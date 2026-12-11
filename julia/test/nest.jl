@testset "nest" begin
    df = DataFrame(id=[2, 1, 2, missing, 1, missing], x=11:16, y=21:26, z=31:36)
    nested = @dplyr df nest(left=x, right=y:z)
    @test propertynames(nested) == [:id, :left, :right]
    @test isequal(nested.id, [2, 1, missing])
    @test nested.left == [df[rows, [:x]] for rows in ([1, 3], [2, 5], [4, 6])]
    @test nested.right == [df[rows, [:y, :z]] for rows in ([1, 3], [2, 5], [4, 6])]
    @test (@dplyr df nest(; data=starts_with("x"), _by=id)).data[1] == DataFrame(x=[11])

    by = DataFrame(id=[2, 1, 2, 1], key=1:4, x=5:8)
    @test (@dplyr by nest(data=x, _by=id)).key == [1, 3, 2, 4]
    @test (@dplyr by nest(data=x)).key == [1, 2, 3, 4]
    @test isequal((@dplyr df nest(data=everything())).data, [df])
    empty = @dplyr df[1:0, :] nest(data=-id)
    @test isequal(empty, DataFrame(id=df.id[1:0], data=DataFrame[]))
    @test isequal(@dplyr(df[1:0, :] |> nest(data=:)), DataFrame(data=DataFrame[]))
    @test (@dplyr df nest(left=x:y, right=y:z)).left[1] == df[[1, 3], [:x, :y]]

    grouped = @dplyr df |> group_by(id; drop=false) |> nest(data=[x, y, z])
    @test groupcols(grouped) == [:id]
    @test DataFrames.metadata(parent(grouped), "dplyr.drop") === false
    @test grouped[(id=1,)].data[1] == df[[2, 5], [:x, :y, :z]]
    subset = groupby(df, :id; sort=true)[[2]]
    @test (@dplyr subset |> nest(data=-id) |> ungroup()).data == [df[[1, 3], [:x, :y, :z]]]

    @test_throws ArgumentError @dplyr df nest(data=absent)
    @test_throws ArgumentError @dplyr df nest(data=starts_with("absent"))
    @test_throws ArgumentError @dplyr df nest(id=x)
    @test_throws ArgumentError @dplyr df nest(data=x, _by=x)
    @test_throws ArgumentError @dplyr df |> group_by(id) |> nest(data=everything())
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df nest(x)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df nest(data=x, data=y)))
end

@testset "unnest_longer" begin
    df = DataFrame(id=1:5, a=Any[[1, 2], missing, Int[], 8, [missing]],
                   b=Any[(3, 4, 5), Int[], missing, 9:10, ()])
    long = @dplyr df unnest_longer(a:b, indices_include=true)
    positions = [1, 2, 3, 1, 2, 1]
    @test isequal(long, DataFrame(id=[1, 1, 1, 4, 4, 5], a=[1, 2, 1, 8, 8, missing],
                                  b=[3, 4, 5, 9, 10, missing], a_id=positions, b_id=positions))
    keep = true
    kept = @dplyr df unnest_longer([a, b]; keep_empty=keep, indices_include=true)
    @test isequal(kept, DataFrame(id=[1, 1, 1, 2, 3, 4, 4, 5], a=[1, 2, 1, missing, missing, 8, 8, missing],
                                  b=[3, 4, 5, missing, missing, 9, 10, missing],
                                  a_id=[1, 2, 3, 1, 1, 1, 2, 1], b_id=[1, 2, 3, 1, 1, 1, 2, 1]))
    @test (@dplyr df[1:0, :] unnest_longer(2, indices_include=true)) ==
        DataFrame(id=Int[], a=Any[], b=Any[], a_id=Int[])
    @test isequal(@dplyr(df |> unnest_longer(starts_with("absent"))), df)
    @test (@dplyr DataFrame(x=[Int[]]) unnest_longer(x)) == DataFrame(x=Int[])
    mixed = DataFrame(a=Vector[[typemax(Int)], [0.5]])
    @test (@dplyr mixed unnest_longer(a)).a[1] === typemax(Int)

    frames = DataFrame(id=1:3, data=Any[DataFrame(x=1:2), DataFrame(x=Int[]), missing])
    expanded = @dplyr frames unnest_longer(data; keep_empty=true)
    @test isequal(expanded.data, [(x=1,), (x=2,), missing, missing])
    @test expanded.id == [1, 1, 2, 3]

    g = @dplyr df |> group_by(id; drop=false) |> unnest_longer(a, b)
    @test groupcols(g) == [:id]
    @test DataFrames.metadata(parent(g), "dplyr.drop") === false
    @test isequal(parent(g), select(long, :id, :a, :b))
    @test_throws ArgumentError @dplyr df unnest_longer(absent)
    @test_throws ArgumentError @dplyr df unnest_longer(a, keep_empty=1)
    @test_throws ArgumentError @dplyr df unnest_longer(a, indices_include="true")
    @test_throws ArgumentError @dplyr DataFrame(a=[[1]], a_id=[2]) unnest_longer(a, indices_include=true)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df unnest_longer(a, keep_empty=true, keep_empty=false)))
end

@testset "unnest_wider" begin
    df = DataFrame(id=1:4, a=Any[[1, 2], missing, [], 5], b=Any[(6,), (7, 8), (), missing])
    @test isequal(@dplyr(df |> unnest_wider(a:b; names_sep="")),
                  DataFrame(id=1:4, a1=[1, missing, missing, 5], a2=[2, missing, missing, missing],
                            b1=[6, 7, missing, missing], b2=[missing, 8, missing, missing]))
    @test isequal(@dplyr(df |> unnest_wider(a:b, names_sep=nothing)),
                  @dplyr(df |> unnest_wider(a:b, names_sep="")))
    @test (@dplyr df[1:0, :] unnest_wider(a:b)) == DataFrame(id=Int[])
    @test (@dplyr DataFrame(id=[1], a=[missing]) unnest_wider(a)) == DataFrame(id=[1])

    dict = DataFrame(info=Any[missing, 0, Dict(:x => Dict(:inner=>1)), Dict("y"=>2)])
    @test isequal(@dplyr(dict |> unnest_wider(info)),
                  DataFrame(info_x=[missing, missing, Dict(:inner=>1), missing], info_y=[missing, missing, missing, 2]))
    tuples = DataFrame(info=Any[(x=1,), (y=2, x=3), missing])
    @test isequal(@dplyr(tuples |> unnest_wider(info, names_sep=nothing)),
                  DataFrame(x=[1, 3, missing], y=[missing, 2, missing]))
    @test isequal(@dplyr(DataFrame(info=[:x=>1, :y=>2]) |> unnest_wider(info)),
                  DataFrame(info_x=[1, missing], info_y=[missing, 2]))

    frames = DataFrame(id=1:3, data=Any[DataFrame(x=Int[]), missing, DataFrame(y=1:2, x=3:4)])
    @test isequal(@dplyr(frames |> unnest_wider(data)),
                  DataFrame(id=1:3, data_x=[Int[], missing, [3, 4]], data_y=[missing, missing, [1, 2]]))
    ordered = DataFrame(id=[2, 1, 2, 1], x=5:8, y=9:12)
    nested = @dplyr ordered nest(first=x, second=y)
    expected = ordered[[1, 3, 2, 4], :]
    @test (@dplyr nested |> unnest_wider(first:second, names_sep=nothing) |> unnest_longer(-id)) == expected
    @test (@dplyr nested |> unnest_longer(first:second) |> unnest_wider(-id, names_sep=nothing)) == expected
    g = @dplyr nested |> group_by(id; drop=false) |> unnest_wider(first:second, names_sep=nothing)
    @test groupcols(g) == [:id]
    @test DataFrames.metadata(parent(g), "dplyr.drop") === false
    @test parent(g) == DataFrame(id=[2, 1], x=[[5, 7], [6, 8]], y=[[9, 11], [10, 12]])
    grouped_list = groupby(DataFrame(id=1:2, a=[(1,), (2,)]), :a; sort=false)
    @test (@dplyr grouped_list unnest_wider(a)) == DataFrame(id=1:2, a_1=1:2)

    @test_throws ArgumentError @dplyr df unnest_wider(a; names_sep=2)
    @test_throws ArgumentError @dplyr df unnest_wider(id)
    @test_throws ArgumentError @dplyr DataFrame(a=[Int[]]) unnest_wider(a)
    @test_throws ArgumentError @dplyr DataFrame(a=[(x=1,)], a_x=[2]) unnest_wider(a)
    @test_throws ArgumentError @dplyr DataFrame(a=[(x=1,)], b=[(x=2,)]) unnest_wider(a, b, names_sep=nothing)
    @test_throws ArgumentError @dplyr DataFrame(a=[Dict(:x=>1, "x"=>2)]) unnest_wider(a)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df unnest_wider(a, keep_empty=true)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df unnest_wider()))
end
