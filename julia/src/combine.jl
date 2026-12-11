using Tables: allocatecolumn
using DataFrames: antijoin, innerjoin, leftjoin, outerjoin, rightjoin, semijoin, metadatakeys, colmetadatakeys, ncol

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

bind_rows(df, others...; source) = vcat(df, others...; cols=:union, source)

function bind_rows(df::DataFrame, other::DataFrame, rest::DataFrame...; source)
    if isnothing(source)
        out = bind_dense_rows(DataFrame[df, other, rest...])
        isnothing(out) || return out
    end
    vcat(df, other, rest...; cols=:union, source)
end

bind_eltype(col::Vector) = eltype(col)
bind_eltype(::Nothing) = Missing

function bind_dense_column(::Type{T}, offsets, cols) where T
    out = allocatecolumn(T, last(offsets))
    for (j, src) in enumerate(cols)
        values = isnothing(src) ? Iterators.repeated(missing, offsets[j+1] - offsets[j]) : src
        copyto!(out, offsets[j] + 1, values)
    end
    out
end

function bind_dense_rows(dfs::Vector{DataFrame})
    # Let DataFrames handle metadata and non-dense columns. Only drop zero-column frames:
    # a typed, zero-row frame still contributes its schema and missingness.
    for df in dfs
        isempty(metadatakeys(df)) && isempty(colmetadatakeys(df)) || return nothing
        all(col -> col isa Vector, eachcol(df)) || return nothing
    end
    filter!(df -> ncol(df) != 0, dfs)
    names = Symbol[]
    for df in dfs
        union!(names, propertynames(df))
    end

    offsets = cumsum([0; nrow.(dfs)])
    cols = Vector{Union{Nothing,Vector}}(undef, length(dfs))
    out = Vector{AbstractVector}(undef, length(names))
    for (i, name) in enumerate(names)
        for (j, df) in enumerate(dfs)
            cols[j] = hasproperty(df, name) ? df[!, name] : nothing
        end
        T = mapreduce(bind_eltype, promote_type, cols)
        out[i] = bind_dense_column(T, offsets, cols)
    end
    DataFrame(out, names; copycols=false)
end

function bind_tables(verb, table, inputs...; source=nothing)
    df = plain_table(table)
    others = map(plain_table, inputs)
    out = verb === :bind_rows ? bind_rows(df, others...; source) :
                               hcat(df, others...; makeunique=true)
    regroup_like(out, table)
end
