@testset "column expressions" begin
    df = DataFrame(g=["b", "a", "b", "a", "b"], x=[1, 2, 3, 4, missing], y=[10, 20, 30, 40, 50])
    bound = 1
    allowed = [2, 4]
    @test (@dplyr df filter(!!bound < x <= 4, x in !!allowed)) == df[[2, 4], :]
    @test isequal((@dplyr df filter(x > 3 || ismissing(x))).x, [4, missing])
    @test (@dplyr df filter(startswith(g, "b") && x .< 3)) == df[[1], :]
    @test (@dplyr df filter(false)) == df[1:0, :]
    @test_throws ArgumentError @dplyr df filter(x .+ 1)
    @test_throws ArgumentError @dplyr df filter(!![true])
    @test (@dplyr df |> group_by(g) |> filter(x > sum(skipmissing(x)) / length(collect(skipmissing(x)))) |> ungroup()) ==
        df[[3, 4], :]
    @test (@dplyr df |> filter(g == "a") |> mutate(t=x * y + 1) |> summarize(total=maximum(t) - minimum(t))) ==
        DataFrame(total=[120])
    @test (@dplyr df transmute(label=g, k=2, value=coalesce(x, 0) + y)) ==
        DataFrame(label=df.g, k=fill(2, 5), value=[11, 22, 33, 44, 50])
    t = @dplyr df |> group_by(g) |> transmute(across(starts_with("y"), sum, names="{col}_sum"), shifted=y - x)
    @test groupcols(t) == [:g]
    @test isequal(parent(t), DataFrame(g=df.g, y_sum=[90, 60, 90, 60, 90], shifted=[9, 18, 27, 36, missing]))
    @test (@dplyr df summarize(total=sum(skipmissing(x)) + sum(y))) == DataFrame(total=[160])

    labels = @dplyr df transmute(a=if_else(x > 2, "hi", "lo", "NA"),
                                b=case_when(x > 2 => "hi", x < 2 => "lo", true => "other"))
    @test labels.a == ["lo", "lo", "hi", "hi", "NA"]
    @test labels.b == ["lo", "other", "hi", "hi", "other"]
    text = DataFrame(x=["1.9", "-2.1", "bogus", missing, "9223372036854775808"])
    fixed = @dplyr text transmute(a=as_integer(x), b=as_float(x), c=as_string(replace_missing(a, 0)))
    @test isequal(fixed.a, [1, -3, missing, missing, missing])
    @test isequal(fixed.b[1:4], [1.9, -2.1, missing, missing])
    @test fixed.c == ["1", "-3", "0", "0", "0"]
    @test isequal((@dplyr df transmute(a=missing_if(x, 1))).a, [missing, 2, 3, 4, missing])

    windows = parent(@dplyr df |> group_by(g) |> transmute(l=lag(y), r=lead(y, 1; default=0), bin=ntile(x, 3)))
    @test isequal(windows.l, [missing, missing, 10, 20, 30])
    @test windows.r == [30, 40, 50, 0, 0]
    @test isequal(windows.bin, [1, 1, 2, 2, missing])
    numbered = parent(@dplyr df |> group_by(g) |> transmute(i=row_number(), nr=n(), scaled=y / n()))
    @test numbered.i == [1, 1, 2, 2, 3]
    @test numbered.nr == [3, 2, 3, 2, 3]
    @test numbered.scaled == df.y ./ numbered.nr
    @test (@dplyr df |> group_by(g) |> filter(row_number() == n()) |> ungroup()).y == [40, 50]
    @test (@dplyr df |> group_by(g) |> summarize(doubled=n() * 2)).doubled == [4, 6]
    @test size(@dplyr DataFrame() transmute(i=row_number())) == (0, 1)
end
