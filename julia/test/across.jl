@testset "across mutate" begin
    df = DataFrame(k=[2, 1, 2], x=[-4, -2, 3], y=[2., 4., 5.], label=["a", "b", "c"])
    record = Float64[]
    twice(v) = (append!(record, v); 2 .* v)
    out = @dplyr df mutate(z = abs.(x), across(c(y, z), twice, names="{.col}_{fn}"),
                          w = abs.(z_twice))
    @test names(out) == ["k", "x", "y", "label", "z", "y_twice", "z_twice", "w"]
    @test record == [2, 4, 5, 4, 2, 3]
    @test out.w == [8, 4, 6]
    @test df.x == [-4, -2, 3]
    @test !hasproperty(df, :z)

    src = DataFrame(k=[2, 1, 2], x=[1, 2, 3], ax=[10, 20, 30])
    out = @dplyr src mutate(ax = -(ax), across(c(x, ax), v -> 2 .* v, names="a{col}"),
                           after = abs.(aax))
    @test out.ax == [2, 4, 6]
    @test out.aax == [-20, -40, -60]
    @test out.after == [20, 40, 60]

    grouped_snapshot = @dplyr src begin
        group_by(k)
        mutate(across(c(x, ax), sum, names="a{col}"))
        ungroup()
    end
    @test grouped_snapshot.ax == [4, 2, 4]
    @test grouped_snapshot.aax == [40, 20, 40]

    grouped = @dplyr df begin
        group_by(k)
        mutate(across(where(is_numeric), v -> v .- first(v)))
        ungroup()
    end
    @test grouped.k == df.k
    @test grouped.x == [0, 0, 7]
    @test grouped.y == [0., 0., 3.]
    @test grouped.label == df.label

    frozen = @dplyr df begin
        group_by(k)
        mutate(k = zero.(k), across(x, sum, names="total"))
        ungroup()
    end
    @test frozen.k == [0, 0, 0]
    @test frozen.total == [-1, -2, -1]
    @test ncol(frozen) == ncol(df) + 1

    @test (@dplyr df mutate(across(c(), identity))) == df
    semicolon = @dplyr df mutate(across(x, reverse, names="nx"); w = abs.(nx))
    @test semicolon.w == [3, 2, 4]
    @test_throws ArgumentError @dplyr df mutate(across(c(x, absent), identity))
    @test_throws ArgumentError @dplyr df begin
        group_by(k)
        mutate(across(c(x, k), identity))
    end
    @test_throws ArgumentError @dplyr df mutate(across(everything(), identity, names="duplicate"))
end

@testset "across summarise" begin
    df = DataFrame(k=["b", "a", "b"], x=[NaN, 1., missing], y=[2, 4, 5], text=["B", "A", "C"])
    pick(v) = first(v)
    out = @dplyr df begin
        group_by(k)
        summarise(rows = n(), across(where(is_numeric), sum; na_rm=true, names="{col}_total"),
                  across(text, pick), lo = minimum(y))
    end
    @test out isa DataFrame
    @test out == DataFrame(k=["a", "b"], rows=UInt32[1, 2], x_total=[1., 0.],
                           y_total=[4., 7.], text=["A", "B"], lo=[4., 2.])
    @test eltype(out.rows) === UInt32
    @test_throws ArgumentError @dplyr df summarise(across(y, identity))
    @test_throws ArgumentError @dplyr df summarise(across(y, v -> DataFrame(y=v)))
    collected = @dplyr df summarise(across(y, Ref))
    @test only(collected.y) == df.y

    totals(d) = @dplyr d |> group_by(a, b) |> summarise(across(x, sum), rows=n())
    fixed = DataFrame(a=fill("é\0", 3), b=["b", "a", "b"], x=[2, 3, 5], _group=zeros(3))
    result = totals(fixed)
    @test result == DataFrame(a=fill("é\0", 2), b=["a", "b"], x=[3., 7.], rows=UInt32[1, 2])
    @test eltype(result.rows) === UInt32 && eltype(result.x) === Float64
    # Variable field lengths must not merge tuples with identical concatenations.
    varying = DataFrame(a=["ab", "a"], b=["c", "bc"], x=[2, 5])
    @test totals(varying) == DataFrame(a=["a", "ab"], b=["bc", "c"], x=[5., 2.], rows=UInt32[1, 1])

    all_cols = @dplyr df begin
        group_by(k)
        summarise(across(everything(), n()))
    end
    @test names(all_cols) == names(df)
    @test all_cols.x == all_cols.y == all_cols.text == [1, 2]
    no_cols = @dplyr df begin
        group_by(k)
        summarise(across(c(), sum))
    end
    @test no_cols == DataFrame(k=["a", "b"])
    @test_throws ArgumentError @dplyr df begin
        group_by(k)
        summarise(across(k, n))
    end
    @test_throws ArgumentError @dplyr df summarise(x = sum(y), across(x, sum))

    stats(d) = @dplyr d summarise(across(x, sum, names="s"), across(x, mean, names="m"),
                                  across(x, minimum, names="lo"), across(x, maximum, names="hi"))
    @test isequal(Tuple(only(stats(DataFrame(x=[NaN, missing])))), (NaN, missing, missing, missing))
    @test isequal(Tuple(only(stats(DataFrame(x=[missing, NaN])))), (missing, missing, missing, missing))
    @test isequal(Tuple(only(stats(DataFrame(x=[NaN])))), (NaN, NaN, NaN, NaN))

    omit(d) = @dplyr d summarise(across(x, sum(na_rm=true), names="s"),
                                 across(x, mean, na_rm=true, names="m"),
                                 across(x, minimum, na_rm=true, names="lo"),
                                 across(x, maximum, na_rm=true, names="hi"), rows = n())
    for x in (Float64[], [NaN], [missing])
        @test isequal(Tuple(only(omit(DataFrame(; x)))), (0., NaN, Inf, -Inf, length(x)))
    end
    empty_groups = @dplyr df[1:0, :] begin
        group_by(k)
        summarise(across(y, mean), across(text, first), rows = n())
    end
    @test names(empty_groups) == ["k", "y", "text", "rows"]
    @test size(empty_groups) == (0, 4)
    @test eltype(empty_groups.y) === Float64
    @test eltype(empty_groups.rows) === UInt32
end
