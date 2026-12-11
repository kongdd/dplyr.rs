using DataFrames: flatten

function text_columns_expr(table, verb, args)
    allowed = verb === :separate ? (:sep, :extra, :remove) :
              verb === :unite ? (:sep, :remove) : (:sep,)
    positional, options = Any[], Dict{Symbol,Any}()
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

    sep = if haskey(options, :sep)
        options[:sep]
    elseif verb === :unite && length(positional) == 2
        "_"
    elseif length(positional) >= (verb === :separate_rows ? 2 : 3)
        pop!(positional)
    else
        throw(ArgumentError("$verb requires columns and a separator"))
    end
    sep = esc(sep)
    if verb === :separate_rows
        isempty(positional) && throw(ArgumentError("separate_rows requires at least one column selector"))
        specs = selection_specs(positional, verb)
        return :(separate_rows_table($table, $specs, $sep))
    end

    length(positional) == 2 || throw(ArgumentError("$verb expects two column arguments and one separator"))
    first_arg, second_arg = positional
    remove = esc(get(options, :remove, true))
    if verb === :unite
        name = QuoteNode(selection_name(first_arg))
        specs = selection_specs((second_arg,), verb)
        return :(unite_table($table, $name, $specs, $sep, $remove))
    end

    names = second_arg isa Expr && second_arg.head in (:tuple, :vect) ? second_arg.args : (second_arg,)
    outputs = Tuple(selection_name.(names))
    !isempty(outputs) && allunique(outputs) || throw(ArgumentError("separate requires distinct output names"))
    specs = selection_specs((first_arg,), verb)
    extra = esc(get(options, :extra, "merge"))
    :(separate_table($table, $specs, $(QuoteNode(outputs)), $sep, $extra, $remove))
end

function text_projection(table, df, inputs, outputs, remove)
    remove isa Bool || throw(ArgumentError("remove must be a Boolean"))
    # A text verb may use grouping columns without removing or overwriting them.
    kept = remove ? setdiff(propertynames(df), setdiff(inputs, group_keys(table))) : propertynames(df)
    isdisjoint(kept, outputs) || throw(ArgumentError("output name conflicts with a retained column"))
    select(df, kept)
end

function check_split_separator(sep)
    sep isa Union{AbstractString,Char,Regex} || throw(ArgumentError("split separator must be a string, character, or regex"))
end

function separate_table(table, specs, outputs, sep, extra, remove)
    check_split_separator(sep)
    extra isa AbstractString && extra in ("merge", "drop", "warn") ||
        throw(ArgumentError("extra must be \"merge\", \"drop\", or \"warn\""))
    df = plain_table(table)
    inputs = selection_columns(df, specs)
    length(inputs) == 1 || throw(ArgumentError("separate requires exactly one input column"))
    out = text_projection(table, df, inputs, outputs, remove)
    n = length(outputs)
    columns = [Vector{Union{Missing,String}}(missing, nrow(df)) for _ in outputs]
    # A split limit retains the original remainder, including any regex matches.
    limit = extra == "merge" ? n : n + 1
    overflow = false
    for (i, value) in enumerate(df[!, only(inputs)])
        ismissing(value) && continue
        value isa AbstractString || throw(ArgumentError("separate requires strings or missing values"))
        parts = split(value, sep; keepempty=true, limit)
        overflow |= length(parts) > n
        for j in 1:min(n, length(parts))
            columns[j][i] = parts[j]
        end
    end
    extra == "warn" && overflow && @warn "Dropping extra split parts in separate"
    for (name, column) in zip(outputs, columns)
        out[!, name] = column
    end
    regroup_like(out, table)
end

function unite_table(table, name, specs, sep, remove)
    sep isa Union{AbstractString,Char} || throw(ArgumentError("unite separator must be a string or character"))
    df = plain_table(table)
    inputs = selection_columns(df, specs)
    isempty(inputs) && throw(ArgumentError("unite requires at least one input column"))
    out = text_projection(table, df, inputs, (name,), remove)
    out[!, name] = map(eachrow(select(df, inputs; copycols=false))) do row
        values = skipmissing(row)
        isempty(values) ? missing : join(values, sep)
    end
    regroup_like(out, table)
end

function separate_rows_table(table, specs, sep)
    check_split_separator(sep)
    df = DataFrame(plain_table(table); copycols=false)
    columns = selection_columns(df, specs)
    isempty(columns) && throw(ArgumentError("separate_rows requires at least one input column"))
    for name in columns
        df[!, name] = [x isa AbstractString ? split(x, sep; keepempty=true) : (x,) for x in df[!, name]]
    end
    # flatten zips equal-length parts of each source row; it never cross-joins them.
    regroup_like(flatten(df, columns), table)
end
