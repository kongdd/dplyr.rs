using DataFrames, dplyr

obs = DataFrame(site=["B", "A", "A", "B", "A", "C"], Q=[20., 16., 30., 19., NaN, 15.])
out = @dplyr obs begin
    filter(Q > 15)
    group_by(site)
    summarise(Q_mean = mean(Q), count = n())
end

@assert out.site == ["A", "B"] && out.Q_mean == [23., 19.5] && out.count == [2, 2]
