@testset "grouped table pipelines" begin
    df = DataFrame(g=["b", "a", "b"], k=[2, 1, 1], x=[4, 3, 8])
    g = @dplyr df group_by(g)
    @test groupcols(g) == [:g]
    @test groupcols(@dplyr g group_by(k; add=true)) == [:g, :k]
    @test groupcols(@dplyr g group_by(k)) == [:k]
    @test (@dplyr g ungroup()) === df
    @test (@dplyr g summarise(total = sum(x))).total == [3, 12]
    @test (@dplyr g[[1]] summarise(total = sum(x))) == DataFrame(g=["a"], total=[3.])

    # Reductions follow group membership; pointwise arithmetic keeps the original row order.
    values = DataFrame(k=[2, 1, 2, 1], x=Union{Missing,Int}[2, 9, 6, missing])
    scored = @dplyr values |> group_by(k) |>
        mutate(z=(x - minimum(x)) * (k + 1), span=maximum(x) - minimum(x)) |> ungroup()
    @test isequal(scored.z, [0, missing, 12, missing])
    @test isequal(scored.span, [4, missing, 4, missing])
    @test propertynames(values) == [:k, :x]
    @test (@dplyr g[[1]] |> mutate(z=x - minimum(x)) |> ungroup()).z == [0]
    @test (@dplyr df |> group_by(g) |> mutate(z=sum(sum(x)) - x) |> ungroup()).z == [8, 0, 4]

    mixed = DataFrame(g=[1, 2], x=Union{Int,Float64}[2^53 + 1, 2.5])
    widened = @dplyr mixed |> group_by(g) |> mutate(y=replace_missing(x, 0)) |> ungroup()
    @test widened.y isa Vector{Float64} && widened.y[1] == Float64(2^53)
    conflicting = DataFrame(g=[1, 2], x=[1, -1], y=[-2, 1])
    err = try
        @dplyr conflicting |> group_by(g) |> mutate(v=sqrt(x) + log(y)) |> ungroup()
    catch ex
        ex
    end
    @test err isa DomainError && err.val == -2

    calls = Ref(0)
    source() = (calls[] += 1; df)
    result = @dplyr source() begin
        group_by(g)
        rename(site = g)
        select(x)
        filter(x > 3)
        count(name = "rows")
        ungroup()
    end
    @test result == DataFrame(site=["b"], rows=[2])
    @test calls[] == 1
    @test propertynames(df) == [:g, :k, :x]
    @test (@dplyr df begin
        group_by(g)
        group_by(k)
        summarise(total = sum(x))
    end) == DataFrame(k=[1, 2], total=[11., 4.])
    weighted = @dplyr g count(k; wt=x, sort=true, name="total")
    @test groupcols(weighted) == [:g]
    @test parent(weighted) == DataFrame(g=["b", "b", "a"], k=[1, 2, 1], total=[8, 4, 3])
    @test (@dplyr df count()).n == [3]
    largest(x) = x .== maximum(x)
    flags = @dplyr g count(peak = largest(x))
    @test parent(flags) == DataFrame(g=["a", "b", "b"], peak=[false, false, true], n=[1, 1, 1])
    @test (@dplyr df count(site = g)) == DataFrame(site=["a", "b"], n=[1, 2])

    factors = DataFrame(f=categorical(["b"]; levels=["a", "b"]))
    grouped = @dplyr factors group_by(f; drop=false)
    @test parent(@dplyr grouped count()).n == [0, 1]
    @test parent(@dplyr grouped count(drop=true)).n == [1]
    @test (@dplyr factors count(f)).n == [1]  # Do not set policy on the input table.
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df count(sort=true, sort=false)))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df group_by(g, add=true, add=false)))
    @test parent(@dplyr df group_by(g, flag=true)).flag == fill(true, nrow(df))
end
