using DataFrames, dplyr

analyze(d) = @dplyr d begin
    filter(Q > 15)
    group_by(site)
    summarise(Q_mean = mean(Q), count = n())
end

analyze_keys(d) = @dplyr d begin
    group_by(site)
    summarise(rows = n(), total = sum(value))
end

include("driver.jl")
