function nest_expr(table, verb, args)
    options, positional = Dict{Symbol,Any}(), Any[]
    labels, nests = Symbol[], Expr[]
    allowed = verb === :unnest_longer ? (:keep_empty, :indices_include) : (:names_sep,)
    for arg in args
        if Meta.isexpr(arg, :kw, 2) || Meta.isexpr(arg, :(=), 2)
            key, value = arg.args
            if verb === :nest && key !== :_by
                label = selection_name(key)
                label in labels && throw(ArgumentError("repeated nest output: $label"))
                push!(labels, label)
                push!(nests, selection_specs((value,), verb))
                continue
            end
            (verb === :nest ? key === :_by : key in allowed) ||
                throw(ArgumentError("unknown $verb option: $key"))
            haskey(options, key) && throw(ArgumentError("repeated $verb option: $key"))
            options[key] = value
        else
            push!(positional, arg)
        end
    end
    if verb === :nest
        isempty(positional) && !isempty(nests) || throw(ArgumentError("nest expects new_column = columns"))
        by = haskey(options, :_by) ? selection_specs((options[:_by],), verb) : nothing
        return :(nest_table($table, $(QuoteNode(labels)), $(Expr(:tuple, nests...)), $by))
    end

    isempty(positional) && throw(ArgumentError("$verb requires a column selector"))
    specs = selection_specs(positional, verb)
    if verb === :unnest_longer
        keep = esc(get(options, :keep_empty, false))
        indices = esc(get(options, :indices_include, nothing))
        return :(unnest_longer_table($table, $specs; keep_empty=$keep, indices_include=$indices))
    end
    sep = esc(get(options, :names_sep, "_"))
    :(unnest_wider_table($table, $specs; names_sep=$sep))
end

function nest_table(table, labels, specs, by_specs)
    df = plain_table(table)
    columns = map(spec -> selection_columns(df, spec), specs)
    any(isempty, columns) && throw(ArgumentError("each nest output must select at least one column"))
    ids = setdiff(propertynames(df), union(columns...))
    by = isnothing(by_specs) ? Symbol[] : selection_columns(df, by_specs)
    keys = group_keys(table)
    issubset(union(keys, by), ids) || throw(ArgumentError("nest cannot move grouping columns into a nested table"))
    isdisjoint(ids, labels) || throw(ArgumentError("nest output conflicts with a retained column"))

    groups = groupby(df, ids; sort=false)
    # Take the outer row and all nested slices from the same group numbering.
    rows = zeros(Int, length(groups))
    for (row, group) in enumerate(groupindices(groups))
        iszero(rows[group]) && (rows[group] = row)
    end
    out = df[rows, ids]
    for (label, cols) in zip(labels, columns)
        out[!, label] = DataFrame[group[:, cols] for group in groups]
    end
    if !isempty(by)
        out = out[sortperm(groupindices(groupby(out, by; sort=false))), :]
    end
    regroup_like(out, table)
end

longer_sequence(x) = (x,)
longer_sequence(::Missing) = ()
longer_sequence(x::Union{AbstractVector,Tuple}) = x
longer_sequence(x::AbstractDataFrame) = NamedTuple.(eachrow(x))

function longer_recycle(items, n)
    length(items) == n && return items
    isempty(items) ? fill(missing, n) : Iterators.take(Iterators.cycle(items), n)
end

function unnest_longer_table(table, specs; keep_empty=false, indices_include=nothing)
    keep_empty isa Bool || throw(ArgumentError("keep_empty must be true or false"))
    indices_include isa Union{Bool,Nothing} || throw(ArgumentError("indices_include must be true, false or nothing"))
    df = plain_table(table)
    columns = selection_columns(df, specs)
    index_names = indices_include === true ? [Symbol(col, "_id") for col in columns] : Symbol[]
    isdisjoint(index_names, propertynames(df)) || throw(ArgumentError("unnest_longer index name conflicts with an input column"))

    sequences = [map(longer_sequence, df[!, col]) for col in columns]
    sizes = fill(Int(keep_empty), nrow(df))
    for sequence in sequences, (row, items) in enumerate(sequence)
        sizes[row] = max(sizes[row], length(items))
    end
    rows = isempty(columns) ? axes(df, 1) : Int[row for (row, n) in enumerate(sizes) for _ in 1:n]
    out = df[rows, Not(columns)]
    for (col, sequence) in zip(columns, sequences)
        out[!, col] = collect(Iterators.flatten(map(longer_recycle, sequence, sizes)))
    end
    select!(out, propertynames(df))
    if !isempty(index_names)
        positions = Int[i for n in sizes for i in 1:n]
        for name in index_names
            out[!, name] = copy(positions)
        end
    end
    regroup_like(out, table)
end

wider_fields(x) = nothing
wider_fields(x::Union{AbstractDict,NamedTuple}) = pairs(x)
wider_fields(x::Pair) = (x,)
wider_fields(x::Union{AbstractArray,Tuple}) = enumerate(x)
wider_fields(x::AbstractDataFrame) = (name => x[!, name] for name in propertynames(x))

wider_positional(x) = x isa Union{AbstractArray,Tuple}

function unnest_wider_column!(out, col, cells, sep)
    names, seen = Symbol[], Set{Symbol}()
    values = Dict{Symbol,Vector{Any}}()
    has_dict = any(x -> x isa AbstractDict, cells)
    has_positions = !has_dict && any(wider_positional, cells)
    for (row, cell) in enumerate(cells)
        ismissing(cell) && continue
        positional = wider_positional(cell)
        fields = wider_fields(cell)
        if isnothing(fields)
            # TidierData allows scalar placeholders for dictionaries and singleton list cells.
            has_dict && continue
            has_positions || throw(ArgumentError("cannot unnest $col wider: unsupported cell type $(typeof(cell))"))
            fields, positional = enumerate((cell,)), true
        end
        empty!(seen)
        for (key, value) in fields
            name = isnothing(sep) && !positional ? Symbol(string(key)) : Symbol(col, something(sep, ""), string(key))
            name in seen && throw(ArgumentError("duplicate output name $name in row $row of $col"))
            push!(seen, name)
            column = get!(values, name) do
                hasproperty(out, name) && throw(ArgumentError("duplicate output column in unnest_wider: $name"))
                push!(names, name)
                fill!(Vector{Any}(undef, length(cells)), missing)
            end
            column[row] = value
        end
    end
    for name in names
        out[!, name] = map(identity, values[name])
    end
    out
end

function unnest_wider_table(table, specs; names_sep="_")
    names_sep isa Union{AbstractString,Nothing} || throw(ArgumentError("names_sep must be a string or nothing"))
    df = plain_table(table)
    columns = selection_columns(df, specs)
    out = select(df, Not(columns))
    for col in columns
        unnest_wider_column!(out, col, df[!, col], names_sep)
    end
    nrow(df) > 0 && isempty(propertynames(out)) &&
        throw(ArgumentError("DataFrames cannot retain rows without columns"))
    regroup(out, setdiff(group_keys(table), columns), drop_policy(table))
end
