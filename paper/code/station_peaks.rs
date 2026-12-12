//! Compare the dplyr and Polars forms of the station query in Paper.typ.
use dplyr::{fread, fwrite, DataFrame, PolarsResult, R};
use polars::prelude::{col, lit, IntoLazy, SortMultipleOptions};
use std::{env, hint::black_box, time::Instant};

fn peaks(data: DataFrame, level: i64) -> PolarsResult<DataFrame> {
    R! {
        data |>
            group_by(site, year) |>
            summarise(peak = max(flow), low = min(flow)) |>
            filter(peak >= @level) |>
            arrange(site, year) |>
            collect()
    }
}

fn polars_peaks(data: DataFrame, level: i64) -> PolarsResult<DataFrame> {
    data.lazy()
        .group_by([col("site"), col("year")])
        .agg([col("flow").max().alias("peak"), col("flow").min().alias("low")])
        .filter(col("peak").gt_eq(lit(level)))
        .sort(["site", "year"], SortMultipleOptions::default())
        .collect()
}

fn main() -> PolarsResult<()> {
    let [input, output]: [String; 2] = env::args()
        .skip(1)
        .collect::<Vec<_>>()
        .try_into()
        .expect("usage: station_peaks input.csv output.csv");
    let data = fread(input)?.collect()?;
    let result = peaks(data.clone(), 990)?;
    assert_eq!(result, polars_peaks(data.clone(), 990)?);
    fwrite(result, output)?;

    // Both queries own a shallow clone. Alternate their order after warm-up.
    let queries = [("dplyr", peaks as fn(_, _) -> _), ("polars", polars_peaks)];
    for i in 0..42 {
        for j in 0..2 {
            let (name, query) = queries[(i + j) % 2];
            let input = data.clone();
            let start = Instant::now();
            let out = query(input, 990)?;
            let ns = start.elapsed().as_nanos();
            black_box(out);
            println!("{i},{name},{ns}");
        }
    }
    Ok(())
}
