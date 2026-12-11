using DataFrames: describe, ncol, rename!

function inspect_expr(table, verb, args)
    if verb === :summary
        return :(summary_table($table, $(selection_specs(args, verb))))
    end
    verb in (:clean_names, :glimpse) || throw(ArgumentError("unsupported verb: $verb"))
    option, default = verb === :clean_names ? (:case, "snake_case") : (:width, 80)
    length(args) <= 1 || throw(ArgumentError("$verb expects at most one $option argument"))
    value = isempty(args) ? default : only(args)
    if Meta.isexpr(value, :kw, 2)
        key, value = value.args
        key === option || throw(ArgumentError("unknown $verb option: $key"))
    end
    verb === :clean_names ? :(clean_names_table($table, $(esc(value)))) :
                           :(glimpse_table(stdout, $table, $(esc(value))))
end

function clean_column_name(name, camel)
    text = Base.Unicode.normalize(name; stripmark=true)
    occursin(r"^[[:upper:]%#\s]+$", text) && (text = lowercase(text))
    text = replace(text, '%' => "Percent", '#' => "Number")
    if !camel
        text = lowercase(replace(text, r"(?<=\p{Ll})(?=\p{Lu})" => "_"))
    end
    words = split(text, r"""[\s._/\\:*?"'<>|!,@$^\[\]{}-]+"""; keepempty=false)
    camel ? lowercasefirst(join(uppercasefirst(word) for word in words)) : join(words, "_")
end

function clean_names_table(table, style)
    style isa AbstractString && style in ("snake_case", "camelCase") ||
        throw(ArgumentError("clean_names case must be \"snake_case\" or \"camelCase\""))
    grouped = table isa GroupedDataFrame
    df = grouped ? parent(table) : table
    camel = style == "camelCase"
    new_names = [clean_column_name(name, camel) for name in names(df)]
    out = rename!(DataFrame(df), new_names; makeunique=true)
    grouped || return out
    # Reuse the original keys to keep any subset and ordering of the groups.
    indices = Int.(indexin(groupcols(table), propertynames(df)))
    new_keys = propertynames(out)[indices]
    groupby(out, new_keys; sort=false)[[Tuple(key) for key in keys(table)]]
end

function print_prefix(io, text, width)
    prefix = first(text, width)
    print(io, prefix)
    width - length(prefix)
end

function glimpse_column(io, label, values, width)
    remaining = print_prefix(io, label, width)
    if remaining > 0
        for (i, value) in enumerate(values)
            i > 1 && (remaining = print_prefix(io, ", ", remaining))
            remaining == 0 && break
            text = value isa AbstractString ? value : sprint(print, value)
            remaining = print_prefix(io, text, remaining)
            remaining == 0 && break
        end
    end
    println(io)
end

function glimpse_table(io, table, width)
    width isa Integer && !(width isa Bool) && width >= 0 ||
        throw(ArgumentError("glimpse width must be a nonnegative integer"))
    grouped = table isa GroupedDataFrame
    df = grouped ? parent(table) : table
    groups = grouped ? table : (table,)
    println(io, "Rows: ", sum(nrow, groups; init=0))
    println(io, "Columns: ", ncol(df))
    grouped && println(io, "Groups: ", join(groupcols(table), ", "), " [", length(table), "]")
    for (name, col) in pairs(eachcol(df))
        label = rpad(".$name", 15) * rpad(eltype(col), 15)
        values = Iterators.flatten(group[!, name] for group in groups)
        glimpse_column(io, label, values, width)
    end
    nothing
end

function summary_table(table, specs)
    # Pool active rows rather than computing one summary per group.
    df = plain_table(table)
    columns = isempty(specs) ? propertynames(df) : selection_columns(df, specs)
    values = [df[!, col] for col in columns]
    numeric = Bool[eltype(col) <: Union{Missing,Real} && any(!ismissing, col) for col in values]
    stats = describe(df, :min, :q25, :median, :mean, :q75, :max; cols=columns[numeric])
    out = DataFrame(column=String.(columns))
    for (source, dest) in ((:min, :min), (:q25, :q1), (:median, :median),
                           (:mean, :mean), (:q75, :q3), (:max, :max))
        data = stats[!, source]
        column = Vector{Union{Nothing,eltype(data)}}(nothing, length(columns))
        column[numeric] = data
        out[!, dest] = column
    end
    missing_counts = [count(ismissing, col) for col in values]
    totals = length.(values)
    out.non_missing_values = totals .- missing_counts
    out.missing_values = missing_counts
    out.total_values = totals
    out.unique_values = [length(Set(skipmissing(col))) for col in values]
    out
end
