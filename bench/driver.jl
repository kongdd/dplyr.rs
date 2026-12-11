function read_input(path)
    n = filesize(path) ÷ 16
    open(path) do io
        site = read!(io, Vector{Float64}(undef, n))
        Q = read!(io, Vector{Float64}(undef, n))
        DataFrame(; site, Q, copycols=false)
    end
end

function verify(out)
    println(join(names(out), '\t'))
    for r in eachrow(out)
        println(r.site, '\t', r.Q_mean, '\t', r.count)
    end
end

function warm(d, reps)
    for _ in 1:reps
        println(@elapsed analyze(d))
    end
end

# A one-shot script must not pay to compile the benchmark or its output verifier.
mode, path, reps = ARGS
d = read_input(path)
out = analyze(d)
if mode == "verify"
    verify(out)
elseif mode == "warm"
    warm(d, parse(Int, reps))
elseif mode != "cold"
    error("unknown mode: $mode")
end
