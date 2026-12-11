module dplyr

using DataFrames: AbstractDataFrame, DataFrame, Not, groupby, groupindices, nrow, select!, transform!
using Libdl: dlext, dlopen, dlsym
using PrecompileTools: @compile_workload

export @dplyr, group_key

# Private ABI; field order and opcodes match native/src/lib.rs.
struct Input
    data::Ptr{Cvoid}
    valid::Ptr{UInt8}
    kind::UInt32
end

struct Step
    op::UInt32
    column::UInt32
    integer::Int64
    real::Float64
end

include("plan.jl")
include("expressions.jl")
include("helpers.jl")
include("mutate.jl")
include("grouped_mutate.jl")
include("table.jl")
include("select.jl")
include("across.jl")
include("count.jl")
include("order.jl")
include("distinct.jl")
include("combine.jl")
include("slice.jl")
include("pivot.jl")
include("rows_columns.jl")
include("text_columns.jl")
include("inspect.jl")
include("nest.jl")

const runptr = Ref{Ptr{Cvoid}}(C_NULL)
const freeptr = Ref{Ptr{Cvoid}}(C_NULL)

function __init__()
    path = get(ENV, "DPLYR_JL_LIBRARY", joinpath(@__DIR__, "..", "deps", "libdplyr_jl.$dlext"))
    isfile(path) || error("dplyr native library not found: $path. Run julia julia/deps/build.jl from the repository root, or set DPLYR_JL_LIBRARY to a prebuilt library.")
    lib = dlopen(path)
    runptr[] = dlsym(lib, :dj_run)
    freeptr[] = dlsym(lib, :dj_free_error)
end

function numeric(v, ::Type{T}, roots, kind) where T
    valid = C_NULL
    if Missing <: eltype(v)
        values = Vector{T}(undef, length(v))
        flags = zeros(UInt8, cld(length(v), 8))
        for (i, x) in enumerate(v)
            bit = i - 1
            flags[(bit >> 3) + 1] |= UInt8(!ismissing(x)) << (bit & 7)
            values[i] = coalesce(x, zero(T))
        end
        push!(roots, flags)
        valid = pointer(flags)
    else
        values = v isa Vector{T} ? v : Vector{T}(v)
    end
    push!(roots, values)
    Input(pointer(values), valid, kind)
end

# Use lexical ranks so Rust can sort groups without borrowing UTF-8 buffers.
function string_ranks(v::AbstractVector{T}) where T
    if issorted(v)
        levels = T[]
        codes = Vector{Int64}(undef, length(v))
        for (i, s) in enumerate(v)
            (isempty(levels) || !isequal(s, last(levels))) && push!(levels, s)
            codes[i] = length(levels)
        end
        return codes, levels
    end

    codes = Vector{Int64}(undef, length(v))
    rank_keys!(codes, v, eachindex(v))
end

# Hash candidate rows once; after sorting the distinct keys, remap integers only.
function rank_keys!(codes, v::AbstractVector{T}, rows) where T
    ids = Dict{T,Int64}()
    for i in rows
        codes[i] = get!(ids, v[i], length(ids) + 1)
    end
    levels = sort!(collect(keys(ids)))
    rank = Vector{Int64}(undef, length(levels))
    for (i, s) in enumerate(levels)
        rank[ids[s]] = i
    end
    for i in rows
        codes[i] = rank[codes[i]]
    end
    codes, levels
end

struct GroupKey{T} <: AbstractVector{T}
    codes::Vector{Int64}
    levels::Vector{T}
end

Base.size(v::GroupKey) = size(v.codes)
Base.IndexStyle(::Type{<:GroupKey}) = IndexLinear()
Base.getindex(v::GroupKey, i::Int) = v.levels[v.codes[i]]
string_ranks(v::GroupKey) = v.codes, v.levels

"""
    group_key(v)

Encode a string column once for repeated `@dplyr` groupings. The returned
read-only vector is independent of subsequent changes to `v`. Store it in
an existing DataFrame with `df[!, :site] = group_key(df[!, :site])`.
"""
group_key(v::Union{AbstractVector{String},AbstractVector{Union{String,Missing}}}) =
    GroupKey(string_ranks(v)...)

plain_string(v) = Base.nonmissingtype(eltype(v)) === String && !(v isa GroupKey)

function key_candidates(df, names, steps)
    nrow(df) >= 4096 || return nothing
    s = first(steps)
    # A positive finite Float64 `>` comparison is identical to the native R-style
    # filter (NaNs never pass). Leave other predicates and numeric types to Rust.
    s.op in (0, 6) || return nothing
    cutoff = s.op == 0 ? Float64(s.integer) : s.real
    0 < cutoff < Inf && (s.op != 0 || cutoff == s.integer) || return nothing
    v = df[!, names[s.column+1]]
    v isa Vector{Float64} || return nothing
    any(step -> step.op == 12 && plain_string(df[!, names[step.column+1]]), steps) || return nothing
    keep = v .> cutoff
    count(keep) <= length(v) ÷ 2 ? findall(keep) : nothing
end

struct PackedKeys end

# Seven bytes plus the length fit in a positive Int64. Big-endian order with
# length as the tie-breaker matches string order, even with embedded NULs.
function pack_keys!(codes, v::Vector{String}, rows)
    @inbounds for i in rows
        s = v[i]
        w = ncodeunits(s)
        w <= 7 || return false
        code = w + 1  # Reserve zero for non-candidates.
        for j in 1:w
            code |= Int64(codeunit(s, j)) << (60 - 8j)
        end
        codes[i] = code
    end
    true
end

function unpack_key(code)
    w = (code & 15) - 1
    w >= 0 || error("unencoded string key")
    String(UInt8[(code >> (60 - 8j)) % UInt8 for j in 1:w])
end

restore_keys(levels, raw) = levels[raw]
restore_keys(::PackedKeys, raw) = unpack_key.(raw)

function prepare(v, key_only, roots, candidates=nothing)
    T = Base.nonmissingtype(eltype(v))
    if T === String && key_only
        # Code 0 is never a level. Rust still performs the complete filter.
        codes, levels = if isnothing(candidates) || v isa GroupKey
            string_ranks(v)
        else
            codes = zeros(Int64, length(v))
            if v isa Vector{String} && pack_keys!(codes, v, candidates)
                codes, PackedKeys()
            else
                rank_keys!(codes, v, candidates)
            end
        end
        return numeric(codes, Int64, roots, 1), levels
    end
    T === Int64 && return numeric(v, T, roots, 1), nothing
    T === Float64 && return numeric(v, T, roots, 2), nothing
    throw(ArgumentError("unsupported column type $(eltype(v)); String is supported only as a group key"))
end

mutable struct Output
    columns::Vector{AbstractVector}
    levels::Vector{Any}
    error::Any
end

function unpack(::Type{T}, data, n, valid, offset, levels) where T
    raw = unsafe_wrap(Vector{T}, Ptr{T}(data), Int(n); own=false)
    !isnothing(levels) && return restore_keys(levels, raw)
    valid == C_NULL && return copy(raw)
    result = Vector{Union{Missing,T}}(undef, n)
    for i in eachindex(raw)
        bit = Int(offset) + i - 1
        byte = unsafe_load(valid, (bit >> 3) + 1)
        result[i] = isodd(byte >> (bit & 7)) ? raw[i] : missing
    end
    result
end

function receive(ctx, i, kind, data, n, valid, offset)::Cint
    out = unsafe_pointer_to_objref(ctx)::Output
    try
        T = kind == 1 ? Int64 : kind == 2 ? Float64 : UInt32
        out.columns[i+1] = unpack(T, data, n, valid, offset, out.levels[i+1])
        return 0
    catch err
        out.error = err  # Never unwind through Rust.
        return 1
    end
end

function _run(df::AbstractDataFrame, names, steps, outputs)
    inputs = Input[]
    roots = Any[]
    out = Output(Vector{AbstractVector}(undef, length(outputs)), Any[nothing for _ in outputs], nothing)
    candidates = key_candidates(df, names, steps)
    for (i, name) in enumerate(names)
        key_only = all(s -> s.column != i-1 || s.op in (12, 13), steps)
        x, levels = prepare(df[!, name], key_only, roots, candidates)
        push!(inputs, x)
        if !isnothing(levels)
            out.levels[findfirst(==(name), outputs)] = levels
        end
    end
    callback = @cfunction(receive, Cint, (Ptr{Cvoid}, Csize_t, UInt32, Ptr{Cvoid}, Csize_t, Ptr{UInt8}, Csize_t))
    err = GC.@preserve roots out begin
        ccall(runptr[], Ptr{Cchar},
              (Ptr{Input}, Csize_t, Csize_t, Ptr{Step}, Csize_t, Ptr{Cvoid}, Ptr{Cvoid}),
              inputs, length(inputs), nrow(df), steps, length(steps), pointer_from_objref(out), callback)
    end
    if err != C_NULL
        try
            isnothing(out.error) ? error(unsafe_string(err)) : throw(out.error)
        finally
            ccall(freeptr[], Cvoid, (Ptr{Cchar},), err)
        end
    end
    DataFrame(out.columns, outputs; copycols=false)
end

# Compile the schema-independent entry points at package installation, not on the first query.
precompile(var"@dplyr", (LineNumberNode, Module, Expr))
precompile(_run, (DataFrame, Vector{Symbol}, Vector{Step}, Vector{Symbol}))
# Compile the dynamically dispatched output copies without loading Rust or saving any pointers.
for T in (Int64, Float64, UInt32)
    precompile(unpack, (Type{T}, Ptr{Cvoid}, Csize_t, Ptr{UInt8}, Csize_t, Nothing))
end
for L in (Vector{String}, Vector{Union{Missing,String}}, PackedKeys)
    precompile(unpack, (Type{Int64}, Ptr{Cvoid}, Csize_t, Ptr{UInt8}, Csize_t, L))
end
@compile_workload begin
    macroexpand(@__MODULE__, :(@dplyr df begin
        filter(x > 0)
        filter(x <= 10.5)
        group_by(k)
        summarise(rows = n(), s = sum(x), m = mean(x, na_rm = true),
                  lo = minimum(x), hi = maximum(x, na_rm = false))
    end))
    macroexpand(@__MODULE__, :(@dplyr df |>
        group_by(k) |>
        summarise(rows = n())))
    # Cache the transform machinery; a caller's own kernel is still compiled on first use.
    obs = DataFrame(a=["k", "k"], b=["x", "y"], i=[1, 2], v=[1., 2.])
    # Compile the Julia-only table verbs on a tiny frame, never on user data or user functions.
    @dplyr obs select(a, v)
    @dplyr obs rename(value = v)
    @dplyr obs left_join(DataFrame(a=["k"], label=[1]); by=a)
    @dplyr obs bind_rows(obs)
    @dplyr obs count(a; wt=v, sort=true)
    @dplyr obs count(a, i; wt=i)
    @dplyr obs begin
        group_by(a)
        summarise(across(where(is_numeric), sum; names="{col}_total"))
    end
    @dplyr obs |> group_by(a) |> summarise(across(c(i, v), sum; names="{col}_total"))
    macroexpand(@__MODULE__, :(@dplyr df mutate(y = identity(v))))
    @dplyr obs mutate(y = abs.(v))
    @dplyr obs begin
        filter(v > 0)
        group_by(a, b)
        mutate(y = sum(v), z = abs.(y))
    end
    # Compile grouped handoff and key restoration without calling the native library.
    groupcols = [:a, :b]
    plans = mutate_tail(groupcols, [:(summarise(rows = n(), total = sum(v)))])
    precompile(_mutate!, (DataFrame, typeof(groupcols), Vector{Mutation}, typeof(plans)))
    restore_group_keys(obs, groupcols, DataFrame(id=[2, 1], rows=UInt32[1, 1], total=[2., 1.]), :id)
    for w in 0:7
        precompile(append_bytes!, (Vector{Int64}, Vector{String}, Val{w}))
    end
    groups = groupby(obs, partition_keys(obs, groupcols, :id); sort=false)
    write_column!(obs, groups, Mutation(:v2, [:v], reverse, false), obs.v)
    write_column!(obs, groups, Mutation(:v3, [:v2], abs, true), obs.v2)
    # Exercise the result schema without calling Rust during package precompilation.
    DataFrame(AbstractVector[Int64[1], Float64[2], UInt32[1]], [:key, :value, :rows]; copycols=false)
    for T in (Int64, Float64, String)
        value = T === String ? "a" : one(T)
        prepare([value], true, Any[])
        prepare(Union{Missing,T}[value, missing], true, Any[])
    end
    for v in (["b", "a"], [missing, "a"])
        prepare(v, true, Any[])
        prepare(v, true, Any[], [2])
        df = DataFrame(site=v; copycols=false)
        df[!, :site] = group_key(df[!, :site])
        prepare(df[!, :site], true, Any[])
    end
end

end
