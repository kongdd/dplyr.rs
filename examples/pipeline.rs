use dplyr::{PolarsResult, R, data_table, dt};

fn main() -> PolarsResult<()> {
    let data = data_table!(
        site = ["B", "A", "A", "B", "C"],
        Q = [Some(1.0), Some(5.0), None, Some(f64::NAN), Some(9.0)],
    )?;
    let q_min = 2.0;

    let result = R! {
        data.clone() |>
            filter(Q > @q_min) |>
            mutate(Q2 = Q * 2, Q3 = Q2 + 1) |>
            group_by(site) |>
            summarise(n = n(), Q_max = max(Q, na_rm = true),
                      Q3_mean = mean(Q3, na_rm = true)) |>
            collect()
    }?;
    println!("dplyr pipeline:\n{result}");

    let result = R! {
        dt!(data, Q > @q_min, [Q_max = max(Q, na_rm = true)], by = site) |>
            mutate(Q_max2 = Q_max * 2) |>
            arrange(desc(Q_max)) |>
            collect()
    }?;
    println!("data.table + pipeline:\n{result}");
    Ok(())
}
