using DataFrames, Statistics

engine, workload, mode, path, reps = ARGS
if engine == "dplyr"
    using dplyr
else
    using TidierData
end

# The fixture writer emits only unquoted codes, numbers and NA.
function read_fixture(path)
    open(path) do io
        names = split(readline(io), ',')
        columns = AbstractVector[name in ("carrier", "origin") ? String[] : Float64[] for name in names]
        for line in eachline(io)
            for (v, s) in zip(columns, split(line, ','))
                push!(v, v isa Vector{String} ? String(s) : s == "NA" ? NaN : parse(Float64, s))
            end
        end
        DataFrame(columns, Symbol.(names); copycols=false)
    end
end

d = read_fixture(path)
center(x) = x .- mean(x)
square(x) = x^2
code = if engine == "dplyr" && workload == "airquality"
    """@dplyr d begin
        filter(Temp >= 80)
        filter(Ozone > 15)
        group_by(Month)
        summarise(rows = n(), average = mean(Ozone), peak = maximum(Ozone))
    end"""
elseif engine == "dplyr" && workload == "mutate"
    """@dplyr d begin
        filter(dep_delay > 15)
        group_by(carrier, origin)
        mutate(anomaly = center(dep_delay), squared = square.(anomaly))
        summarise(rows = n(), variance = mean(squared))
    end"""
elseif engine == "dplyr"
    """@dplyr d begin
        filter(dep_delay > 15)
        group_by(carrier, origin)
        summarise(rows = n(), average = mean(dep_delay), total = sum(dep_delay))
    end"""
elseif workload == "airquality"
    """sort!(@chain(d, @filter(Temp >= 80 && Ozone > 15), @group_by(Month),
                    @summarize(rows = n(), average = mean(Ozone), peak = maximum(Ozone))), :Month)"""
elseif workload == "mutate"
    """sort!(@chain(d, @filter(dep_delay > 15), @group_by(carrier, origin),
                    @mutate(anomaly = ~center(dep_delay)), @mutate(squared = square(anomaly)),
                    @summarize(rows = n(), variance = mean(squared)),
                    @ungroup()), [:carrier, :origin])"""
else
    """sort!(@chain(d, @filter(dep_delay > 15), @group_by(carrier, origin),
                    @summarize(rows = n(), average = mean(dep_delay), total = sum(dep_delay)),
                    @ungroup()), [:carrier, :origin])"""
end

t = time_ns()
out = Core.eval(Main, Meta.parse(code))
first = (time_ns() - t) / 1e9
if mode == "verify"
    println(join(names(out), '\t'))
    for row in eachrow(out)
        println(join(row, '\t'))
    end
elseif mode == "cold"
    println(first)
else
    @eval query(d) = $(Meta.parse(code))
    function warm(f, d, reps, batch)
        f(d)
        for _ in 1:reps
            t = time_ns()
            for _ in 1:batch
                f(d)
            end
            println((time_ns() - t) / (batch * 1e9))
        end
    end
    warm(query, d, parse(Int, reps), workload == "mutate" ? 1 : 20)
end
