using DataFrames, TidierData, Statistics

analyze(d) = @chain d begin
    @filter(Q > 15)
    @group_by(site)
    @summarize(Q_mean = mean(Q), count = n())
end

analyze_keys(d) = @chain d begin
    @group_by(site)
    @summarize(rows = n(), total = sum(value))
end

include("driver.jl")
