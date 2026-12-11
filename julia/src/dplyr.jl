module dplyr

using DataFrames: AbstractDataFrame, DataFrame, nrow
using Libdl: dlext, dlopen, dlsym
using PrecompileTools: @compile_workload

export @dplyr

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

const runptr = Ref{Ptr{Cvoid}}(C_NULL)
const freeptr = Ref{Ptr{Cvoid}}(C_NULL)

function __init__()
    path = get(ENV, "DPLYR_JL_LIBRARY", joinpath(@__DIR__, "..", "deps", "libdplyr_jl.$dlext"))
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

# Encode repeated string keys once per distinct value, without copying their UTF-8 bytes.
function prepare(v, key_only, roots)
    T = Base.nonmissingtype(eltype(v))
    if T === String && key_only
        levels = sort!(unique(v))
        ranks = Dict(s => i for (i, s) in enumerate(levels))
        codes = Int64[ranks[s] for s in v]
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
    !isnothing(levels) && return levels[raw]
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
    for (i, name) in enumerate(names)
        key_only = all(s -> s.column != i-1 || s.op in (12, 13), steps)
        x, levels = prepare(df[!, name], key_only, roots)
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
precompile(_run, (DataFrame, Vector{Symbol}, Vector{Step}, Vector{Symbol}))
# Compile the dynamically dispatched output copies without loading Rust or saving any pointers.
for T in (Int64, Float64, UInt32)
    precompile(unpack, (Type{T}, Ptr{Cvoid}, Csize_t, Ptr{UInt8}, Csize_t, Nothing))
end
for T in (String, Union{Missing,String})
    precompile(unpack, (Type{Int64}, Ptr{Cvoid}, Csize_t, Ptr{UInt8}, Csize_t, Vector{T}))
end
@compile_workload begin
    macroexpand(@__MODULE__, :(@dplyr df begin
        filter(x > 0.5)
        group_by(k)
        summarise(s = sum(x, na_rm = true), rows = n())
    end))
    for T in (Int64, Float64, String)
        value = T === String ? "a" : one(T)
        prepare([value], true, Any[])
        prepare(Union{Missing,T}[value, missing], true, Any[])
    end
end

end
