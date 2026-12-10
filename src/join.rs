use polars::prelude::*;

fn join(x: &DataFrame, y: &DataFrame, by: &str, how: JoinType) -> PolarsResult<DataFrame> {
    let key = [col(by)];
    let args = JoinArgs {
        nulls_equal: true,
        maintain_order: MaintainOrderJoin::LeftRight,
        ..JoinArgs::new(how)
    };
    x.clone().lazy().join(y.clone().lazy(), &key, &key, args).collect()
}

/// 按同名键保留左表匹配行，保序、不复制行；与 dplyr 一样，NA 匹配 NA。
pub fn semi_join(x: &DataFrame, y: &DataFrame, by: &str) -> PolarsResult<DataFrame> {
    join(x, y, by, JoinType::Semi)
}

/// 保留左表全部行；重复键展开，未匹配的右表列填 null。
pub fn join_left(x: &DataFrame, y: &DataFrame, by: &str) -> PolarsResult<DataFrame> {
    join(x, y, by, JoinType::Left)
}

/// 保留右表全部行；匹配行按左表顺序输出，随后追加右表未匹配行。
pub fn join_right(x: &DataFrame, y: &DataFrame, by: &str) -> PolarsResult<DataFrame> {
    join(x, y, by, JoinType::Right)
}

/// 从升序 Int64 坐标中选取闭区间内的行，并在左侧附上区间的指定列。
/// 区间按起点升序排列；两侧各扩展 pad，重叠时只取一次，归入首个匹配区间。
pub fn slice_ranges(
    x: &DataFrame,
    on: &str,
    ranges: &DataFrame,
    bounds: (&str, &str),
    pad: i64,
    labels: &[&str],
) -> PolarsResult<DataFrame> {
    let points = x.column(on)?.i64()?.rechunk();
    polars_ensure!(points.null_count() == 0, ComputeError: "coordinates must be non-null");
    let points = points.cont_slice()?;
    let starts = ranges.column(bounds.0)?.i64()?;
    let ends = ranges.column(bounds.1)?.i64()?;
    polars_ensure!(points.is_sorted(), ComputeError: "coordinates must be sorted");
    polars_ensure!(pad >= 0, ComputeError: "extension must be nonnegative");
    polars_ensure!(starts.null_count() == 0 && ends.null_count() == 0, ComputeError: "range bounds must be non-null");
    polars_ensure!(starts.into_no_null_iter().is_sorted(), ComputeError: "range starts must be sorted");

    let mut rows = Vec::new();
    let mut ids = Vec::new();
    let mut next = 0;
    for (id, (a, b)) in starts.into_no_null_iter().zip(ends.into_no_null_iter()).enumerate() {
        polars_ensure!(a <= b, ComputeError: "range starts after its end");
        let lo = next.max(points.partition_point(|&t| t < a.saturating_sub(pad)));
        let hi = points.partition_point(|&t| t <= b.saturating_add(pad));
        if lo < hi {
            rows.extend(lo as IdxSize..hi as IdxSize);
            if !labels.is_empty() {
                ids.extend(std::iter::repeat_n(id as IdxSize, hi - lo));
            }
            next = hi;
        }
    }
    let data = x.take(&IdxCa::from_vec("".into(), rows))?;
    if labels.is_empty() {
        return Ok(data);
    }
    ranges
        .select(labels.iter().copied())?
        .take(&IdxCa::from_vec("".into(), ids))?
        .hstack(data.columns())
}
