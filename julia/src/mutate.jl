using DataFrames: AsTable

# A concrete callable keeps DataFrames from compiling its transform for each new UDF.
struct Mutation <: Function
    name::Symbol
    inputs::Vector{Symbol}
    f::Any
    rowwise::Bool
end

(m::Mutation)(xs...) = m.rowwise ? broadcast(m.f, xs...) : m.f(xs...)
struct ContextColumn{F} <: Function
    f::F
end

(c::ContextColumn)(cols) = c.f(isempty(cols) ? Base.OneTo(0) : first(cols))

function mutation_source(m, f)
    row_context in m.inputs ? AsTable(:) => ContextColumn(f) => m.name : m.inputs => f => m.name
end

transform_column!(groups, m) = transform!(groups, mutation_source(m, m); threads=false)

function mutate_columns!(out, keys, operations, outputs=nothing; temporary=false)
    source, by = temporary ? comparison_keys(out, keys) : (out, keys)
    groups = isempty(by) ? out : groupby(source, by; sort=false)
    excluded = keys
    id = nothing
    if by !== keys || !isempty(keys) && any(op -> op isa Mutation && op.name in keys, operations)
        # Replacing a key must not change group membership midway through mutate.
        id = gensym(:group)
        out[!, id] = groupindices(groups)
        groups = groupby(out, id; sort=false)
        excluded = [keys; id]  # Hide the temporary key from across selections.
    end
    for op in operations
        if op isa Mutation
            transform_column!(groups, op)
            isnothing(outputs) || op.name in outputs || push!(outputs, op.name)
        else
            mutations = transform_across!(out, groups, excluded, op)
            isnothing(outputs) || union!(outputs, (m.name for m in mutations))
        end
    end
    if !isnothing(outputs)
        isempty(outputs) && nrow(out) > 0 && throw(ArgumentError("DataFrames cannot retain rows without columns"))
        return select!(out, outputs)
    end
    isnothing(id) ? out : select!(out, Not(id))
end

preserves_keys(m, keys) = !(m.name in keys) && row_context ∉ m.inputs && isdisjoint(m.inputs, keys)

function _mutate!(out, keys, mutations, summary)
    if !isnothing(summary) && !isnothing(summary.compact) &&
       all(m -> preserves_keys(m, keys), mutations) && all(k -> plain_string(out[!, k]), keys)
        return grouped_summary!(out, keys, mutations, summary.compact)
    end
    mutate_columns!(out, keys, mutations)
    isnothing(summary) ? out : _run(out, summary.full...)
end

function _before_mutate(df, op, col, value)
    x = df[!, col]
    Base.nonmissingtype(eltype(x)) in (Int64, Float64) || throw(ArgumentError("expected numeric filter column: $col"))
    # Ordered comparisons and equality already reject NaN. Keep exact mixed-type comparisons.
    if x isa Vector{Float64} && op !== (!=) && Float64(value) == value
        return view(df, findall(Base.Fix2(op, Float64(value)), x), :)
    end
    keep = map(v -> !ismissing(v) && !isnan(v) && op(v, value), x)
    view(df, keep, :)
end
