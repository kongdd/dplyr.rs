using DataFrames, dplyr

analyze(d) = @dplyr d begin
    filter(Q > 15)
    group_by(site)
    summarise(Q_mean = mean(Q), count = n())
end

include("driver.jl")
