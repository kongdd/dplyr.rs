order_columns(col::Symbol) = (col,)
function order_columns(arg)
    Meta.isexpr(arg, :tuple) && !isempty(arg.args) && all(c -> c isa Symbol, arg.args) &&
        return Tuple(arg.args)
    throw(ArgumentError("expected a column or tuple of columns: $arg"))
end

const ArrangeSpecs = Tuple{Vararg{Tuple{Symbol,Bool}}}

function arrange_spec(arg)::Tuple{Symbol,Bool}
    arg isa Symbol && return (arg, false)
    is_call(arg, :desc) && length(arg.args) == 2 && arg.args[2] isa Symbol &&
        return (arg.args[2], true)
    throw(ArgumentError("expected a column or desc(column) in arrange: $arg"))
end

function order_expr(table, verb, args)
    arrange = verb === :arrange
    allowed = arrange ? (:by_group,) : (:order_by, :n, :prop, :by, :with_ties, :na_rm)
    columns, options, seen = Any[], Expr[], Set{Symbol}()
    for arg in args
        if Meta.isexpr(arg, :kw, 2) || Meta.isexpr(arg, :(=), 2)
            key, value = arg.args
            key in allowed || throw(ArgumentError("unknown $verb option: $key"))
            key in seen && throw(ArgumentError("repeated $verb option: $key"))
            push!(seen, key)
            if key === :order_by
                push!(columns, value)
            else
                rhs = key === :by ? QuoteNode(value === :nothing ? () : order_columns(value)) : esc(value)
                push!(options, Expr(:kw, key, rhs))
            end
        else
            push!(columns, arg)
        end
    end
    parameters = Expr(:parameters, options...)
    if arrange
        return Expr(:call, :arrange_table, parameters, table, QuoteNode(Tuple(map(arrange_spec, columns))))
    end
    length(columns) == 1 || throw(ArgumentError("$verb requires one order_by argument"))
    :n in seen && :prop in seen && throw(ArgumentError("supply n or prop, not both"))
    Expr(:call, :slice_ordered_table, parameters, table, QuoteNode(order_columns(only(columns))), verb === :slice_max)
end

order_missing(x) = ismissing(x) || (x isa AbstractFloat && isnan(x))
# Julia orders signed zeros separately; dplyr gives them the same rank.
order_value(x) = x isa AbstractFloat && iszero(x) ? zero(x) : x

function order_less(columns, descending, i, j)
    for (col, rev) in zip(columns, descending)
        a, b = col[i], col[j]
        na, nb = order_missing(a), order_missing(b)
        na != nb && return nb
        na && continue
        a, b = order_value(a), order_value(b)
        isless(a, b) && return !rev
        isless(b, a) && return rev
    end
    false
end

const ArrangeBuiltin = Union{Missing,Bool,Base.BitInteger,Base.IEEEFloat,String,SubString{String},Symbol}

function arrange_builtin(col)
    T = eltype(col)
    T === Missing || (T <: ArrangeBuiltin && isconcretetype(Base.nonmissingtype(T)))
end

# Gather an indirectly indexed sort key once, not on every comparison.
arrange_values(col) = col isa SubArray && !(col isa StridedVector) && arrange_builtin(col) ? collect(col) : col

@inline function arrange_key_less(a, b, descending)
    order_missing(a) && return false
    order_missing(b) && return true
    a, b = order_value(a), order_value(b)
    descending ? isless(b, a) : isless(a, b)
end

function arrange_column!(rows, runs, next, col, descending, refine)
    lt(i, j) = @inbounds arrange_key_less(col[i], col[j], descending)
    for run in runs
        sort!(view(rows, run); lt)
        refine || continue
        # Only ties on every preceding key need another pass.
        start = first(run)
        for i in (start + 1):last(run)
            if lt(rows[start], rows[i])
                i - start > 1 && push!(next, start:(i - 1))
                start = i
            end
        end
        last(run) > start && push!(next, start:last(run))
    end
end

# Dense integers and repeated labels can share the same stable counting passes.
function compact_order!(rows, columns)
    length(rows) >= 128 && all(c -> first(c) isa Union{Vector{Int},Vector{String}}, columns) || return false
    keys = Tuple{Vector{Int},Bool,Int,Int}[]
    for (col, desc) in columns
        if col isa Vector{String}
            # Bound dictionary growth on identifier columns; compare those instead.
            codes = similar(rows)
            ranked = rank_keys!(codes, col, eachindex(col), length(rows) ÷ 16)
            isnothing(ranked) && return false
            push!(keys, (codes, desc, 1, length(last(ranked))))
        else
            values = col::Vector{Int}
            lo, hi = extrema(values)
            span = unsigned(hi) - unsigned(lo)
            span < length(rows) || return false
            push!(keys, (values, desc, lo, Int(span) + 1))
        end
    end
    src, dst = rows, similar(rows)
    counts = Int[]
    for (values, desc, lo, n) in Iterators.reverse(keys)
        n == 1 && continue
        fill!(resize!(counts, n), 0)
        @inbounds for v in values
            counts[v - lo + 1] += 1
        end
        pos = 1
        for b in (desc ? (n:-1:1) : (1:n))
            counts[b], pos = pos, pos + counts[b]
        end
        @inbounds for i in src
            b = values[i] - lo + 1
            dst[counts[b]] = i
            counts[b] += 1
        end
        src, dst = dst, src
    end
    src === rows || copyto!(rows, src)
    true
end

Base.@nospecializeinfer function arrange_table(table, @nospecialize(specs::ArrangeSpecs); by_group::Bool=false)
    df = plain_table(table)
    columns = Tuple{AbstractVector,Bool}[]
    if by_group
        for name in group_keys(table)
            push!(columns, (arrange_values(df[!, name]), false))
        end
    end
    for (name, descending) in specs
        push!(columns, (arrange_values(df[!, name]), descending))
    end

    rows = collect(1:nrow(df))
    if any(s -> !arrange_builtin(first(s)), columns)
        # Retain the original comparator for user-defined orderings.
        keys, descending = Tuple(map(first, columns)), Tuple(map(last, columns))
        sort!(rows; lt=(i, j) -> order_less(keys, descending, i, j))
    elseif length(rows) > 1 && !isempty(columns) && !compact_order!(rows, columns)
        runs, next = [1:length(rows)], UnitRange{Int}[]
        for (i, (col, descending)) in enumerate(columns)
            isempty(runs) && break
            arrange_column!(rows, runs, next, col, descending, i < length(columns))
            empty!(runs)
            runs, next = next, runs
        end
    end
    regroup_like(arrange_rows(df, rows), table)
end

function arrange_rows(df, rows)
    # copy retains even non-note metadata; keep row indexing for tagged tables.
    if df isa DataFrame && !isempty(rows) && length(rows) == nrow(df) &&
       isempty(metadatakeys(df)) && isempty(colmetadatakeys(df))
        for i in eachindex(rows)
            rows[i] == i || return df[rows, :]
        end
        for col in eachcol(df)
            join_gatherable(col) || return df[rows, :]
        end
        # Unlike indexed gathers, copy does not throw for unassigned references.
        return copy(df)
    end
    df[rows, :]
end

function slice_order_groups(df, columns; sort)
    isempty(columns) && return (1:nrow(df),)
    table, by = comparison_keys(df, collect(columns))
    groups = groupby(table, by; sort)
    rows = [Int[] for _ in 1:length(groups)]
    for (row, group) in enumerate(groupindices(groups))
        push!(rows[group], row)
    end
    rows
end

function slice_order_size(len, amount, proportional)
    v = proportional ? clamp(amount, -1, 1) * len : clamp(amount, -len, len)
    Int(v < 0 ? ceil(len + v) : floor(v))
end

function slice_order_first!(rows, group, lt, keep, with_ties)
    best = 1
    for k in 2:length(group)
        lt(group[k], group[best]) && (best = k)
    end
    row = group[best]
    # Equal ranking keys share the same missingness.
    keep(row) || return
    push!(rows, row)
    with_ties || return
    for k in (best + 1):length(group)
        !lt(row, group[k]) && push!(rows, group[k])
    end
end

function slice_ordered_table(table, names, desc; n=1, prop=nothing, by=(), with_ties::Bool=true, na_rm::Bool=false)
    proportional = !isnothing(prop)
    amount = proportional ? prop : n
    amount isa Real && !(amount isa Bool) && (proportional ? !isnan(amount) : isinteger(amount) || isinf(amount)) ||
        throw(ArgumentError(proportional ? "prop must be a number" : "n must be a round number"))

    df, keys = plain_table(table), group_keys(table)
    isempty(keys) || isempty(by) || throw(ArgumentError("by cannot be used on a grouped table"))
    columns = map(c -> df[!, c], names)
    descending = map(_ -> desc, names)
    lt(i, j) = order_less(columns, descending, i, j)
    # Filter only after ranking: incomplete composite keys may precede complete keys.
    keep(row) = !na_rm || all(col -> !order_missing(col[row]), columns)
    rows = Int[]
    for group in slice_order_groups(df, isempty(keys) ? by : keys; sort=!isempty(keys))
        take = slice_order_size(length(group), amount, proportional)
        iszero(take) && continue
        if take == 1
            slice_order_first!(rows, group, lt, keep, with_ties)
            continue
        end
        group = sort!(group isa AbstractRange ? collect(group) : group; lt)
        if with_ties
            while take < length(group) && !lt(group[take], group[take + 1])
                take += 1
            end
        end
        for k in 1:take
            row = group[k]
            keep(row) && push!(rows, row)
        end
    end
    regroup_like(df[rows, :], table)
end
