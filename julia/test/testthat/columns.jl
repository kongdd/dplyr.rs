@testset "test-across.R" begin
    # L3, L10, L20: one column, excluded grouping keys, and output names.
    one = DataFrame(x=[1])
    @test (@dplyr one mutate(across(everything(), identity))) == one

    df = DataFrame(g=[1], y=[2], z=[3], s=[""])
    gdf = @dplyr df group_by(g)
    @test (@dplyr gdf summarise(across(everything(), only))) == df
    @test (@dplyr gdf summarise(across(everything(), only; names="id_{.col}"))) ==
        DataFrame(g=[1], id_y=[2], id_z=[3], id_s=[""])
    @test (@dplyr gdf summarise(across(where(is_numeric), sum; names="{.fn}_{.col}"))) ==
        DataFrame(g=[1], sum_y=[2.0], sum_z=[3.0])

    # L171: named results follow selector order, even across different column types.
    mixed = DataFrame(x=[1, 2], y=["a", "b"])
    @test (@dplyr mixed summarise(across(c(y, x), eltype; names="{col}_type"))) ==
        DataFrame(y_type=[String], x_type=[Int])

    # L185, L205: select against the current schema without reordering existing columns.
    df = DataFrame(a=[1], b=[2])
    out = @dplyr df mutate(a="x", x=3, across(where(is_numeric), identity; names="copy_{col}"))
    @test out == DataFrame(a=["x"], b=[2], x=[3], copy_b=[2], copy_x=[3])
    @test (@dplyr df mutate(across(c(b, a), v -> v .+ 1))) == DataFrame(a=[2], b=[3])

    # L213, L234: failures while resolving a function or applying it to a later column.
    fail() = error("oh no!")
    @test_throws ErrorException("oh no!") @dplyr gdf summarise(across(everything(), fail()))
    @test_throws ArgumentError("unknown column: absent") @dplyr one summarise(across(absent, sum))
    check(v) = only(v) < 2 ? 42 : error("too small")
    @test_throws ErrorException("too small") @dplyr df summarise(across(everything(), check))
    @test_throws ErrorException("too small") @dplyr df mutate(across(everything(), check))

    # L383, L484: empty selection is a no-op; a zero-column input stays empty.
    @test (@dplyr one mutate(across(starts_with("absent"), v -> error("no selected columns")))) == one
    @test size(@dplyr DataFrame() mutate(across(everything(), identity))) == (0, 0)

    # L431, L929: selectors injected from the lexical scope, not read from the table.
    df = DataFrame(x=[1, 2], y=[2.4, 3.4])
    y = [:x]
    summarize_columns(data, cols, f) = @dplyr data summarise(across(!!cols, f))
    @test summarize_columns(df, y, sum) == DataFrame(x=[3.0])
    @test (@dplyr df mutate(across(!!y, reverse))) == DataFrame(x=[2, 1], y=[2.4, 3.4])

    # L1187: where() sees the entire column, even when no group varies within itself.
    df = DataFrame(x=[1, 1, 2], g=[1, 1, 2])
    varies(v) = length(unique(v)) > 1
    add10(v) = v .+ 10
    @test (@dplyr df mutate(across(where(varies), add10))) ==
        DataFrame(x=[11, 11, 12], g=[11, 11, 12])
    out = @dplyr df |> group_by(g) |> mutate(across(where(varies), add10))
    @test groupcols(out) == [:g]
    @test parent(out) == DataFrame(x=[11, 11, 12], g=[1, 1, 2])

    # L1283: recycle scalars but reject results whose length does not match the rows.
    df = DataFrame(x=[true, false, true], y=[1, 2, 3])
    logical(v) = eltype(v) === Bool ? v : true
    @test (@dplyr df mutate(across(c(x, y), logical))) ==
        DataFrame(x=[true, false, true], y=trues(3))
    @test_throws ArgumentError @dplyr df mutate(across(c(x, y), v -> v[1:2]))

    # L1848, L1864, L1881: a function is required; pass options or use a closure.
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr one mutate(across(x; names="z"))))
    @test (@dplyr DataFrame(x=[1, missing]) summarise(across(everything(), mean(na_rm=true)))) ==
        DataFrame(x=[1.0])
    @test (@dplyr one mutate(across(x, v -> v .+ 1))) == DataFrame(x=[2])

    # L1962, L1987, L1996: resolve the callable and its arguments in Julia scope.
    df = DataFrame(mean=1:5)
    @test (@dplyr df summarise(across(everything(), mean))) == DataFrame(mean=[3.0])
    df = DataFrame(foo=[1], bar=["a"])
    @test (@dplyr df mutate(across(Between(1, 2), foo -> foo))) == df
    foo = "OK"
    @test (@dplyr df mutate(across(2, v -> v .* " " .* foo))) == DataFrame(foo=[1], bar=["a OK"])
end

@testset "test-select.R" begin
    # L1, L9, L27: projected grouping keys are renamed or kept when omitted.
    df = DataFrame(g=1:3, x=3:-1:1)
    gdf = @dplyr df group_by(g)
    out = @dplyr gdf select(h=g)
    @test groupcols(out) == [:h]
    @test parent(out) == DataFrame(h=1:3)
    @test parent(@dplyr gdf select(x)) == df
    @test_throws ArgumentError @dplyr gdf select(g=x)
    odd = DataFrame("a b" => [1], "x" => [2])
    out = @dplyr odd |> group_by(var"a b") |> select()
    @test groupcols(out) == [Symbol("a b")]
    @test parent(out) == odd[:, ["a b"]]

    # L34, L141: unnamed columns do not prevent selecting other columns.
    @test (@dplyr DataFrame("x" => [1], "" => [2]) select(x)) == DataFrame(x=[1])
    @test (@dplyr DataFrame("" => [1], "y" => [2]) select(y)) == DataFrame(y=[2])

    # L46, L56, L62: DataFrames can represent 0 × 0, but not N × 0 for N > 0.
    @test size(@dplyr df[1:0, :] select(c())) == (0, 0)
    @test size(@dplyr df[1:0, :] select(-matches("."))) == (0, 0)
    @test_throws ArgumentError @dplyr df select(starts_with("absent"))
    @test (@dplyr df select(-starts_with("absent"))) == df

    # L79, L92: projection composes with grouping and supports byte-valued columns.
    df = DataFrame(id=[1, 1, 2], year=[2013, 2013, 2012], value=[1., 3., 6.], bytes=UInt8[1, 2, 3])
    out = @dplyr df |> group_by(id, year) |> select(id, year, value) |> summarise(value=mean(value))
    @test out == DataFrame(id=[1, 2], year=[2013, 2012], value=[2., 6.])
    @test (@dplyr df select(bytes)) == DataFrame(bytes=UInt8[1, 2, 3])
    @test (@dplyr df select(-bytes)) == df[:, [:id, :year, :value]]

    # L99, L123: alias names are not options; mixed selectors deduplicate in order.
    @test (@dplyr df select(var=id, exclude=year, include=bytes)) ==
        DataFrame(var=df.id, exclude=df.year, include=df.bytes)
    extra = ["id", "bytes", "value"]
    @test (@dplyr df select("id", "year", !!extra)) == df[:, [:id, :year, :bytes, :value]]

    # L159, L165: preserve table metadata; reject a non-selector expression.
    metadata!(df, "source", "example"; style=:note)
    @test metadata(@dplyr(df, select(id)), "source") == "example"
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df select(1 + "")))

    # L192, L205: invalid positions are rejected before projection.
    @test_throws BoundsError @dplyr df select(0)
    @test_throws BoundsError @dplyr df select(5)
end

@testset "test-rename.R" begin
    # L6, L20, L27, L34: names are literal, and renaming a key preserves grouping.
    df = DataFrame(a=[1], b=[2])
    gdf = @dplyr df group_by(a)
    for (out, key) in ((@dplyr(gdf, rename(var=a)), :var),
                       (@dplyr(gdf, rename(strict=a)), :strict))
        @test groupcols(out) == [key]
        @test parent(out) == DataFrame(key => [1], :b => [2])
    end
    @test (@dplyr df rename(var"幸"="a", new="b")) == DataFrame("幸" => [1], "new" => [2])

    # L54, L62: select by position or name; a closure binds replacement arguments.
    df = DataFrame(x=[1], y=[2])
    @test (@dplyr df rename_with(uppercase, 1)) == DataFrame(X=[1], y=[2])
    @test (@dplyr df rename_with(s -> replace(s, "y" => "Y"), y)) == DataFrame(x=[1], Y=[2])

    # L70, L78, L87, L96: reject duplicates, non-names, and renaming selectors.
    @test_throws ArgumentError("duplicate output column name in rename") @dplyr df rename_with(_ -> "X")
    @test_throws ArgumentError @dplyr df rename_with(_ -> 1)
    @test_throws ArgumentError @dplyr df rename_with(_ -> ["a", "b", "c"])
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df rename_with(uppercase, z=x)))
end

@testset "test-relocate.R" begin
    # L4, L25, L30: single-column anchors and the default move to the front.
    df = DataFrame(x=[1], y=[2])
    expected = DataFrame(y=[2], x=[1])
    @test (@dplyr df relocate(x; after=y)) == expected
    @test (@dplyr df relocate(y; before=x)) == expected
    @test (@dplyr df relocate(y)) == expected
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df relocate(y; before=x, after=x)))

    # L10: move a noncontiguous block selected by type, preserving values and order.
    df = DataFrame(x=[1], a=["a"], y=[2], b=["b"])
    @test (@dplyr df relocate(where(is_string))) == df[:, [:a, :b, :x, :y]]
    @test (@dplyr df relocate(where(is_string); after=where(is_numeric))) == df[:, [:x, :y, :a, :b]]

    # L19: a noncontiguous anchor does not rearrange the intervening columns.
    df = DataFrame(a=[1], b=[2], c=[3], d=[4], e=[5])
    @test (@dplyr df relocate(b; after=c(a, c, e))) == df[:, [:a, :c, :d, :e, :b]]
    @test (@dplyr df relocate(e; before=c(b, d))) == df[:, [:a, :e, :b, :c, :d]]

    # L38, L50: explicit anchor injection and requested order, including a moved anchor.
    df = DataFrame(a=[1], x=[2], b=[3], z=[4], y=[5])
    anchor = 5
    @test (@dplyr df relocate(3; before=!!anchor)) == df[:, [:a, :x, :z, :b, :y]]
    @test (@dplyr df relocate(3; after=!!anchor)) == df[:, [:a, :x, :z, :y, :b]]
    @test (@dplyr df relocate(x, y, z; before=x)) == df[:, [:a, :x, :y, :z, :b]]
    @test (@dplyr df relocate(x, y, z; after=y)) == df[:, [:a, :b, :x, :y, :z]]
    @test (@dplyr df relocate(x, a, z)) == df[:, [:x, :a, :z, :b, :y]]

    # L104, L118, L128, L153, L164, L175: metadata, empty inputs, and broad or empty anchors.
    metadata!(df, "foo", "bar"; style=:note)
    @test metadata(@dplyr(df, relocate(y; before=x)), "foo") == "bar"
    @test size(@dplyr DataFrame() relocate(starts_with("b"); after=where(is_string))) == (0, 0)
    df = DataFrame(w=[1], x=[2], y=[3], z=[4])
    @test (@dplyr df relocate(c(y, z); before=everything())) == df[:, [:y, :z, :w, :x]]
    @test (@dplyr df relocate(c(y, z); after=everything())) == df
    @test (@dplyr df relocate(y; before=where(is_string))) == df[:, [:y, :w, :x, :z]]
    @test (@dplyr df relocate(y; after=where(is_string))) == df[:, [:w, :x, :z, :y]]
end

@testset "test-select-helpers.R" begin
    # L1: inject groupcols(); appending a key differs from auto-prepending it.
    df = DataFrame(x=1:3, y=1:3, z=4:6)
    gdf = @dplyr df group_by(x)
    keys = groupcols(gdf)
    @test parent(@dplyr gdf select(!!keys)) == df[:, [:x]]
    @test parent(@dplyr gdf select(y, !!keys)) == df[:, [:y, :x]]
end

@testset "test-pull.R" begin
    # L6: Julia pull() takes an explicit name or a positive integer position.
    df = DataFrame(x=1:10, y=string.('a':'j'))
    @test (@dplyr df pull(x)) == 1:10
    @test (@dplyr df pull(1)) == 1:10
end
