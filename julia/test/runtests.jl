using Test, DataFrames, dplyr

mean_ref(x) = sum(x) / length(x)

@testset "DataFrame → Rust → DataFrame" begin
    df = DataFrame(site=["B", "A", "A", "B", "A", "C"], Q=[20., 16., 30., 19., NaN, 15.], unused=fill(:unused, 6))
    got = @dplyr df begin
        filter(Q > 15)
        group_by(site)
        summarise(Q_mean = mean(Q), count = n())
    end
    ref = combine(groupby(df[(df.Q .> 15) .& .!isnan.(df.Q), :], :site; sort=true), :Q => mean_ref => :Q_mean, nrow => :count)
    @test isequal(got, ref)
    @test isequal(df.Q, [20., 16., 30., 19., NaN, 15.])
    @test (@dplyr df summarise(rows = n())).rows == [6]
    @test (@dplyr view(df, 2:3, :) summarise(total = sum(Q))).total == [46.]

    src = DataFrame(k=Union{Missing,String}[missing,"B","A","A"], v=Union{Missing,Int64}[2,missing,1,missing])
    res = @dplyr src begin
        group_by(k)
        summarise(lo = minimum(v), total = sum(v, na_rm = true), rows = n())
    end
    @test isequal(res.k, ["A", "B", missing])
    @test isequal(res.lo, [missing, missing, 2])
    @test res.total == [1, 0, 2]
    @test res.rows == [2, 1, 1]
    empty = @dplyr src begin
        filter(v > 99)
        group_by(k)
        summarise(rows = n())
    end
    @test size(empty) == (0, 2)
    @test (@dplyr df[1:0, :] summarise(rows = n())).rows == [0]
    @test isnan(only((@dplyr df summarise(m = mean(Q))).m))
    @test only((@dplyr df summarise(m = mean(Q, na_rm = true))).m) == 20.
    @test_throws ArgumentError (@dplyr df summarise(bad = sum(site)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df summarise(x = median(Q))))
    roots = Any[]
    input, _ = dplyr.prepare(df.Q, false, roots)
    @test only(roots) === df.Q && input.data == pointer(df.Q)
    @test dplyr.plan(:(summarise(x = sum(Q))))[1] == [:Q]
end

@testset "numeric reduction contracts" begin
    all_stats(d) = @dplyr d summarise(rows = n(), s = sum(x), m = mean(x), lo = minimum(x), hi = maximum(x))
    omit_na(d) = @dplyr d summarise(s = sum(x, na_rm = true), m = mean(x, na_rm = true),
                                     lo = minimum(x, na_rm = true), hi = maximum(x, na_rm = true))
    for x in ([3, -2, 5], [3., -2., 5.])
        d = DataFrame(; x)
        @test Tuple(only(all_stats(d))) == (3, 6., 2., -2., 5.)
        @test Tuple(only(omit_na(d))) == (6., 2., -2., 5.)
    end
    for x in (Float64[], [NaN], Union{Missing,Int64}[missing])
        @test isequal(Tuple(only(omit_na(DataFrame(; x)))), (0., NaN, Inf, -Inf))
    end
    for x in ([NaN, missing], [missing, NaN])
        d = DataFrame(; x)
        @test isequal(Tuple(only(all_stats(d))), (2, first(x), missing, missing, missing))
    end
    @test isequal(Tuple(only(all_stats(DataFrame(x=[1., NaN])))), (2, NaN, NaN, NaN, NaN))
    @test isequal(Tuple(only(all_stats(DataFrame(x=[Inf, -Inf])))), (2, NaN, NaN, -Inf, Inf))
end
