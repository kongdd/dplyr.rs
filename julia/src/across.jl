using DataFrames: combine

struct AcrossColumns
    selector::Union{Symbol,Vector{Symbol}}
    f::Any
    template::Union{Nothing,String}
    fname::String
end

function across_selector(selector)
    if is_call(selector, :everything) && length(selector.args) == 1
        return :everything
    elseif is_call(selector, :where) && selector.args[2:end] == [:is_numeric]
        return :numeric
    end
    cols = is_call(selector, :c) ? selector.args[2:end] : (selector,)
    names = Symbol[]
    for col in cols
        name = col isa QuoteNode ? col.value : col
        name isa Symbol || throw(ArgumentError("unsupported across selector: $selector"))
        name in names || push!(names, name)
    end
    names
end

function across_numeric(x)
    T = Base.nonmissingtype(eltype(x))
    T <: Real && T !== Union{} && T !== Bool
end

function across_mutations(df, keys, a::AcrossColumns)
    selection = a.selector
    if selection isa Vector{Symbol}
        isdisjoint(keys, selection) || throw(ArgumentError("across cannot select a grouping column"))
        all(in(propertynames(df)), selection) || throw(ArgumentError("unknown across column in $selection"))
    else
        selection = [c for c in propertynames(df) if !(c in keys) &&
                     (selection === :everything || across_numeric(df[!, c]))]
    end
    outputs = if isnothing(a.template)
        selection
    else
        [Symbol(replace(a.template, "{col}" => String(c), "{.col}" => String(c),
                        "{fn}" => a.fname, "{.fn}" => a.fname)) for c in selection]
    end
    allunique(outputs) || throw(ArgumentError("duplicate across output names"))
    isdisjoint(keys, outputs) || throw(ArgumentError("across output conflicts with a grouping column"))
    [Mutation(out, [col], a.f, false) for (col, out) in zip(selection, outputs)]
end

function across_mutate(df, keys, operations)
    out = DataFrame(df)
    groups = isempty(keys) ? out : groupby(out, keys; sort=false)
    # As in ordinary mutate, replacing a key must not change membership within this verb.
    id = nothing
    if any(m -> m isa Mutation && m.name in keys, operations)
        id = gensym(:group)
        out[!, id] = groupindices(groups)
        groups = groupby(out, id; sort=false)
        keys = [keys; id]
    end
    for op in operations
        if op isa Mutation
            transform_column!(groups, op)
        else
            mutations = across_mutations(out, keys, op)
            isempty(mutations) && continue
            # One transform reads the pre-across table even when outputs shadow inputs.
            transform!(groups, [m.inputs => m => m.name for m in mutations]; threads=false)
        end
    end
    isnothing(id) ? out : select!(out, Not(id))
end

struct AcrossReduction <: Function
    op::Symbol
    na_rm::Bool
end

function (r::AcrossReduction)(x)
    Base.nonmissingtype(eltype(x)) <: Real || throw(ArgumentError("expected a numeric column for $(r.op)"))
    op = r.op
    value = op === :minimum ? Inf : op === :maximum ? -Inf : 0.0
    count = 0
    for v in x
        if ismissing(v) || isnan(v)
            r.na_rm && continue
            # Sum returns the first NA/NaN; the other reductions give missing precedence.
            ismissing(v) && return missing
            op === :sum && return NaN
        end
        y = Float64(v)
        value = op === :minimum ? min(value, y) : op === :maximum ? max(value, y) : value + y
        count += 1
    end
    op === :mean ? value / count : value
end

# A summary produces one cell per group. Ref opts in to storing a collection in that cell.
struct AcrossScalar <: Function
    mutation::Mutation
end

function (s::AcrossScalar)(xs...)
    value = s.mutation(xs...)
    value isa Union{AbstractArray,AbstractDataFrame} &&
        throw(ArgumentError("summary $(s.mutation.name) must return one value per group; use Ref to store a collection"))
    value isa Ref ? value : Ref(value)
end

function across_summarise(df, keys, operations)
    mutations = Mutation[]
    for op in operations
        op isa Mutation ? push!(mutations, op) : append!(mutations, across_mutations(df, keys, op))
    end
    outputs = [m.name for m in mutations]
    allunique(outputs) || throw(ArgumentError("duplicate summary output names"))
    isdisjoint(keys, outputs) || throw(ArgumentError("summary output conflicts with a grouping column"))
    if isempty(mutations)
        return isempty(keys) ? DataFrame() : sort!(unique(df[:, keys]), keys)
    end
    if !isempty(keys) && nrow(df) == 0
        # There are no groups: do not probe a caller's UDF on a synthetic row set.
        out = df[:, keys]
        for m in mutations
            cols = [df[!, c] for c in m.inputs]
            m.f isa AcrossReduction && m(only(cols))
            T = isnothing(m.f) ? UInt32 : m.f isa AcrossReduction ? Float64 : Any
            out[!, m.name] = T[]
        end
        return out
    end
    groups = isempty(keys) ? df : groupby(df, keys; sort=true)
    specs = [isnothing(m.f) ? nrow => m.name : m.inputs => AcrossScalar(m) => m.name for m in mutations]
    out = combine(groups, specs; threads=false)
    for m in mutations
        isnothing(m.f) && (out[!, m.name] = UInt32.(out[!, m.name]))
    end
    out
end

function across_options(options)
    result = Dict{Symbol,Any}()
    for opt in options
        Meta.isexpr(opt, :kw, 2) || throw(ArgumentError("expected an across keyword: $opt"))
        key, value = opt.args
        valid = key === :names && value isa String || key === :na_rm && value isa Bool
        valid && !haskey(result, key) || throw(ArgumentError("invalid or repeated across option: $opt"))
        result[key] = value
    end
    result
end

function across_function(f, options, verb)
    # A reduction can also be written as sum(na_rm=true), without a column argument.
    name = Meta.isexpr(f, :call) ? first(f.args) : f
    if name in reductions && (verb === :summarise || haskey(options, :na_rm) || name !== f)
        if name !== f
            nested = across_options(ordered_args(f.args[2:end]))
            all(==(:na_rm), keys(nested)) && isdisjoint(keys(options), keys(nested)) ||
                throw(ArgumentError("expected one na_rm option for $name"))
            merge!(options, nested)
        end
        return :(AcrossReduction($(QuoteNode(name)), $(get(options, :na_rm, false))))
    end
    haskey(options, :na_rm) && throw(ArgumentError("na_rm requires a built-in reduction"))
    verb === :summarise && (f === :n || is_call(f, :n) && length(f.args) == 1) ? nothing : esc(f)
end

function across_call(arg, verb)
    args = ordered_args(arg.args[2:end])
    pos = filter(a -> !Meta.isexpr(a, :kw), args)
    length(pos) == 2 || throw(ArgumentError("expected across(selector, function)"))
    selector, f = pos
    options = across_options(filter(a -> Meta.isexpr(a, :kw), args))
    callable = across_function(f, options, verb)
    name = Meta.isexpr(f, :call) ? first(f.args) : f
    :(AcrossColumns($(QuoteNode(across_selector(selector))), $callable,
                    $(get(options, :names, nothing)), $(name isa Symbol ? String(name) : "")))
end

function across_summary_assignment(arg)
    Meta.isexpr(arg, :kw, 2) && first(arg.args) isa Symbol || throw(ArgumentError("expected name = f(column, ...)"))
    name, rhs = arg.args
    if is_call(rhs, :n) && length(rhs.args) == 1
        return :(Mutation($(QuoteNode(name)), Symbol[], nothing, false))
    elseif Meta.isexpr(rhs, :call) && first(rhs.args) in reductions
        op = first(rhs.args)
        args = ordered_args(rhs.args[2:end])
        cols = filter(x -> !Meta.isexpr(x, :kw), args)
        length(cols) == 1 && only(cols) isa Symbol || throw(ArgumentError("expected $op(column)"))
        opts = across_options(filter(x -> Meta.isexpr(x, :kw), args))
        haskey(opts, :names) && throw(ArgumentError("names is only supported inside across"))
        return :(Mutation($(QuoteNode(name)), $(QuoteNode(Symbol[only(cols)])),
                          AcrossReduction($(QuoteNode(op)), $(get(opts, :na_rm, false))), false))
    end
    mutation(arg)
end

function across_expr(df_expr, keys_expr, verb::Symbol, args)
    ordinary = verb === :mutate ? mutation : across_summary_assignment
    operations = [is_call(arg, :across) ? across_call(arg, verb) : ordinary(arg) for arg in args]
    run = verb === :mutate ? :across_mutate : :across_summarise
    :($run($df_expr, $keys_expr, ($(operations...),)))
end
