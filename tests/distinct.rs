use dplyr::{data_table, PolarsResult, R};

#[test]
fn distinct_keeps_first_rows_in_input_order() -> PolarsResult<()> {
    let d = data_table!(
        value = [10, 20, 20, 30, 40, 40],
        g = ["b", "a", "a", "a", "b", "b"],
        key = [2, 2, 2, 1, 2, 2]
    )?;
    let out = R! { d |> distinct() |> collect() }?;
    assert_eq!(
        out.column("value")?.i32()?.into_no_null_iter().collect::<Vec<_>>(),
        [10, 20, 30, 40]
    );

    let grouped = R! { d |> group_by(g) |> distinct("key", key) };
    assert_eq!(grouped.group_vars(), ["g"]);
    let out = grouped.collect()?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["g", "key"]));
    assert_eq!(
        out.column("g")?.str()?.iter().collect::<Vec<_>>(),
        [Some("b"), Some("a"), Some("a")]
    );
    assert_eq!(out.column("key")?.i32()?.into_no_null_iter().collect::<Vec<_>>(), [2, 2, 1]);

    let out = R! { d |> group_by(g) |> distinct(key, .keep_all = TRUE) };
    assert_eq!(out.group_vars(), ["g"]);
    let out = out.collect()?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["value", "g", "key"]));
    assert_eq!(out.column("value")?.i32()?.into_no_null_iter().collect::<Vec<_>>(), [10, 20, 30]);

    let out = R! { d |> distinct(key, keep_all = true) |> collect() }?;
    assert_eq!(out.column("value")?.i32()?.into_no_null_iter().collect::<Vec<_>>(), [10, 30]);
    assert!(R! { d |> distinct(missing) |> collect() }.is_err());
    Ok(())
}

#[test]
fn distinct_handles_zero_columns_and_missing_keys() -> PolarsResult<()> {
    let d = data_table!(x = [Some(f64::NAN), None, Some(-0.0), Some(0.0), Some(f64::NAN), None])?;
    let out = R! { d |> distinct(x) |> collect() }?;
    let x = out.column("x")?.f64()?;
    assert_eq!(x.len(), 3);
    assert!(x.get(0).unwrap().is_nan());
    assert_eq!(x.get(1), None);
    assert!(x.get(2).unwrap().is_sign_negative());
    let out = R! { d |> select() |> distinct() |> mutate(id = 1i32) |> collect() }?;
    assert_eq!(out.height(), 1);
    let out = R! { d |> filter(FALSE) |> select() |> distinct() |> collect() }?;
    assert_eq!(out.height(), 0);
    Ok(())
}

#[test]
fn n_distinct_counts_values_and_tuples_by_group() -> PolarsResult<()> {
    let d = data_table!(
        g = ["a", "a", "a", "a", "a", "a", "a", "b", "b", "c"],
        x = [
            Some(1.0),
            Some(1.0),
            Some(1.0),
            Some(2.0),
            None,
            Some(f64::NAN),
            Some(f64::NAN),
            Some(2.0),
            Some(2.0),
            None
        ],
        y = [
            Some("p"),
            Some("p"),
            Some("q"),
            None,
            Some("p"),
            Some("p"),
            Some("p"),
            Some("p"),
            Some("q"),
            None
        ]
    )?;
    let out = R! { d |> group_by(g) |> summarise(
        values = n_distinct(x),
        tuples = n_distinct(x + 1, y),
        complete = n_distinct(x, y, na_rm = TRUE),
        recycled = n_distinct("constant", y, na_rm = true),
    ) |> collect() }?;
    for (name, expected) in [
        ("values", [4, 1, 1]),
        ("tuples", [5, 2, 1]),
        ("complete", [2, 2, 0]),
        ("recycled", [2, 2, 0]),
    ] {
        assert_eq!(out.column(name)?.u32()?.into_no_null_iter().collect::<Vec<_>>(), expected);
    }
    let empty = data_table!(x = Vec::<f64>::new())?;
    let out =
        R! { empty |> summarise(values = n_distinct(x), tuples = n_distinct(x, 1)) |> collect() }?;
    assert_eq!(out.column("values")?.u32()?.get(0), Some(0));
    assert_eq!(out.column("tuples")?.u32()?.get(0), Some(0));
    Ok(())
}

#[test]
fn n_distinct_counts_a_tuple_of_untyped_nulls_once() -> PolarsResult<()> {
    let d = data_table!(x = [1, 2, 3])?;
    let out = R! { d |> mutate(a = @(polars::prelude::NULL))
    |> summarise(pairs = n_distinct(a, a), complete = n_distinct(a, a, na_rm = true))
    |> collect() }?;
    assert_eq!(out.column("pairs")?.u32()?.get(0), Some(1));
    assert_eq!(out.column("complete")?.u32()?.get(0), Some(0));
    Ok(())
}
