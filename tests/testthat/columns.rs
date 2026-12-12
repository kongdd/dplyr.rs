use dplyr::*;

// test-select.R:27
#[test]
fn select_keeps_a_non_syntactic_group_key() -> PolarsResult<()> {
    let data = data_table!("a b" => [1_i32, 2], "y" => [3, 4])?;
    let out = data.group_by(["a b"]).select([] as [&str; 0]);
    assert_eq!(out.group_vars(), ["a b"]);
    assert_eq!(out.collect()?, data_table!("a b" => [1_i32, 2])?.collect()?);
    Ok(())
}

// test-select.R:56; explicit names stand in for the selector matches.
#[test]
fn select_keeps_rows_when_exclusion_or_no_match_leaves_no_columns() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2, 3], y = [4, 5, 6])?;
    assert_eq!(data.clone().drop(["x", "y"]).collect()?.shape(), (3, 0));
    assert_eq!(data.select_any(["missing"]).collect()?.shape(), (3, 0));
    Ok(())
}

// test-select.R:141
#[test]
fn select_works_when_another_column_has_an_empty_name() -> PolarsResult<()> {
    let data = data_table!("x" => [1_i32], "y" => [2], "" => [3])?;
    assert_eq!(data.select(["x"]).collect()?, data_table!(x = [1_i32])?.collect()?);

    let data = data_table!("" => [1_i32], "y" => [2], "z" => [3])?;
    assert_eq!(data.select(["y"]).collect()?, data_table!(y = [2_i32])?.collect()?);
    Ok(())
}

// test-select.R:92; raw byte vectors are represented as binary columns.
#[test]
fn select_and_drop_preserve_binary_columns() -> PolarsResult<()> {
    let bytes: [&[u8]; 3] = [b"\x01", b"\x02", b"\x03"];
    let data = data_table!(a = [1_i32, 2, 3], b = bytes)?;
    let expected = data_table!(a = [1_i32, 2, 3])?.collect()?;
    assert_eq!(data.clone().select(["a"]).collect()?, expected);
    assert_eq!(data.clone().drop(["b"]).collect()?, expected);
    assert_eq!(data.select(["b"]).collect()?, data_table!(b = bytes)?.collect()?);
    Ok(())
}

// test-rename.R:20, 27
#[test]
fn rename_with_string_pairs_preserves_values_and_positions() -> PolarsResult<()> {
    let data = data_table!(a = [1_i32, 2], keep = [true, false], b = ["x", "y"])?;
    let pairs = [("letter", "b"), ("幸", "a")];
    let expected =
        data_table!("幸" => [1_i32, 2], "keep" => [true, false], "letter" => ["x", "y"])?;
    assert_eq!(data.rename(pairs).collect()?, expected.collect()?);
    Ok(())
}

// test-rename.R:6; option-like names are ordinary destinations.
#[test]
fn rename_accepts_option_like_names() -> PolarsResult<()> {
    let data = data_table!(a = [1_i32, 2], b = [3, 4])?.group_by(["a"]);
    let out = R! { data |> rename(var = b, strict = a) };
    assert_eq!(out.group_vars(), ["strict"]);
    assert_eq!(out.collect()?, data_table!(strict = [1_i32, 2], var = [3, 4])?.collect()?);
    Ok(())
}

// test-relocate.R:4
#[test]
fn relocate_one_column_before_or_after() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32], y = [2])?;
    let expected = data_table!(y = [2_i32], x = [1])?.collect()?;
    assert_eq!(data.clone().relocate_after(["x"], "y").collect()?, expected);
    assert_eq!(data.relocate_before(["y"], "x").collect()?, expected);
    Ok(())
}

// test-relocate.R:10, 19; use explicit columns and the nearest anchor.
#[test]
fn relocate_keeps_noncontiguous_columns_and_their_values() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32], a = ["a"], y = [2], b = ["b"])?;
    let front = data_table!(a = ["a"], b = ["b"], x = [1_i32], y = [2])?.collect()?;
    let back = data_table!(x = [1_i32], y = [2], a = ["a"], b = ["b"])?.collect()?;
    assert_eq!(data.clone().relocate_before(["a", "b"], "x").collect()?, front);
    assert_eq!(data.relocate_after(["a", "b"], "y").collect()?, back);
    Ok(())
}

// test-relocate.R:50
#[test]
fn relocate_respects_requested_order_even_when_anchor_moves() -> PolarsResult<()> {
    let data = data_table!(a = [1_i32], x = [2], b = [3], z = [4], y = [5])?;
    let before = data_table!(a = [1_i32], x = [2], y = [5], z = [4], b = [3])?.collect()?;
    let after = data_table!(a = [1_i32], b = [3], x = [2], y = [5], z = [4])?.collect()?;
    assert_eq!(data.clone().relocate_before(["x", "y", "z"], "x").collect()?, before);
    assert_eq!(data.relocate_after(["x", "y", "z"], "y").collect()?, after);
    Ok(())
}

// test-relocate.R:67; the Rust API composes relocation and renaming.
#[test]
fn relocate_and_rename_a_column() -> PolarsResult<()> {
    let data = data_table!(a = [1_i32], c = [3], d = ["d"], f = ["f"])?;
    let out = data.relocate_after(["f"], "c").rename([("ffff", "f")]);
    assert_eq!(
        out.collect()?,
        data_table!(a = [1_i32], c = [3], ffff = ["f"], d = ["d"])?.collect()?
    );
    Ok(())
}

// test-across.R:3, 383, 484
#[test]
fn across_handles_single_and_empty_selections() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2])?;
    let one = R! { data.clone() |> mutate(across(everything(), ~.x)) |> collect() }?;
    let none = R! { data.clone() |> mutate(across(c(), ~.x + 1)) |> collect() }?;
    let expected = data.collect()?;
    assert_eq!(one, expected);
    assert_eq!(none, expected);

    let empty = Frame::new(DataFrame::empty());
    let out = R! { empty |> mutate(across(everything(), ~.x)) |> collect() }?;
    assert_eq!(out.shape(), (0, 0));
    Ok(())
}

// test-across.R:20; default output names survive a mixed-type, grouped selection.
#[test]
fn across_summarise_names_and_numeric_selection() -> PolarsResult<()> {
    let data = data_table!(
        x = [1_i32, 1, 2],
        y = [2.0, 4.0, 8.0],
        s = ["a", "b", "c"],
        z = [3.0, 7.0, 9.0]
    )?
    .group_by(["x"]);
    let all = R! { data.clone() |> summarise(across(everything(), first)) |> collect() }?;
    let numeric = R! { data |> summarise(across(where(is_numeric), mean)) |> collect() }?;
    assert_eq!(
        all,
        data_table!(x = [1_i32, 2], y = [2.0, 8.0], s = ["a", "c"], z = [3.0, 9.0])?.collect()?
    );
    assert_eq!(numeric, data_table!(x = [1_i32, 2], y = [3.0, 8.0], z = [5.0, 9.0])?.collect()?);
    Ok(())
}

// test-across.R:185; the next selector sees new columns and type changes.
#[test]
fn across_numeric_selection_uses_the_current_schema() -> PolarsResult<()> {
    let data = data_table!(a = [1_i32, 2])?;
    let out = R! {
        data |> mutate(a = "x", b = 2) |> mutate(across(where(is_numeric), ~.x * 10)) |> collect()
    }?;
    assert_eq!(out, data_table!(a = ["x", "x"], b = [20_i32, 20])?.collect()?);
    Ok(())
}

// test-across.R:205, 491, 533; a pipeline step precedes the across mutation.
#[test]
fn across_reads_all_source_columns_before_replacing_them() -> PolarsResult<()> {
    let data = data_table!(x = [2.0], y = [4.0], z = [8.0])?;
    let out = R! { data |> mutate(a = 2) |> mutate(across(c(z, x, y), ~.x / y)) |> collect() }?;
    assert_eq!(out, data_table!(x = [0.5], y = [1.0], z = [2.0], a = [2_i32])?.collect()?);
    Ok(())
}

// test-across.R:875; the formula captures a Rust value with `@`.
#[test]
fn across_formulas_can_read_local_values() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2], offset = [100, 200])?;
    let offset = 5_i32;
    let out = R! { data |> mutate(across(x, ~.x + @offset)) |> collect() }?;
    assert_eq!(out, data_table!(x = [6_i32, 7], offset = [100, 200])?.collect()?);
    Ok(())
}

// test-mutate.R:1
#[test]
fn empty_mutate_is_an_identity_with_or_without_groups() -> PolarsResult<()> {
    let data = data_table!(x = [2_i32, 1, 2], y = ["a", "b", "c"])?;
    let expected = data.clone().collect()?;
    assert_eq!(R! { data.clone() |> mutate() |> collect() }?, expected);
    let grouped = R! { data |> group_by(x) |> mutate() };
    assert_eq!(grouped.group_vars(), ["x"]);
    assert_eq!(grouped.collect()?, expected);
    Ok(())
}

// test-mutate.R:24; repeated assignments to the same name see the last value.
#[test]
fn mutate_can_update_the_same_column_twice() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 10])?;
    let out = R! { data |> mutate(x = x + 1, x = x + 1) |> collect() }?;
    assert_eq!(out, data_table!(x = [3_i32, 12])?.collect()?);
    Ok(())
}

// test-mutate.R:37, 67; external scalars recycle within uneven groups.
#[test]
fn mutate_recycles_an_external_scalar() -> PolarsResult<()> {
    let data = data_table!(g = [1_i32, 2, 2, 1, 2], x = [1, 2, 3, 4, 5])?;
    let value = 7_i32;
    let expected =
        data_table!(g = [1_i32, 2, 2, 1, 2], x = [1, 2, 3, 4, 5], out = [7; 5])?.collect()?;
    assert_eq!(R! { data.clone() |> mutate(out = @value) |> collect() }?, expected);
    assert_eq!(R! { data |> group_by(g) |> mutate(out = @value) |> collect() }?, expected);
    Ok(())
}

// test-mutate.R:43, 812; use drop() for an existing column.
#[test]
fn mutate_and_drop_an_intermediate_column() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2], y = [3, 4])?.group_by(["x"]);
    let out = R! { data |> mutate(z = y + 1) |> drop(y) };
    assert_eq!(out.group_vars(), ["x"]);
    assert_eq!(out.clone().collect()?, data_table!(x = [1_i32, 2], z = [4, 5])?.collect()?);
    assert!(matches!(
        R! { out |> mutate(w = y) |> collect() },
        Err(PolarsError::SchemaFieldNotFound(name)) if name.contains("y")
    ));
    Ok(())
}

// test-mutate.R:102
#[test]
fn mutate_checks_literal_vectors_against_the_whole_table() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2, 3, 4], g = [1, 1, 2, 2])?;
    let y = Series::new("".into(), [10_i32, 20, 30, 40]);
    let expected =
        data_table!(x = [1_i32, 2, 3, 4], g = [1, 1, 2, 2], y = [10, 20, 30, 40])?.collect()?;
    let y = lit(y);
    let short = lit(Series::new("".into(), [10_i32, 20]));
    for input in [data.clone(), data.group_by(["g"])] {
        assert_eq!(input.clone().mutate([("y", y.clone())]).collect()?, expected);
        assert!(input.mutate([("y", short.clone())]).collect().is_err());
    }
    Ok(())
}

// test-mutate.R:218, 434
#[test]
fn mutate_preserves_null_and_nan_in_a_utf8_column() -> PolarsResult<()> {
    let data = data_table!(a = [Some(1.0), None, Some(f64::NAN)])?;
    let out = R! { data |> mutate("幸" = a * 1.0) |> collect() }?;
    assert_eq!(out.get_column_names(), &["a", "幸"]);
    let values = out.column("幸")?.f64()?;
    assert_eq!(values.get(0), Some(1.0));
    assert_eq!(values.get(1), None);
    assert!(values.get(2).is_some_and(f64::is_nan));
    Ok(())
}

// test-mutate.R:345, 763
#[test]
fn mutate_keeps_a_typed_empty_result_with_zero_groups() -> PolarsResult<()> {
    let empty: [f64; 0] = [];
    let data = data_table!(x = empty)?.group_by(["x"]);
    let out = R! { data |> mutate(y = x + 1.0) };
    assert_eq!(out.group_vars(), ["x"]);
    assert_eq!(out.collect()?, data_table!(x = empty, y = empty)?.collect()?);
    Ok(())
}

// test-filter.R:21, 408
#[test]
fn filter_combines_a_boolean_column_with_other_conditions() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2, 3, 4], test = [true, true, false, false])?;
    let expected = data_table!(x = [2_i32], test = [true])?.collect()?;
    let comma = R! { data.clone() |> filter(test, x > 1, x < 4) |> collect() }?;
    let conjunction = R! { data |> group_by(x) |> filter(test & x > 1 & x < 4) |> collect() }?;
    assert_eq!(comma, expected);
    assert_eq!(conjunction, expected);
    Ok(())
}

// test-filter.R:51; a scalar predicate keeps or rejects a whole group.
#[test]
fn filter_recycles_scalar_aggregates_within_groups() -> PolarsResult<()> {
    let data = data_table!(g = [1_i32, 2, 1, 2], x = [1, 2, 3, 0])?;
    let all = R! { data.clone() |> filter(min(x) >= 0) |> collect() }?;
    assert_eq!(all, data.clone().collect()?);

    let out = R! { data |> group_by(g) |> filter(min(x) > 0) };
    assert_eq!(out.group_vars(), ["g"]);
    assert_eq!(out.collect()?, data_table!(g = [1_i32, 1], x = [1, 3])?.collect()?);
    Ok(())
}

// test-filter.R:87
#[test]
fn filter_preserves_date_type() -> PolarsResult<()> {
    let data = data_table!(date = [15_706_i32, 15_707], value = [5_i32, 8])?
        .mutate([("date", col("date").cast(DataType::Date))]);
    let cutoff = lit(15_706_i32).cast(DataType::Date);
    let out = data.filter(col("date").gt(cutoff)).collect()?;
    assert_eq!(out.shape(), (1, 2));
    assert_eq!(out.column("date")?.dtype(), &DataType::Date);
    assert_eq!(out.column("date")?.cast(&DataType::Int32)?.i32()?.get(0), Some(15_707));
    assert_eq!(out.column("value")?.i32()?.get(0), Some(8));
    Ok(())
}

// test-filter.R:205, 213
#[test]
fn filter_accepts_constant_predicates_on_empty_and_nonempty_data() -> PolarsResult<()> {
    let empty = Frame::new(DataFrame::empty());
    assert_eq!(R! { empty.clone() |> filter(TRUE) |> collect() }?.shape(), (0, 0));
    assert_eq!(R! { empty |> filter(FALSE) |> collect() }?.shape(), (0, 0));

    let data = data_table!(x = [1_i32, 2, 3, 4, 5])?;
    let out = R! { data.clone() |> filter(TRUE, TRUE) |> collect() }?;
    assert_eq!(out, data.collect()?);
    Ok(())
}

// test-filter.R:310
#[test]
fn filter_can_compare_a_string_to_its_lag_with_default() -> PolarsResult<()> {
    let data = data_table!(id = [1_i32, 2, 3, 4, 5], xx = ["A", "A", "B", "B", "A"])?;
    let out = data.filter(col("xx").eq(lag_default(col("xx"), 1, lit("foo")))).collect()?;
    assert_eq!(out, data_table!(id = [2_i32, 4], xx = ["A", "B"])?.collect()?);
    Ok(())
}

// test-filter.R:338
#[test]
fn filter_preserves_list_contents() -> PolarsResult<()> {
    let first = Series::new("".into(), (1_i32..=10).collect::<Vec<_>>());
    let second = Series::new("".into(), (1_i32..=5).collect::<Vec<_>>());
    let data = data_table!(a = [1_i32, 2], x = [first.clone(), second])?;
    let expected = data_table!(a = [1_i32], x = [first])?.collect()?;
    assert_eq!(R! { data.clone() |> filter(a == 1) |> collect() }?, expected);
    assert_eq!(R! { data |> group_by(a) |> filter(a == 1) |> collect() }?, expected);
    Ok(())
}

// test-filter.R:362, 612
#[test]
fn filter_preserves_order_across_interleaved_groups() -> PolarsResult<()> {
    let data = data_table!(g = [1_i32, 2, 1, 2, 1], time = [5, 4, 3, 2, 1], x = [5, 4, 3, 2, 1])?;
    let out = R! { data |> group_by(g) |> filter(x <= 4) };
    assert_eq!(out.group_vars(), ["g"]);
    assert_eq!(
        out.collect()?,
        data_table!(g = [2_i32, 1, 2, 1], time = [4, 3, 2, 1], x = [4, 3, 2, 1])?.collect()?
    );
    Ok(())
}

// test-filter.R:514
#[test]
fn filter_rejects_non_boolean_and_missing_predicates() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2, 3])?;
    assert!(data.clone().filter(col("x")).collect().is_err());
    assert!(matches!(
        data.filter(col("_x")).collect(),
        Err(PolarsError::SchemaFieldNotFound(name)) if name.contains("_x")
    ));
    Ok(())
}

// test-transmute.R:6; transmute is expressed as mutate followed by select.
#[test]
fn transmute_projection_preserves_updated_group_keys() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2], y = [2, 2])?.group_by(["x"]);
    let out = R! { data |> mutate(x = 1) |> select(x) };
    assert_eq!(out.group_vars(), ["x"]);
    assert_eq!(out.clone().collect()?, data_table!(x = [1_i32, 1])?.collect()?);
    let groups = out.summarise([("size", n())]).collect()?;
    assert_eq!(groups, data_table!(x = [1_i32], size = [2_u32])?.collect()?);
    Ok(())
}

// test-transmute.R:74, 80; transmute is expressed as mutate followed by select.
#[test]
fn transmute_projection_keeps_untouched_group_keys_first() -> PolarsResult<()> {
    let data = data_table!(x = [1_i32, 2, 3], g1 = [3, 2, 1], g2 = [1, 1, 2], y = [4, 5, 6])?;
    let out = R! { data |> group_by(g1, g2) |> mutate(z = x + 1) |> select(x, z, y, g1) };
    assert_eq!(out.group_vars(), ["g1", "g2"]);
    assert_eq!(
        out.collect()?,
        data_table!(
            g2 = [1_i32, 1, 2],
            x = [1, 2, 3],
            z = [2, 3, 4],
            y = [4, 5, 6],
            g1 = [3, 2, 1]
        )?
        .collect()?
    );
    Ok(())
}
