use dplyr::*;

fn ids(data: &DataFrame) -> Vec<i32> {
    data.column("id").unwrap().i32().unwrap().into_no_null_iter().collect()
}

#[test]
fn sorts_extrema_and_breaks_ties_by_input_order() -> PolarsResult<()> {
    let d = data_table!("id" => [1_i32, 2, 3, 4, 5, 6], "x" => [2, 4, 1, 4, 1, 3])?;
    assert_eq!(ids(&R! {d |> slice_min(x) |> collect()}?), [3, 5]);
    assert_eq!(ids(&R! {d |> slice_max(x) |> collect()}?), [2, 4]);
    assert_eq!(
        ids(&R! {d |> slice_max(n = 1, order_by = "x", with_ties = FALSE) |> collect()}?),
        [2]
    );
    assert_eq!(ids(&R! {d |> slice_min(x, n = 100) |> collect()}?), [3, 5, 1, 6, 2, 4]);
    assert_eq!(ids(&R! {d |> slice_min(x, n = -5) |> select(id) |> collect()}?), [3, 5]);
    assert_eq!(
        ids(&R! {d |> arrange(desc(id)) |> slice_min(x, with_ties = false) |> collect()}?),
        [5]
    );
    assert_eq!(
        R! {d |> slice_min(x, with_ties = false) |> filter(id > 3) |> collect()}?.height(),
        0
    );
    for n in [0, -6, i64::MIN] {
        let out = R! {d |> slice_max(x, n = @n) |> collect()}?;
        assert_eq!((out.height(), out.width()), (0, 2));
    }
    Ok(())
}

#[test]
fn na_and_nan_are_one_last_tie_without_changing_values() -> PolarsResult<()> {
    let d = data_table!(
        "id" => [1_i32, 2, 3, 4, 5, 6],
        "x" => [Some(f64::NAN), None, Some(3.0), Some(f64::INFINITY), None, Some(-1.0)]
    )?;
    assert_eq!(ids(&R! {d |> slice_min(x, n = 3) |> collect()}?), [6, 3, 4]);
    let out = R! {d |> slice_max(x, n = 4) |> collect()}?;
    assert_eq!(ids(&out), [4, 3, 6, 1, 2, 5]);
    let x = out.column("x")?.f64()?;
    assert!(x.get(3).unwrap().is_nan());
    assert_eq!(x.get(4), None);
    assert_eq!(ids(&R! {d |> slice_min(x, n = 4, with_ties = false) |> collect()}?), [6, 3, 4, 1]);
    assert_eq!(ids(&R! {d |> slice_max(x, n = -2, na_rm = TRUE) |> collect()}?), [4, 3, 6]);
    Ok(())
}

#[test]
fn grouped_slice_sizes_use_original_group_sizes_and_keep_grouping() -> PolarsResult<()> {
    let d = data_table!(
        "id" => [1_i32, 2, 3, 4, 5, 6, 7, 8],
        "g" => ["b", "a", "b", "a", "b", "b", "c", "a"],
        "x" => [Some(1.0), Some(4.0), Some(3.0), None, Some(3.0), Some(4.0), Some(5.0), Some(2.0)]
    )?;
    let no_ties = false;
    let out = R! {d |> group_by(g) |> slice_max(x, n = -1, with_ties = @no_ties, na_rm = true)};
    assert_eq!(out.group_vars(), ["g"]);
    let out = R! {out |> mutate(size = n()) |> select(id, size) |> collect()}?;
    assert_eq!(ids(&out), [2, 8, 6, 3, 5]);
    assert_eq!(out.column("size")?.idx()?.into_no_null_iter().collect::<Vec<_>>(), [2, 2, 3, 3, 3]);
    assert_eq!(
        ids(&R! {d |> group_by(g) |> slice_max(x, n = 2) |> collect()}?),
        [2, 8, 6, 3, 5, 7]
    );
    assert_eq!(ids(&R! {d |> by(g) |> slice_max(x) |> collect()}?), [6, 2, 7]);
    Ok(())
}

#[test]
fn keeps_na_and_nan_groups_distinct_and_ties_signed_zeros() -> PolarsResult<()> {
    let d = data_table!(
        "id" => [1_i32, 2, 3, 4, 5, 6],
        "g" => [None, Some(f64::NAN), Some(1.0), Some(1.0), None, Some(f64::NAN)],
        "x" => [2.0, 4.0, -0.0, 0.0, 5.0, 6.0]
    )?;
    assert_eq!(ids(&R! {d |> group_by(g) |> slice_min(x) |> collect()}?), [3, 4, 2, 1]);
    assert_eq!(ids(&R! {d |> keyby(g) |> slice_min(x) |> collect()}?), [1, 2, 3, 4]);
    Ok(())
}

#[test]
fn handles_empty_missing_and_string_keys_without_exposing_temp_columns() -> PolarsResult<()> {
    let d = data_table!(
        "id" => [1_i32, 2], "g" => ["b", "a"], "h" => [2, 1],
        "__r_rows_slice_key" => ["y", "x"], "__r_rows_slice_pos" => [1, 2],
        "x" => [None::<f64>, Some(f64::NAN)]
    )?;
    assert_eq!(ids(&R! {d |> slice_min(__r_rows_slice_key) |> collect()}?), [2]);
    assert_eq!(ids(&R! {d |> slice_max(x) |> collect()}?), [1, 2]);
    let empty = R! {d |> group_by(g, h) |> slice_min(x, na_rm = true)};
    assert_eq!(empty.group_vars(), ["g", "h"]);
    let empty = R! {empty |> slice_max(h) |> collect()}?;
    assert_eq!((empty.height(), empty.width()), (0, 6));
    assert!(R! {d |> slice_min(unknown, n = 0) |> collect()}.is_err());
    Ok(())
}
