function read_input(path)
    n = filesize(path) ÷ 16
    open(path) do io
        site = read!(io, Vector{Float64}(undef, n))
        Q = read!(io, Vector{Float64}(undef, n))
        DataFrame(; site, Q, copycols=false)
    end
end

function read_keys(path)
    ids = open(io -> read!(io, Vector{Int32}(undef, filesize(io) ÷ 4)), path)
    labels = ["site_" * lpad(i, 6, '0') for i in 1:maximum(ids)]
    DataFrame(site=labels[ids], value=mod.(eachindex(ids), 13); copycols=false)
end

function verify(out)
    println(join(names(out), '\t'))
    for row in eachrow(out)
        println(join(row, '\t'))
    end
end

function warm(f, d, reps)
    f(d)
    for _ in 1:reps
        println(@elapsed f(d))
    end
end

# A one-shot script must not pay to compile the benchmark or its output verifier.
encoded = first(ARGS) == "encoded_keys"
keys_case = encoded || first(ARGS) == "keys"
keys_case && popfirst!(ARGS)
mode, path, reps = ARGS
d = keys_case ? read_keys(path) : read_input(path)
code = keys_case ? key_query : numeric_query
start = time_ns()
encoded && (d[!, :site] = group_key(d[!, :site]))
out = Core.eval(Main, Meta.parse(code))
first_seconds = (time_ns() - start) / 1e9
if mode == "verify"
    verify(out)
elseif mode == "warm"
    @eval query(d) = $(Meta.parse(code))
    warm(query, d, parse(Int, reps))
elseif mode == "cold"
    println(first_seconds)
else
    error("unknown mode: $mode")
end
