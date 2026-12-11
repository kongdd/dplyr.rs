# Expand only the small query plan, never a Julia function specialised on the input table.
const comparisons = (:>, :>=, :<, :<=, :(==), :(!=))
const reductions = (:mean, :sum, :minimum, :maximum)
is_call(x, f) = Meta.isexpr(x, :call) && first(x.args) === f

query_calls(block) = Meta.isexpr(block, :block) ? filter(x -> !(x isa LineNumberNode), block.args) : [block]

function filter_parts(call)
    cond = only(call.args[2:end])
    Meta.isexpr(cond, :call, 3) || throw(ArgumentError("expected filter(column > number)"))
    op, x, value = cond.args
    k = findfirst(==(op), comparisons)
    !isnothing(k) && x isa Symbol && value isa Union{Int64,Float64} || throw(ArgumentError("unsupported filter: $cond"))
    k, x, value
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
    inputs, steps, outputs
end

function native_query(df, block)
    names, steps, outputs = plan(block)
    :(_run($df, $(QuoteNode(names)), $(QuoteNode(steps)), $(QuoteNode(outputs))))
end

"""Query a DataFrame with filter, group_by, mutate and summarise."""
macro dplyr(df, block)
    calls = query_calls(block)
    last_mutate = findlast(x -> is_call(x, :mutate), calls)
    isnothing(last_mutate) && return native_query(esc(df), block)
    mutate_query(esc(df), calls, last_mutate)
end
