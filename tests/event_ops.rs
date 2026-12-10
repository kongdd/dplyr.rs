use dplyr::{data_table, join_left, join_right, semi_join, slice_ranges, Frame, PolarsResult, R};

#[test]
fn gap_threshold_and_missing_rows() -> PolarsResult<()> {
    fn summarise_groups(x: Frame) -> Frame {
        R! { x |> group_by(g) |> summarise(start = first(t), end = last(t)) }
    }
    let d = data_table!(t = [Some(1_i64), Some(3), Some(6), None, None, Some(7)])?;
    let classify = |data: Frame, gap: i64| R! { data |> mutate(g = gap_id(t, @gap)) };
    let info = R! { d |> classify(2) |> summarise_groups() |> collect() }?;
    assert!(info.column("g")?.f64()?.into_no_null_iter().eq([1., 2., 3., 4., 5.]));
    assert!(info.column("start")?.i64()?.iter().eq([Some(1), Some(6), None, None, Some(7)]));
    assert!(info.column("end")?.i64()?.iter().eq([Some(3), Some(6), None, None, Some(7)]));
    Ok(())
}

#[test]
fn semi_join_preserves_left_order_and_matches_null_once() -> PolarsResult<()> {
    let x = data_table!(k = [Some(3), None, Some(2), Some(3)], id = [1, 2, 3, 4])?.collect()?;
    let y = data_table!(k = [None, Some(3), Some(3)])?.collect()?;
    let out = semi_join!(x, y, "k")?;
    assert!(out.column("id")?.i32()?.into_no_null_iter().eq([1, 2, 4]));
    Ok(())
}

#[test]
fn outer_joins_expand_matches_and_fill_unmatched_rows() -> PolarsResult<()> {
    let x = data_table!(k = [Some(2), None, Some(1)], v = [20, 30, 10])?.collect()?;
    let y = data_table!(k = [Some(3), None, Some(2), Some(2)], v = [3, 4, 5, 6])?.collect()?;

    let left = join_left(&x, &y, "k")?;
    assert!(left.column("v")?.i32()?.into_no_null_iter().eq([20, 20, 30, 10]));
    assert!(left.column("v_right")?.i32()?.iter().eq([Some(5), Some(6), Some(4), None]));

    let right = join_right(&x, &y, "k")?;
    assert!(right.column("k")?.i32()?.iter().eq([Some(2), Some(2), None, Some(3)]));
    assert!(right.column("v")?.i32()?.iter().eq([Some(20), Some(20), Some(30), None]));
    assert!(right.column("v_right")?.i32()?.into_no_null_iter().eq([5, 6, 4, 3]));
    Ok(())
}

#[test]
fn ranges_are_closed_and_first_match_wins() -> PolarsResult<()> {
    let x = data_table!(t = [1_i64, 2, 2, 3, 4, 5, 6])?.collect()?;
    let ranges = data_table!(a = [2_i64, 2, 5], b = [3_i64, 2, 5], id = [1, 2, 3])?.collect()?;
    let apply = |ranges: &dplyr::DataFrame, pad, labels: &[&str]| {
        slice_ranges(&x, "t", ranges, ("a", "b"), pad, labels)
    };
    let out = slice_ranges!(x, "t", ranges, ("a", "b"), 1, ["id"])?;
    assert!(out.column("id")?.i32()?.into_no_null_iter().eq([1, 1, 1, 1, 1, 3, 3]));
    assert!(apply(&ranges, 0, &[])?.column("t")?.i64()?.into_no_null_iter().eq([2, 2, 3, 5]));
    assert_eq!(apply(&ranges.head(Some(0)), 0, &["id"])?.shape(), (0, 2));
    assert!(apply(&ranges, -1, &[]).is_err());
    let invalid = data_table!(a = [2_i64], b = [1_i64])?.collect()?;
    assert!(apply(&invalid, 0, &[]).is_err());
    Ok(())
}
