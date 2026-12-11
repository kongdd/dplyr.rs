using DataFrames: dropmissing

rows_selectors(args, verb) = selection_specs(isempty(args) ? (:(:),) : args, verb)

function rows_columns_expr(table, verb, args)
    if verb === :head
        length(args) <= 1 || throw(ArgumentError("head expects at most one row count"))
        return :(head_table($table, $(isempty(args) ? 6 : esc(only(args)))))
    end

    df = gensym(:df)
    step = if verb === :drop_missing
        specs = rows_selectors(args, verb)
        :(regroup_like(dropmissing($df, selection_columns($df, $specs)), $table))
    elseif verb === :fill_missing
        isempty(args) && throw(ArgumentError("fill_missing expects columns followed by a direction: \"up\" or \"down\""))
        specs = rows_selectors(args[1:end-1], verb)
        :(fill_missing_table($table, $df, $specs, $(esc(last(args)))))
    elseif verb === :pull
        length(args) == 1 || throw(ArgumentError("pull expects one column name or position"))
        col = only(args)
        index = col isa Integer ? col : QuoteNode(selection_name(col))
        :($df[:, $index])
    elseif verb === :relocate
        relocate_expr(table, df, args)
    else
        throw(ArgumentError("unsupported verb: $verb"))
    end
    :(let $df = plain_table($table); $step end)
end

function fill_missing_column!(column, down)
    last_value = missing
    rows = down ? eachindex(column) : Iterators.reverse(eachindex(column))
    for i in rows
        value = column[i]
        if ismissing(value)
            ismissing(last_value) || (column[i] = last_value)
        else
            last_value = value
        end
    end
end

function fill_missing_table(table, df, specs, direction)
    direction isa AbstractString && direction in ("up", "down") ||
        throw(ArgumentError("fill_missing direction must be \"up\" or \"down\""))
    columns = setdiff(selection_columns(df, specs), group_keys(table))
    out = regroup_like(DataFrame(df), table)
    for group in (out isa GroupedDataFrame ? out : (out,)), col in columns
        fill_missing_column!(group[!, col], direction == "down")
    end
    out
end

function relocate_expr(table, df, args)
    cols, anchor, after = [], nothing, false
    for arg in args
        if Meta.isexpr(arg, :kw, 2)
            key, value = arg.args
            key in (:before, :after) || throw(ArgumentError("unknown relocate option: $key"))
            isnothing(anchor) || throw(ArgumentError("relocate accepts only one of before and after"))
            value === :nothing && continue
            anchor, after = selection_specs((value,), :relocate), key === :after
        else
            push!(cols, arg)
        end
    end
    isempty(cols) && throw(ArgumentError("relocate expects at least one column selector"))
    :(relocate_table($table, $df, $(selection_specs(cols, :relocate)), $anchor, $after))
end

function relocate_table(table, df, specs, anchor, after)
    columns, moved = propertynames(df), selection_columns(df, specs)
    targets = isnothing(anchor) ? Symbol[] : selection_columns(df, anchor)
    if isempty(targets)
        order = vcat(moved, setdiff(columns, moved))
    else
        # TidierData moves multiple anchor columns together at the first anchor's position.
        rest = setdiff(columns, moved, targets)
        i = findfirst(==(first(targets)), columns)
        prefix = count(in(rest), view(columns, 1:(i - 1)))
        targets = setdiff(targets, moved)
        block = after ? vcat(targets, moved) : vcat(moved, targets)
        order = vcat(rest[1:prefix], block, rest[(prefix + 1):end])
    end
    regroup_like(select(df, order), table)
end

function head_table(table, n)
    n isa Integer && !(n isa Bool) && n >= 0 || throw(ArgumentError("head expects a nonnegative integer"))
    table isa GroupedDataFrame || return first(table, n)
    rows = Int[]
    for group in table
        indices = group_rows(group)
        append!(rows, Iterators.take(indices, min(n, length(indices))))
    end
    regroup_like(parent(table)[rows, :], table)
end
