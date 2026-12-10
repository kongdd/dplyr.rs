//! 单站洪水划分：time 为升序 UTC Unix 秒，Q_obs 为流量，P（可选）为降水。
mod flood;
use dplyr::{semi_join, slice_ranges, DataFrame, DataFrameExt, Frame, PolarsResult, R};
use flood::{extend_windows, label_events};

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

fn flood_divide(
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
            mutate(days = (date_end - date_beg) / 86400) |>
            label_events();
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

fn main() -> dplyr::Result<()> {
    flood::run()
}
