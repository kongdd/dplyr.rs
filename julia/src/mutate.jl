# Specialize the Julia kernel on its columns, not the entire DataFrames transform on each UDF.
struct ColumnCall <: Function
    f::Any
    rowwise::Bool
end

(m::ColumnCall)(xs...) = m.rowwise ? broadcast(m.f, xs...) : m.f(xs...)

function mutation(arg)
    Meta.isexpr(arg, :kw, 2) && first(arg.args) isa Symbol || throw(ArgumentError("expected name = f(column, ...)"))
    name, rhs = arg.args
    rowwise = Meta.isexpr(rhs, :., 2) && Meta.isexpr(rhs.args[2], :tuple)
    rowwise || Meta.isexpr(rhs, :call) || throw(ArgumentError("expected f(column, ...) or f.(column, ...)"))
    f = esc(first(rhs.args))
    cols = rowwise ? rhs.args[2].args : rhs.args[2:end]
    !isempty(cols) && all(x -> x isa Symbol, cols) || throw(ArgumentError("expected column names in $rhs"))
    :($(QuoteNode(Symbol[cols...])) => ColumnCall($f, $rowwise) => $(QuoteNode(name)))
end

function _mutate!(out, keys, specs)
    groups = isempty(keys) ? out : groupby(out, keys; sort=false)
    id = nothing
    if any(spec -> last(last(spec)) in keys, specs)
        # Only freeze membership separately if this mutate replaces a grouping key.
        id = gensym(:group)
        out[!, id] = groupindices(groups)
        groups = groupby(out, id; sort=false)
    end
    for spec in specs
        transform!(groups, spec; threads=false)
    end
    isnothing(id) || select!(out, Not(id))
    out
end

function _before_mutate(df, op, col, value)
    x = df[!, col]
    Base.nonmissingtype(eltype(x)) in (Int64, Float64) || throw(ArgumentError("expected numeric filter column: $col"))
    keep = map(v -> !ismissing(v) && !isnan(v) && op(v, value), x)
    view(df, keep, :)
end

function mutate_query(df, calls, last_mutate)
    keys = Symbol[]
    for call in calls[1:last_mutate]
        if is_call(call, :filter)
            k, col, value = filter_parts(call)
            df = :(_before_mutate($df, $(getfield(Base, comparisons[k])), $(QuoteNode(col)), $value))
        elseif is_call(call, :group_by)
            cols = call.args[2:end]
            isempty(keys) && !isempty(cols) && all(x -> x isa Symbol, cols) || throw(ArgumentError("expected one group_by(columns...)"))
            append!(keys, cols)
        elseif is_call(call, :mutate)
            length(call.args) > 1 || throw(ArgumentError("expected mutate(name = f(column), ...)"))
            specs = map(mutation, call.args[2:end])
            df = :(_mutate!(DataFrame($df), $(QuoteNode(copy(keys))), [$(specs...)]))
        else
            throw(ArgumentError("expected filter, group_by or mutate; got $call"))
        end
    end
    last_mutate == length(calls) && return df
    tail = calls[last_mutate+1:end]
    if !isempty(keys)
        # Row-wise filters can run before Rust groups the updated rows.
        pos = findfirst(call -> !is_call(call, :filter), tail)
        insert!(tail, something(pos, length(tail) + 1), Expr(:call, :group_by, keys...))
    end
    native_query(df, Expr(:block, tail...))
end
