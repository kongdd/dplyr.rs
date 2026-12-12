use dplyr::*;
use polars::{df, prelude::TimeUnit};

// test-count-tally.R:16 — a named count key need not appear under its input name.
#[test]
fn count_renames_its_key() -> PolarsResult<()> {
    let data = data_table!(x = [2, 1, 1, 2, 1])?;
    let out = R! { data |> count(y = x) |> collect() }?;
    let expected = df!("y" => [1, 2], "n" => [3u32, 2])?;
    assert_eq!(out.schema(), expected.schema());
    assert_eq!(out, expected);
    Ok(())
}

// test-count-tally.R:126 — a second count uses the first totals only with an explicit weight.
#[test]
fn count_chains_only_explicit_weights() -> PolarsResult<()> {
    let data = data_table!(g = [1, 1, 2, 2], n = [1, 2, 3, 4])?;
    let totals = R! { data |> count(g, wt = n) };
    assert_eq!(totals.clone().collect()?, df!("g" => [1, 2], "n" => [3.0, 7.0])?);
    assert_eq!(R! { totals |> count(wt = n) |> collect() }?, df!("n" => [10.0])?);
    assert_eq!(totals.count([]).collect()?, df!("n" => [2u32])?);
    Ok(())
}

// test-group-by.R:125 — grouping and sorting preserve the key's data type.
#[test]
fn grouped_keys_keep_their_types() -> PolarsResult<()> {
    let data = data_table!(l = [true, false], i = [2, 1], x = [2.5, 1.5], s = ["b", "a"])?
        .mutate([
            ("d", col("i").cast(DataType::Date)),
            ("t", col("i").cast(DataType::Datetime(TimeUnit::Milliseconds, None))),
        ])
        .collect()?;
    for key in ["l", "i", "x", "s", "d", "t"] {
        let out = Frame::from(&data).group_by([key]).summarise([("n", n())]).collect()?;
        let expected = data.select([key])?.reverse().hstack(df!("n" => [1u32, 1])?.columns())?;
        assert_eq!(out.column(key)?.dtype(), data.column(key)?.dtype(), "{key}");
        assert_eq!(out, expected, "{key}");
    }
    Ok(())
}

// test-group-by.R:190 — equal list keys share a group.
#[test]
fn group_by_handles_list_keys() -> PolarsResult<()> {
    let short = Series::new("".into(), [1, 2]);
    let long = Series::new("".into(), [1, 2, 3]);
    let data = df!("x" => [1, 2, 3], "y" => [short.clone(), long.clone(), short.clone()])?;
    let out =
        Frame::from(data).group_by(["y"]).summarise([("rows", paste(col("x"), ":"))]).collect()?;
    assert_eq!(out, df!("y" => [short, long], "rows" => ["1:3", "2"])?);
    Ok(())
}

// test-group-by.R:273 — lag uses the arranged row order within each group.
#[test]
fn grouping_uses_the_arranged_row_order() -> PolarsResult<()> {
    let data = data_table!(Log = [1, 2, 1, 2, 1, 2], Time = [10, 1, 3, 0, 15, 11])?;
    let out = R! { data |> arrange(Time) |> group_by(Log) |> mutate(Diff = Time - lag(Time)) };
    assert_eq!(out.group_vars(), ["Log"]);
    assert_eq!(
        out.collect()?,
        df!("Log" => [2, 2, 1, 1, 2, 1], "Time" => [0, 1, 3, 10, 11, 15],
            "Diff" => [None, Some(1), None, Some(7), Some(10), Some(5)])?,
    );
    Ok(())
}

// test-group-by.R:335; test-grouped-df.R:79,99 — editing a grouped copy keeps key order.
#[test]
fn editing_group_keys_does_not_change_the_original() -> PolarsResult<()> {
    let source = df!("a" => [1, 2, 1], "b" => [8, 8, 9], "x" => [4, 5, 6])?;
    let original = Frame::from(&source).group_by(["b", "a"]);
    let edited = original.clone().mutate([("a", lit(0i32))]).rename([("new_b", "b")]);
    assert_eq!(original.group_vars(), ["b", "a"]);
    assert_eq!(edited.group_vars(), ["new_b", "a"]);
    assert_eq!(original.collect()?, source);
    assert_eq!(
        edited.summarise([("n", n())]).collect()?,
        df!("new_b" => [8, 9], "a" => [0, 0], "n" => [2u32, 1])?,
    );
    Ok(())
}

// test-group-by.R:221,376,396–408 — zero rows do not discard grouping or column types.
#[test]
fn grouped_verbs_preserve_an_empty_table() -> PolarsResult<()> {
    let empty = df!("x" => [] as [i32; 0], "g" => [] as [&str; 0])?;
    let grouped = Frame::from(&empty).group_by(["g"]);
    let mutated = grouped.clone().mutate([("y", mean(col("x"), false)), ("n", n())]);
    assert_eq!(mutated.group_vars(), ["g"]);
    let mutated = mutated.collect()?;
    let expected = empty.hstack(df!("y" => [] as [f64; 0], "n" => [] as [u32; 0])?.columns())?;
    assert_eq!(mutated.schema(), expected.schema());
    assert_eq!(mutated, expected);
    for out in [grouped.clone().filter(col("x").gt(3)), grouped.clone().arrange([asc("x")])] {
        assert_eq!(out.group_vars(), ["g"]);
        assert_eq!(out.collect()?, empty);
    }
    let selected = grouped.select(["x"]);
    assert_eq!(selected.group_vars(), ["g"]);
    let selected = selected.collect()?;
    assert_eq!(selected.get_column_names(), &["g", "x"]);
    assert_eq!(selected.height(), 0);
    Ok(())
}

// test-group-by.R:553; test-grouped-df.R:208; test-context.R:40 (positions via an input column).
#[test]
fn character_groups_use_byte_order_and_keep_input_positions() -> PolarsResult<()> {
    let data = data_table!(
        x = [Some("a"), None, Some("A"), Some("Z"), Some("b"), Some("a"), None],
        pos = [1, 2, 3, 4, 5, 6, 7]
    )?;
    let rows = [("rows", paste(col("pos"), ":"))];
    assert_eq!(data.clone().summarise(rows.clone()).collect()?, df!("rows" => ["1:2:3:4:5:6:7"])?,);
    assert_eq!(
        data.group_by(["x"]).summarise(rows).collect()?,
        df!("x" => [Some("A"), Some("Z"), Some("a"), Some("b"), None],
            "rows" => ["3", "4", "1:6", "5", "2:7"])?,
    );
    Ok(())
}

// test-group-data.R:98,111; test-group-by.R:414; test-by.R:58 — group sizes via n().
#[test]
fn empty_keys_form_one_group_and_nonempty_keys_partition_rows() -> PolarsResult<()> {
    let data = data_table!(x = [1, 2, 3].repeat(10))?;
    let total = df!("n" => [30u32])?;
    for unkeyed in [data.clone().group_by([] as [&str; 0]), data.clone().by([] as [&str; 0])] {
        assert!(unkeyed.group_vars().is_empty());
        assert_eq!(unkeyed.summarise([("n", n())]).collect()?, total);
    }
    assert_eq!(
        data.group_by(["x"]).summarise([("n", n())]).collect()?,
        df!("x" => [1, 2, 3], "n" => [10u32; 3])?,
    );
    Ok(())
}

// test-by.R:14 — first occurrence orders the distinct tuples, not each key separately.
#[test]
fn by_keeps_first_appearance_of_key_tuples() -> PolarsResult<()> {
    let data = data_table!(x = [5, 4, 5, 5], y = [2, 3, 1, 2], pos = [1, 2, 3, 4])?;
    let out = data.by(["x", "y"]).summarise([("rows", paste(col("pos"), ":"))]);
    assert!(out.group_vars().is_empty());
    assert_eq!(
        out.collect()?,
        df!("x" => [5, 4, 5], "y" => [2, 3, 1], "rows" => ["1:4", "2", "3"])?
    );
    Ok(())
}

// test-summarise.R:336,369 — by() orders the means and does not group the next operation.
#[test]
fn by_is_local_to_the_summary() -> PolarsResult<()> {
    let data = data_table!(g = [2, 1, 2, 0], x = [4, 2, 8, 5])?;
    let out = R! { data |> by(g) |> summarise(x = mean(x)) |> mutate(rows = n()) |> collect() }?;
    assert_eq!(out, df!("g" => [2, 1, 0], "x" => [6.0, 2.0, 5.0], "rows" => [3u32; 3])?);
    Ok(())
}

// test-group-by.R:655; test-by.R:67; test-summarise.R:475 — unknown columns are rejected.
#[test]
fn grouping_and_aggregation_require_existing_columns() -> PolarsResult<()> {
    let data = data_table!(x = [1, 2])?;
    for out in [
        data.clone().group_by(["z"]),
        data.clone().by(["z"]),
        data.clone().summarise([("y", first(col("z")))]),
        data.group_by(["x"]).summarise([("y", first(col("z")))]),
    ] {
        assert!(
            matches!(out.collect(), Err(PolarsError::SchemaFieldNotFound(name)) if &*name == "z")
        );
    }
    Ok(())
}

// test-summarise.R:8,33 — zero input columns still carry rows; no expressions return one row.
#[test]
fn ungrouped_summary_does_not_require_columns_or_expressions() -> PolarsResult<()> {
    let empty = data_table!(x = [] as [i32; 0])?;
    assert_eq!(empty.summarise([]).collect()?.shape(), (1, 0));
    let no_columns = data_table!(x = [1; 10])?.select([] as [&str; 0]);
    assert_eq!(no_columns.clone().summarise([]).collect()?.shape(), (1, 0));
    assert_eq!(no_columns.summarise([("n", n())]).collect()?, df!("n" => [10u32])?);
    Ok(())
}

// test-summarise.R:20,82 — scalar summaries have one value per observed group.
#[test]
fn scalar_summary_of_empty_groups_keeps_its_type() -> PolarsResult<()> {
    let data = data_table!(x = [] as [i32; 0])?;
    let one = 1i32;
    assert_eq!(R! { data |> summarise(y = @one) |> collect() }?, df!("y" => [1i32])?);
    let grouped = R! { data |> group_by(x) |> summarise(y = @one) };
    assert!(grouped.group_vars().is_empty());
    let grouped = grouped.collect()?;
    let expected = df!("x" => [] as [i32; 0], "y" => [] as [i32; 0])?;
    assert_eq!(grouped.schema(), expected.schema());
    assert_eq!(grouped.height(), 0);
    Ok(())
}

// test-summarise.R:33,185,192 — the surviving keys drive a second summary.
#[test]
fn empty_summary_expressions_project_keys_and_rebuild_groups() -> PolarsResult<()> {
    let grouped =
        data_table!(x = [2, 1, 2, 1, 1], y = [4, 3, 2, 1, 1], z = [5; 5])?.group_by(["x", "y"]);
    let keys = grouped.summarise([]);
    assert_eq!(keys.group_vars(), ["x"]);
    assert_eq!(keys.clone().collect()?, df!("x" => [1, 1, 2, 2], "y" => [1, 3, 2, 4])?);
    let next = keys.summarise([("n", n())]);
    assert!(next.group_vars().is_empty());
    assert_eq!(next.collect()?, df!("x" => [1, 2], "n" => [2u32, 2])?);
    Ok(())
}

// test-summarise.R:546 — a multi-value result is not a scalar summary.
#[test]
fn summarise_rejects_multi_value_results() -> PolarsResult<()> {
    let data = data_table!(g = [1, 1, 2], x = [1, 2, 3])?;
    for frame in [data.clone(), data.clone().by(["g"]), data.group_by(["g"])] {
        let values = lit(Series::new("".into(), [1i32, 2, 3]));
        assert!(matches!(
            frame.summarise([("x", values)]).collect(),
            Err(PolarsError::InvalidOperation(msg)) if msg.contains("one value per group")
        ));
    }
    Ok(())
}
