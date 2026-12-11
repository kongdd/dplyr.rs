@testset "per-operation grouping" begin
    df = DataFrame(site=["B", "A", "B", "A"], year=[2, 1, 1, 1], x=[4, 1, 8, 3])
    original = copy(df)
    out = @dplyr summarise(df, avg=mean(x), rows=n(); by=site)
    @test out == DataFrame(site=["B", "A"], avg=[6., 2.], rows=[2, 2])
    @test out isa DataFrame
    @test (@dplyr summarize(df, n=n(), by=c(site, year))) ==
        DataFrame(site=["B", "A", "B"], year=[2, 1, 1], n=[1, 2, 1])
    @test (@dplyr summarise(df, across(x, sum); by=starts_with("si"))).x == [12, 4]
    @test (@dplyr summarise(df, site=n(); by=site)).site == [2, 2]
    @test (@dplyr summarise(df; by=site)).site == ["B", "A"]
    @test (@dplyr summarise(df, n=n(); by=c())).n == [4]
    @test (@dplyr summarise(df, n=n(); by=nothing)).n == [4]

    mutated = @dplyr mutate(df, i=row_number(), total=sum(x), by=site)
    @test mutated isa DataFrame
    @test mutated.i == [1, 1, 2, 2] && mutated.total == [12, 4, 12, 4]
    @test (@dplyr df |> mutate(total=sum(x); by=site) |> summarise(n=n())).n == [4]
    @test (@dplyr transmute(df, total=sum(x); by=site)) == select(mutated, :site, :total)
    @test (@dplyr mutate(df, site="all", total=sum(x); by=site)).total == mutated.total
    @test (@dplyr filter(df, x > sum(x) / n(); by=site)) == df[[3, 4], :]
    @test (@dplyr filter(view(df, [4, 2, 3], :), row_number() == 1; by=site)) == df[[4, 3], :]
    @test df == original

    grouped = @dplyr group_by(df, site)
    @test_throws ArgumentError (@dplyr mutate(grouped, rows=n(); by=year))
    @test_throws ArgumentError (@dplyr filter(grouped, x > 0; by=year))
    @test_throws ArgumentError (@dplyr df |> group_by(site) |> summarise(across(x, sum); by=year))
    @test_throws ArgumentError (@dplyr summarise(df, n=n(); by=absent))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr filter(df, x > 0, by=site, by=year)))

    special = DataFrame(g=[missing, -0., 1., missing, 0., NaN], x=1:6)
    counts = @dplyr summarise(special, n=n(); by=g)
    @test isequal(counts.g, [missing, -0., 1., NaN]) && counts.n == [2, 2, 1, 1]
    @test (@dplyr mutate(special, n=n(); by=g)).n == [2, 2, 1, 2, 2, 1]
    @test (@dplyr filter(special, n() > 1; by=g)).x == [1, 2, 4, 5]
    @test (@dplyr summarise(df[1:0, :], n=n(); by=site)) == DataFrame(site=String[], n=UInt32[])
end
