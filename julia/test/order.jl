@testset "arrange and ordered slices" begin
    df = DataFrame(g=["b", "a", "b", "a", "b", "c"], x=[missing, NaN, 2., missing, 2., 1.],
                   y=[3, 4, 1, 2, 0, 5], id=1:6)
    @test (@dplyr df arrange(x)).id == [6, 3, 5, 1, 2, 4]
    @test (@dplyr df |> arrange(desc(x))).id == [3, 5, 6, 1, 2, 4]
    @test (@dplyr df arrange(desc(x), y)).id == [5, 3, 6, 4, 1, 2]
    @test (@dplyr df arrange()).id == 1:6
    @test df.id == 1:6

    @test (@dplyr df slice_min(x)).id == [6]
    @test (@dplyr df slice_max(x)).id == [3, 5]
    @test (@dplyr df slice_max(x; with_ties=false)).id == [3]
    @test (@dplyr df slice_min(order_by=x, n=4)).id == [6, 3, 5, 1, 2, 4]
    @test (@dplyr df slice_min(x; n=4, with_ties=false)).id == [6, 3, 5, 1]
    @test (@dplyr df slice_max(x, n=4, na_rm=true)).id == [3, 5, 6]
    @test (@dplyr df slice_min((x, y); n=2)).id == [6, 5]
    incomplete = DataFrame(x=[0, 1, 2], y=[missing, 1, 1], id=1:3)
    @test isempty(@dplyr incomplete slice_min((x, y); na_rm=true))
    @test (@dplyr incomplete slice_min((x, y); n=2, na_rm=true)).id == [2]
    late = DataFrame(x=[2, 2, missing, 1, 3, 1], id=1:6)
    @test (@dplyr late slice_min(x)).id == [4, 6]
    @test (@dplyr late slice_min(x; with_ties=false)).id == [4]
    all_na = df[[1, 2, 4], :]
    @test (@dplyr all_na slice_max(x)).id == [1, 2, 4]
    @test (@dplyr all_na slice_max(x; with_ties=false)).id == [1]
    @test isempty(@dplyr all_na slice_max(x; na_rm=true))
    signed = DataFrame(x=[0.0, -0.0], id=1:2)
    @test (@dplyr signed slice_min(x)).id == [1, 2]
    @test (@dplyr signed arrange(x)).id == [1, 2]

    amount = 0.34
    @test (@dplyr df slice_max(x; prop=amount, with_ties=false)).id == [3, 5]
    @test (@dplyr df slice_max(x; prop=-0.5)).id == [3, 5, 6]
    @test (@dplyr df slice_min(x; n=-1, with_ties=false)).id == [6, 3, 5, 1, 2]
    @test (@dplyr df slice_min(x; n=20, na_rm=true)).id == [6, 3, 5]
    @test isempty(@dplyr df slice_min(x; n=-20))
    @test isempty(@dplyr df[1:0, :] slice_max(x; prop=Inf))

    g = @dplyr df group_by(g; drop=false)
    sorted = @dplyr g arrange(desc(x))
    @test groupcols(sorted) == [:g]
    @test parent(sorted).id == [3, 5, 6, 1, 2, 4]
    @test parent(@dplyr g arrange(desc(x); by_group=true)).id == [2, 4, 3, 5, 1, 6]
    lowest = @dplyr g slice_min(x; prop=0.5)
    @test groupcols(lowest) == [:g]
    @test parent(lowest).id == [2, 4, 3, 5]
    @test !dplyr.drop_policy(lowest)
    @test parent(@dplyr g slice_max(x; na_rm=true)).id == [3, 5, 6]
    @test (@dplyr g[[2, 1]] |> slice_min(x) |> ungroup()).id == [2, 4, 3, 5]
    @test (@dplyr df slice_min(x; by=g)).id == [3, 5, 2, 4, 6]
    @test (@dplyr view(df, 2:5, :) slice_max(y; by=(g, x))).id == [2, 3, 4]
    skipped = groupby(df, :x; skipmissing=true)
    @test parent(@dplyr skipped slice_max(y)).id == [6, 3, 2]
    zero_keys = DataFrame(g=[-0.0, 1.0, 0.0, -0.0], x=[1, 10, 2, 1], id=1:4)
    @test isequal(@dplyr(zero_keys, slice_min(x; by=g)), zero_keys[[1, 4, 2], :])
    grouped_zeros = @dplyr zero_keys group_by(g)
    @test isequal(parent(@dplyr grouped_zeros slice_min(x)), zero_keys[[1, 4, 2], :])

    @test_throws ArgumentError @dplyr g slice_min(x; by=g)
    @test_throws ArgumentError @dplyr df slice_min(x; n=1.5)
    @test_throws ArgumentError @dplyr df slice_max(x; prop=NaN)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df slice_max(x; n=1, prop=0.5)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df slice_min(x; order_by=y)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df arrange(desc(x, y))))
end
