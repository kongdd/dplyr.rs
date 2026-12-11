#[path = "../../../flood_divide.rs"]
mod flood;

use extendr_api::prelude::*;
use polars::prelude::*;

fn whole_seconds(x: f64) -> bool {
    x.fract() == 0.0 && x >= i64::MIN as f64 && x < i64::MAX as f64
}

fn observations(name: &str, values: &[f64]) -> Column {
    Float64Chunked::from_iter_options(
        name.into(),
        values.iter().map(|&x| (!x.is_nan()).then_some(x)),
    )
    .into_column()
}

fn numeric(table: &DataFrame, name: &str) -> PolarsResult<Robj> {
    let column = table.column(name)?.cast(&DataType::Float64)?;
    let values = column.f64()?.iter().map(|x| x.map_or_else(Rfloat::na, Rfloat::from));
    Ok(Doubles::from_values(values).into())
}

fn compute(
    time: &[f64],
    flow: &[f64],
    rain: Option<&[f64]>,
    q_min: f64,
    q_peak: f64,
    pad: f64,
) -> PolarsResult<List> {
    let n = time.len();
    polars_ensure!(n <= i32::MAX as usize, ComputeError: "too many observation rows");
    polars_ensure!(time.iter().copied().all(whole_seconds), ComputeError: "time must contain non-missing whole Unix seconds");
    polars_ensure!(whole_seconds(pad) && pad >= 0.0, ComputeError: "extend must be nonnegative and represent whole seconds");
    polars_ensure!(q_min.is_finite() && q_peak.is_finite(), ComputeError: "thresholds must be finite");

    let mut columns = vec![
        Int64Chunked::from_iter_values("time".into(), time.iter().map(|&t| t as i64)).into_column(),
        observations("Q_obs", flow),
        Int32Chunked::from_iter_values("row".into(), 1..=n as i32).into_column(),
    ];
    if let Some(rain) = rain {
        columns.push(observations("P", rain));
    }
    let (detail, info) =
        flood::flood_divide(&DataFrame::new(n, columns)?, q_min, q_peak, pad as i64)?;
    let summary = ["group", "date_beg", "date_end", "days", "Q_min", "Q_max", "Q_mean"]
        .into_iter()
        .map(|name| Ok((name, numeric(&info, name)?)))
        .collect::<PolarsResult<Vec<_>>>()?;
    Ok(list!(
        row = Integers::from_values(detail.column("row")?.i32()?.into_no_null_iter()),
        group = numeric(&detail, "group")?,
        info = List::from_pairs(summary)
    ))
}

#[extendr]
fn flood_indices(
    time: &[f64],
    flow: &[f64],
    rain: Option<&[f64]>,
    q_min: f64,
    q_peak: f64,
    pad: f64,
) -> List {
    compute(time, flow, rain, q_min, q_peak, pad)
        .unwrap_or_else(|err| list!(error = err.to_string()))
}

extendr_module! {
    mod floodr;
    fn flood_indices;
}
