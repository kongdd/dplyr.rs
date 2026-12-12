use dplyr::*;
use polars::df;

// test-arrange.R:4,15
#[test]
fn arrange_preserves_input_without_keys_and_sorts_empty_tables() -> PolarsResult<()> {
    let input = df!("x" => [2, 1, 2], "y" => [3, 2, 1])?;
    let d = Frame::new(input.clone());
    assert_eq!(R! {d |> arrange() |> collect()}?, input);
    let grouped = R! {d |> group_by(x) |> arrange()};
    assert_eq!(grouped.group_vars(), ["x"]);
    assert_eq!(grouped.collect()?, input);

    let empty = input.head(Some(0));
    let d = Frame::new(empty.clone());
    assert_eq!(R! {d |> arrange(x) |> collect()}?, empty);
    Ok(())
}

// test-arrange.R:27,120
#[test]
fn arrange_uses_c_collation_and_rejects_unknown_columns() -> PolarsResult<()> {
    let d = data_table!(x = ["A", "a", "b", "B"])?;
    assert_eq!(R! {d |> arrange(x) |> collect()}?, df!("x" => ["A", "B", "a", "b"])?);
    assert_eq!(R! {d |> arrange(desc(x)) |> collect()}?, df!("x" => ["b", "a", "B", "A"])?);
    assert!(matches!(
        R! {d |> arrange(y) |> collect()},
        Err(PolarsError::SchemaFieldNotFound(name)) if name.as_ref() == "y"
    ));
    Ok(())
}

// test-arrange.R:195,203
#[test]
fn arrange_ignores_group_keys_but_updates_group_membership() -> PolarsResult<()> {
    let d = data_table!(g = [2, 2, 1, 1], x = [1, 3, 2, 4])?;
    let sorted = R! {d |> group_by(g) |> arrange(x)};
    assert_eq!(sorted.group_vars(), ["g"]);
    assert_eq!(
        R! {sorted |> mutate(group_first = first(x)) |> collect()}?,
        df!("g" => [2, 1, 2, 1], "x" => [1, 2, 3, 4], "group_first" => [1, 2, 1, 2])?
    );
    Ok(())
}

// test-slice.R:408,447
#[test]
fn slice_extrema_sort_the_boundary_and_accept_negative_counts() -> PolarsResult<()> {
    let d = data_table!(id = [1, 2, 3, 4], x = [2, 3, 1, 2])?;
    assert_eq!(R! {d |> slice_min(x, n = -2) |> select(id) |> collect()}?, df!("id" => [3, 1, 4])?);
    assert_eq!(R! {d |> slice_max(x, n = -2) |> select(id) |> collect()}?, df!("id" => [2, 1, 4])?);
    assert_eq!(
        R! {d |> slice_min(x, n = 2, with_ties = FALSE) |> select(id) |> collect()}?,
        df!("id" => [3, 1])?
    );
    assert_eq!(
        R! {d |> slice_max(x, n = 2, with_ties = FALSE) |> select(id) |> collect()}?,
        df!("id" => [2, 1])?
    );
    Ok(())
}

// test-slice.R:463
#[test]
fn slice_extrema_by_emit_groups_in_first_appearance_order() -> PolarsResult<()> {
    let d = data_table!(g = [2, 2, 1, 1], x = [1, 2, 3, 1])?;
    assert_eq!(R! {d |> by(g) |> slice_min(x) |> collect()}?, df!("g" => [2, 1], "x" => [1, 1])?);
    assert_eq!(R! {d |> by(g) |> slice_max(x) |> collect()}?, df!("g" => [2, 1], "x" => [2, 3])?);
    Ok(())
}

// test-slice.R:470
#[test]
fn slice_extrema_options_are_not_masked_by_columns() -> PolarsResult<()> {
    let d = data_table!(x = [Some(1), Some(1), None], with_ties = [1, 2, 3], na_rm = [0; 3])?;
    let with_ties = false;
    let na_rm = true;
    assert_eq!(
        R! {d |> slice_min(x, with_ties = @with_ties) |> select(with_ties) |> collect()}?,
        df!("with_ties" => [1])?
    );
    assert_eq!(
        R! {d |> slice_max(x, n = 3, na_rm = @na_rm) |> select(with_ties) |> collect()}?,
        df!("with_ties" => [1, 2])?
    );
    Ok(())
}

// test-distinct.R:105,110
#[test]
fn distinct_respects_explicit_key_order_even_for_group_columns() -> PolarsResult<()> {
    let d = data_table!(x = [1, 2, 1, 2], y = [3, 4, 3, 3])?;
    let out = R! {d |> distinct(y, x) |> collect()}?;
    assert_eq!(out.get_column_names(), ["y", "x"]);
    let out = R! {d |> group_by(y) |> distinct(x, y)};
    assert_eq!(out.group_vars(), ["y"]);
    assert_eq!(out.collect()?.get_column_names(), ["x", "y"]);
    Ok(())
}

// test-distinct.R:59,151
#[test]
fn distinct_without_keys_uses_all_columns_of_grouped_data() -> PolarsResult<()> {
    let d = data_table!(g = [2, 2, 1, 2], x = [3, 4, 4, 3])?;
    let out = R! {d |> group_by(g) |> distinct()};
    assert_eq!(out.group_vars(), ["g"]);
    assert_eq!(out.collect()?, df!("g" => [2, 2, 1], "x" => [3, 4, 4])?);
    Ok(())
}

// test-distinct.R:86 — equal list values participate in row deduplication.
#[test]
fn distinct_handles_list_columns() -> PolarsResult<()> {
    let a = Series::new("".into(), [1, 2]);
    let b = Series::new("".into(), [1, 3]);
    let list = Series::new("items".into(), &[a.clone(), a.clone(), b.clone()]);
    let d = data_table!(id = [1, 1, 1], items = list)?;
    let expected = df!("id" => [1, 1], "items" => Series::new("".into(), &[a, b]))?;
    assert_eq!(R! {d |> distinct() |> collect()}?, expected);
    Ok(())
}

// test-lead-lag.R:6,12,115
#[test]
fn shifts_by_zero_or_the_full_length() -> PolarsResult<()> {
    let d = data_table!(x = [10, 8, 1])?;
    let out = R! {d |> mutate(
        lag0 = lag(x, 0), lead0 = lead(x, 0), filled0 = lag(x, 0, default = -1),
        lag3 = lag(x, 3), lead3 = lead(x, 3),
    ) |> collect()}?;
    assert_eq!(
        out,
        df!("x" => [10, 8, 1], "lag0" => [10, 8, 1], "lead0" => [10, 8, 1],
            "filled0" => [10, 8, 1], "lag3" => [None::<i32>; 3], "lead3" => [None::<i32>; 3])?
    );
    Ok(())
}

// test-lead-lag.R:96,106
#[test]
fn shifts_with_padding_and_on_empty_input() -> PolarsResult<()> {
    let d = data_table!(x = [1, 2, 3, 4, 5])?;
    assert_eq!(
        R! {d |> mutate(previous = lag(x, 2, default = 0), next = lead(x, 2)) |> collect()}?,
        df!("x" => [1, 2, 3, 4, 5], "previous" => [0, 0, 1, 2, 3],
            "next" => [Some(3), Some(4), Some(5), None, None])?
    );
    let empty = Vec::<i32>::new();
    let d = data_table!(x = empty.clone())?;
    assert_eq!(
        R! {d |> mutate(previous = lag(x, 2, default = 3), next = lead(x, 2)) |> collect()}?,
        df!("x" => empty.clone(), "previous" => empty.clone(), "next" => empty)?
    );
    Ok(())
}

// test-lead-lag.R:53
#[test]
fn shifts_preserve_temporal_types() -> PolarsResult<()> {
    let d = data_table!(days = [1, 2, 3], ms = [1000i64, 2000, 3000])?;
    let date = DataType::Date;
    let datetime = DataType::Datetime(polars::prelude::TimeUnit::Milliseconds, None);
    let d = d.mutate([
        ("day", col("days").cast(date.clone())),
        ("time", col("ms").cast(datetime.clone())),
    ]);
    let out = R! {d |> mutate(
        day_before = lag(day), day_after = lead(day),
        time_before = lag(time), time_after = lead(time),
    ) |> collect()}?;
    for (name, before, after, dtype) in
        [("day", "day_before", "day_after", date), ("time", "time_before", "time_after", datetime)]
    {
        let original = out.column(name)?;
        let before = out.column(before)?;
        let after = out.column(after)?;
        assert_eq!(before.dtype(), &dtype);
        assert_eq!(after.dtype(), &dtype);
        assert_eq!(before.null_count(), 1);
        assert_eq!(after.null_count(), 1);
        assert_eq!(before.get(1)?, original.get(0)?);
        assert_eq!(after.get(1)?, original.get(2)?);
    }
    Ok(())
}

// test-lead-lag.R:64,155,163
#[test]
fn shifts_validate_steps_and_lag_defaults() -> PolarsResult<()> {
    let d = data_table!(x = [1i32])?;
    let out = R! {d |> mutate(y = lag(x, default = 2.0)) |> collect()}?;
    assert_eq!(out.column("y")?.i32()?.get(0), Some(2));
    let pairs = data_table!(x = [1, 2, 2, 4], g = [1, 1, 2, 2])?;
    for result in [
        R! {d |> mutate(y = lag(x, default = 1.5)) |> collect()},
        R! {pairs |> group_by(g) |> mutate(y = lag(x, default = mean(x))) |> collect()},
    ] {
        assert!(result.unwrap_err().to_string().contains("lossy integer lag default"));
    }
    assert!(matches!(
        R! {d |> mutate(y = lead(x, -1)) |> collect()},
        Err(PolarsError::InvalidOperation(msg)) if msg.contains("n >= 0")
    ));
    for values in [&[][..], &[1, 2][..]] {
        let default = lit(Series::new("".into(), values));
        let out = d.clone().mutate([("y", lag_default(col("x"), 1, default))]);
        assert!(matches!(
            out.collect(),
            Err(PolarsError::InvalidOperation(msg)) if msg.contains("scalar default")
        ));
    }
    Ok(())
}

// test-nth-value.R:194,231
#[test]
fn first_and_last_use_input_order() -> PolarsResult<()> {
    let d = data_table!(x = [3, 2, 5, 1, 4])?;
    let out = R! {d |> summarise(a = first(x), b = last(x)) |> collect()}?;
    assert_eq!(out, df!("a" => [3], "b" => [4])?);
    Ok(())
}

// test-nth-value.R:198
#[test]
fn first_of_empty_input_is_a_single_typed_null() -> PolarsResult<()> {
    let d = data_table!(
        b = Vec::<bool>::new(),
        i = Vec::<i32>::new(),
        f = Vec::<f64>::new(),
        s = Vec::<&str>::new()
    )?;
    let out =
        R! {d |> summarise(b = first(b), i = first(i), f = first(f), s = first(s)) |> collect()}?;
    let expected = df!("b" => [None::<bool>], "i" => [None::<i32>], "f" => [None::<f64>], "s" => [None::<&str>])?;
    assert_eq!(out.schema(), expected.schema());
    assert_eq!(out, expected);
    Ok(())
}

// test-nth-value.R:219,235
#[test]
fn first_and_last_select_whole_list_elements() -> PolarsResult<()> {
    let a = Series::new("".into(), [2, 3]);
    let b = Series::new("".into(), [4, 5]);
    let d = data_table!(x = Series::new("".into(), &[a.clone(), b.clone()]))?;
    let out = R! {d |> summarise(a = first(x), b = last(x)) |> collect()}?;
    assert_eq!(out.shape(), (1, 2));
    assert_eq!(out.column("a")?.list()?.get_as_series(0).as_ref(), Some(&a));
    assert_eq!(out.column("b")?.list()?.get_as_series(0).as_ref(), Some(&b));
    Ok(())
}

// test-n-distinct.R:6,23,39
#[test]
fn n_distinct_counts_typed_values_and_skips_incomplete_tuples() -> PolarsResult<()> {
    let d = data_table!(
        b = [Some(true), Some(false), None, Some(true)],
        s = [Some("x"), Some("y"), None, Some("x")]
    )?;
    let out = R! {d |> summarise(b = n_distinct(b), s = n_distinct(s)) |> collect()}?;
    assert_eq!(out.shape(), (1, 2));
    assert_eq!(out.column("b")?.idx()?.get(0), Some(3));
    assert_eq!(out.column("s")?.idx()?.get(0), Some(3));

    let d = data_table!(x = [None, Some(0)], y = [Some(0), None], z = [0, 0])?;
    let out = R! {d |> summarise(
        no_complete = n_distinct(x, y, na_rm = TRUE),
        one_complete = n_distinct(x, z, na_rm = TRUE),
    ) |> collect()}?;
    assert_eq!(out.shape(), (1, 2));
    assert_eq!(out.column("no_complete")?.idx()?.get(0), Some(0));
    assert_eq!(out.column("one_complete")?.idx()?.get(0), Some(1));
    assert!(matches!(
        d.summarise([("count", n_distinct([], false))]).collect(),
        Err(PolarsError::InvalidOperation(msg)) if msg.contains("at least one expression")
    ));
    Ok(())
}
