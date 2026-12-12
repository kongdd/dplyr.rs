using DataAPI: levels
using DataFrames: allowmissing, combine

function count_zero(v)
    T = Base.nonmissingtype(eltype(v))
    isconcretetype(T) ? sum(T[]) : 0
end

count_weight(v, z) = sum(x -> ismissing(x) || isnan(x) ? z : x, v; init=z)
count_sort_key(x) = isnan(x) ? (false, zero(x)) : (true, x)

# The generic levels method only reports observed values, not a declared domain.
count_domain(col) = which(levels, (typeof(col),)) === which(levels, (Any,)) ? nothing : levels(col)

function expand_count_rows(observed, by, target, domains, z)
    cols = AbstractVector[observed[!, k] for k in by]
    labels = AbstractVector[col[Int[]] for col in cols]
    counts = observed[!, target]
    totals = similar(counts, 0)
    path = Vector{Any}(undef, length(by))
    empty_rows = Int[]

    function visit(depth, rows)
        if depth > length(by)
            for (i, value) in enumerate(path)
                if ismissing(value) && !(Missing <: eltype(labels[i]))
                    labels[i] = allowmissing(labels[i])
                end
                push!(labels[i], value)
            end
            push!(totals, isempty(rows) ? z : counts[only(rows)])
            return
        end

        col, domain = cols[depth], domains[depth]
        buckets = Dict{eltype(col),Vector{Int}}()
        for row in rows
            push!(get!(Vector{Int}, buckets, col[row]), row)
        end
        values = if isnothing(domain)
            # Within an empty parent, a non-factor key is missing, not globally crossed.
            isempty(rows) ? (missing,) : sort!(collect(keys(buckets)))
        elseif haskey(buckets, missing)
            Iterators.flatten((domain, (missing,)))
        else
            domain
        end
        for value in values
            path[depth] = value
            visit(depth + 1, get(buckets, value, empty_rows))
        end
    end

    visit(1, eachindex(counts))
    out = DataFrame(labels, by; copycols=false)
    out[!, target] = totals
    out
end

# Integer sums are order-independent. Accumulate in input order without building group views.
function integer_counts(df, groups, by, target, weight::Vector{Int})
    rows = zeros(Int, length(groups))
    totals = zeros(Int, length(groups))
    for (row, id) in enumerate(groupindices(groups))
        iszero(rows[id]) && (rows[id] = row)
        totals[id] += weight[row]
    end
    out = gather_rows(df, rows, by)
    out[!, target] = totals
    out
end

function count_rows(df::AbstractDataFrame, keys::Vector{Symbol}, added::Vector{Symbol};
                    wt::Union{Nothing,Symbol}=nothing, sort::Bool=false,
                    name::Union{Nothing,Symbol,AbstractString}=nothing, drop::Bool=true)
    by = union(keys, added)
    if isnothing(name)
        name = :n
        while name in by
            name = Symbol(name, :n)
        end
    else
        name = Symbol(name)
    end
    weight = isnothing(wt) ? nothing : df[!, wt]
    z = isnothing(weight) ? 0 : count_zero(weight)
    isempty(by) && return DataFrame(name => [isnothing(weight) ? nrow(df) : count_weight(weight, z)])

    domains = drop ? nothing : [count_domain(df[!, k]) for k in by]
    expand = !isnothing(domains) && any(!isnothing, domains)
    target = name in by ? gensym(name) : name
    groups = groupby(df, by; sort=!expand)
    out = if weight isa Vector{Int}
        integer_counts(df, groups, by, target, weight)
    else
        tally = isnothing(wt) ? nrow => target : wt => (v -> count_weight(v, z)) => target
        combine(groups, tally)
    end
    expand && (out = expand_count_rows(out, by, target, domains, z))
    if target !== name
        # An explicit output name may replace a grouping column, as in summarise.
        out[!, name] = out[!, target]
        select!(out, Not(target))
    end
    sort ? out[sortperm(out[!, name]; by=count_sort_key, rev=true), :] : out
end
