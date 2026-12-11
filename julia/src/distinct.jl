using DataFrames: nonunique

distinct_negative_zero(x) = x isa AbstractFloat && iszero(x) && signbit(x)

function distinct_key_column(col)
    typeintersect(eltype(col), AbstractFloat) === Union{} && return col
    any(distinct_negative_zero, col) || return col
    map(x -> distinct_negative_zero(x) ? zero(x) : x, col)
end

function comparison_keys(df, keys)
    table, by = df, keys
    for (i, key) in pairs(keys)
        column = df[!, key]
        normalized = distinct_key_column(column)
        normalized === column && continue
        if by === keys
            table, by = DataFrame(df; copycols=false), copy(keys)
        end
        # Group by a temporary key so reductions still see the original column.
        by[i] = gensym(key)
        table[!, by[i]] = normalized
    end
    table, by
end

function distinct_table(table, columns; keep_all::Bool=false)
    df, keys = plain_table(table), group_keys(table)
    by = isempty(columns) ? propertynames(df) : union(setdiff(keys, columns), columns)
    # Normalize comparison keys, never the rows returned to the caller.
    keycols = AbstractVector[distinct_key_column(df[!, c]) for c in by]
    first_rows = .!nonunique(DataFrame(keycols, by; copycols=false))
    out = df[first_rows, keep_all ? Colon() : by]
    regroup_like(out, table)
end

function distinct_expr(table, args)
    columns, keep_all = Symbol[], nothing
    for arg in args
        if Meta.isexpr(arg, :kw, 2)
            key, value = arg.args
            key === :keep_all && isnothing(keep_all) || throw(ArgumentError("expected one keep_all option in distinct"))
            keep_all = esc(value)
        else
            push!(columns, selection_name(arg))
        end
    end
    :(distinct_table($table, $(QuoteNode(columns)); keep_all=$(something(keep_all, false))))
end

struct DistinctCount <: Function
    na_rm::Bool
end

distinct_missing(x) = ismissing(x) || (x isa Number && isnan(x))

function (f::DistinctCount)(cols...)
    rows = zip(map(distinct_key_column, cols)...)
    length(Set(f.na_rm ? Iterators.filter(row -> !any(distinct_missing, row), rows) : rows))
end

is_distinct_summary(arg) = Meta.isexpr(arg, :kw, 2) && is_call(last(arg.args), :n_distinct)

function distinct_summary_assignment(arg)
    name, rhs = arg.args
    name isa Symbol || throw(ArgumentError("expected a summary output name"))
    columns, na_rm = Symbol[], nothing
    for item in ordered_args(rhs)
        if Meta.isexpr(item, :kw, 2)
            key, value = item.args
            key === :na_rm && value isa Bool && isnothing(na_rm) ||
                throw(ArgumentError("expected one na_rm = true or false in n_distinct"))
            na_rm = value
        else
            push!(columns, selection_name(item))
        end
    end
    isempty(columns) && throw(ArgumentError("n_distinct requires at least one column"))
    :(Mutation($(QuoteNode(name)), $(QuoteNode(unique!(columns))), DistinctCount($(something(na_rm, false))), false))
end
