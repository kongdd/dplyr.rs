# Expand only the small query plan, never a Julia function specialised on the input table.
const comparisons = (:>, :>=, :<, :<=, :(==), :(!=))
const reductions = (:mean, :sum, :minimum, :maximum)
is_call(x, f) = Meta.isexpr(x, :call) && first(x.args) === f

query_calls(block) = Meta.isexpr(block, :block) ? filter(x -> !(x isa LineNumberNode), block.args) : [block]

# Julia moves arguments after `;` ahead of positional arguments in the AST.
function ordered_args(call)
    args = call.args
    length(args) > 1 && Meta.isexpr(args[2], :parameters) ?
        [args[3:end]; args[2].args] : args[2:end]
end

function filter_parts(call)
    cond = only(call.args[2:end])
    Meta.isexpr(cond, :call, 3) || throw(ArgumentError("expected filter(column > number)"))
    op, x, value = cond.args
    k = findfirst(==(op), comparisons)
    !isnothing(k) && x isa Symbol && value isa Union{Int64,Float64} || throw(ArgumentError("unsupported filter: $cond"))
    k, x, value
end

function filter_expr(df, call)
    k, col, value = filter_parts(call)
    :(_before_mutate($df, $(getfield(Base, comparisons[k])), $(QuoteNode(col)), $value))
end

function plan(block)
    inputs, outputs, steps = Symbol[], Symbol[], Step[]
    function column(x)
        x isa Symbol || throw(ArgumentError("expected a column name: $x"))
        x in inputs || push!(inputs, x)
        findfirst(==(x), inputs) - 1
    end
    function output(x)
        x isa Symbol && !(x in outputs) || throw(ArgumentError("invalid or duplicate output: $x"))
        push!(outputs, x)
    end
    calls = query_calls(block)
    !isempty(calls) && is_call(last(calls), :summarise) || throw(ArgumentError("end the query with summarise(...)"))
    grouped = false
    for (j, call) in enumerate(calls)
        if is_call(call, :filter) && !grouped && length(call.args) == 2
            k, x, value = filter_parts(call)
            s = value isa Int64 ? Step(k-1, column(x), value, 0) : Step(k+5, column(x), 0, value)
            push!(steps, s)
        elseif is_call(call, :group_by) && !grouped && length(call.args) > 1
            grouped = true
            for x in call.args[2:end]
                output(x)
                push!(steps, Step(12, column(x), 0, 0))
            end
        elseif j == length(calls) && length(call.args) > 1
            for arg in call.args[2:end]
                Meta.isexpr(arg, :kw, 2) || throw(ArgumentError("expected name = reduction(column)"))
                name, expr = arg.args
                output(name)
                if is_call(expr, :n) && length(expr.args) == 1
                    push!(steps, Step(13, 0, 0, 0))
                    continue
                end
                Meta.isexpr(expr, :call) && length(expr.args) in (2, 3) || throw(ArgumentError("unsupported summary: $expr"))
                op, x = expr.args[1:2]
                k = findfirst(==(op), reductions)
                isnothing(k) && throw(ArgumentError("unsupported reduction: $op"))
                na_rm = false
                if length(expr.args) == 3
                    opt = expr.args[3]
                    Meta.isexpr(opt, :kw, 2) && opt.args[1] === :na_rm && opt.args[2] isa Bool ||
                        throw(ArgumentError("expected na_rm = true or false"))
                    na_rm = opt.args[2]
                end
                push!(steps, Step(13+k, column(x), na_rm, 0))
            end
        else
            throw(ArgumentError("expected filter → optional group_by → summarise; got $call"))
        end
    end
    (; inputs, steps, outputs)
end

function native_query(df, block)
    names, steps, outputs = plan(block)
    :(_run($df, $(QuoteNode(names)), $(QuoteNode(steps)), $(QuoteNode(outputs))))
end

function mutation(arg)
    Meta.isexpr(arg, :kw, 2) && first(arg.args) isa Symbol || throw(ArgumentError("expected name = f(column, ...)"))
    name, rhs = arg.args
    rowwise = Meta.isexpr(rhs, :., 2) && Meta.isexpr(rhs.args[2], :tuple)
    rowwise || Meta.isexpr(rhs, :call) || throw(ArgumentError("expected f(column, ...) or f.(column, ...)"))
    inputs = rowwise ? rhs.args[2].args : rhs.args[2:end]
    !isempty(inputs) && all(x -> x isa Symbol, inputs) || throw(ArgumentError("expected column names in $rhs"))
    :(Mutation($(QuoteNode(name)), $(QuoteNode(Symbol[inputs...])), $(esc(first(rhs.args))), $rowwise))
end

function mutate_tail(keys, tail)
    isempty(tail) && return nothing
    block(calls) = plan(Expr(:block, calls...))
    isempty(keys) && return (full=block(tail), compact=nothing)
    # Filters act on the mutated rows before Rust groups them for the final summary.
    pos = something(findfirst(call -> !is_call(call, :filter), tail), length(tail) + 1)
    insert!(tail, pos, Expr(:call, :group_by, keys...))
    full = block(tail)
    tail[pos] = Expr(:call, :group_by, gensym(:group))
    compact = block(tail)
    (full=full, compact=isdisjoint(keys, compact.inputs) ? compact : nothing)
end

function mutate_query(df, calls, last_mutate)
    keys = Symbol[]
    for (i, call) in enumerate(calls[1:last_mutate])
        if is_call(call, :filter)
            df = filter_expr(df, call)
        elseif is_call(call, :group_by)
            cols = call.args[2:end]
            isempty(keys) && !isempty(cols) && all(x -> x isa Symbol, cols) || throw(ArgumentError("expected one group_by(columns...)"))
            append!(keys, cols)
        elseif is_call(call, :mutate)
            length(call.args) > 1 || throw(ArgumentError("expected mutate(name = f(column), ...)"))
            mutations = map(mutation, call.args[2:end])
            tail = i == last_mutate ? mutate_tail(keys, calls[i+1:end]) : nothing
            df = :(_mutate!(DataFrame($df), $(QuoteNode(copy(keys))), [$(mutations...)], $(QuoteNode(tail))))
        else
            throw(ArgumentError("expected filter, group_by or mutate; got $call"))
        end
    end
    df
end

function needs_table_transform(verb, args)
    (verb in (:mutate, :summarise) && any(a -> is_call(a, :across), args)) ||
        (verb === :summarise && any(is_distinct_summary, args))
end

# Keep the fused Rust / UDF plan for a filter → group → mutate → summary pipeline.
# Verbs that change the schema or expose a grouped table execute one stage at a time.
function fused_pipeline(calls)
    isempty(calls) && return false
    (is_call(last(calls), :mutate) || is_call(last(calls), :summarise)) || return false
    grouped = mutated = false
    for (i, call) in enumerate(calls)
        if is_call(call, :group_by)
            (grouped || length(call.args) < 2 || !all(x -> x isa Symbol, call.args[2:end])) && return false
            grouped = true
        elseif is_call(call, :filter)
            grouped && !mutated && return false
        elseif is_call(call, :mutate) || (i == length(calls) && is_call(call, :summarise))
            needs_table_transform(first(call.args), ordered_args(call)) && return false
            mutated |= is_call(call, :mutate)
        else
            return false
        end
    end
    true
end

"""
    @dplyr table |> verb(...) |> ...
    @dplyr table begin ... end

Apply dplyr table verbs to a DataFrame or a GroupedDataFrame.
"""
macro dplyr(df)
    block = Expr(:block)
    while is_call(df, :|>) && length(df.args) == 3
        _, df, call = df.args
        push!(block.args, call)
    end
    isempty(block.args) && throw(ArgumentError("expected a table followed by |> verb(...)"))
    reverse!(block.args)
    expand_query(df, block)
end

macro dplyr(df, block)
    expand_query(df, block)
end

function expand_query(df, block)
    calls = query_calls(block)
    isempty(calls) && throw(ArgumentError("expected a table verb"))
    fused_pipeline(calls) || return table_query(esc(df), calls)
    last_mutate = findlast(c -> is_call(c, :mutate), calls)
    fused(input) = isnothing(last_mutate) ? native_query(input, block) : mutate_query(input, calls, last_mutate)
    first_nonfilter = findfirst(c -> !is_call(c, :filter), calls)
    is_call(calls[first_nonfilter], :group_by) && return fused(:(plain_table($(esc(df)))))
    input = gensym(:input)
    :(let $input = $(esc(df))
          $input isa GroupedDataFrame ? $(table_query(input, calls)) : $(fused(input))
      end)
end
