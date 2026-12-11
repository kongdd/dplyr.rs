@testset "clean_names" begin
    df = DataFrame("Café ID" => [2, 1, 2, missing], "camelCase" => 1:4,
                   "cafe-id" => 5:8, "cafe_id_1" => 9:12)
    @test names(@dplyr df clean_names()) == ["cafe_id", "camel_case", "cafe_id_2", "cafe_id_1"]
    style = "camelCase"
    @test names(@dplyr df clean_names(case=style)) == ["cafeID", "camelCase", "cafeId", "cafeId1"]
    @test names(df) == ["Café ID", "camelCase", "cafe-id", "cafe_id_1"]
    @test_throws ArgumentError @dplyr df clean_names("upper")

    metadata!(df, "dplyr.drop", false; style=:note)
    colmetadata!(df, "Café ID", "label", "identifier"; style=:note)
    g = groupby(df, "Café ID"; sort=true, skipmissing=true)[[2, 1]]
    out = @dplyr g clean_names()
    @test groupcols(out) == [:cafe_id]
    @test isequal(groupindices(out), groupindices(g))
    @test parent(out).camel_case == df.camelCase
    @test metadata(parent(out), "dplyr.drop") == false
    @test colmetadata(parent(out), :cafe_id, "label") == "identifier"
    @test isempty(@dplyr g[Int[]] clean_names())
end

@testset "glimpse" begin
    df = DataFrame(g=[2, 1, 2, 1], x=["你", "é", "好長", "à"])
    g = groupby(df, :g; sort=true)[[2]]
    mktemp() do _, io
        width = 34
        result = redirect_stdout(io) do
            @dplyr g glimpse(width=width)
        end
        @test result === nothing
        seekstart(io)
        @test read(io, String) == join(("Rows: 2", "Columns: 2", "Groups: g [1]",
                                        rpad(".g", 15) * rpad(Int, 15) * "2, 2",
                                        rpad(".x", 15) * rpad(String, 15) * "你, 好", ""), '\n')
    end
    @test_throws ArgumentError @dplyr df glimpse(-1)
end

@testset "summary" begin
    df = DataFrame(x=[1, missing, 3, 5], label=["a", "a", missing, "b"],
                   empty=fill(missing, 4))
    stats = @dplyr df summary()
    @test names(stats) == ["column", "min", "q1", "median", "mean", "q3", "max",
                           "non_missing_values", "missing_values", "total_values", "unique_values"]
    @test stats.column == ["x", "label", "empty"]
    @test Tuple(stats[1, 2:7]) == (1, 2, 3, 3, 4, 5)
    @test all(isnothing, stats[2, 2:7]) && all(isnothing, stats[3, 2:7])
    @test stats.non_missing_values == [3, 3, 0]
    @test stats.missing_values == [1, 1, 4]
    @test stats.total_values == [4, 4, 4]
    @test stats.unique_values == [3, 2, 0]
    @test (@dplyr df summary(label, starts_with("x"))).column == ["label", "x"]
    @test isempty(@dplyr df summary(matches("absent")))

    g = groupby(df, :label; sort=false, skipmissing=true)[[1]]
    @test (@dplyr g summary(x)).max == [1]
end
