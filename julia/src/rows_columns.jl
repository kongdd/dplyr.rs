using DataFrames: columnindex, dropmissing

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

function relocate_specs(df, args)
    # Literal names can share a read-only plan, independent of the input schema.
    if all(a -> (a isa Symbol && a !== :(:)) || a isa String, args)
        return QuoteNode(unique!(Symbol[selection_name(a) for a in args]))
    end
    :(selection_columns($df, $(selection_specs(args, :relocate))))
end

function relocate_expr(table, df, args)
    cols, anchor, after = [], nothing, false
    for arg in args
        if Meta.isexpr(arg, :kw, 2)
            key, value = arg.args
            key in (:before, :after) || throw(ArgumentError("unknown relocate option: $key"))
            isnothing(anchor) || throw(ArgumentError("relocate accepts only one of before and after"))
            value === :nothing && continue
            # Match the selector list type so anchors reuse the same compiled parser.
            anchor, after = relocate_specs(df, Any[value]), key === :after
        else
            push!(cols, arg)
        end
    end
    isempty(cols) && throw(ArgumentError("relocate expects at least one column selector"))
    :(relocate_table($table, $df, $(relocate_specs(df, cols)), $anchor, $after))
end

function relocate_table(table, df, cols, anchor, after)
    function index(c)
        i = columnindex(df, c)
        iszero(i) && throw(ArgumentError("unknown column: $c"))
        i
    end

    # Anchors refer to the original order, even when they also move.
    start = if isnothing(anchor) || isempty(anchor)
        after ? ncol(df) + 1 : 1
    else
        after ? maximum(index, anchor) + 1 : minimum(index, anchor)
    end

    # Build [moved, prefix, suffix] in one buffer, then swap the first two blocks.
    order = Vector{Int}(undef, ncol(df))
    picked = falses(length(order))
    prefix = start - 1
    for (i, c) in enumerate(cols)
        j = index(c)
        order[i] = j
        picked[j] = true
        prefix -= j < start
    end
    k = length(cols)
    for j in eachindex(picked)
        picked[j] && continue
        k += 1
        order[k] = j
    end
    prefix > 0 && circshift!(view(order, 1:prefix+length(cols)), prefix)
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
