using DataFrames: stack, unstack

function pivot_longer_table(table, selectors; names_to=:variable, values_to=:value, values_drop_na::Bool=false)
    df = plain_table(table)
    columns = selection_columns(df, selectors)
    ids = setdiff(propertynames(df), columns)
    out = stack(df, columns, ids; variable_name=names_to, value_name=values_to)
    values_drop_na && (out = out[findall(!ismissing, out[!, values_to]), :])
    regroup(out, intersect(group_keys(table), ids), drop_policy(table))
end

function pivot_wider_table(table, name_selectors, value_selectors; id_cols=nothing, values_fill=missing)
    df = plain_table(table)
    names_from = selection_columns(df, name_selectors)
    values = selection_columns(df, value_selectors)
    length(names_from) == 1 || throw(ArgumentError("pivot_wider requires one names_from column"))
    isempty(values) && throw(ArgumentError("pivot_wider requires at least one values_from column"))
    from = only(names_from)
    from in values && throw(ArgumentError("names_from and values_from must be disjoint"))
    measures = [from; values]
    ids = isnothing(id_cols) ? setdiff(propertynames(df), measures) : selection_columns(df, id_cols)
    isdisjoint(ids, measures) || throw(ArgumentError("id_cols must exclude names_from and values_from"))

    parts = map(values) do value
        label = length(values) == 1 ? string : key -> string(key, '_', value)
        unstack(df, ids, from, value; fill=values_fill, renamecols=label)
    end
    # The same keys go into every unstack, so first-seen row order agrees across measures.
    out = hcat(first(parts), (part[!, Not(ids)] for part in Iterators.drop(parts, 1))...; copycols=false)
    regroup(out, intersect(group_keys(table), ids), drop_policy(table))
end

function pivot_expr(table, verb, args)
    longer = verb === :pivot_longer
    allowed = longer ? (:cols, :names_to, :values_to, :values_drop_na) :
                       (:names_from, :values_from, :id_cols, :values_fill)
    options, positional = Dict{Symbol,Any}(), Any[]
    for arg in args
        if Meta.isexpr(arg, :kw, 2)
            key, value = arg.args
            key in allowed || throw(ArgumentError("unknown $verb option: $key"))
            haskey(options, key) && throw(ArgumentError("repeated $verb option: $key"))
            options[key] = value
        else
            push!(positional, arg)
        end
    end
    if longer
        if haskey(options, :cols)
            isempty(positional) || throw(ArgumentError("specify pivot_longer columns only once"))
            push!(positional, pop!(options, :cols))
        end
        isempty(positional) && push!(positional, :(:))
        selectors = selection_specs(positional, verb)
        names_to = QuoteNode(selection_name(get(options, :names_to, :variable)))
        values_to = QuoteNode(selection_name(get(options, :values_to, :value)))
        drop = esc(get(options, :values_drop_na, false))
        return :(pivot_longer_table($table, $selectors; names_to=$names_to, values_to=$values_to, values_drop_na=$drop))
    end

    isempty(positional) || throw(ArgumentError("pivot_wider requires keyword arguments"))
    all(haskey(options, key) for key in (:names_from, :values_from)) ||
        throw(ArgumentError("pivot_wider requires names_from and values_from"))
    from = selection_specs((options[:names_from],), verb)
    values = selection_specs((options[:values_from],), verb)
    ids = haskey(options, :id_cols) ? selection_specs((options[:id_cols],), verb) : nothing
    fill = esc(get(options, :values_fill, missing))
    :(pivot_wider_table($table, $from, $values; id_cols=$ids, values_fill=$fill))
end
