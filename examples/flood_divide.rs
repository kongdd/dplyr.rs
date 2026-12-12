//! 单站洪水划分：time 为升序 UTC Unix 秒，Q_obs 为流量，P（可选）为降水。
use dplyr::{DataFrameExt, Frame, R, semi_join, slice_ranges};
use polars::prelude::*;

fn extend_windows(peaks: Frame, pad: i64) -> PolarsResult<DataFrame> {
    polars_ensure!(pad >= 0, ComputeError: "extension must be nonnegative");
    R! {
        peaks |>
            select(date_beg, date_end) |>
            mutate(date_beg = offset(date_beg, @(-pad)), date_end = offset(date_end, @pad)) |>
            collect()
    }
}

fn event_info(obs: Frame) -> Frame {
    R! {
        obs |>
            mutate(group = gap_id(time, 2 * 86400)) |>
            group_by(group) |>
            summarise(date_beg = first(time), date_end = last(time),
                      Q_min = min(Q_obs, na_rm = true), Q_max = max(Q_obs, na_rm = true),
                      Q_mean = mean(Q_obs, na_rm = true))
    }
}

pub(crate) fn flood_divide(
    data: &DataFrame,
    q_min: f64,
    q_peak: f64,
    pad: i64,
) -> PolarsResult<(DataFrame, DataFrame)> {
    R! {
        let by = ("time", "date_beg", "date_end");
        let obs = data.select(["time", "Q_obs"])?;
        windows <- obs |>
            filter(Q_obs > @q_min) |>
            event_info() |>
            filter(Q_max > @q_peak) |>
            extend_windows(pad);

        // 扩展洪峰窗口后重新分组。汇总只用入选观测，明细取最终区间内的所有行。
        let selected = slice_ranges!(obs, windows, by)?;
        info <- selected |>
            event_info() |>
            mutate(group_name = format(as_datetime(date_beg), "%Y.%m.%d"),
                   days = (date_end - date_beg) / 86400,
                   label_days = sprintf("%.1f days", days)) |>
            select(group, group_name, date_beg, date_end, days, label_days, Q_min, Q_max, Q_mean) |>
            collect();
        let intervals = info.select(["date_beg", "date_end", "group", "group_name"])?;
        let detail = slice_ranges!(data, intervals, by)?;
        if !detail.has_name("P") {
            return Ok((detail, info));
        }

        wet <- detail |>
            group_by(group) |>
            summarise(rain = sum(P, na_rm = true)) |>
            filter(rain > 1 | is_na(rain)) |>
            collect();

        (semi_join!(detail, wet, "group")?, semi_join!(info, wet, "group")?)
    }
}

// 输入、预热及写出均不计时；每次划分耗时（秒）供 R 对照脚本读取。
#[allow(dead_code, reason = "语言绑定按模块复用本文件，不调用命令行入口")]
fn main() -> dplyr::Result<()> {
    use std::{env, time::Instant};

    let args: Vec<_> = env::args().skip(1).collect();
    let [input, prefix, runs, q_min, q_peak, pad] = args.as_slice() else {
        return Err(
            "usage: flood_divide input.csv output_prefix runs Q_min Q_peak extend_seconds".into()
        );
    };
    let data = dplyr::fread(input)?.collect()?;
    let (q_min, q_peak, pad) = (q_min.parse()?, q_peak.parse()?, pad.parse()?);
    let run = || flood_divide(&data, q_min, q_peak, pad);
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
