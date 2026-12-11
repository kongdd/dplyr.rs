@testset "joins and binding" begin
    x = DataFrame(id=[2, 1, 3], x=[20, 10, 30])
    y = DataFrame(id=[1, 2, 2, 4], y=[100, 200, 201, 400])
    @test isequal(@dplyr(x |> left_join(y)), DataFrame(id=[2, 2, 1, 3], x=[20, 20, 10, 30], y=[200, 201, 100, missing]))
    @test isequal(@dplyr(x |> right_join(y)), DataFrame(id=[1, 2, 2, 4], x=[10, 20, 20, missing], y=[100, 200, 201, 400]))
    @test isequal(@dplyr(x |> full_join(y)), DataFrame(id=[2, 2, 1, 3, 4], x=[20, 20, 10, 30, missing], y=[200, 201, 100, missing, 400]))
    @test (@dplyr x |> semi_join(y)) == x[1:2, :]
    @test (@dplyr x |> anti_join(y)) == x[3:3, :]
    @test (@dplyr x |> inner_join(y)).id == [2, 2, 1]
    @test (@dplyr x |> left_join(y[1:0, :])).id == x.id

    a = DataFrame(g=[1, 2], id=[missing, 1], x=[3, 5])
    b = DataFrame(g=[1, 2], key=[missing, 1], x=[4, 6])
    calls = Ref(0)
    get_b() = (calls[] += 1; b)
    joined = @dplyr a |> group_by(g) |> inner_join(get_b(), by=join_by(g, id == key))
    @test calls[] == 1
    @test DataFrames.groupcols(joined) == [:g]
    @test isequal(parent(joined), DataFrame(g=[1, 2], id=[missing, 1], x=[3, 5], x_1=[4, 6]))
    @test (@dplyr a |> inner_join(b, by=(g, id => key), na_matches=:never)).id == [1]
    out = @dplyr a |> full_join(b, by=(g, id => key), na_matches=:never)
    @test isequal(out.id, [missing, 1, missing])
    @test isequal(out.x, [3, 5, missing])
    @test isequal(out.x_1, [missing, 6, 4])
    @test_throws ArgumentError @dplyr x |> left_join(DataFrame(other=[1]))

    bound = @dplyr x |> bind_rows(y, id="source")
    @test bound.source == [1, 1, 1, 2, 2, 2, 2]
    @test isequal(bound.x, [20, 10, 30, missing, missing, missing, missing])
    @test isequal(bound.y, [missing, missing, missing, 100, 200, 201, 400])
    parts = [x, x]
    @test (@dplyr x |> bind_rows(parts...)) == vcat(x, x, x)
    @test (@dplyr x |> bind_cols(x)) == DataFrame(id=x.id, x=x.x, id_1=x.id, x_1=x.x)
    @test_throws ArgumentError @dplyr x |> bind_cols(y)
    @test propertynames(x) == [:id, :x]
end
