const INVENTORY_DAYS = 90
const INVENTORY_PATHS = 256

function read_inventory(path)
    demand = read(path)
    skus, rest = divrem(length(demand), INVENTORY_DAYS * INVENTORY_PATHS)
    skus > 0 && rest == 0 || error("invalid inventory fixture size")
    DataFrame(sku=repeat(1:skus; inner=INVENTORY_DAYS * INVENTORY_PATHS), demand=demand;
              copycols=false)
end

function inventory_metrics(demand::AbstractMatrix{UInt8}, reorder::Int, lot::Int)
    lost_units = cost = 0
    days, paths = axes(demand)
    for path in paths
        stock = 120
        due_today = due_tomorrow = due_in_two_days = 0
        @inbounds for day in days
            balance = stock + due_today - Int(demand[day, path])
            stock = max(balance, 0)
            lost = max(-balance, 0)
            lost_units += lost
            # After today's receipt, only the next two arrivals count toward inventory position.
            order = stock + due_tomorrow + due_in_two_days <= reorder
            due_today, due_tomorrow, due_in_two_days = due_tomorrow, due_in_two_days, ifelse(order, lot, 0)
            cost += stock + 20 * lost + 35 * order
        end
    end
    (; lost_units, cost)
end

function inventory_policy(demand::AbstractVector{UInt8})
    data = demand isa Vector{UInt8} ? demand : collect(demand)
    paths = reshape(data, INVENTORY_DAYS, INVENTORY_PATHS)
    units = sum(data)
    best_cost = typemax(Int)
    point = quantity = lost = 0
    for reorder in 40:10:120, lot in (40, 60, 80)
        result = inventory_metrics(paths, reorder, lot)
        if 50 * result.lost_units < units && result.cost < best_cost
            best_cost = result.cost
            point, quantity, lost = reorder, lot, result.lost_units
        end
    end
    point != 0 || error("no replenishment policy meets the fill-rate target")
    Ref((reorder_point=point, order_quantity=quantity, loss_rate=lost / units, total_cost=best_cost))
end

inventory_table(out) = hcat(select(out, :sku), DataFrame(out.policy))

function check_inventory()
    demand = reshape(UInt8[70, 40, 40, 20, 95], :, 1)
    @assert inventory_metrics(demand, 60, 50) == (lost_units=45, cost=1095)
end
