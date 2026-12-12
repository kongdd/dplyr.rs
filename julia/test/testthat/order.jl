using Dates: Date, DateTime

@testset "test-slice.R" begin
    @testset "Positions and groups (L1–105)" begin
        df = DataFrame(g=[1, 2, 2, 3, 3, 3], id=1:6)
        gf = @dplyr df group_by(g)
        out = @dplyr gf slice()
        @test parent(out) == df[Int[], :]
        @test groupcols(out) == [:g] && isempty(out)
        @test (@dplyr df slice(1)) == df[1:1, :]
        @test (@dplyr df[Int[], :] slice(1)) == df[Int[], :]
        @test parent(@dplyr gf slice(0, 1)).id == [1, 2, 4]
        @test parent(@dplyr gf slice(2)).id == [3, 5]
        @test parent(@dplyr gf slice(missing, -1)).id == [3, 5, 6]
        @test parent(@dplyr gf slice(-1, -2)).id == [6]
        @test isempty(@dplyr gf slice(0, missing))

        out = @dplyr gf slice(2, 3)
        @test [first(group.g) for group in out] == [2, 3]
        @test groupindices(out) == [1, 2, 2]
        @test_throws ArgumentError @dplyr DataFrame() slice(1, -1)
        @test_throws ArgumentError @dplyr df slice("a")
        @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df slice(1; foo=g)))
    end

    @testset "Transient grouping (L139–195)" begin
        df = DataFrame(g=[2, 1, 2, 0], x=[4, 2, 8, 5])
        metadata!(df, "source", "slice"; style=:note)
        # Use the helpers for group-relative positions and predicates.
        out = @dplyr df slice_tail(by=g)
        @test out isa DataFrame && out == df[[3, 2, 4], :]
        @test metadata(out, "source") == "slice"
        @test (@dplyr df slice(1; by=g)) == df[[1, 2, 4], :]
        @test (@dplyr df slice_max(x; by=g)) == df[[3, 2, 4], :]
        @test (@dplyr df slice_min(x; by=g)) == df[[1, 2, 4], :]
        gf = @dplyr df group_by(g)
        @test_throws ArgumentError @dplyr gf slice(1; by=g)
        @test_throws ArgumentError @dplyr gf slice_sample(by=g) # L372
    end

    @testset "Helper sizes (L215–319)" begin
        df = DataFrame(x=1:10, n=10:-1:1)
        @test (@dplyr df slice_head(prop=0.16)).x == 1:1
        @test (@dplyr df slice_head(prop=-0.16)).x == 1:9
        @test (@dplyr df slice_tail(prop=2)) == df
        @test isempty(@dplyr df slice_tail(prop=-2))
        @test (@dplyr df slice_max(x; n=11)).x == 10:-1:1
        @test isempty(@dplyr df slice_tail(n=0))
        @test isempty(@dplyr df slice_min(x; n=0))
        @test isempty(@dplyr df slice_max(x; n=0))
        n = 2
        @test (@dplyr df slice_min(order_by=n, n=n)).x == [10, 9]
        @test (@dplyr df slice_max(order_by=n, n=n)).x == [1, 2]
        @test_throws ArgumentError @dplyr df slice_head(n="a")
        @test_throws ArgumentError @dplyr df slice_sample(n="a")
        @test_throws ArgumentError @dplyr df slice_tail(prop="a")
    end

    @testset "Ordered slices (L399–508)" begin
        df = DataFrame(id=1:5, x=[1, 1, 1, 2, 2], with_ties=1:5)
        @test (@dplyr df slice_min(x)).id == [1, 2, 3]
        @test (@dplyr df slice_max(x)).id == [4, 5]
        @test (@dplyr df slice_min(x; with_ties=false)).id == [1]
        @test (@dplyr df slice_max(x; with_ties=false)).id == [4]

        df = DataFrame(id=1:4, x=[2, 3, 1, 2])
        @test (@dplyr df slice_min(x; n=2)).id == [3, 1, 4]
        @test (@dplyr df slice_max(x; n=2)).id == [2, 1, 4]
        @test (@dplyr df slice_min(x; n=2, with_ties=false)).id == [3, 1]
        @test (@dplyr df slice_max(x; n=2, with_ties=false)).id == [2, 1]
        @test (@dplyr df slice_min(x; n=-1)).id == [3, 1, 4]
        @test (@dplyr df slice_max(x; n=-1)).id == [2, 1, 4]
        @test isempty(@dplyr df slice_max(x; n=-10))

        df = DataFrame(id=1:3, x=[1, missing, missing], na_rm=1:3)
        @test (@dplyr df slice_min(x; n=2)).id == [1, 2, 3]
        @test (@dplyr df slice_max(x; n=2)).id == [1, 2, 3]
        @test (@dplyr df slice_min(x; n=2, with_ties=false)).id == [1, 2]
        @test (@dplyr df slice_min(x; n=2, na_rm=true)).id == [1]
        @test (@dplyr df slice_max(x; n=2, na_rm=true)).id == [1]
        @test isempty(@dplyr df[2:3, :] slice_min(x; n=2, na_rm=true))

        df = DataFrame(id=1:3, a=[1, 2, missing], b=[2, missing, missing])
        @test (@dplyr df slice_min((a, b); n=3, na_rm=true)).id == [1]
        @test (@dplyr df slice_max((a, b); n=3, na_rm=true)).id == [1]
        df = DataFrame(id=1:4, x=ones(Int, 4), y=[1, 4, 2, 3])
        @test (@dplyr df slice_min((x, y))).id == [1]
        @test (@dplyr df slice_max((x, y))).id == [2]
        @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df slice_min(1:2)))
        @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df slice_max()))
        @test_throws TypeError @dplyr df slice_min(x; with_ties=1)
        @test_throws TypeError @dplyr df slice_max(x; na_rm=1)
    end

    @testset "Sampling (L522–577)" begin
        df = DataFrame(x=1:10)
        @test sort((@dplyr df slice_sample(n=20; replace=false)).x) == 1:10
        @test nrow(@dplyr df slice_sample(n=20; replace=true)) == 20
        empty = DataFrame(x=String[])
        @test (@dplyr empty slice_sample(prop=0.5)) == empty
        @test_throws ArgumentError @dplyr df slice_sample(replace=missing)

        df = DataFrame(g=[1], replace=[1])
        gf = @dplyr df group_by(g)
        @test (@dplyr df slice_sample(n=2)) == df
        @test parent(@dplyr gf slice_sample(n=3; replace=true)) == df[[1, 1, 1], :]
        @test parent(@dplyr gf slice_sample(prop=3; replace=true)) == df[[1, 1, 1], :]
        df = DataFrame(g=[2, 2, 2, 1], x=[1, 2, 3, 1])
        @test (@dplyr df slice_sample(n=2; by=g)).g == [2, 2, 1]
        @test isempty(@dplyr df slice_sample(n=-5))
        @test isempty(@dplyr df slice_sample(prop=-2))
    end

    @testset "Head and tail (L580–627)" begin
        df = DataFrame(g=[1, 2, 2, 3, 3, 3], id=1:6)
        gf = @dplyr df group_by(g)
        @test parent(@dplyr gf slice_head(n=2)).id == [1, 2, 3, 4, 5]
        @test parent(@dplyr gf slice_tail(n=2)).id == [1, 2, 3, 5, 6]
        @test parent(@dplyr gf slice_head(n=-1)).id == [2, 4, 5]
        @test parent(@dplyr gf slice_tail(n=-1)).id == [3, 5, 6]
        @test parent(@dplyr gf slice_head(n=-2)).id == [4]
        @test parent(@dplyr gf slice_tail(n=-2)).id == [6]
        for (size, expected) in ((Inf, df), (-Inf, df[Int[], :]))
            @test (@dplyr df slice_head(n=size)) == expected
            @test (@dplyr df slice_tail(n=size)) == expected
            @test (@dplyr df slice_head(prop=size)) == expected
            @test (@dplyr df slice_tail(prop=size)) == expected
        end
        df = DataFrame(g=[2, 2, 2, 1], x=[1, 2, 3, 1])
        @test (@dplyr df slice_head(n=2; by=g)) == df[[1, 2, 4], :]
        @test (@dplyr df slice_tail(n=2; by=g)) == df[[2, 3, 4], :]
    end
end

@testset "test-arrange.R" begin
    # L4–27: identity, empty input, missing-last, unknown column.
    df = DataFrame(x=[2, 1, missing], g=[1, 2, 1])
    @test isequal(@dplyr(df, arrange()), df)
    gf = @dplyr df group_by(g)
    out = @dplyr gf arrange()
    @test isequal(parent(out), df) && groupcols(out) == [:g]
    @test isequal(@dplyr(df[Int[], :], arrange(x)), df[Int[], :])
    @test isequal((@dplyr df arrange(x)).x, [1, 2, missing])
    @test isequal((@dplyr df arrange(desc(x))).x, [2, 1, missing])
    @test_throws ArgumentError @dplyr df arrange(y)

    # L55, L60–65, L86, L109: bytes, fixed-width row keys, record and version order.
    for y in (UInt8[3, 2, 1], [(3, 6), (2, 5), (1, 4)], [(z=3,), (z=2,), (z=1,)])
        df = DataFrame(id=1:3, y=y)
        @test (@dplyr df arrange(y)) == df[3:-1:1, :]
    end
    df = DataFrame(id1=fill((x=1, y=1), 3), id2=[1, 3, 2])
    @test (@dplyr df arrange(id1, id2)).id2 == [1, 2, 3]
    df = DataFrame(x=[v"1.11", v"1.2.3", v"1.2.2"])
    @test (@dplyr df arrange(x)) == df[[3, 2, 1], :]

    # L120: default lexical order.
    df = DataFrame(x=["A", "a", "b", "B"])
    @test (@dplyr df arrange(x)).x == ["A", "B", "a", "b"]
    @test (@dplyr df arrange(desc(x))).x == ["b", "a", "B", "A"]

    # L185–209: class, optional group ordering, and updated group memberships.
    df = DataFrame(g=[2, 1, 2, 1], x=4:-1:1)
    gf = @dplyr df group_by(g)
    @test (@dplyr df arrange(x)) isa DataFrame
    @test parent(@dplyr gf arrange(x)) == df[4:-1:1, :]
    @test parent(@dplyr gf arrange(x; by_group=true)) == df[[4, 2, 3, 1], :]
    df = DataFrame(g=[2, 2, 1, 1], x=[1, 3, 2, 4])
    out = @dplyr df |> group_by(g) |> arrange(x)
    @test groupcols(out) == [:g] && groupindices(out) == [2, 1, 2, 1]
    @test parent(out).x == 1:4

    # L540: stable ties in composite keys, including missing values.
    df = DataFrame(a=ones(Int, 5), b=[3, missing, 2, 3, missing], id=1:5)
    @test (@dplyr df arrange(a, b)).id == [3, 1, 4, 2, 5]
    @test (@dplyr df arrange(desc(a), desc(b))).id == [1, 4, 3, 2, 5]

    # L551: nested tuple keys compare lexicographically with a secondary key.
    df = DataFrame(x=[((1, 1), (1, 2)), ((1, 1), (1, 1)), ((1, 2), (1, 1)),
                      ((1, 2), (1, 2)), ((1, 2), (1, 2))], y=[1, 1, 1, 1, 0])
    @test (@dplyr df arrange(x, y)) == df[[2, 1, 3, 5, 4], :]
end

@testset "test-desc.R" begin
    # L1: desc is an arrange modifier and accepts only a column name.
    df = DataFrame(x=1:2)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df arrange(desc(Base.identity))))
    # test-arrange.R L306: wrong arity.
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df arrange(desc(x, x))))
end

@testset "test-distinct.R" begin
    # L1–50: whole rows, projections, first representative, duplicate selections.
    df = DataFrame(x=ones(Int, 5), y=[1, 1, 2, 2, 1], z=[1, 2, 1, 2, 1])
    @test (@dplyr df distinct()) == df[1:4, :]
    @test (@dplyr df distinct(x; keep_all=false)) == df[1:1, [:x]]
    @test (@dplyr df distinct(y; keep_all=false)) == df[[1, 3], [:y]]
    @test (@dplyr df distinct(y; keep_all=true)) == df[[1, 3], :]
    @test (@dplyr df distinct(y, y, x)) == df[[1, 3], [:y, :x]] # Also L105.
    @test size(@dplyr DataFrame() distinct()) == (0, 0) # L97, empty table only.

    # L52–66, L110–114, L151: group keys participate and retain their requested order.
    df = DataFrame(x=[1, 1, 1, 2], g=[1, 1, 2, 2])
    gf = @dplyr df group_by(g)
    out = @dplyr gf distinct(x)
    @test parent(out) == df[[1, 3, 4], [:g, :x]]
    @test groupcols(out) == [:g] && groupindices(out) == [1, 2, 2]
    @test parent(@dplyr gf distinct(x, g)) == df[[1, 3, 4], [:x, :g]]
    @test parent(@dplyr gf distinct(g, g)) == df[[1, 3], [:g]]
    @test parent(@dplyr gf distinct()) == (@dplyr df distinct())

    # L86–96: list column values participate in equality.
    df = DataFrame(a=["1", "1", "2", "2", "3", "3"], b=[["A"] for _ in 1:6])
    @test (@dplyr df distinct()) == df[[1, 3, 5], :]
    df = DataFrame(x=1:5, y=[collect(i:i+2) for i in 1:5])
    @test (@dplyr df distinct()) == df

    # L116: repeated missing keys collapse to one row.
    df = DataFrame(x=[1.0, missing, missing])
    @test isequal(@dplyr(df, distinct()), df[1:2, :])

    # L163–186: preserve note metadata and reject unknown columns.
    df = DataFrame(x=[1, 1])
    metadata!(df, "source", "distinct"; style=:note)
    @test metadata(@dplyr(df, distinct(x)), "source") == "distinct"
    @test_throws ArgumentError @dplyr df distinct(unknown, x)
end

@testset "test-lead-lag.R" begin
    # L1–18, L96–126: direction, default, zero/full offset and empty input.
    df = DataFrame(x=1:5)
    out = @dplyr df transmute(l=lag(x), r=lead(x), l2=lag(x, 2), r2=lead(x, 2),
                            lp=lag(x, 2; default=0), rp=lead(x, 2; default=0))
    @test isequal(out.l, [missing, 1, 2, 3, 4])
    @test isequal(out.r, [2, 3, 4, 5, missing])
    @test isequal(out.l2, [missing, missing, 1, 2, 3])
    @test isequal(out.r2, [3, 4, 5, missing, missing])
    @test out.lp == [0, 0, 1, 2, 3]
    @test out.rp == [3, 4, 5, 0, 0]
    @test (@dplyr df transmute(l=lag(x, 0), r=lead(x, 0; default=-1))) == DataFrame(l=1:5, r=1:5)
    out = @dplyr df transmute(l=lag(x, length(x)), r=lead(x, length(x)))
    @test isequal(out, DataFrame(l=fill(missing, 5), r=fill(missing, 5)))
    out = @dplyr df[Int[], :] transmute(l=lag(x, 2), r=lead(x, 2; default=3))
    @test size(out) == (0, 2)
    @test eltype(out.l) === Union{Missing,Int}
    @test eltype(out.r) === Int

    # L53: dates and timestamps retain their value types.
    for T in (Date, DateTime)
        df = DataFrame(x=T.(2013, 1, 2:4))
        out = @dplyr df transmute(l=lag(x), r=lead(x))
        @test isequal(out.l, [missing; df.x[1:2]]) && out.l[2] isa T
        @test isequal(out.r, [df.x[2:3]; missing]) && out.r[1] isa T
    end

    # L155: defaults must convert to the column type without truncation.
    ints = DataFrame(x=[1, 2])
    padded = (@dplyr ints mutate(y=lag(x; default=2.0))).y
    @test padded == [2, 1] && eltype(padded) === Int
    @test_throws InexactError @dplyr ints mutate(y=lead(x; default=1.5))

    # L64–82 and L172: offset must be nonnegative and scalar; reject unknown keywords.
    @test_throws ArgumentError @dplyr df mutate(l=lag(x, -1))
    @test_throws ArgumentError @dplyr df mutate(r=lead(x, -1))
    df = DataFrame(x=1:5)
    @test_throws MethodError @dplyr df mutate(l=lag(x, 1:2))
    @test_throws MethodError @dplyr df mutate(r=lead(x, 1:2))
    @test_throws MethodError @dplyr df mutate(l=lag(x; deault=1))
    @test_throws MethodError @dplyr df mutate(r=lead(x; deault=1))
end

@testset "test-rank.R" begin
    # L3, L82: empty or entirely missing input is still integer-valued.
    out = @dplyr DataFrame(x=Float64[]) transmute(bin=ntile(x, 3))
    @test isempty(out.bin) && Base.nonmissingtype(eltype(out.bin)) === Int
    out = @dplyr DataFrame(x=[missing]) transmute(bin=ntile(x, 3))
    @test isequal(out.bin, [missing]) && Base.nonmissingtype(eltype(out.bin)) === Int

    # L44: row_number() uses each group's size in mutate.
    sizes = [1, 5, 2, 9]
    df = DataFrame(id=[i for (i, n) in enumerate(sizes) for _ in 1:n])
    @test (@dplyr df mutate(rn=row_number())).rn == 1:sum(sizes)
    out = @dplyr df |> group_by(id) |> mutate(rn=row_number()) |> ungroup()
    @test out.rn == vcat((1:size for size in sizes)...)

    # L56–80: larger bins first, ties split stably, NA/NaN left unranked.
    for bins in (5, 7), size in 1:(bins + 1)
        df = DataFrame(x=1:size)
        expected = size <= bins ? collect(1:size) : [1; 1:bins]
        @test (@dplyr df transmute(bin=ntile(x, !!bins))).bin == expected
    end
    df = DataFrame(x=[1, 2, missing, 1, 0, NaN]) # L14 input.
    @test isequal((@dplyr df transmute(bin=ntile(x, 3))).bin, [1, 3, missing, 2, 1, missing])
    @test isequal((@dplyr df transmute(bin=ntile(x, 1))).bin, [1, 1, missing, 1, 1, missing])

    # L92: pass row_number() explicitly to bin by position.
    df = DataFrame(id=[1, 1, 2, 2, 2])
    @test (@dplyr df transmute(bin=ntile(row_number(), 3))).bin == [1, 1, 2, 2, 3]
    out = @dplyr df |> group_by(id) |> mutate(bin=ntile(row_number(), 2)) |> ungroup()
    @test out.bin == [1, 2, 1, 1, 2]

    # L87, L100–113: no overflow and validate the number of bins.
    df = DataFrame(x=1:100_000)
    @test (@dplyr df transmute(bin=ntile(x, 100_000))).bin == df.x
    df = DataFrame(x=[1])
    @test_throws MethodError @dplyr df transmute(bin=ntile(x, 1.5))
    @test_throws MethodError @dplyr df transmute(bin=ntile(x, [1, 2]))
    @test_throws MethodError @dplyr df transmute(bin=ntile(x, missing))
    @test_throws ArgumentError @dplyr df transmute(bin=ntile(x, 0))
end
