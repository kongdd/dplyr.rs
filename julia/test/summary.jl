using Test, DataFrames, dplyr

@testset "Single-table summaries" begin
    plan = dplyr.plan(:(summarise(rows = n(), total = sum(x), average = mean(x),
        low = minimum(x), high = maximum(x), clean = sum(x, na_rm = true),
        avg = mean(x, na_rm = true), lo = minimum(x, na_rm = true), hi = maximum(x, na_rm = true))))
    for x in (Int64[], Float64[], Int64[2^52, 2^52], Int64[2^53 + 1, -2^53],
              Int64[typemin(Int64), typemax(Int64), -1], [2.5, 3.0, -5.5],
              Float64[1e16, 1, -1e16, zeros(125)...], Int64[2^53, 1, -2^53, zeros(Int64, 125)...],
              [-0.0], [-0.0, 0.0], [NaN], [NaN, 1.0], [Inf, -Inf],
              [i % 17 == 0 ? NaN : i / 8 for i in -1024:1024],
              [NaN, missing, 2.0], [missing, NaN, 2.0], Union{Missing,Int64}[1, 2],
              Union{Missing,Int64}[missing, missing])
        df = DataFrame(; x)
        got = @dplyr df summarise(rows = n(), total = sum(x), average = mean(x),
            low = minimum(x), high = maximum(x), clean = sum(x, na_rm = true),
            avg = mean(x, na_rm = true), lo = minimum(x, na_rm = true), hi = maximum(x, na_rm = true))
        ref = dplyr._run(df, plan...)
        @test isequal(got, ref)
        @test map(eltype, eachcol(got)) == map(eltype, eachcol(ref))
    end

    df = DataFrame(key=[2, 1, 2], volume=[2, 3, 4], rate=[1.5, NaN, 0.5])
    got = @dplyr summarize(df; peak = maximum(rate, na_rm = true), total = sum(volume),
                           count = n(), lo = minimum(volume), rows = n())
    @test propertynames(got) == [:peak, :total, :count, :lo, :rows]
    @test Tuple(only(got)) === (1.5, 9.0, UInt32(3), 2.0, UInt32(3))
    @test (@dplyr view(df, [3, 1], :) |> summarize(total = sum(volume))).total == [6.0]
    @test (@dplyr groupby(df, :key) summarize(total = sum(volume))).total == [3.0, 6.0]
    @test (@dplyr df summarize(total = sum(volume), by = key)).total == [6.0, 3.0]
    @test_throws ArgumentError (@dplyr DataFrame(x=Int32[1]) summarize(total = sum(x)))
    @test_throws ArgumentError (@dplyr df summarize(total = sum(absent)))
end
