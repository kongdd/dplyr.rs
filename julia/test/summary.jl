using Test, DataFrames, dplyr

@testset "Single-table summaries" begin
    plan = dplyr.plan(:(summarise(rows = n(), total = sum(x), average = mean(x),
        low = minimum(x), high = maximum(x), clean = sum(x, na_rm = true),
        avg = mean(x, na_rm = true), lo = minimum(x, na_rm = true), hi = maximum(x, na_rm = true))))
    for x in (Int64[], Float64[], Int64[2^52, 2^52], Int64[2^53 + 1, -2^53],
              Int64[typemin(Int64), typemax(Int64), -1], [2.5, 3.0, -5.5],
              Float64[1e16, 1, -1e16, zeros(125)...], Int64[2^53, 1, -2^53, zeros(Int64, 125)...],
              [-0.0], [-0.0, 0.0], [NaN], [NaN, 1.0], [Inf, -Inf],
              [i % 17 == 0 ? NaN : i / 8 for i in -1024:1024],
              [NaN, missing, 2.0], [missing, NaN, 2.0], Union{Missing,Int64}[1, 2],
              Union{Missing,Int64}[missing, missing])
        df = DataFrame(; x)
        got = @dplyr df summarise(rows = n(), total = sum(x), average = mean(x),
            low = minimum(x), high = maximum(x), clean = sum(x, na_rm = true),
            avg = mean(x, na_rm = true), lo = minimum(x, na_rm = true), hi = maximum(x, na_rm = true))
        ref = dplyr.run_native(df, plan...)
        @test isequal(got, ref)
        @test map(eltype, eachcol(got)) == map(eltype, eachcol(ref))
    end

    df = DataFrame(key=[2, 1, 2], volume=[2, 3, 4], rate=[1.5, NaN, 0.5])
    got = @dplyr summarize(df; peak = maximum(rate, na_rm = true), total = sum(volume),
                           count = n(), lo = minimum(volume), rows = n())
    @test propertynames(got) == [:peak, :total, :count, :lo, :rows]
    @test Tuple(only(got)) === (1.5, 9.0, UInt32(3), 2.0, UInt32(3))
    @test (@dplyr view(df, [3, 1], :) |> summarize(total = sum(volume))).total == [6.0]
    @test (@dplyr groupby(df, :key) summarize(total = sum(volume))).total == [3.0, 6.0]
    @test (@dplyr df summarize(total = sum(volume), by = key)).total == [6.0, 3.0]
    counts = @dplyr df |> group_by(key) |> summarise(rows = n()) |> filter(rows > 1)
    @test counts == DataFrame(key=[2], rows=UInt32[2])

    # The same plan runs after a schema change, on strided views, and after mutation.
    sub = view(df, 1:2:3, :)
    ref = dplyr.run_native(sub, dplyr.plan(:(summarise(total = sum(volume))))...)
    @test isequal((@dplyr sub |> summarise(total = sum(volume))), ref)
    @test isequal((@dplyr sub |> select(volume) |> summarise(total = sum(volume))), ref)
    @test isequal((@dplyr sub |> mutate(v = identity(volume)) |> summarise(total = sum(v))), ref)
    @test_throws ArgumentError (@dplyr DataFrame(x=Int32[1]) summarize(total = sum(x)))
    @test_throws ArgumentError (@dplyr df summarize(total = sum(absent)))
end

@testset "Integer reduction exactness guard" begin
    # 4 | 3 exceeds 5 even though both inputs are valid.
    @test dplyr.integer_reduction(Int64[4, -3], UInt32(15), Int64(5)) === 1.0
    for n in (1, 31, 256, 1001)
        bound = (Int64(1) << 53) ÷ n
        x = fill(-bound, n)
        total(v) = dplyr.integer_reduction(v, UInt32(15), bound)
        @test total(x) === Float64(-bound * n)
        @test total(view(x, n:-1:1)) === total(x)
        for outside in (bound + 1, -bound - 1, typemin(Int64), typemax(Int64))
            x[end] = outside
            @test isnothing(total(x))
        end
    end
end

@testset "Scalar summaries over fresh and external groups" begin
    df = DataFrame(k=[2, 1, 2, 1], x=[10, 20, 30, 40])
    calls = Int[]
    f(x) = (push!(calls, first(x)); sum(x))
    got = @dplyr df |> group_by(k) |> summarise(s=f(x), rows=n())
    @test got == DataFrame(k=[1, 2], s=[60, 40], rows=UInt32[2, 2])
    @test calls == [20, 10]
    subset = groupby(df, :k; sort=true)[[2]]
    @test (@dplyr subset summarise(s=f(x))) == DataFrame(k=[2], s=[40])
    @test (@dplyr subset |> group_by(k) |> summarise(s=f(x))) == DataFrame(k=[2], s=[40])
    # Resolving the callable can mutate the keys before the second grouping.
    resolve() = (df.k .= 1; f)
    @test (@dplyr df |> group_by(k) |> summarise(s=resolve()(x))) == DataFrame(k=[1], s=[100])
    @test calls == [20, 10, 10, 10, 10]
end

@testset "Grouped summary prefix" begin
    df = DataFrame(species=["droid", missing, "droid", missing, "human"],
                   fleet=[2, 1, 2, 1, 1], mass=[missing, 3, 4, 2, 100])
    got = @dplyr df |> group_by(species, fleet) |>
        summarize(rows = n(), total = sum(mass, na_rm = true), raw = sum(mass)) |>
        filter(rows > 1) |> arrange(desc(total))
    @test isequal(got, DataFrame(species=[missing, "droid"], fleet=[1, 2], rows=UInt32[2, 2],
                                total=[5.0, 4.0], raw=[5.0, missing]))

    expanded = macroexpand(@__MODULE__, :(@dplyr df |> group_by(fleet) |> summarise(rows = n()) |> arrange(rows)))
    has_ref(x, ref) = x === ref
    has_ref(x::Expr, ref) = any(a -> has_ref(a, ref), x.args)
    @test has_ref(expanded, GlobalRef(dplyr, :_run))
    @test !has_ref(expanded, GlobalRef(dplyr, :group_table))

    # A Julia callback can appear on either side of the native summary.
    function with_callbacks(df, shift, visit)
        @dplyr df |> mutate(x = shift.(fleet)) |> group_by(species) |>
            summarise(total = sum(x)) |> mutate(score = visit.(total)) |> arrange(score)
    end
    calls = Float64[]
    offset = 2
    out = with_callbacks(df, x -> x + offset, x -> (push!(calls, x); -x))
    @test calls == [8, 3, 6]
    @test isequal(out.species, ["droid", missing, "human"])
    @test_throws ErrorException with_callbacks(df, identity, x -> error("callback failed"))

    grouped = groupby(df, :species; skipmissing=true)
    @test (@dplyr grouped |> group_by(fleet) |> summarise(rows = n()) |> arrange(fleet)) ==
        DataFrame(fleet=[1, 2], rows=UInt32[1, 2])
    @test (@dplyr grouped |> group_by(fleet; add=true) |> summarise(rows = n()) |> arrange(fleet)) ==
        DataFrame(species=["human", "droid"], fleet=[1, 2], rows=UInt32[1, 2])
    @test (@dplyr df |> group_by(fleet) |> summarise(species_n = n_distinct(species)) |> arrange(fleet)) ==
        DataFrame(fleet=[1, 2], species_n=[2, 1])
end
