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
post_supported(table, p) = false
function post_supported(df::DataFrame, p)
    first_output = findfirst(s -> s.op >= 12, p.steps)
    for s in p.steps
        if s.op <= 17
            s.op == 13 && continue
            name = p.inputs[s.column+1]
            hasproperty(df, name) || return false
            col = df[!, name]
            col isa Vector || return false
            T = Base.nonmissingtype(eltype(col))
            T === Int64 || T === Float64 || T === String || return false
            if T === String
                s.op == 12 || return false
                # Pre-filter fusion may encode rows that Julia would never inspect.
                first_output > 1 && !all(i -> isassigned(col, i), eachindex(col)) && return false
            end
            s.op < 12 && !exact_filter(T, s.op < 6, s.integer) && return false
        else
            i = Int(s.column) + 1
            op = p.steps[first_output + i - 1].op
            if op == 12
                T = eltype(df[!, p.outputs[i]])
                # missing is the largest encoded string rank, including in descending sorts.
                T === Union{Missing,String} && s.op >= 30 && !iszero(s.integer) && return false
                T = Base.nonmissingtype(T)
            else
                T = op == 13 ? UInt32 : Float64
            end
            s.op < 30 && (T === String || !exact_filter(T, s.op < 24, s.integer)) && return false
        end
    end
    true
end

@inline function exact_filter(T, integer, value)
    T === Float64 && return !integer || Float64(value) == value
    integer && (T === Int64 || T === UInt32)
end

function _run(df::AbstractDataFrame, inputs, steps, outputs)
    if all(s -> 13 <= s.op <= 17, steps)
        out = dense_summary(df, inputs, steps, outputs)
        isnothing(out) || return out
    end
    run_native(df, inputs, steps, outputs)
end
