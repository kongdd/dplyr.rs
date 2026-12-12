using Dates: DateTime, Hour, Minute

@testset "test-bind-rows.R" begin
    # 1, 9, 47, 86: append in input order, align by name, and identify each input.
    x = DataFrame(x=[1, 2], y=["a", "b"])
    y = DataFrame(y=["c"], x=[3])
    z = DataFrame(x=[4], y=["d"])
    parts = [y, z]
    expected = DataFrame(x=1:4, y=["a", "b", "c", "d"])
    @test (@dplyr x bind_rows(parts...)) == expected
    tagged = @dplyr x bind_rows(parts..., id="id")
    @test tagged == insertcols(expected, :id => [1, 1, 2, 3])

    # 16, 24, 32, 93: union of schemas; zero-column and empty splats add no rows.
    x = DataFrame(x=[1])
    y = DataFrame(y=[2])
    @test isequal(@dplyr(x, bind_rows(y)), DataFrame(x=[1, missing], y=[missing, 2]))
    @test (@dplyr DataFrame() bind_rows(x)) == x
    @test (@dplyr x bind_rows(DataFrame[]...)) == x
    empty = @dplyr DataFrame(x=Float64[]) bind_rows(y)
    @test isequal(empty, DataFrame(x=[missing], y=[2]))
    @test eltype(empty.x) === Union{Missing,Float64}

    # 71: preserve grouping and drop policy while recomputing group sizes.
    x = DataFrame(e=ones(Int, 4), f=[1, 1, 2, 2], g=[1, 1, 2, 2], x=[1, 2, 1, 4])
    grouped = @dplyr x group_by(e, f, g; drop=false)
    bound = @dplyr grouped bind_rows(grouped)
    @test groupcols(bound) == [:e, :f, :g]
    @test metadata(parent(bound), "dplyr.drop") === false
    @test [nrow(g) for g in bound] == [4, 4]

    # 201, 218, 226, 234, 242: promotion and non-scalar/native Julia column types.
    x = DataFrame(a=[1], b=[1], z=[1 + im], date=Union{Missing,DateTime}[missing],
                  nested=[DataFrame(a=[1], b=[1])], elapsed=[Hour(1)])
    y = DataFrame(a=[1.5], b=[2], z=[2 + im], date=[DateTime(2015, 5, 5)],
                  nested=[DataFrame(a=[2], b=[2])], elapsed=[Minute(1)])
    bound = @dplyr x bind_rows(y)
    @test bound.a == [1.0, 1.5] && eltype(bound.a) === Float64
    @test bound.b == [1, 2] && eltype(bound.b) === Int
    @test bound.z == [1 + im, 2 + im]
    @test isequal(bound.date, [missing, DateTime(2015, 5, 5)])
    @test bound.nested == [DataFrame(a=[1], b=[1]), DataFrame(a=[2], b=[2])]
    @test bound.elapsed == [Minute(60), Minute(1)] && eltype(bound.elapsed) === Minute

    # 251: the identifier must have a valid column name.
    @test_throws TypeError @dplyr x bind_rows(y, id=5)
end

@testset "test-bind-cols.R" begin
    # 20, 30, 39, 54: table splats, the empty input, and unique names.
    x = DataFrame(x=[1, 2], y=["a", "b"])
    parts = [DataFrame(x=[3, 4]), DataFrame(z=[5, 6])]
    @test (@dplyr x bind_cols(parts...)) == DataFrame(x=1:2, y=["a", "b"], x_1=3:4, z=5:6)
    @test (@dplyr DataFrame() bind_cols()) == DataFrame()

    # 95: the first table supplies grouping; grouping on later inputs is ignored.
    x = DataFrame(a=1:10, b=repeat(1:2; inner=5))
    y = DataFrame(c=11:20, d=repeat(1:2; inner=5))
    grouped = @dplyr y group_by(d)
    out = @dplyr grouped bind_cols(x)
    @test groupcols(out) == [:d]
    @test [nrow(g) for g in out] == [5, 5]
    @test parent(out) == DataFrame(c=y.c, d=y.d, a=x.a, b=x.b)
    @test (@dplyr x bind_cols(grouped)) isa DataFrame

    # 140: incompatible lengths fail whichever input is first.
    short = DataFrame(c=1:2)
    @test_throws ArgumentError @dplyr x bind_cols(short)
    @test_throws ArgumentError @dplyr short bind_cols(x)
end

@testset "test-join-by.R" begin
    # 4, 51, 57: renamed keys, shorthand equality, and string column names.
    x = DataFrame(a=[1, 1, 2], b=[1, 2, 1])
    y = DataFrame(d=[1, 2, 1], c=[1, 1, 2], val=[10, 20, 30])
    expected = DataFrame(a=x.a, b=x.b, val=[10, 20, 30])
    @test (@dplyr x inner_join(y, join_by(a == c, b == d))) == expected
    @test (@dplyr x inner_join(y, by=join_by("a" == "c", "b" == "d"))) == expected
    same_keys = DataFrame(b=[2, 1], a=[1, 2], val=[20, 30])
    @test (@dplyr x inner_join(same_keys, join_by(a, b))) == expected[2:3, :]

    # 198, 374, 382: empty explicit keys, natural keys with spaces, no common keys.
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr x inner_join(y, join_by())))
    x = DataFrame("_x" => [1, 1], "foo bar" => [1, 2])
    y = DataFrame("foo bar" => [2], "_x" => [1], "value" => [3])
    @test (@dplyr x inner_join(y)) == DataFrame("_x" => [1], "foo bar" => [2], "value" => [3])
    @test_throws ArgumentError @dplyr x inner_join(DataFrame(other=[1]))
end

@testset "test-join-cols.R" begin
    # 1, 19, 29: keys in different positions; only non-key collisions get repaired.
    x = DataFrame(x=[1, 2, 2], y=[1, 2, 1], z=[10, 20, 30], z_1=[40, 50, 60])
    y = DataFrame(z=[70, 80], b=[1, 2], a=[2, 2])
    @test (@dplyr x inner_join(y, by=join_by(x == a, y == b))) ==
          DataFrame(x=[2, 2], y=[2, 1], z=[20, 30], z_1=[50, 60], z_2=[80, 70])

    # 172: errors for keys missing from either table or listed more than once.
    @test_throws ArgumentError @dplyr x inner_join(y, by=join_by(absent == a))
    @test_throws ArgumentError @dplyr x inner_join(y, by=join_by(x == absent))
    @test_throws ArgumentError @dplyr x inner_join(x, by=join_by(x, x))
end

@testset "test-join-rows.R" begin
    # 1: all pairs of duplicate equality keys survive, independent of tie order.
    x = DataFrame(k=[1, 1], l=1:2)
    y = DataFrame(k=[1, 1], r=1:2)
    @test sort(@dplyr(x, inner_join(y, k)), [:l, :r]) ==
          DataFrame(k=ones(Int, 4), l=[1, 1, 2, 2], r=[1, 2, 1, 2])

    # 44, 54, 64, 74: source row indices make matching and missing padding observable.
    x = DataFrame(k=[2, 1], l=1:2)
    y = DataFrame(k=[3, 4, 1], r=1:3)
    @test (@dplyr x inner_join(y, k)) == DataFrame(k=[1], l=[2], r=[3])
    @test isequal(@dplyr(x, left_join(y, k)), DataFrame(k=[2, 1], l=[1, 2], r=[missing, 3]))
    @test isequal(@dplyr(x, right_join(y, k)), DataFrame(k=[3, 4, 1], l=[missing, missing, 2], r=1:3))
    @test isequal(@dplyr(x, full_join(y[1:2:3, :], k)),
                  DataFrame(k=[2, 1, 3], l=[1, 2, missing], r=[missing, 3, 1]))
end

@testset "test-join.R" begin
    # 3, 32: mutating joins retain column order; filtering joins retain LHS rows and order.
    x = DataFrame(a=1:3)
    y = DataFrame(b=fill(1, 4), c=fill(2, 4), a=4:-1:1)
    @test (@dplyr x inner_join(y, a)) == DataFrame(a=1:3, b=fill(1, 3), c=fill(2, 3))
    @test (@dplyr x right_join(y, a)) == DataFrame(a=4:-1:1, b=y.b, c=y.c)
    x = DataFrame(a=4:-1:1, b=fill(1, 4))
    y = DataFrame(b=[1, 1], c=[2, 2], a=[2, 3])
    @test (@dplyr x semi_join(y, a)) == x[2:3, :]
    @test (@dplyr x anti_join(y, a)) == x[[1, 4], :]

    # 161, 169: missing keys match by default, or never match when requested.
    x = DataFrame(a=["1", missing])
    y = DataFrame(a=["2", missing], b=1:2)
    @test isequal(@dplyr(x, inner_join(y, a)), y[2:2, :])
    @test isequal(@dplyr(x, semi_join(y, a)), x[2:2, :])
    y.a[1] = "1"
    @test isequal(@dplyr(x, left_join(y, a, na_matches=:never)), DataFrame(a=x.a, b=[1, missing]))
    @test (@dplyr x inner_join(y, a, na_matches=:never)) == y[1:1, :]
    @test (@dplyr x semi_join(y, a, na_matches=:never)) == x[1:1, :]
    @test isequal(@dplyr(x, anti_join(y, a, na_matches=:never)), x[2:2, :])
    @test isequal(@dplyr(x, full_join(y, a, na_matches=:never)),
                  DataFrame(a=["1", missing, missing], b=[1, missing, 2]))

    # 364, 376, 494: invalid match mode, key syntax, and unexpected options.
    @test_throws ArgumentError @dplyr x left_join(y, a, na_matches=:foo)
    @test_throws ArgumentError @dplyr x semi_join(y, a, na_matches=:foo)
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr x left_join(y, by=1)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr x anti_join(y, on=a)))

    # 415, 421: natural joins infer all common columns, not just the first one.
    x = DataFrame(x=[1, 1, 2], y=[2, 3, 3])
    y = DataFrame(x=[1, 3], y=[2, 3], z=[20, 30])
    @test isequal(@dplyr(x, left_join(y)), DataFrame(x=x.x, y=x.y, z=[20, missing, missing]))
    @test (@dplyr x semi_join(y)) == x[1:1, :]

    # 427, 451: an all-missing key preserves its schema even when no rows match.
    x = DataFrame(a=[missing])
    @test isequal(@dplyr(x, inner_join(x, join_by(a))), x)
    @test isequal(@dplyr(x, semi_join(x, join_by(a))), x)
    for out in ((@dplyr x inner_join(x, a, na_matches=:never)),
                (@dplyr x semi_join(x, a, na_matches=:never)))
        @test isempty(out) && eltype(out.a) === Missing
    end

    # 641, 660: reconstruct LHS groups from actual output rows, ignoring RHS groups.
    x = @dplyr DataFrame(f=[1, 1, 2, 2], x=[1, 2, 1, 4]) group_by(f)
    y = @dplyr DataFrame(f=[2, 2, 3, 3], y=[1, 2, 3, 4]) group_by(y)
    for (out, sizes) in ((@dplyr(x, left_join(y, f)), [2, 4]),
                         (@dplyr(x, right_join(y, f)), [4, 2]),
                         (@dplyr(x, full_join(y, f)), [2, 4, 2]),
                         (@dplyr(x, inner_join(y, f)), [4]),
                         (@dplyr(x, semi_join(y, f)), [2]),
                         (@dplyr(x, anti_join(y, f)), [2]))
        @test groupcols(out) == [:f] && [nrow(g) for g in out] == sizes
    end
end

@testset "test-sets.R" begin
    # 1, 12: same-schema row sets via binding/filtering joins plus distinct.
    x = DataFrame(x=[1, 1, 2, 3, 4], y=ones(Int, 5))
    y = DataFrame(y=ones(Int, 4), x=[4, 2, 2, 5])
    @test (@dplyr x bind_rows(y)) == DataFrame(x=[1, 1, 2, 3, 4, 4, 2, 2, 5], y=ones(Int, 9))
    @test (@dplyr x |> bind_rows(y) |> distinct()) == DataFrame(x=1:5, y=ones(Int, 5))
    @test (@dplyr x |> semi_join(y) |> distinct()) == x[[3, 5], :]
    left_only = @dplyr x |> anti_join(y) |> distinct()
    right_only = @dplyr y anti_join(x)
    @test left_only == x[[1, 4], :]
    @test (@dplyr left_only |> bind_rows(right_only) |> distinct()) ==
          DataFrame(x=[1, 3, 5], y=ones(Int, 3))

    # 23, 34: mixed numeric keys; the same-schema union keeps LHS groups.
    x = @dplyr DataFrame(x=1:4, g=[1, 1, 2, 2]) group_by(g)
    y = DataFrame(x=3.0:6.0, g=[2, 2, 3, 3])
    out = @dplyr x |> bind_rows(y) |> distinct()
    @test groupcols(out) == [:g]
    @test parent(out) == DataFrame(x=1.0:6.0, g=[1, 1, 2, 2, 3, 3])
    @test eltype(parent(out).x) === Float64
end

@testset "test-group-nest.R" begin
    # 1, 30: nest by two retained keys, with and without pre-existing groups.
    x = DataFrame(species=["droid", "human", "human", "human"],
                  homeworld=["Naboo", "Naboo", "Tatooine", "Naboo"],
                  name=["R2-D2", "Padmé Amidala", "Luke Skywalker", "Palpatine"])
    expected = x[1:3, [:species, :homeworld]]
    expected.data = [x[rows, [:name]] for rows in ([1], [2, 4], [3])]
    @test (@dplyr x nest(data=-[species, homeworld])) == expected
    out = @dplyr x |> group_by(species, homeworld) |> nest(data=name)
    @test parent(out) == expected
    @test eltype(parent(out).data) <: AbstractDataFrame
end

@testset "test-nest-by.R" begin
    # 1, 10, 16, 28: nest inherits groups, supports a custom column name, and excludes the key.
    x = DataFrame(g=1:2, x=1:2, y=1:2)
    out = @dplyr x |> group_by(g) |> nest(key=[x, y])
    @test groupcols(out) == [:g]
    @test parent(out) == DataFrame(g=1:2, key=[x[i:i, [:x, :y]] for i in 1:2])
end

@testset "test-rows.R" begin
    # 107, 143: bind_rows appends unconditionally and fills absent columns.
    x = DataFrame(a=[1], b=[2], c=[3])
    y = DataFrame(a=[1, 2, 1], b=[3, 4, 5])
    @test isequal(@dplyr(x, bind_rows(y)), DataFrame(a=[1, 1, 2, 1], b=2:5, c=[3, missing, missing, missing]))

    # 416, 440, 450, 460, 470: key-based deletion with anti_join ignores unmatched RHS keys.
    x = DataFrame(a=[1, 2, 1, 3], b=[missing, 3, 4, missing], c=["a", "b", "c", "d"])
    y = DataFrame(a=[1.0, 1.0, 3.0, 4.0], b=11:14)
    out = @dplyr x anti_join(y, a)
    @test isequal(out, x[2:2, :])
    @test eltype(out.a) === Int
end
