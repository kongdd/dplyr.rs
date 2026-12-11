using Statistics: mean as statistics_mean

abstract type ColumnOperand end

struct ColumnInput <: ColumnOperand
    index::Int
end

struct ColumnLiteral <: ColumnOperand
    value::Any
end

struct ColumnCall <: ColumnOperand
    f::Any
    args::Vector{ColumnOperand}
    rowwise::Bool
end

# Formula shape is data, not a type. Only the Julia kernels for each operation
# and its argument types specialize; there is no formula-specific row loop.
struct ColumnProgram <: Function
    root::ColumnCall
end

(p::ColumnProgram)(xs...) = evaluate_column(p.root, Any[xs...])

evaluate_column(x::ColumnInput, xs) = xs[x.index]
evaluate_column(x::ColumnLiteral, xs) = x.value
function evaluate_column(x::ColumnCall, xs)
    args = Any[evaluate_column(arg, xs) for arg in x.args]
    x.rowwise ? broadcast(x.f, args...) : x.f(args...)
end

# Compile only the closed subset of the already-lowered expression. In
# particular, don't evaluate interpolations, user functions or keyword arguments.
function column_operand(x, inputs, bindings)
    if x isa Symbol
        i = findfirst(==(x), inputs)
        return isnothing(i) ? nothing : ColumnInput(i)
    elseif x isa QuoteNode
        return ColumnLiteral(x.value)
    elseif x isa Union{Number,Char,String,Nothing,Missing}
        return ColumnLiteral(x)
    elseif Meta.isexpr(x, :escape, 1)
        name = only(x.args)
        name isa Symbol && name in (:missing, :nothing, :NaN, :Inf) || return nothing
        return ColumnLiteral(column_binding!(bindings, name))
    elseif !Meta.isexpr(x, :call) || isempty(x.args)
        return nothing
    end

    f, args = first(x.args), x.args[2:end]
    rowwise = f === :broadcast
    if rowwise
        isempty(args) && return nothing
        f = popfirst!(args)
        if Meta.isexpr(f, :escape, 1)
            name = only(f.args)
            name isa Symbol && name in row_calls || return nothing
            f = column_binding!(bindings, name)
        elseif f === :query_compare
            f = query_compare
        elseif f === :case_pick
            f = case_pick
        elseif !(any(g -> f === g, values(row_helpers)) || f === (&) || f === (|))
            return nothing
        end
    elseif Meta.isexpr(f, :escape, 1) && length(args) == 1
        name = only(f.args)
        name isa Symbol && name in (reductions..., :length, :skipmissing, :prod) || return nothing
        f = column_binding!(bindings, name)
    elseif f === :Ref && length(args) == 1 && Meta.isexpr(only(args), :escape, 1)
        name = only(only(args).args)
        name isa Symbol && name in comparisons || return nothing
        op = column_binding!(bindings, name)
        return ColumnCall(Ref, ColumnOperand[ColumnLiteral(op)], false)
    else
        return nothing
    end

    operands = ColumnOperand[]
    for arg in args
        operand = column_operand(arg, inputs, bindings)
        isnothing(operand) && return nothing
        push!(operands, operand)
    end
    ColumnCall(f, operands, rowwise)
end

function column_binding!(bindings, name)
    f = name === :mean ? statistics_mean : getfield(Base, name)
    bindings[name] = f
end

function column_program(body, inputs, fallback, kernel=nothing)
    bindings = Dict{Symbol,Any}()
    root = column_operand(body, inputs, bindings)
    root isa ColumnCall || return fallback
    program = QuoteNode(isnothing(kernel) ? ColumnProgram(root) : kernel)
    isempty(bindings) && return program
    # Only constant caller bindings can be baked into a program. A captured
    # local may change between mutations or groups, even if its value matches now.
    caller = esc(:(@__MODULE__))
    checks = [:($(Expr(:isdefined, esc(name))) && isconst($caller, $(QuoteNode(name))) &&
                $(esc(name)) === $(QuoteNode(value))) for (name, value) in bindings]
    guard = reduce((a, b) -> Expr(:&&, a, b), checks)
    :($choose_program($guard, $program, $fallback))
end

choose_program(valid, program, fallback) = valid && fieldcount(typeof(fallback)) == 0 ? program : fallback
