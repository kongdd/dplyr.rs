function integer_reduction(x::StridedVector{Int64}, op::UInt32, bound::Int64)
    op == 16 && return isempty(x) ? Inf : Float64(minimum(x))
    op == 17 && return isempty(x) ? -Inf : Float64(maximum(x))
    if !isempty(x)
        lo, hi = extrema(x)
        # Every partial sum must fit exactly in Float64, regardless of reduction order.
        -bound <= lo && hi <= bound || return nothing
    end
    total = Float64(sum(x))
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

function _run(df::AbstractDataFrame, inputs, steps, outputs)
    if all(s -> 13 <= s.op <= 17, steps)
        out = dense_summary(df, inputs, steps, outputs)
        isnothing(out) || return out
    end
    run_native(df, inputs, steps, outputs)
end
