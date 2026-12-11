@testset "pivot_longer" begin
    df = DataFrame(id=[2, 1], a=[10, 20], b=[30, 40])
    expected = DataFrame(id=[2, 1, 2, 1], variable=["a", "a", "b", "b"], value=[10, 20, 30, 40])
    @test (@dplyr df pivot_longer(a:b)) == expected
    @test (@dplyr df pivot_longer(-id)) == expected
    @test (@dplyr df pivot_longer(everything(), -id)) == expected
    @test (@dplyr df pivot_longer(; cols=[:a, "b"])) == expected
    @test (@dplyr df pivot_longer(a, b, a)) == expected
    @test (@dplyr df pivot_longer([b, a])) == expected[[3, 4, 1, 2], :]
    @test (@dplyr df pivot_longer(-(a:b))) ==
        DataFrame(a=df.a, b=df.b, variable=fill("id", 2), value=df.id)
    @test (@dplyr df pivot_longer(-[a, b])) == (@dplyr df pivot_longer(id))
    @test (@dplyr df pivot_longer()) == (@dplyr df pivot_longer(:)) ==
        (@dplyr df pivot_longer(everything())) ==
        DataFrame(variable=["id", "id", "a", "a", "b", "b"], value=[2, 1, 10, 20, 30, 40])
    prefix = "a"
    @test (@dplyr df pivot_longer(starts_with(prefix); names_to="key", values_to=:val)) ==
        DataFrame(id=df.id, b=df.b, key=fill("a", 2), val=df.a)
    @test (@dplyr df pivot_longer(matches(r"^[ab]$"))) == expected

    mixed = DataFrame(id=[2, 1], a=["x", missing], b=[30, 40])
    long = @dplyr mixed pivot_longer(a:b, names_to=key, values_to=val, values_drop_na=true)
    @test long == DataFrame(id=[2, 2, 1], key=["a", "b", "b"], val=["x", 30, 40])
    @test (@dplyr df[1:0, :] pivot_longer(a:b)) == expected[1:0, :]
    @test size(@dplyr DataFrame() pivot_longer()) == (0, 2)
    @test_throws ArgumentError @dplyr df pivot_longer(absent)
    @test_throws ArgumentError @dplyr df pivot_longer(a:b; names_to=id)
end

@testset "pivot_wider" begin
    df = DataFrame(id=[2, 1, 2], key=["b", "a", "a"], num=[10, 20, 30])
    expected = DataFrame(id=[2, 1], b=[10, missing], a=[30, 20])
    @test isequal((@dplyr df pivot_wider(names_from=key, values_from=num)), expected)
    @test isequal((@dplyr df pivot_wider(; names_from="key", values_from=:num)), expected)
    pad = 0
    @test (@dplyr df pivot_wider(names_from=key, values_from=num, values_fill=pad)) ==
        DataFrame(id=[2, 1], b=[10, 0], a=[30, 20])
    explicit_missing = DataFrame(id=df.id, key=df.key, num=[missing, 20, 30])
    @test isequal((@dplyr explicit_missing pivot_wider(names_from=key, values_from=num, values_fill=0)),
                  DataFrame(id=[2, 1], b=[missing, 0], a=[30, 20]))

    multi = DataFrame(df; copycols=true)
    multi.txt = ["x", "y", "z"]
    @test isequal((@dplyr multi pivot_wider(names_from=key, values_from=num:txt)),
                  DataFrame(id=[2, 1], b_num=[10, missing], a_num=[30, 20],
                            b_txt=["x", missing], a_txt=["z", "y"]))
    @test propertynames(@dplyr multi pivot_wider(names_from=key, values_from=[txt, num])) ==
        [:id, :b_txt, :a_txt, :b_num, :a_num]
    multi.junk = [1, 2, 3]
    @test isequal((@dplyr multi pivot_wider(names_from=key, values_from=num, id_cols=id)), expected)

    no_id = DataFrame(key=[2, 1], num=[4, 8])
    @test (@dplyr no_id pivot_wider(names_from=key, values_from=num)) ==
        DataFrame(Symbol("2") => [4], Symbol("1") => [8])
    @test (@dplyr df[1:0, :] pivot_wider(names_from=key, values_from=num)) == DataFrame(id=Int[])
    @test_throws ArgumentError @dplyr df[[1, 1], :] pivot_wider(names_from=key, values_from=num)
    @test_throws ArgumentError @dplyr df pivot_wider(names_from=[key, id], values_from=num)
    @test_throws ArgumentError @dplyr df pivot_wider(names_from=key, values_from=key)
    @test_throws ArgumentError @dplyr DataFrame(id=[1], key=["id"], num=[1]) pivot_wider(names_from=key, values_from=num)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df pivot_wider(names_from=key)))
end

@testset "pivot grouping" begin
    df = DataFrame(id=[2, 1], x=[1, 2], y=[3, 4])
    long = @dplyr df |> group_by(id, x; drop=false) |> pivot_longer(x:y, names_to=x)
    @test groupcols(long) == [:id]
    @test DataFrames.metadata(parent(long), "dplyr.drop") === false
    @test parent(long) == DataFrame(id=[2, 1, 2, 1], x=["x", "x", "y", "y"], value=[1, 2, 3, 4])
    wide = @dplyr long |> group_by(id, x) |> pivot_wider(names_from=x, values_from=value)
    @test wide isa GroupedDataFrame
    @test groupcols(wide) == [:id]
    @test DataFrames.metadata(parent(wide), "dplyr.drop") === false
    @test parent(wide) == df
    @test (@dplyr df |> group_by(x) |> pivot_longer(x:y)) isa DataFrame

    subgroup = groupby(df, :id; sort=true)[[1]]
    @test (@dplyr subgroup |> pivot_longer(x:y) |> ungroup()) ==
        DataFrame(id=[1, 1], variable=["x", "y"], value=[2, 4])
end
