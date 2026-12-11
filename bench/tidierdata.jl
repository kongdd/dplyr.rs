using DataFrames, TidierData, Statistics

analyze(d) = @chain d begin
    @filter(Q > 15)
    @group_by(site)
    @summarize(Q_mean = mean(Q), count = n())
end

include("driver.jl")
