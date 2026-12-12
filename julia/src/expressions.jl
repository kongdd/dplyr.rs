const row_context = gensym(:row_context)

const row_calls = (:+, :-, :*, :/, :^, :%, :!, :&, :|, :abs, :abs2, :sqrt, :log, :exp,
                   :ismissing, :isnan, :isfinite, :isinf, :isequal, :isodd, :iseven,
                   :startswith, :endswith, :contains, :occursin, :coalesce, :ifelse)

const column_constants = (:missing, :nothing, :NaN, :Inf)

function column_expression(x, bind)
    if x isa Symbol
        x in column_constants && return esc(x)
        return bind(x)
    elseif x isa QuoteNode || !(x isa Expr)
        return x
    elseif Meta.isexpr(x, :call)
        f, args = first(x.args), x.args[2:end]
        if f === :! && length(args) == 1 && is_call(args[1], :!) && length(args[1].args) == 2
            return esc(args[1].args[2])
        end
        if f in (:n, :row_number) && isempty(args)
            ctx = bind(row_context)
            return f === :n ? :(length($ctx)) : :(Base.OneTo(length($ctx)))
        elseif f === :case_when
            out = missing
            for arg in Iterators.reverse(args)
                is_call(arg, :(=>)) && length(arg.args) == 3 ||
                    throw(ArgumentError("case_when expects condition => value"))
                a, b = map(x -> column_expression(x, bind), arg.args[2:end])
                out = :(broadcast(case_pick, $a, $b, $out))
            end
            return out
        elseif f in comparisons && length(args) == 2
            a, b = column_expression(args[1], bind), column_expression(args[2], bind)
            return :(broadcast(query_compare, Ref($(esc(f))), $a, $b))
        elseif f in (:in, :∈, :∉) && length(args) == 2
            a, b = map(x -> column_expression(x, bind), args)
            return :(broadcast($(esc(f)), $a, Ref($b)))
        end
        # Rewrite the private argument list in place; lowered nodes need not share a type.
        keywords = false
        for i in eachindex(args)
            arg = args[i]
            args[i] = if Meta.isexpr(arg, :parameters)
                keywords = true  # Keywords are caller options, not column names.
                Expr(:parameters, [Expr(:kw, opt.args[1], esc(opt.args[2])) for opt in arg.args]...)
            elseif Meta.isexpr(arg, :kw)
                keywords = true
                Expr(:kw, arg.args[1], esc(arg.args[2]))
            else
                column_expression(arg, bind)
            end
        end
        if f isa Symbol && haskey(row_helpers, f)
            return :(broadcast($(getproperty(row_helpers, f)), $(args...)))
        elseif f in row_calls && !keywords
            return :(broadcast($(esc(f)), $(args...)))
        end
        callable = f isa Symbol && haskey(column_helpers, f) ? getproperty(column_helpers, f) : esc(f)
        return Expr(:call, callable, args...)
    elseif Meta.isexpr(x, :., 2) && Meta.isexpr(x.args[2], :tuple)
        f, args = x.args
        callable = f isa Symbol && haskey(row_helpers, f) ? getproperty(row_helpers, f) : esc(f)
        return :(broadcast($callable, $(map(x -> column_expression(x, bind), args.args)...)))
    elseif x.head in (:&&, :||)
        f = x.head === :&& ? (&) : (|)
        return :(broadcast($f, $(map(x -> column_expression(x, bind), x.args)...)))
    elseif Meta.isexpr(x, :comparison)
        args = x.args
        pairs = [Expr(:call, args[i], args[i-1], args[i+1]) for i in 2:2:length(args)]
        return column_expression(reduce((a, b) -> Expr(:&&, a, b), pairs), bind)
    elseif x.head in (:vect, :tuple) || Meta.isexpr(x, :macrocall) && first(x.args) === Symbol("@r_str")
        return esc(x)
    end
    throw(ArgumentError("unsupported column expression: $x"))
end

query_compare(op, x, y) = order_missing(x) || order_missing(y) ? missing : op(x, y)

include("expression_program.jl")

function expression_mutation(name, rhs, kernel=nothing)
    columns, params = Symbol[], Symbol[]
    function bind(col)
        i = findfirst(==(col), columns)
        !isnothing(i) && return params[i]
        push!(columns, col)
        push!(params, gensym(col))
        last(params)
    end
    body = column_expression(rhs, bind)
    context = findfirst(==(row_context), columns)
    if !isnothing(context) && length(columns) > 1
        # A referenced column already carries the size of this group.
        deleteat!(columns, context)
        param = splice!(params, context)
        body = :(let $param = $(first(params)); $body end)
    end
    fallback = Expr(:->, Expr(:tuple, params...), body)
    f = column_program(body, params, fallback, kernel)
    :(Mutation($(QuoteNode(name)), $(QuoteNode(columns)), $f, false))
end

function table_filter_expr(table, call, args)
    isempty(args) && return table
    fallback = :(regroup_like(filter_rows(plain_table($table), group_keys($table), $(filter_conditions(args))), $table))
    parts = filter_parts(call)
    if !isnothing(parts)
        result = filter_expr(:(plain_table($table)), call)
        return :($(builtin_binding(comparisons[first(parts)])) ? regroup_like($result, $table) : $fallback)
    end
    length(args) == 1 || return fallback
    condition = args[1]
    predicate = unary_filter_parts(condition)
    # Grouped conditions still run on group views, and shadowed functions use the caller's path.
    if !isnothing(predicate)
        name, col, negated = predicate
        guard = base_filter_binding(name)
        negated && (guard = :($guard && $(base_filter_binding(:!))))
        x = gensym(:column)
        return :(if $table isa DataFrame && $guard && ($x = $table[!, $(QuoteNode(col))]) isa PrimitiveFilterColumn
                     $table[column_predicate_mask($(getfield(Base, name)), $x, $negated), :]
                 else
                     $fallback
                 end)
    end
    Meta.isexpr(condition, :call, 3) || return fallback
    op, lhs, rhs = condition.args
    op in comparisons && lhs isa Symbol && rhs isa Symbol &&
        lhs ∉ column_constants && rhs ∉ column_constants || return fallback
    :(if $table isa DataFrame && $(base_filter_binding(op))
          filter_columns($table, $(getfield(Base, op)), $(QuoteNode(lhs)), $(QuoteNode(rhs)))
      else
          $fallback
      end)
end

function base_filter_binding(name)
    binding = esc(name)
    :($(Expr(:isdefined, binding)) && $binding === $(getfield(Base, name)))
end

function unary_filter_parts(condition)
    negated = is_call(condition, :!) && length(condition.args) == 2
    call = negated ? condition.args[2] : condition
    Meta.isexpr(call, :call, 2) || return nothing
    name, col = call.args
    name in (:ismissing, :isnan, :isfinite, :isinf) && col isa Symbol && col ∉ column_constants || return nothing
    (name, col, negated)
end

# One executor signature for any number of predicates, without a vararg constructor.
function filter_conditions(args)
    conditions = gensym(:conditions)
    block = Expr(:block, :(local $conditions = Vector{Mutation}(undef, $(length(args)))))
    for i in eachindex(args)
        push!(block.args, :($conditions[$i] = $(filter_condition(args[i]))))
    end
    push!(block.args, conditions)
    block
end

struct LiteralFilter{F,T} <: Function
    op::F
    bound::T
end

(f::LiteralFilter)(x) = broadcast(query_compare, Ref(f.op), x, f.bound)

struct UnaryFilter{F} <: Function
    predicate::F
    negated::Bool
end

function (f::UnaryFilter)(x)
    result = broadcast(f.predicate, x)
    f.negated ? broadcast(!, result) : result
end

function filter_condition(arg)
    predicate = unary_filter_parts(arg)
    if !isnothing(predicate)
        name, _, negated = predicate
        return expression_mutation(:filter, arg, UnaryFilter(getfield(Base, name), negated))
    end
    parts = literal_filter_parts(arg)
    isnothing(parts) && return expression_mutation(:filter, arg)
    idx, col, bound = parts
    col in column_constants && return expression_mutation(:filter, arg)
    expression_mutation(:filter, arg, LiteralFilter(getfield(Base, comparisons[idx]), bound))
end

function filter_rows(df, keys, conditions)
    keep = trues(nrow(df))
    if isempty(keys)
        apply_conditions!(keep, df, conditions)
    else
        for rows in slice_order_groups(df, keys; sort=false)
            apply_conditions!(view(keep, rows), view(df, rows, :), conditions)
        end
    end
    df[keep, :]
end

function apply_conditions!(keep, df, conditions)
    for condition in conditions
        column(c) = c === row_context ? Base.OneTo(nrow(df)) : df[!, c]
        inputs = condition.inputs
        if length(inputs) == 1
            x = column(only(inputs))
            f = condition.f
            if !condition.rowwise && keep isa BitVector && x isa PrimitiveFilterColumn &&
               f isa Union{UnaryFilter,LiteralFilter}
                apply_column_filter!(keep, f, x)
            else
                apply_filter_result!(keep, condition(x))
            end
        else
            apply_filter_result!(keep, condition(map(column, inputs)...))
        end
    end
end

function apply_filter_result!(keep, result)
    if result isa AbstractVector
        length(result) == length(keep) || throw(ArgumentError("filter must return one value per row"))
        for (i, value) in enumerate(result)
            keep[i] &= filter_bool(value)
        end
    else
        keep .&= filter_bool(result)
    end
    keep
end

filter_bool(::Missing) = false
filter_bool(x::Bool) = x
filter_bool(x) = throw(ArgumentError("filter must return true, false or missing, got $(typeof(x))"))

function filter_columns(df, op::F, lhs, rhs) where F
    x = df[!, lhs]
    y = rhs === lhs ? x : df[!, rhs]
    df[column_comparison_mask(op, x, y), :]
end

const PrimitiveFilterColumn = Union{BitVector,Vector{<:Union{Missing,Bool,Base.BitInteger,Base.IEEEFloat}}}

function column_predicate_mask(f::F, x::PrimitiveFilterColumn, negated::Bool) where F
    keep = BitVector(undef, length(x))
    @inbounds for i in eachindex(x)
        value = f(x[i])
        keep[i] = filter_bool(negated ? !value : value)
    end
    keep
end

filter_value(f::LiteralFilter, x) = query_compare(f.op, x, f.bound)
function filter_value(f::UnaryFilter, x)
    value = f.predicate(x)
    f.negated ? !value : value
end

function apply_column_filter!(keep::BitVector, f::F, x::PrimitiveFilterColumn) where F
    length(x) == length(keep) || throw(ArgumentError("filter must return one value per row"))
    # Read every row even if an earlier condition rejected it.
    @inbounds for i in eachindex(x)
        keep[i] &= filter_bool(filter_value(f, x[i]))
    end
end

function column_comparison_mask(op, x, y)
    apply_filter_result!(trues(length(x)), broadcast(query_compare, Ref(op), x, y))
end

comparison_present(x) = !ismissing(x) && !(x isa AbstractFloat && isnan(x))

function column_comparison_mask(op::F, x::PrimitiveFilterColumn, y::PrimitiveFilterColumn) where F
    keep = BitVector(undef, length(x))
    @inbounds for i in eachindex(x, y)
        a, b = x[i], y[i]
        # Reject NaN even for !=; let Base compare the original types without promoting them.
        keep[i] = comparison_present(a) && comparison_present(b) && filter_bool(op(a, b))
    end
    keep
end

# Cache kernels by operand type, not by column name or query shape.
for name in comparisons
    F = typeof(getfield(Base, name))
    precompile(filter_columns, (DataFrame, F, Symbol, Symbol))
    for X in (Int, Float64), Y in (Int, Float64),
        A in (X, Union{Missing,X}), B in (Y, Union{Missing,Y})
        precompile(column_comparison_mask, (F, Vector{A}, Vector{B}))
    end
end
