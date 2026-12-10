//! 与 R 对齐的展示列和基准入口；不参与事件判定。
use dplyr::Frame;
use polars::prelude::*;
use std::{env, time::Instant};

pub(super) fn label_events(info: Frame) -> PolarsResult<DataFrame> {
    let mut info = info.collect()?;
    let labels: Vec<_> =
        info.column("days")?.f64()?.into_no_null_iter().map(|d| format!("{d:.1} days")).collect();
    info.with_column(Column::new("label_days".into(), labels))?;
    let date = (col("date_beg") * lit(1000)).cast(DataType::Datetime(TimeUnit::Milliseconds, None));
    info.lazy().with_column(date.dt().strftime("%Y.%m.%d").alias("group_name")).collect()?.select([
        "group",
        "group_name",
        "date_beg",
        "date_end",
        "days",
        "label_days",
        "Q_min",
        "Q_max",
        "Q_mean",
    ])
}

// 输入、预热及写出均不计时；每次划分耗时（秒）供 R 对照脚本读取。
pub(super) fn run() -> dplyr::Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    let [input, prefix, runs, q_min, q_peak, pad] = args.as_slice() else {
        return Err(
            "usage: flood_divide input.csv output_prefix runs Q_min Q_peak extend_seconds".into()
        );
    };
    let data = dplyr::fread(input)?.collect()?;
    let (q_min, q_peak, pad) = (q_min.parse()?, q_peak.parse()?, pad.parse()?);
    let run = || super::flood_divide(&data, q_min, q_peak, pad);
    let (detail, info) = run()?;
    for _ in 0..runs.parse::<usize>()? {
        let start = Instant::now();
        let result = run()?;
        println!("{:.9}", start.elapsed().as_secs_f64());
        drop(result);
    }
    dplyr::fwrite(detail, format!("{prefix}-data.csv"))?;
    dplyr::fwrite(info, format!("{prefix}-info.csv"))?;
    Ok(())
}
