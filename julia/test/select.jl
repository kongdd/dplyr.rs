@testset "select and rename" begin
    df = DataFrame(g=["b", "a", "b"], h=[2, 1, 3], x=[30, 10, 20], y=[7, 8, 9])
    original = copy(df)
    @test (@dplyr df select(y, z=x)) == DataFrame(y=df.y, z=df.x)
    @test (@dplyr df select(y; z=x)) == DataFrame(y=df.y, z=df.x)
    @test (@dplyr df select(:y, "x")) == df[:, [:y, :x]]
    @test (@dplyr df select(x:y)) == df[:, [:x, :y]]
    @test (@dplyr df select(Between(3, 4))) == df[:, [:x, :y]]
    @test (@dplyr df select(Cols(starts_with("g"), matches("[xy]")))) == df[:, [:g, :x, :y]]
    @test (@dplyr df select(!c(g, h))) == df[:, [:x, :y]]
    @test (@dplyr df select(contains("y"), ends_with("x"))) == df[:, [:y, :x]]
    cols = [:y, :x]
    @test (@dplyr df select(!!cols)) == df[:, cols]
    @test (@dplyr df select(where(col -> col === df.x))) == df[:, [:x]]
    @test (@dplyr df rename_with(uppercase, r"^[xy]$")) == DataFrame(g=df.g, h=df.h, X=df.x, Y=df.y)
    @test propertynames(@dplyr df rename_with(uppercase)) == [:G, :H, :X, :Y]
    @test (@dplyr df select(y, everything())) == df[:, [:y, :g, :h, :x]]
    @test (@dplyr df select(z=x, everything())) == DataFrame(z=df.x, g=df.g, h=df.h, y=df.y)
    @test (@dplyr df select(everything(), z=x)) == DataFrame(g=df.g, h=df.h, z=df.x, y=df.y)
    @test (@dplyr df select(z=x, w=x)) == DataFrame(z=df.x, w=df.x)
    @test (@dplyr df select(-h, -g)) == df[:, [:x, :y]]
    @test (@dplyr df select(y, x, -y)) == df[:, [:x]]
    @test (@dplyr df select(-everything(), y)) == df[:, [:y]]
    @test_throws ArgumentError (@dplyr df select())
    @test size(@dplyr df[1:0, :] select()) == (0, 0)
    swapped = @dplyr df rename(y=x, x=y)
    @test swapped == DataFrame(g=df.g, h=df.h, y=df.x, x=df.y)
    swapped.y[1] = 0
    swapped.h[1] = 0
    unchanged = @dplyr df rename()
    @test unchanged == df == original
    @test unchanged.x !== df.x

    renamed_view = @dplyr view(df, 2:3, :) rename(z=x)
    @test renamed_view.z == [10, 20]
    renamed_view.z[1] = 0
    @test df == original

    calls = Ref(0)
    input() = (calls[] += 1; df)
    out = @dplyr input() select(x)
    @test calls[] == 1
    out.x[1] = 0
    @test df == original

    @test_throws ArgumentError (@dplyr df select(unknown))
    @test_throws ArgumentError (@dplyr df select(x, -unknown))
    @test_throws ArgumentError("unknown column: unknown") (@dplyr df rename(z=unknown))
    @test_throws ArgumentError (@dplyr df select(z=x, z=y))
    @test_throws ArgumentError("duplicate output column name in rename") (@dplyr df rename(y=x))
    @test_throws ArgumentError("column renamed more than once: x") (@dplyr df rename(x=x, w=x))
    @test_throws ArgumentError("unknown column: unknown") (@dplyr df rename(z=x, w=x, q=unknown))
    @test_throws ArgumentError macroexpand(@__MODULE__, :(@dplyr df rename(x)))

    grouped = @dplyr df group_by(g, h; drop=false)
    picked = @dplyr grouped select(z=x, site=g, -h)
    @test groupcols(picked) == [:site, :h]
    @test parent(picked) == DataFrame(h=df.h, z=df.x, site=df.g)
    @test !dplyr.drop_policy(picked)
    @test parent(@dplyr grouped select(-everything())) == df[:, [:g, :h]]
    @test_throws ArgumentError (@dplyr grouped select(g=x))

    renamed = @dplyr grouped rename(site=g, run=h)
    @test groupcols(renamed) == [:site, :run]
    @test parent(renamed) == DataFrame(site=df.g, run=df.h, x=df.x, y=df.y)
    @test !dplyr.drop_policy(renamed)
    subset = grouped[[2]]
    rows = subset[1]
    swapped_group = @dplyr subset rename(x=g, g=x)
    @test groupcols(swapped_group) == [:x, :h]
    @test parent(swapped_group) == DataFrame(x=rows.g, h=rows.h, g=rows.x, y=rows.y)
    @test !dplyr.drop_policy(swapped_group)
    parent(renamed).x[1] = 0
    @test groupcols(grouped) == [:g, :h]
    @test df == original
end
