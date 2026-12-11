@testset "distinct" begin
    df = DataFrame(g=[2, 2, 1, 2, 1, 1], x=[missing, missing, NaN, NaN, NaN, 3.],
                   id=[10, 11, 12, 13, 12, 15])
    @test isequal((@dplyr df distinct()), df[[1, 2, 3, 4, 6], :])
    @test isequal((@dplyr df distinct(x, x)), df[[1, 3, 6], [:x]])
    @test isequal((@dplyr df distinct(x; keep_all=true)), df[[1, 3, 6], :])
    @test isequal((@dplyr df distinct(x, g)), df[[1, 3, 4, 6], [:x, :g]])
    @test isequal((@dplyr df[1:0, :] distinct(x)), df[1:0, [:x]])
    @test isempty(@dplyr DataFrame() distinct())

    grouped = @dplyr df |> group_by(g; drop=false) |> distinct(x)
    @test grouped isa GroupedDataFrame
    @test groupcols(grouped) == [:g]
    @test DataFrames.metadata(parent(grouped), "dplyr.drop") === false
    @test isequal(parent(grouped), df[[1, 3, 4, 6], [:g, :x]])
    kept = @dplyr df |> group_by(g) |> distinct(x; keep_all=true)
    @test groupcols(kept) == [:g]
    @test isequal(parent(kept), df[[1, 3, 4, 6], :])

    subgroups = groupby(df, :g; sort=true)[[1]]
    @test isequal((@dplyr subgroups |> distinct(x; keep_all=true) |> ungroup()), df[[3, 6], :])
    @test_throws ArgumentError @dplyr df distinct(absent)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df distinct(x; other=true)))
end

@testset "n_distinct" begin
    df = DataFrame(g=[2, 1, 2, 1, 1, 1, 2], x=[1., 1., 1., missing, NaN, 1., 1.],
                   y=["b", "a", "b", "a", "a", missing, "a"], z=1:7)
    out = @dplyr df summarise(single = n_distinct(x), pair = n_distinct(x, y),
                              complete = n_distinct(x, y; na_rm=true), same = n_distinct(x, x))
    @test out == DataFrame(single=[3], pair=[5], complete=[2], same=[3])
    @test (@dplyr df summarise(; complete = n_distinct(x, y, na_rm=true))).complete == [2]
    @test (@dplyr df summarise(across(z, sum), d = n_distinct(y))) == DataFrame(z=[28.], d=[3])

    grouped = @dplyr df |> filter(z > 1) |> group_by(g) |>
        summarise(rows = n(), total = sum(z), d = n_distinct(x, y; na_rm=true))
    @test grouped == DataFrame(g=[1, 2], rows=UInt32[4, 2], total=[17., 10.], d=[1, 2])
    group_view = groupby(df, :g; sort=true)[[1]]
    @test (@dplyr group_view summarise(d = n_distinct(x, y))).d == [4]

    empty = df[1:0, :]
    @test (@dplyr empty summarise(d = n_distinct(x, y; na_rm=true))).d == [0]
    @test (@dplyr df[4:6, :] summarise(d = n_distinct(x, y; na_rm=true))).d == [0]
    no_groups = @dplyr empty |> group_by(g) |> summarise(d = n_distinct(x, y))
    @test no_groups == DataFrame(g=Int[], d=Int[])
    @test eltype(no_groups.d) === Int
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df summarise(d = n_distinct())))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df summarise(d = n_distinct(x; na_rm=1))))
end

@testset "distinct signed zero keys" begin
    zero_df = DataFrame(x=[-0.0, +0.0])
    @test isequal((@dplyr zero_df distinct()), DataFrame(x=[-0.0]))
    @test (@dplyr zero_df summarise(d = n_distinct(x))).d == [1]

    df = DataFrame(x=Union{Missing,Float32}[-0.0, +0.0, +0.0, -0.0, missing, NaN],
                   y=Any[+0.0, -0.0, -0.0, +0.0, +0.0, +0.0],
                   g=["a", "a", "b", "b", "a", "a"], id=1:6)
    rows = [1, 3, 5, 6]
    projected, kept = df[rows, [:x, :y, :g]], df[rows, :]
    @test isequal((@dplyr df distinct(x, y, g)), projected)
    @test isequal((@dplyr df distinct(x, y, g; keep_all=true)), kept)
    out = @dplyr df |> group_by(g) |>
        summarise(d = n_distinct(x, y), complete = n_distinct(x, y; na_rm=true))
    @test out == DataFrame(g=["a", "b"], d=[3, 1], complete=[1, 1])
    @test isequal(df.x[1:4], Float32[-0.0, +0.0, +0.0, -0.0])
    @test isequal(df.y[1:4], [+0.0, -0.0, -0.0, +0.0])
end

@testset "n_distinct with signed zero grouping keys" begin
    g = [-0.0, +0.0, +0.0, -0.0, 1.0, missing]
    df = DataFrame(g=g, k=["b", "a", "b", "a", "a", "a"], h=.-g, x=[1, 1, 2, 1, 3, 4])
    out = @dplyr df |> group_by(g, k, h) |>
        summarise(d = n_distinct(x), rows = n(), lo = minimum(g))
    @test isequal(out, DataFrame(g=[+0.0, -0.0, 1.0, missing], k=["a", "b", "a", "a"],
                                 h=[-0.0, +0.0, -1.0, missing], d=[1, 2, 1, 1],
                                 rows=UInt32[2, 2, 1, 1], lo=[-0.0, -0.0, 1.0, missing]))
    @test eltype(out.rows) === UInt32
    @test isequal(df.g, g) && isequal(df.h, .-g)
    @test propertynames(df) == [:g, :k, :h, :x]

    grouped = groupby(view(df, 2:4, :), :g; sort=true)
    reduced = @dplyr grouped summarise(d = n_distinct(k))
    @test isequal(reduced, DataFrame(g=[+0.0], d=[2]))
end
