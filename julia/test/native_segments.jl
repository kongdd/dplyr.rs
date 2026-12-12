module NativeSegmentTests

using Test, DataFrames, dplyr

# Count actual ABI crossings, not syntax matches in a macro expansion.
const native = Ref{Ptr{Cvoid}}(C_NULL)
const segments = Vector{UInt32}[]
function counted(inputs, width, rows, steps, count, ctx, emit)::Ptr{Cchar}
    push!(segments, [unsafe_load(steps, i).op for i in 1:Int(count)])
    ccall(native[], Ptr{Cchar}, (Ptr{dplyr.Input}, Csize_t, Csize_t, Ptr{dplyr.Step}, Csize_t, Ptr{Cvoid}, Ptr{Cvoid}),
          inputs, width, rows, steps, count, ctx, emit)
end

@testset "native segments and Julia boundaries" begin
    df = DataFrame(k=[2, 1, 2, 3], x=[4, 3, 8, 2])
    original = copy(df)
    query(d) = @dplyr d |> group_by(k) |> summarise(total=sum(x)) |> filter(total > 1) |> arrange(desc(total))
    native[] = dplyr.postptr[]
    countedptr = @cfunction(counted, Ptr{Cchar}, (Ptr{dplyr.Input}, Csize_t, Csize_t, Ptr{dplyr.Step}, Csize_t, Ptr{Cvoid}, Ptr{Cvoid}))
    try
        for entry in (native[] == C_NULL ? (C_NULL,) : (C_NULL, countedptr))
            dplyr.postptr[] = entry
            empty!(segments)
            @test query(df) == DataFrame(k=[2, 1, 3], total=[12., 3., 2.])
            @test segments == (entry == C_NULL ? [] : [[12, 15, 18, 30]])
            empty!(segments)

            # A partial second sort must not leak its first key into the native plan.
            partial = @dplyr df |> group_by(k) |> summarise(total=sum(x)) |>
                arrange(desc(total)) |> arrange(k, by_group=false)
            @test partial.k == [1, 2, 3]
            @test segments == (entry == C_NULL ? [] : [[12, 15, 30]])
            empty!(segments)

            # Returned filters retain their unfiltered parent. Views (including
            # repeated, non-contiguous rows) must be interpreted in view order.
            v = @dplyr df |> group_by(k) |> summarise(total=sum(x)) |> filter(total > 2)
            @test v isa SubDataFrame && parent(v).total == [3., 12., 2.]
            @test query(view(df, [3, 1, 3, 2], :)).total == [20., 3.]
            @test isempty(segments)

            # Mixed comparisons outside the ABI's exact range stay in Julia.
            big = DataFrame(k=[1, 2], x=[2.0^53, 2.0^53 + 2])
            precise = @dplyr big |> group_by(k) |> summarise(v=minimum(x)) |>
                filter(v < 9007199254740993) |> arrange(k)
            @test precise.k == [1] && isempty(segments)
            counts = @dplyr df |> group_by(k) |> summarise(rows=n()) |> filter(rows > 1.5) |> arrange(k)
            @test counts.k == [2] && isempty(segments)
            nullable = DataFrame(k=[missing, "a", "b"], x=1:3)
            ordered = @dplyr nullable |> group_by(k) |> summarise(n=n()) |> arrange(desc(k))
            @test isequal(ordered.k, ["b", "a", missing]) && isempty(segments)

            zeros = DataFrame(k=[1, 2, 3, 4], x=[0., -0., -0., 0.])
            ties = @dplyr zeros |> group_by(k) |> summarise(v=minimum(x)) |> arrange(desc(k)) |> arrange(v)
            @test ties.k == [4, 3, 2, 1] && signbit.(ties.v) == signbit.(reverse(zeros.x))
            empty!(segments)

            let seen = Int[]
                (>) = (a, b) -> (push!(seen, a); a < b)
                out = @dplyr df |> filter(x > 5) |> group_by(k) |> summarise(total=sum(x)) |> arrange(total)
                @test seen == df.x && out.total == [2., 3., 4.]
                @test length(segments) == (entry == C_NULL ? 0 : 1)
            end
            empty!(segments)
            let seen = Int[], (>) = (a, b) -> a < b
                sum = x -> (push!(seen, length(x)); -Base.sum(x))
                out = @dplyr df |> group_by(k) |> summarise(total=sum(x)) |> filter(total > -2) |> arrange(total)
                @test seen == [1, 2, 1]
                @test out.total == [-12, -3]
            end
            let seen = Bool[]
                sum = (x; na_rm=false) -> (push!(seen, na_rm); -Base.sum(x))
                got = @dplyr df |> group_by(k) |> summarise(v=sum(x, na_rm=true)) |> arrange(k)
                @test got.v == [-3, -12, -2] && seen == [true, true, true]
            end
            let seen = Int[]
                # A Julia stage can even change the binding used by the next summary.
                sum = Base.sum
                swap(x) = (sum = ys -> (push!(seen, length(ys)); -Base.sum(ys)); x)
                got = @dplyr df |> mutate(v=swap(x)) |> summarise(s=sum(v))
                @test got.s == [-17] && seen == [4]
            end
            @test isempty(segments)

            seen = Float64[]
            held = Ref{Any}()
            offset = 2
            callback(x) = (held[] = x; append!(seen, x); x .+ offset)
            out = @dplyr df |> group_by(k) |> summarise(total=sum(x)) |> arrange(desc(total)) |>
                mutate(score=callback(total)) |> group_by(k) |> summarise(high=maximum(score)) |> arrange(high)
            @test seen == held[] == [12., 3., 2.]
            @test out.high == [4., 5., 14.]
            out.high[1] = 0
            @test held[] == [12., 3., 2.] && df == original
            @test length(segments) == (entry == C_NULL ? 0 : 2)

            empty!(segments)
            empty!(seen)
            fail(x) = (push!(seen, x); x == 3 && error("stop"); x)
            @test_throws ErrorException (@dplyr df |> group_by(k) |> summarise(total=sum(x)) |> arrange(desc(total)) |>
                mutate(score=fail.(total)) |> group_by(k) |> summarise(high=maximum(score)) |> arrange(high))
            @test seen == [12., 3.] && length(segments) == (entry == C_NULL ? 0 : 1)
        end
    finally
        dplyr.postptr[] = native[]
    end
end

end
