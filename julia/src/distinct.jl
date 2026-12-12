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

function distinct_fast_key(col)
    col isa Vector || return false
    eltype(col) === Missing && return true
    T = Base.nonmissingtype(eltype(col))
    isconcretetype(T) || return false
    T <: Union{Bool,Int,String,Symbol} && return true
    T <: Base.IEEEFloat || return false
    # DataFrames' integer refpool subtracts an offset that must stay exact in T.
    bound = maxintfloat(T)
    all(x -> ismissing(x) || !isfinite(x) || abs(x) < bound, col)
end

function distinct_refine!(next, parents, slots, col::Vector)
    fill!(slots, 0)
    mask = length(slots) - 1
    @inbounds for i in eachindex(parents, col)
        p, x = parents[i], col[i]
        # The old representative is already first in its subgroup.
        if p == i || isequal(x, col[p])
            next[i] = p
            continue
        end
        slot = Int(hash(x, UInt(p)) & UInt(mask)) + 1
        while true
            j = slots[slot]
            if j == 0
                next[i] = slots[slot] = UInt16(i)
                break
            elseif p == parents[j] && isequal(x, col[j])
                next[i] = j
                break
            end
            slot = (slot & mask) + 1
        end
    end
end

const DISTINCT_SMALL_ROWS = 256

function distinct_first_rows(keycols, n)
    n <= 1 && return trues(n)
    # Small-table row IDs fit in UInt16; reuse the same half-full hash table per key.
    parents, next = ones(UInt16, n), Vector{UInt16}(undef, n)
    slots = zeros(UInt16, nextpow(2, 2n))
    for col in keycols
        distinct_refine!(next, parents, slots, col)
        parents, next = next, parents
    end
    parents .== eachindex(parents)
end

function distinct_table(table, columns; keep_all::Bool=false)
    df, keys = plain_table(table), group_keys(table)
    by = isempty(columns) ? propertynames(df) : union(setdiff(keys, columns), columns)
    # Normalize comparison keys, never the rows returned to the caller.
    keycols = AbstractVector[distinct_key_column(df[!, c]) for c in by]
    first_rows = if nrow(df) <= DISTINCT_SMALL_ROWS && all(distinct_fast_key, keycols)
        distinct_first_rows(keycols, nrow(df))
    else
        .!nonunique(DataFrame(keycols, by; copycols=false))
    end
    out = gather_rows(df, first_rows, keep_all ? Colon() : by)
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
