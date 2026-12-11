using DataFrames

engine, workload, mode, path, reps = ARGS
if engine == "dplyr"
    using dplyr
else
    using TidierData
end

# The synthetic fixture contains only unquoted site codes and integers.
function read_fixture(path)
    site = String[]
    batch, x, y, w = Int[], Int[], Int[], Int[]
    open(path) do io
        readline(io)
        for line in eachline(io)
            a, b, c, d, e = split(line, ',')
            push!(site, String(a))
            push!(batch, parse(Int, b))
            push!(x, parse(Int, c))
            push!(y, parse(Int, d))
            push!(w, parse(Int, e))
        end
    end
    DataFrame(; site, batch, x, y, w, copycols=false)
end

function verify(out)
    grouped = out isa GroupedDataFrame
    table = grouped ? parent(out) : out
    println(join(names(table), '\t'))
    for row in eachrow(table)
        println(join(row, '\t'))
    end
    if grouped
        println()
        println(join([string.(groupcols(out)); ".rows"], '\t'))
        for (key, group) in pairs(out)
            println(join(values(key), '\t'), '\t', join(parentindices(group)[1], ','))
        end
    end
end

queries = if engine == "dplyr"
    (
        across = """@dplyr d |>
            group_by(site) |>
            summarise(across(c(x, y), sum, names="{.col}_sum"))""",
        count = "@dplyr d count(site, batch; wt=w)",
        select = "@dplyr d select(y, site, x)",
        rename = "@dplyr d rename(station=site, score=y)",
        group_by = "@dplyr d group_by(site, batch)",
        left_join = "@dplyr d left_join(sites, by=site)",
        bind_rows = "@dplyr d bind_rows(extra)",
    )
else
    # TidierData groups in encounter order. Match R's key order in the timed queries.
    (
        across = "sort!(@chain(d, @group_by(site), @summarize(across((x, y), sum))), :site)",
        count = "sort!(@count(d, site, batch, wt=w), [:site, :batch])",
        select = "@select(d, y, site, x)",
        rename = "@rename(d, station=site, score=y)",
        # Permute groups, not parent rows or rows within each group.
        group_by = """let g = @group_by(d, site, batch)
            g[sortperm(Tuple.(keys(g)))]
        end""",
        left_join = "sort!(@left_join(d, sites, site), :row_id)",
        bind_rows = "@bind_rows(d, extra)",
    )
end

function warm(f, d, reps)
    f(d)
    for _ in 1:reps
        t = time_ns()
        out = f(d)
        elapsed = GC.@preserve out time_ns() - t
        println(elapsed / 1e9)
    end
end

d = read_fixture(path)
if workload == "left_join"
    d.row_id = 1:nrow(d)
    sites = DataFrame(site=["s" * lpad(i, 2, '0') for i in 0:36], region=mod.(0:36, 5))
elseif workload == "bind_rows"
    extra = d[1:min(1000, nrow(d)), :]
end
code = queries[Symbol(workload)]
if mode == "warm"
    @eval query(d) = $(Meta.parse(code))
    warm(query, d, parse(Int, reps))
elseif mode == "cold"
    t = time_ns()
    out = Core.eval(Main, Meta.parse(code))
    println((time_ns() - t) / 1e9)
else
    @assert mode == "verify"
    verify(Core.eval(Main, Meta.parse(code)))
end
