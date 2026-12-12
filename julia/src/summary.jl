function integer_reduction(x::StridedVector{Int64}, op::UInt32, bound::Int64)
    op == 16 && return isempty(x) ? Inf : Float64(minimum(x))
    op == 17 && return isempty(x) ? -Inf : Float64(maximum(x))
    # Bitwise OR bounds every magnitude, including abs(typemin(Int64)) as unsigned.
    bits = UInt64(0)
    acc = Int64(0)
    @inbounds @simd for i in eachindex(x)
        v = x[i]
        bits |= unsigned(abs(v))
        acc += v
    end
    if bits > bound
        # The bound can be loose. Check before using the possibly wrapped sum.
        lo, hi = extrema(x)
        -bound <= lo && hi <= bound || return nothing
    end
    total = Float64(acc)
    op == 15 ? total : total / length(x)
end

function dense_summary(df, inputs, steps, outputs)
    # Keep the native accumulation order for floats and the existing NA handling.
    for name in inputs
        df[!, name] isa StridedVector{Int64} || return nothing
    end
    rows = nrow(df)
    rows <= typemax(UInt32) || return nothing
    bound = (Int64(1) << 53) ÷ max(1, rows)
    columns = Vector{AbstractVector}(undef, length(outputs))
    for (i, s) in enumerate(steps)
        columns[i] = if s.op == 13
            UInt32[rows]
        else
            x = df[!, inputs[s.column + 1]]::StridedVector{Int64}
            value = integer_reduction(x, s.op, bound)
            isnothing(value) && return nothing
            Float64[value]
        end
    end
    DataFrame(columns, outputs; copycols=false)
end

# Validate column storage and comparison promotion without reading any row or
# invoking user code. Other tables (including views) keep their original path.
const RankedKey = Union{String,Date,DateTime,Bool}

function post_supported(df::DataFrame, p, ranked)
    first_output = findfirst(s -> s.op >= 12, p.steps)
    for (idx, s) in enumerate(p.steps)
        if s.op <= 17
            s.op == 13 && continue
            name = p.inputs[s.column+1]
            hasproperty(df, name) || return false
            col = df[!, name]
            col isa Union{Vector,BitVector,GroupKey} || return false
            T = Base.nonmissingtype(eltype(col))
            if T !== Int64 && T !== Float64
                s.op == 12 && T <: RankedKey && isconcretetype(T) || return false
                # Pre-filter fusion may encode rows that Julia would never inspect.
                first_output > 1 && !all(i -> isassigned(col, i), eachindex(col)) && return false
            end
            s.op < 12 && !exact_filter(T, s.op < 6, s.integer) && return false
        else
            i = Int(s.column) + 1
            op = p.steps[first_output + i - 1].op
            if op == 12
                T = eltype(df[!, p.outputs[i]])
                # A rank for missing sorts last only in ascending order.
                if s.op >= 30 && !iszero(s.integer) && Missing <: T && Base.nonmissingtype(T) <: RankedKey
                    return false
                end
                T = Base.nonmissingtype(T)
            else
                T = op == 13 ? UInt32 : Float64
            end
            s.op >= 30 && continue
            value = isnothing(ranked) ? nothing : get(ranked, idx, nothing)
            if isnothing(value)
                exact_filter(T, s.op < 24, s.integer) || return false
            else
                T === typeof(value) || return false
            end
        end
    end
    true
end

@inline function exact_filter(T, integer, value)
    T === Float64 && return !integer || Float64(value) == value
    integer && (T === Int64 || T === UInt32)
end

# A threshold need not occur in the dictionary. For an empty insertion range,
# last(r) is the preceding rank; zero is never assigned to a group.
function rank_filter(s, levels, value)
    r = searchsorted(levels, value)
    rank = if s.op in (18, 21)  # >, <=
        last(r)
    elseif s.op in (19, 20)     # >=, <
        first(r)
    else                        # ==, !=
        isempty(r) ? 0 : first(r)
    end
    Step(s.op, s.column, rank, 0)
end

function bind_ranks(df, p, ranked)
    data = df[!, p.inputs]  # Share input columns; replace only filtered keys.
    for i in sort!(collect(keys(ranked)); rev=true)
        s = p.steps[i]
        name = p.outputs[s.column+1]
        col = data[!, name]
        if !(col isa GroupKey)
            col = GroupKey(string_ranks(col)...)
            data[!, name] = col
        end
        levels = col.levels
        p.steps[i] = rank_filter(s, levels, ranked[i])
        # Unlike a numeric null, a missing key has a rank. Exclude it even for !=.
        if !isempty(levels) && ismissing(last(levels))
            insert!(p.steps, i, Step(20, s.column, length(levels), 0))
        end
    end
    data
end

# Never mutate the macro's shared template or evaluate user expressions here.
function run_bound_post(df, p, bounds...)
    df isa DataFrame || return nothing
    steps = isempty(bounds) ? p.steps : copy(p.steps)
    ranked = nothing
    for (i, value) in bounds
        s = steps[i]
        if value isa Union{RankedKey,SubString{String}}
            isnothing(ranked) && (ranked = Dict{Int,Any}())
            ranked[i] = value isa SubString ? String(value) : value
        elseif value isa Base.BitInteger && typemin(Int64) <= value <= typemax(Int64)
            steps[i] = post_filter(s.op, s.column, Int64(value))
        elseif value isa Base.IEEEFloat
            steps[i] = post_filter(s.op, s.column, Float64(value))
        else
            return nothing
        end
    end
    plan = (; p.inputs, steps, p.outputs)
    post_supported(df, plan, ranked) || return nothing
    data = isnothing(ranked) ? df : bind_ranks(df, plan, ranked)
    run_native(data, p.inputs, steps, p.outputs, postptr[])
end

function _run(df::AbstractDataFrame, inputs, steps, outputs)
    if all(s -> 13 <= s.op <= 17, steps)
        out = dense_summary(df, inputs, steps, outputs)
        isnothing(out) || return out
    end
    run_native(df, inputs, steps, outputs)
end
