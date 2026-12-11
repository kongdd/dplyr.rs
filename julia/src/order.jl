order_columns(col::Symbol) = (col,)
function order_columns(arg)
    Meta.isexpr(arg, :tuple) && !isempty(arg.args) && all(c -> c isa Symbol, arg.args) &&
        return Tuple(arg.args)
    throw(ArgumentError("expected a column or tuple of columns: $arg"))
end

function arrange_spec(arg)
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

function arrange_table(table, specs; by_group::Bool=false)
    df = plain_table(table)
    by_group && (specs = (map(k -> (k, false), group_keys(table))..., specs...))
    columns = map(s -> df[!, s[1]], specs)
    descending = map(last, specs)
    rows = collect(1:nrow(df))
    isempty(columns) || sort!(rows; lt=(i, j) -> order_less(columns, descending, i, j))
    regroup_like(df[rows, :], table)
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
