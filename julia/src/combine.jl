using DataFrames: antijoin, innerjoin, leftjoin, outerjoin, rightjoin, semijoin

const table_joins = (
    inner_join=innerjoin, left_join=leftjoin, right_join=rightjoin,
    full_join=outerjoin, semi_join=semijoin, anti_join=antijoin,
)

function join_key(arg)
    if Meta.isexpr(arg, :(=), 2) || Meta.isexpr(arg, :kw, 2)
        x, y = arg.args
    elseif (is_call(arg, :(=>)) || is_call(arg, :(==))) && length(arg.args) == 3
        _, x, y = arg.args
    else
        return selection_name(arg)
    end
    selection_name(x) => selection_name(y)
end

function join_keys(arg)
    keys = if is_call(arg, :join_by)
        arg.args[2:end]
    elseif Meta.isexpr(arg, :tuple) || Meta.isexpr(arg, :vect)
        arg.args
    else
        (arg,)
    end
    isempty(keys) && throw(ArgumentError("supply at least one join key"))
    Union{Symbol,Pair{Symbol,Symbol}}[join_key(k) for k in keys]
end

function join_expr(table, verb, args)
    inputs, options = Any[], Expr[]
    seen = Set{Symbol}()
    for arg in args
        if Meta.isexpr(arg, :kw, 2)
            key, value = arg.args
            key in (:by, :na_matches, :makeunique) || throw(ArgumentError("unknown $verb option: $key"))
            key in seen && throw(ArgumentError("repeated $verb option: $key"))
            push!(seen, key)
            push!(options, Expr(:kw, key, key === :by ? QuoteNode(join_keys(value)) : esc(value)))
        else
            push!(inputs, arg)
        end
    end
    1 <= length(inputs) <= 2 || throw(ArgumentError("expected $verb(table, [by])"))
    if length(inputs) == 2
        :by in seen && throw(ArgumentError("supply the join keys only once"))
        push!(options, Expr(:kw, :by, QuoteNode(join_keys(last(inputs)))))
    end
    Expr(:call, :join_table, Expr(:parameters, options...), table, esc(first(inputs)), QuoteNode(verb))
end

function join_table(table, other, verb; by=nothing, na_matches=:na, makeunique::Bool=true)
    lhs, rhs = plain_table(table), plain_table(other)
    isnothing(by) && (by = intersect(propertynames(lhs), propertynames(rhs)))
    isempty(by) && throw(ArgumentError("no common columns; supply join keys with by"))
    matchmissing = na_matches === :na ? :equal : na_matches === :never ? :notequal : na_matches
    join = getproperty(table_joins, verb)
    out = if verb in (:semi_join, :anti_join)
        join(lhs, rhs; on=by, matchmissing)
    elseif verb === :full_join && matchmissing === :notequal
        # DataFrames cannot keep unmatched missing keys on both sides with :notequal.
        flag = gensym(:missing_key)
        lhs, rhs = DataFrame(lhs; copycols=false), DataFrame(rhs; copycols=false)
        lhs[!, flag] = falses(nrow(lhs))
        keys = [k isa Symbol ? k : last(k) for k in by]
        rhs[!, flag] = [any(k -> ismissing(rhs[i, k]), keys) for i in 1:nrow(rhs)]
        joined = join(lhs, rhs; on=[by; flag], matchmissing=:equal, makeunique, order=:left)
        select!(joined, Not(flag))
    else
        order = verb === :right_join ? :right : :left
        join(lhs, rhs; on=by, matchmissing, makeunique, order)
    end
    regroup_like(out, table)
end

function bind_expr(table, verb, args)
    inputs, options = Any[], Expr[]
    for arg in args
        if Meta.isexpr(arg, :kw, 2)
            verb === :bind_rows && arg.args[1] === :id && isempty(options) ||
                throw(ArgumentError("unexpected $verb option: $arg"))
            push!(options, Expr(:kw, :source, esc(arg.args[2])))
        elseif Meta.isexpr(arg, :..., 1)
            push!(inputs, Expr(:..., esc(only(arg.args))))
        else
            push!(inputs, esc(arg))
        end
    end
    Expr(:call, :bind_tables, Expr(:parameters, options...), QuoteNode(verb), table, inputs...)
end

function bind_tables(verb, table, inputs...; source=nothing)
    df = plain_table(table)
    others = map(plain_table, inputs)
    out = verb === :bind_rows ? vcat(df, others...; cols=:union, source) :
                               hcat(df, others...; makeunique=true)
    regroup_like(out, table)
end
