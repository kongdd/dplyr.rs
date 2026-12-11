using DataFrames: GroupedDataFrame, groupcols, metadata, metadata!

plain_table(df::AbstractDataFrame) = df
function plain_table(g::GroupedDataFrame)
    # A DataFrames group view may exclude rows (skipmissing or a subset of groups).
    ids = groupindices(g)
    any(ismissing, ids) ? view(parent(g), findall(!ismissing, ids), :) : parent(g)
end

group_keys(::AbstractDataFrame) = Symbol[]
group_keys(g::GroupedDataFrame) = groupcols(g)
drop_policy(::AbstractDataFrame) = true
drop_policy(g::GroupedDataFrame) = metadata(parent(g), "dplyr.drop", true)

function regroup(df, keys, drop)
    isempty(keys) && return df
    if metadata(df, "dplyr.drop", true) != drop
        df = DataFrame(df; copycols=false)  # Do not set metadata on the caller's table.
        metadata!(df, "dplyr.drop", drop; style=:note)
    end
    groupby(df, keys; sort=true)
end

function group_table(table, df, columns; add::Bool=false, drop::Bool=drop_policy(table))
    keys = add ? union(group_keys(table), columns) : columns
    regroup(df, keys, drop)
end

function counted_table(table, df, added; drop=drop_policy(table), options...)
    keys = group_keys(table)
    out = count_rows(df, keys, added; drop, options...)
    regroup(out, keys, drop_policy(table))
end

function table_summary(table, plan)
    df, keys = plain_table(table), group_keys(table)
    isempty(keys) && return _run(df, plan...)
    isdisjoint(keys, plan.outputs) || throw(ArgumentError("summary name conflicts with a grouping column"))
    inputs = union(plan.inputs, keys)
    groups = [Step(12, findfirst(==(k), inputs) - 1, 0, 0) for k in keys]
    _run(df, inputs, vcat(groups, plan.steps), vcat(keys, plan.outputs))
end

# Rebind the table once per verb: callers may supply an expression, not just a variable.
function table_query(input, calls)
    table = gensym(:table)
    body = Expr(:block)
    for call in calls
        Meta.isexpr(call, :call) || throw(ArgumentError("expected a table verb: $call"))
        verb, args = first(call.args), ordered_args(call.args[2:end])
        step = if verb in (:group_by, :count)
            group_expr(table, verb, args)
        elseif verb === :ungroup && isempty(args)
            :(plain_table($table))
        elseif verb in (:select, :rename)
            select_expr(table, verb, args)
        elseif verb === :filter
            k, col, value = filter_parts(call)
            filtered = :(_before_mutate(plain_table($table), $(getfield(Base, comparisons[k])), $(QuoteNode(col)), $value))
            :(regroup($filtered, group_keys($table), drop_policy($table)))
        elseif verb in (:mutate, :summarise) && any(a -> is_call(a, :across), args)
            result = across_expr(:(plain_table($table)), :(group_keys($table)), verb, args)
            verb === :mutate ? :(regroup($result, group_keys($table), drop_policy($table))) : result
        elseif verb === :mutate && !isempty(args)
            mutations = map(mutation, args)
            :(regroup(mutate_columns!(DataFrame(plain_table($table)), group_keys($table), [$(mutations...)]),
                      group_keys($table), drop_policy($table)))
        elseif verb === :summarise
            :(table_summary($table, $(QuoteNode(plan(call)))))
        else
            throw(ArgumentError("unsupported table verb: $call"))
        end
        push!(body.args, :($table = $step))
    end
    :(let $table = $input; $body; $table end)
end

function group_expr(table, verb, args)
    columns, options, computed = Symbol[], Expr[], Expr[]
    allowed = verb === :count ? (:wt, :sort, :name, :drop) : (:add, :drop)
    seen = Set{Symbol}()
    for arg in args
        if arg isa Symbol
            arg in columns || push!(columns, arg)
            continue
        end
        (Meta.isexpr(arg, :kw, 2) || Meta.isexpr(arg, :(=), 2)) || throw(ArgumentError("expected column or option in $verb: $arg"))
        k, v = arg.args
        if !(k in allowed)
            rhs = v isa Symbol ? :(identity($v)) : v
            push!(computed, mutation(Expr(:kw, k, rhs)))
            k in columns || push!(columns, k)
            continue
        end
        k in seen && throw(ArgumentError("repeated $verb option: $k"))
        push!(seen, k)
        if k === :wt
            v isa Symbol || throw(ArgumentError("wt must name a column"))
            value = v === :nothing ? nothing : QuoteNode(v)
        elseif k === :name && v isa String
            value = QuoteNode(Symbol(v))
        else
            value = esc(v)
        end
        push!(options, Expr(:kw, k, value))
    end
    f = verb === :count ? :counted_table : :group_table
    df = :(plain_table($table))
    # Computed grouping keys are evaluated on the ungrouped input, even after group_by.
    isempty(computed) || (df = :(mutate_columns!(DataFrame($df), Symbol[], [$(computed...)])))
    Expr(:call, f, Expr(:parameters, options...), table, df, QuoteNode(columns))
end
