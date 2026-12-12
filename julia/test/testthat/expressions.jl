using Statistics: mean

@testset "test-filter.R" begin
    # L1,21,51: symbols, caller values and scalar predicates.
    df = DataFrame(x=1:4, test=[true, true, false, false])
    @test (@dplyr df filter(test)) == df[1:2, :]
    lo, hi = 1, 4
    for input in (df, groupby(df, :x))
        @test parent(@dplyr input filter(test, x > !!lo, x < !!hi)) == df[2:2, :]
        @test parent(@dplyr input filter(minimum(x) > 0)) == df
    end

    # L68,112,205,213: NA drops a row; no predicates and TRUE retain it.
    df = DataFrame(i=1:5, x=[missing, 1, 1, 0, 0])
    @test (@dplyr df filter(x == 1)) == df[2:3, :]
    @test isequal((@dplyr df filter()), df)
    @test isequal((@dplyr df filter(true, true)), df)
    @test (@dplyr DataFrame() filter(true)) == DataFrame()
    @test (@dplyr DataFrame() filter(false)) == DataFrame()

    # L253,362,408,612: interleaved groups keep their row order and membership.
    df = DataFrame(g=[1, 2, 1, 2, 1], time=5:-1:1, x=5:-1:1)
    grouped = @dplyr df group_by(g)
    out = @dplyr grouped filter(x <= 4, x > 2)
    @test parent(out) == df[2:3, :]
    @test groupcols(out) == [:g]
    @test groupindices(out) == groupindices(@dplyr out mutate(z=x * 2))
    @test parent(out) == (@dplyr df filter((x <= 4) & (x > 2)))
    expected = df[5:-1:2, :]
    @test parent(@dplyr grouped |> filter(x <= 4) |> arrange(time)) == expected
    @test parent(@dplyr grouped |> arrange(time) |> filter(x <= 4)) == expected

    # L781,837: .by lasts for exactly one verb.
    df = DataFrame(g=[1, 1, 2, 1, 2], x=[5, 10, 1, 2, 3])
    @test (@dplyr df filter(x > mean(x); by=g)) == df[[2, 5], :]
    @test_throws ArgumentError @dplyr grouped filter(x > 0; by=g)
end

@testset "test-mutate.R" begin
    # L1,24,37,92,102: evaluate assignments from left to right, including replacements.
    df = DataFrame(x=[1])
    @test (@dplyr df mutate()) == df
    @test (@dplyr df mutate(; by=x)) == df
    @test groupcols(@dplyr groupby(df, :x) mutate()) == [:x]
    @test (@dplyr df mutate(y=x + 1, z=y + 1)) == DataFrame(x=[1], y=[2], z=[3])
    @test (@dplyr df mutate(x=x + 1, x=x + 1)).x == [3]
    @test (@dplyr df mutate(x=2, y=x)) == DataFrame(x=[2], y=[2])
    @test df.x == [1]
    df = DataFrame(x=1:4)
    @test (@dplyr df mutate(y=1)).y == ones(Int, 4)
    y = [2, 4, 6, 8]
    @test (@dplyr df mutate(y=!!y)).y == y
    @test_throws ArgumentError @dplyr df mutate(y=!![1, 2])

    # L218,434,450: missing values, Unicode names, and an all-missing group.
    df = DataFrame(x=[1.0, missing, NaN])
    @test isequal((@dplyr df mutate(y=x * 1)).y, df.x)
    @test propertynames(@dplyr df mutate(幸=x)) == [:x, :幸]
    df = DataFrame(x=[1, 2], y=[1, missing])
    @test isequal((@dplyr df mutate(z=if_else(y > 1, 1, 2); by=x)).z, [2, missing])

    # L290,303,345,763: replacing a key regroups, even on a zero-row input.
    grouped = @dplyr df group_by(x)
    out = @dplyr grouped mutate(x=1)
    @test groupcols(out) == [:x]
    @test length(out) == 1
    @test groupindices(@dplyr grouped mutate(z=1)) == groupindices(grouped)
    empty = DataFrame(a=Float64[], b=String[])
    out = @dplyr empty |> group_by(b; drop=false) |> mutate(a2=a * 2)
    @test groupcols(out) == [:b]
    @test parent(out) == DataFrame(a=Float64[], b=String[], a2=Float64[])
    @test eltype(parent(out).a2) == Float64
    @test (@dplyr DataFrame() mutate(x=!!Float64[])) == DataFrame(x=Float64[])

    # L535,575: group means overwrite the source, not the grouping key.
    df = DataFrame(g=[1, 1, 2, 1, 2], x=[5, 2, 1, 2, 3])
    @test (@dplyr df mutate(x=mean(x); by=g)) == DataFrame(g=df.g, x=[3, 3, 2, 3, 2])
    @test_throws ArgumentError @dplyr grouped mutate(z=1; by=x)
end

@testset "test-transmute.R" begin
    # L1,6,21,74,80: keep untouched keys first, then the supplied column order.
    df = DataFrame(x=1:3, g1=1:3, g2=1:3, y=4:6)
    @test propertynames(@dplyr df transmute(x=x, z=x + 1, y=y)) == [:x, :z, :y]
    grouped = @dplyr df group_by(g1, g2)
    @test parent(@dplyr grouped transmute()) == select(df, :g1, :g2)
    @test_throws ArgumentError @dplyr df transmute()  # DataFrames cannot keep rows without columns.
    out = @dplyr grouped transmute(x=x, z=x + 1, y=y, g1=g1)
    @test propertynames(parent(out)) == [:g2, :x, :z, :y, :g1]
    @test groupcols(out) == [:g1, :g2]
    @test length(@dplyr df |> group_by(x) |> transmute(x=1)) == 1
end

@testset "test-if-else.R" begin
    # L1,6,13,62: scalar/vector branches, missing and empty conditions.
    df = DataFrame(x=[true, true, false, false])
    @test (@dplyr df mutate(y=if_else(x, 1, 2))).y == [1, 1, 2, 2]
    df = DataFrame(x=[-1, 0, 1])
    @test (@dplyr df mutate(y=if_else(x < 0, x, 0))).y == [-1, 0, 0]
    @test (@dplyr df mutate(y=if_else(x > 0, x, 0))).y == [0, 0, 1]
    df = DataFrame(x=[true, missing, false])
    @test isequal((@dplyr df mutate(y=if_else(x, -1, 1))).y, [-1, missing, 1])
    @test isempty((@dplyr df[1:0, :] mutate(y=if_else(x, 1, 2, 3))).y)
end

@testset "test-case-when.R" begin
    # L3,15,26,38,48: first true condition wins; missing is not true.
    df = DataFrame(x=[1, 2, 3, missing])
    out = @dplyr df transmute(a=case_when(x <= 1 => 1, x <= 2 => 2, x <= 3 => 3),
                             b=case_when(x <= 1 => 1, x <= 2 => 2, ismissing(x) => 0))
    @test isequal(out.a, [1, 2, 3, missing])
    @test isequal(out.b, [1, 2, missing, 0])
    df = DataFrame(ok=[true, false, missing], x=1:3)
    @test (@dplyr df mutate(y=case_when(ok => x, true => 4))).y == [1, 4, 4]
    # L80: the first four rows of mtcars.
    cars = DataFrame(cyl=[6, 6, 4, 6], am=[1, 1, 1, 0])
    @test (@dplyr cars mutate(y=case_when(cyl == 4 => 1, am == 1 => 2, true => 0))).y == [2, 2, 1, 0]
end

@testset "test-coalesce.R" begin
    # L1,13,18,104,111: take the first non-missing argument per row.
    df = DataFrame(x=[1, missing], y=[2, 3])
    @test (@dplyr df mutate(z=coalesce(x, 1))).z == [1, 1]
    @test (@dplyr df mutate(z=coalesce(1, y))).z == [1, 1]
    @test (@dplyr df mutate(z=coalesce(x, 2, 3))).z == [1, 2]
    @test isequal((@dplyr df mutate(z=coalesce(x, missing))).z, df.x)
    df = DataFrame(x=[1, missing, missing], y=[missing, 2, missing], z=[missing, missing, 3])
    @test (@dplyr df mutate(a=coalesce(x, y, z))).a == 1:3
end

@testset "test-na-if.R" begin
    # L1,7,13,17,35: scalar and column comparisons, including NaN.
    df = DataFrame(x=[0, 1, 0], y=[0, 1, 2])
    @test isequal((@dplyr df mutate(z=missing_if(x, 0))).z, [missing, 1, missing])
    @test isequal((@dplyr df mutate(z=missing_if(x, 1))).z, [0, missing, 0])
    @test isequal((@dplyr df mutate(z=missing_if(x, y))).z, [missing, missing, 0])
    df = DataFrame(x=[1, missing, 2], y=[1, missing, missing])
    @test isequal((@dplyr df mutate(z=missing_if(x, y))).z, [missing, missing, 2])
    df = DataFrame(x=[NaN, -0.0, 1.0], y=[NaN, 0.0, NaN])
    @test isequal((@dplyr df mutate(z=missing_if(x, y))).z, [missing, missing, 1.0])
end
