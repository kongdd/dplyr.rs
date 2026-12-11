using Test, DataFrames, dplyr

@testset "sparse short string keys" begin
    keys = ["", "\0", "\0\0", "a", "a\0", "a\0a", "abcdeff", "abcdefg", "é", "界", "界世a"]
    df = DataFrame(key=fill("excluded long key", 5000), x=zeros(5000))
    rows = 10:10:(10 * length(keys))
    df.key[rows] = reverse(keys)
    df.x[rows] .= 16.0
    df.key[500] = "a\0"
    df.x[500] = 17.0

    query(d) = @dplyr d begin
        filter(x > 15)
        group_by(key)
        summarise(rows = n(), total = sum(x))
    end
    # These candidates trigger packing. A selected long key must fall back
    # to ranks, including when the earlier candidates were already packed.
    for include_long in (false, true)
        df.x[end] = include_long ? 16.0 : 0.0
        selected = df[df.x .> 15, :]
        expected = combine(groupby(selected, :key; sort=true), nrow => :rows, :x => sum => :total)
        @test isequal(query(df), expected)
    end
end
