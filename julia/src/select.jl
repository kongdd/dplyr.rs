import DataFrames: Between, Cols, rename!, select

struct WhereColumns{F}
    predicate::F
end

column_type(x, T) = Base.nonmissingtype(eltype(x)) <: T && Base.nonmissingtype(eltype(x)) !== Union{}
as_regex(pattern, flags...) = Regex(pattern, flags...)
as_regex(pattern::Regex) = pattern

function selector_expr(arg)
    arg isa Integer && return arg
    arg === :(:) && return Colon()
    if Meta.isexpr(arg, :vect) || Meta.isexpr(arg, :tuple)
        return Expr(:tuple, map(selector_expr, arg.args)...)
    elseif Meta.isexpr(arg, :call)
        f, xs = first(arg.args), arg.args[2:end]
        isempty(xs) && f === :everything && return Colon()
        if f in (:Cols, :c)
            return Expr(:tuple, map(selector_expr, xs)...)
        elseif f in (:Between, :(:)) && length(xs) == 2
            return Expr(:call, :Between, map(selector_expr, xs)...)
        elseif f in (:starts_with, :startswith, :ends_with, :endswith, :contains) && length(xs) == 1
            pred = f in (:starts_with, :startswith) ? startswith : f in (:ends_with, :endswith) ? endswith : contains
            return :(Cols(Base.Fix2($pred, $(esc(only(xs))))))
        elseif f === :matches && length(xs) in (1, 2)
            return Expr(:call, :as_regex, map(esc, xs)...)
        elseif f === :where && length(xs) == 1
            predicate = only(xs)
            predicate === :is_numeric && return :(WhereColumns(across_numeric))
            types = (is_number=Number, is_float=AbstractFloat, is_integer=Integer, is_string=AbstractString)
            if predicate isa Symbol && haskey(types, predicate)
                return :(WhereColumns(Base.Fix2(column_type, $(getproperty(types, predicate)))))
            end
            return :(WhereColumns($(esc(predicate))))
        elseif f === :! && length(xs) == 1 && is_call(only(xs), :!) && length(only(xs).args) == 2
            return esc(only(xs).args[2])
        end
    elseif Meta.isexpr(arg, :macrocall) && first(arg.args) === Symbol("@r_str")
        return esc(arg)
    end
    QuoteNode(selection_name(arg))
end

selection_sources(df, selector) = Symbol.(names(df, selector))
selection_sources(df, ::Colon) = propertynames(df)
function selection_sources(df, selector::Symbol)
    hasproperty(df, selector) || throw(ArgumentError("unknown column: $selector"))
    [selector]
end
selection_sources(df, selector::Tuple) = unique!(reduce(vcat, (selection_sources(df, s) for s in selector); init=Symbol[]))
selection_sources(df, selector::WhereColumns) = filter(c -> selector.predicate(df[!, c]), propertynames(df))

function selection_name(x)
    x isa QuoteNode && (x = x.value)
    x isa Symbol && return x
    x isa String && return Symbol(x)
    throw(ArgumentError("expected a column name: $x"))
end

function selection_spec(arg, verb)
    if Meta.isexpr(arg, :kw, 2)
        verb in (:select, :rename) || throw(ArgumentError("unexpected selector option in $verb: $arg"))
        new, old = arg.args
        return :(false, $(QuoteNode(selection_name(old))), $(QuoteNode(selection_name(new))))
    end
    verb === :rename && throw(ArgumentError("expected new = old in rename: $arg"))
    if arg isa Integer && arg < 0
        return :(true, $(-arg), nothing)
    end
    exclude = (is_call(arg, :-) || is_call(arg, :!) && !is_call(last(arg.args), :!) ||
               is_call(arg, :Not)) && length(arg.args) == 2
    selector = selector_expr(exclude ? arg.args[2] : arg)
    :(($exclude, $selector, nothing))
end

const SelectionSpec = Tuple{Bool,Any,Union{Nothing,Symbol}}
selection_specs(args, verb) = Expr(:ref, SelectionSpec, map(a -> selection_spec(a, verb), args)...)
selection_columns(df, specs) = first.(selected_columns(df, specs))

function select_expr(table, verb::Symbol, args)
    if verb === :rename_with
        isempty(args) && throw(ArgumentError("expected rename_with(function, [columns...])"))
        specs = selection_specs(args[2:end], verb)
        return :(rename_with_table($table, $(esc(first(args))), $specs))
    end
    specs = selection_specs(args, verb)
    verb === :rename && return :(rename_table($table, $specs))
    :(select_table($table, $specs))
end

function selected_columns(df, specs)
    selected = Pair{Symbol,Union{Nothing,Symbol}}[]
    for (i, (exclude, selector, alias)) in enumerate(specs)
        sources = selection_sources(df, selector)
        if exclude
            i == 1 && append!(selected, (col => nothing for col in propertynames(df)))
            filter!(p -> first(p) ∉ sources, selected)
        else
            for source in sources
                if isnothing(alias)
                    any(p -> first(p) === source, selected) || push!(selected, source => nothing)
                else
                    (source => alias) in selected && continue
                    # An explicit alias replaces an implicit selection at its original position.
                    pos = findfirst(==(source => nothing), selected)
                    isnothing(pos) ? push!(selected, source => alias) : (selected[pos] = source => alias)
                end
            end
        end
    end
    [source => something(alias, source) for (source, alias) in selected]
end

function rename_table(table, specs)
    df = plain_table(table)
    for (_, source, _) in specs
        hasproperty(df, source) || throw(ArgumentError("unknown column: $source"))
    end
    aliases = Dict{Symbol,Symbol}()
    for (_, source, alias) in specs
        haskey(aliases, source) && throw(ArgumentError("column renamed more than once: $source"))
        aliases[source] = alias
    end
    columns = [get(aliases, c, c) for c in propertynames(df)]
    allunique(columns) || throw(ArgumentError("duplicate output column name in rename"))
    keys = [get(aliases, k, k) for k in group_keys(table)]
    regroup(rename!(copy(df), columns), keys, drop_policy(table))
end

function rename_with_table(table, f, specs)
    df = plain_table(table)
    cols = isempty(specs) ? propertynames(df) : selection_columns(df, specs)
    rename_table(table, [(false, col, selection_name(f(String(col)))) for col in cols])
end

function select_table(table, specs)
    df, keys = plain_table(table), group_keys(table)
    projection = selected_columns(df, specs)
    required, outkeys = Pair{Symbol,Symbol}[], Symbol[]
    for key in keys
        pos = findfirst(p -> first(p) === key, projection)
        if isnothing(pos)
            push!(required, key => key)
            push!(outkeys, key)
        else
            push!(outkeys, (key => key) in projection ? key : last(projection[pos]))
        end
    end
    projection = vcat(required, projection)
    allunique(last(p) for p in projection) || throw(ArgumentError("duplicate output column name in select"))
    # An N×0 projection would silently become 0×0 and make a subsequent count() wrong.
    isempty(projection) && nrow(df) > 0 && throw(ArgumentError("DataFrames cannot retain rows without columns"))
    regroup(select(df, projection), outkeys, drop_policy(table))
end
