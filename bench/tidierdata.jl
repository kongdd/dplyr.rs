using DataFrames, TidierData, Statistics

numeric_query = """@chain d begin
    @filter(Q > 15)
    @group_by(site)
    @summarize(Q_mean = mean(Q), count = n())
end"""

key_query = """@chain d begin
    @group_by(site)
    @summarize(rows = n(), total = sum(value))
end"""

include("driver.jl")
