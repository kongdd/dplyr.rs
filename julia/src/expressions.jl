const row_context = gensym(:row_context)

const row_calls = (:+, :-, :*, :/, :^, :%, :!, :&, :|, :abs, :abs2, :sqrt, :log, :exp,
                   :ismissing, :isnan, :isfinite, :isinf, :isequal, :isodd, :iseven,
                   :startswith, :endswith, :contains, :occursin, :coalesce, :ifelse)

function column_expression(x, bind)
    if x isa Symbol
        x in (:missing, :nothing, :NaN, :Inf) && return esc(x)
        return bind(x)
    elseif x isa QuoteNode || !(x isa Expr)
        return x
    elseif Meta.isexpr(x, :call)
        f, args = first(x.args), x.args[2:end]
        if f === :! && length(args) == 1 && is_call(only(args), :!) && length(only(args).args) == 2
            return esc(only(args).args[2])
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
            a, b = map(x -> column_expression(x, bind), args)
            return :(broadcast(query_compare, Ref($(esc(f))), $a, $b))
        elseif f in (:in, :∈, :∉) && length(args) == 2
            a, b = map(x -> column_expression(x, bind), args)
            return :(broadcast($(esc(f)), $a, Ref($b)))
        end
        # Rewrite the private argument list in place; lowered nodes need not share a type.
        keywords = false
        for (i, arg) in enumerate(args)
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

function expression_mutation(name, rhs)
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
    f = column_program(body, params, fallback)
    :(Mutation($(QuoteNode(name)), $(QuoteNode(columns)), $f, false))
end

function table_filter_expr(table, call, args)
    if !isnothing(filter_parts(call))
        result = filter_expr(:(plain_table($table)), call)
        return :(regroup_like($result, $table))
    end
    isempty(args) && return table
    :(regroup_like(filter_rows(plain_table($table), group_keys($table), $(filter_conditions(args))), $table))
end

filter_conditions(args) = Expr(:tuple, (expression_mutation(:filter, arg) for arg in args)...)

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
        result = condition(map(c -> c === row_context ? Base.OneTo(nrow(df)) : df[!, c], condition.inputs)...)
        if result isa AbstractVector
            length(result) == length(keep) || throw(ArgumentError("filter must return one value per row"))
            for (i, value) in enumerate(result)
                keep[i] &= filter_bool(value)
            end
        else
            keep .&= filter_bool(result)
        end
    end
end

filter_bool(::Missing) = false
filter_bool(x::Bool) = x
filter_bool(x) = throw(ArgumentError("filter must return true, false or missing, got $(typeof(x))"))
