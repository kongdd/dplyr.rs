function slice_expr(table, verb, args)
    allowed = verb === :slice ? (:by,) :
              verb === :slice_sample ? (:n, :prop, :by, :replace) : (:n, :prop, :by)
    positional, options, seen = Any[], Expr[], Set{Symbol}()
    for arg in args
        if Meta.isexpr(arg, :kw, 2) || Meta.isexpr(arg, :(=), 2)
            key, value = arg.args
            key in allowed || throw(ArgumentError("unknown $verb option: $key"))
            key in seen && throw(ArgumentError("repeated $verb option: $key"))
            push!(seen, key)
            rhs = key === :by ? QuoteNode(value === :nothing ? () : order_columns(value)) : esc(value)
            push!(options, Expr(:kw, key, rhs))
        else
            push!(positional, esc(arg))
        end
    end
    if verb === :slice
        return Expr(:call, :slice_table, Expr(:parameters, options...), table, Expr(:tuple, positional...))
    end
    length(positional) <= 1 || throw(ArgumentError("$verb accepts at most one positional count"))
    if !isempty(positional)
        :n in seen && throw(ArgumentError("repeated $verb option: n"))
        push!(seen, :n)
        push!(options, Expr(:kw, :n, only(positional)))
    end
    :n in seen && :prop in seen && throw(ArgumentError("supply n or prop, not both"))
    Expr(:call, :slice_sized_table, Expr(:parameters, options...), table, QuoteNode(verb))
end

function slice_groups(table, by)
    df, keys = plain_table(table), group_keys(table)
    isempty(keys) || isempty(by) || throw(ArgumentError("by cannot be used on a grouped table"))
    df, slice_order_groups(df, isempty(keys) ? by : keys; sort=!isempty(keys))
end

function slice_positions(positions, limit)
    indices, direction = Int[], 0
    for arg in positions, i in (arg isa Union{Tuple,AbstractVector} ? arg : (arg,))
        order_missing(i) && continue
        i isa Real && !(i isa Bool) && isinteger(i) || throw(ArgumentError("slice indices must be integers"))
        iszero(i) && continue
        dir = i > 0 ? 1 : -1
        direction in (0, dir) || throw(ArgumentError("cannot mix positive and negative slice indices"))
        direction = dir
        -limit <= i <= limit && push!(indices, Int(i))
    end
    indices, direction < 0
end

function slice_table(table, positions; by=())
    df, groups = slice_groups(table, by)
    indices, exclude = slice_positions(positions, nrow(df))
    rows = Int[]
    if exclude
        dropped = Set(-i for i in indices)
        for group in groups, (i, row) in enumerate(group)
            i in dropped || push!(rows, row)
        end
    else
        for group in groups, i in indices
            i <= length(group) && push!(rows, group[i])
        end
    end
    regroup_like(df[rows, :], table)
end

function slice_sample_rows!(rows, group, take, replace)
    if replace || take == 1
        for _ in 1:take
            push!(rows, rand(group))
        end
    else
        # Partial Fisher–Yates, storing only slots moved by the draws.
        swaps = Dict{Int,Int}()
        len = length(group)
        for i in len:-1:(len - take + 1)
            j = rand(1:i)
            push!(rows, group[get(swaps, j, j)])
            swaps[j] = get(swaps, i, i)
        end
    end
end

function slice_sized_table(table, verb; n=1, prop=nothing, by=(), replace=false)
    proportional = !isnothing(prop)
    amount = proportional ? prop : n
    amount isa Real && !(amount isa Bool) && (proportional ? !isnan(amount) : isinteger(amount) || isinf(amount)) ||
        throw(ArgumentError(proportional ? "prop must be a number" : "n must be a round number"))
    replace isa Bool || throw(ArgumentError("replace must be true or false"))

    df, groups = slice_groups(table, by)
    rows = Int[]
    for group in groups
        len = length(group)
        iszero(len) && continue
        take = if replace && amount > 0
            if proportional && amount isa Integer && amount > typemax(Int) ÷ len
                throw(ArgumentError("sample size is too large"))
            end
            count = proportional ? amount * len : amount
            count <= typemax(Int) || throw(ArgumentError("sample size is too large"))
            floor(Int, count)
        else
            slice_order_size(len, amount, proportional)
        end
        iszero(take) && continue
        if verb === :slice_sample
            slice_sample_rows!(rows, group, take, replace)
        else
            positions = verb === :slice_head ? (1:take) : ((len - take + 1):len)
            append!(rows, view(group, positions))
        end
    end
    regroup_like(df[rows, :], table)
end
