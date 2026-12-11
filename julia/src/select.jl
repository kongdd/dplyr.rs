import DataFrames: select

function selection_name(x)
    x isa QuoteNode && (x = x.value)
    x isa Symbol && return x
    x isa String && return Symbol(x)
    throw(ArgumentError("expected a column name: $x"))
end

function selection_spec(arg, verb)
    if Meta.isexpr(arg, :kw, 2)
        new, old = arg.args
        return false, selection_name(old), selection_name(new)
    end
    verb === :rename && throw(ArgumentError("expected new = old in rename: $arg"))
    exclude = is_call(arg, :-) && length(arg.args) == 2
    selector = exclude ? arg.args[2] : arg
    source = is_call(selector, :everything) && length(selector.args) == 1 ? nothing : selection_name(selector)
    exclude, source, nothing
end

function select_expr(table_expr, verb::Symbol, args)
    specs = Tuple{Bool,Union{Nothing,Symbol},Union{Nothing,Symbol}}[
        selection_spec(arg, verb) for arg in args
    ]
    :(select_table($table_expr, $(QuoteNode(verb)), $(QuoteNode(specs))))
end

function selected_columns(columns, specs)
    selected = Pair{Symbol,Union{Nothing,Symbol}}[]
    for (i, (exclude, source, alias)) in enumerate(specs)
        if exclude
            i == 1 && append!(selected, (col => nothing for col in columns))
            isnothing(source) ? empty!(selected) : filter!(p -> first(p) !== source, selected)
        elseif isnothing(source)
            seen = Set(first(p) for p in selected)
            append!(selected, (col => nothing for col in columns if col ∉ seen))
        elseif isnothing(alias)
            any(p -> first(p) === source, selected) || push!(selected, source => nothing)
        else
            (source => alias) in selected && continue
            # An explicit alias replaces an implicit selection at its original position.
            pos = findfirst(==(source => nothing), selected)
            isnothing(pos) ? push!(selected, source => alias) : (selected[pos] = source => alias)
        end
    end
    [source => something(alias, source) for (source, alias) in selected]
end

function renamed_columns(columns, specs)
    aliases = Dict{Symbol,Symbol}()
    for (_, source, alias) in specs
        haskey(aliases, source) && throw(ArgumentError("column renamed more than once: $source"))
        aliases[source] = alias
    end
    [source => get(aliases, source, source) for source in columns]
end

function select_table(table, verb, specs)
    df, keys = plain_table(table), group_keys(table)
    columns = propertynames(df)
    available = Set(columns)
    for (_, source, _) in specs
        isnothing(source) || source in available || throw(ArgumentError("unknown column: $source"))
    end

    projection = verb === :rename ? renamed_columns(columns, specs) : selected_columns(columns, specs)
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
    allunique(last(p) for p in projection) || throw(ArgumentError("duplicate output column name in $verb"))
    # An N×0 projection would silently become 0×0 and make a subsequent count() wrong.
    isempty(projection) && nrow(df) > 0 && throw(ArgumentError("DataFrames cannot retain rows without columns"))
    regroup(select(df, projection), outkeys, drop_policy(table))
end
