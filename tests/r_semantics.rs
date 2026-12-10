// Forty real-R cases check cell values, missing states, row/column order and groups.
// Numeric widths may differ. Not covered: lag(order_by), data.table's two missing
// sort policies, or its GForce mixed-NA/NaN reductions. Dependent summaries use
// the documented summarise(...).mutate(...) migration shown below.
use dplyr::*;
use polars::prelude::AnyValue;

fn observations() -> PolarsResult<Frame> {
    data_table!(
        "id" => [1_i32, 2, 3, 4, 5, 6, 7],
        "site" => [Some("b"), Some("A"), Some("a"), Some("b"), None, Some("A"), Some("B")],
        "Q" => [Some(3.0), None, Some(1.0), Some(3.0), Some(2.0), Some(f64::NAN), Some(0.0)],
        "P" => [Some(0.0), Some(1.0), Some(2.0), None, Some(4.0), Some(5.0), Some(6.0)]
    )
}

fn summary_data() -> PolarsResult<Frame> {
    data_table!(
        "site" => ["wet", "wet", "missing", "missing", "mixed", "mixed", "nan", "nan"],
        "Q" => [Some(1.0), Some(3.0), None, None, None, Some(5.0), Some(f64::NAN), Some(f64::NAN)]
    )
}

fn numeric_keys() -> PolarsResult<Frame> {
    data_table!(
        "key" => [None, Some(f64::NAN), Some(1.0), None, Some(f64::NAN), Some(1.0)],
        "id" => [1_i32, 2, 3, 4, 5, 6]
    )
}

fn vector_data() -> PolarsResult<Frame> {
    data_table!("Q" => [Some(10.0), None, Some(30.0), Some(50.0)])
}

fn frame(case: &str) -> PolarsResult<Frame> {
    let d = observations()?;
    Ok(match case {
        "filter_missing_predicates" => d.filter(col("Q").ne(1.0)),
        "filter_combines_with_and" => d.filter(col("Q").gt(1.0) & col("P").ge(0.0)),
        "filter_explicit_missing" => d.filter(is_na(col("Q")) | col("Q").gt(2.0)),
        "filter_empty_keeps_schema" => d.filter(col("Q").gt(100.0)),
        "three_valued_logic" => data_table!(
            "a" => [Some(false), Some(true), None, None],
            "b" => [None, None, Some(false), Some(true)]
        )?.mutate([("and", col("a") & col("b")), ("or", col("a") | col("b")), ("not", !col("a"))]),
        "select_reorders_columns" => d.select(["P", "id", "Q"]),
        "select_no_columns_keeps_height" => d.select([] as [&str; 0]),
        "select_missing_name_errors" => d.select(["Q", "missing"]),
        "select_any_of_skips_missing" => d.select_any(["Q", "missing", "site"]),
        "select_keeps_group_keys" => d.group_by(["site"]).select(["Q"]),
        "mutate_new_columns_sequential" => d.select(["id", "Q"]).mutate([
            ("Q2", col("Q") * 2.0), ("Q3", col("Q2") + 1.0), ("constant", lit(7.0)),
        ]),
        "mutate_replaces_in_place_sequential" => d.select(["id", "Q"])
            .mutate([("Q", col("Q") + 1.0), ("Q2", col("Q") * 2.0)]),
        "datatable_assign_rhs_parallel" => d.select(["id", "Q"])
            .assign([("Q", col("Q") + 1.0), ("Q2", col("Q") * 2.0)]),
        "mutate_new_column_before" => d.mutate([("valid", !is_na(col("Q")))])
            .relocate_before(["valid"], "Q"),
        "mutate_remove_column" => d.drop(["P"]),
        "mutate_invalid_length_errors" => d.mutate([("invalid", lit(Series::new("".into(), [1_i32, 2])))]),
        "group_dplyr_sorted_character" => d.group_by(["site"])
            .summarise([("ids", paste(col("id"), ":")), ("n", n())]).ungroup(),
        "group_datatable_first_seen" => d.by(["site"])
            .summarise([("ids", paste(col("id"), ":")), ("n", n())]),
        "group_datatable_keyby" => d.keyby(["site"])
            .summarise([("ids", paste(col("id"), ":")), ("n", n())]),
        "group_dplyr_distinguishes_na_nan" => numeric_keys()?.group_by(["key"])
            .summarise([("ids", paste(col("id"), ":"))]).ungroup(),
        "group_datatable_distinguishes_na_nan" => numeric_keys()?.by(["key"])
            .summarise([("ids", paste(col("id"), ":"))]),
        "summarise_missing_and_na_rm" => summary_data()?.group_by(["site"]).summarise([
            ("n", n()), ("sum", sum(col("Q"), false)), ("mean", mean(col("Q"), false)),
            ("min", min(col("Q"), false)), ("max", max(col("Q"), false)),
            ("sum_rm", sum(col("Q"), true)), ("mean_rm", mean(col("Q"), true)),
            ("min_rm", min(col("Q"), true)), ("max_rm", max(col("Q"), true)),
        ]).ungroup(),
        "summarise_mixed_na_nan_dplyr" => data_table!(
            "group" => ["na_nan", "na_nan", "na_nan", "na_nan", "nan_na", "nan_na", "nan_na", "nan_na"],
            "Q" => [Some(1.0), None, Some(f64::NAN), Some(2.0), Some(1.0), Some(f64::NAN), None, Some(2.0)]
        )?.group_by(["group"]).summarise([
            ("sum", sum(col("Q"), false)), ("mean", mean(col("Q"), false)),
            ("min", min(col("Q"), false)), ("max", max(col("Q"), false)),
        ]).ungroup(),
        "summarise_empty_ungrouped" => data_table!("Q" => Vec::<f64>::new())?.summarise([
            ("n", n()), ("sum", sum(col("Q"), false)), ("mean", mean(col("Q"), false)),
            ("min", min(col("Q"), false)), ("max", max(col("Q"), false)),
        ]),
        "summarise_empty_grouped" => data_table!("site" => Vec::<&str>::new(), "Q" => Vec::<f64>::new())?
            .group_by(["site"]).summarise([("n", n()), ("sum", sum(col("Q"), false))]).ungroup(),
        // R allows references within summarise; this documented migration uses a following mutate.
        "summarise_sequential_expressions" => summary_data()?.group_by(["site"])
            .summarise([("total", sum(col("Q"), true))]).ungroup().mutate([("twice", col("total") * 2.0)]),
        "summarise_drops_last_group_only" => data_table!(
            "a" => ["b", "a", "b"], "b" => [2.0, 1.0, 1.0], "Q" => [4.0, 5.0, 6.0]
        )?.group_by(["a", "b"]).summarise([("total", sum(col("Q"), false))]),
        "grouped_mutate_restores_row_order" => d.group_by(["site"])
            .mutate([("previous", lag(col("Q"), 1)), ("total", sum(col("Q"), true))]),
        "arrange_ascending_missing_last" => d.arrange([asc("Q")]),
        "arrange_descending_missing_last" => d.arrange([desc("Q")]),
        "arrange_multiple_keys" => d.arrange([asc("site"), desc("Q")]),
        "arrange_mixed_missing_stable_ascending" => data_table!(
            "id" => [1_i32, 2, 3, 4, 5, 6], "Q" => [Some(f64::NAN), None, Some(f64::NAN), None, Some(2.0), Some(1.0)]
        )?.arrange([asc("Q")]),
        "arrange_mixed_missing_stable_descending" => data_table!(
            "id" => [1_i32, 2, 3, 4, 5, 6], "Q" => [Some(f64::NAN), None, Some(f64::NAN), None, Some(2.0), Some(1.0)]
        )?.arrange([desc("Q")]),
        "comparisons_na_nan_are_unknown" => data_table!("Q" => [None, Some(f64::NAN), Some(1.0), Some(2.0)])?
            .mutate([("eq", col("Q").eq(1.0)), ("gt", col("Q").gt(1.0)), ("ne", col("Q").ne(1.0))]),
        "lag_lead_and_shift_padding" => vector_data()?.mutate([
            ("lag", lag(col("Q"), 1)), ("lead", lead(col("Q"), 1)),
            ("shift", lag(col("Q"), 1)), ("delta", col("Q") - lag(col("Q"), 1)),
        ]),
        "lag_two_fill_zero" => vector_data()?.mutate([("lag", lag_default(col("Q"), 2, lit(0.0)))]),
        "base_diff_shortens_length" => vector_data()?.j([("delta", diff(col("Q"), 1))]),
        "cumsum_na_propagates" => data_table!("Q" => [Some(1.0), None, Some(3.0), Some(4.0)])?
            .mutate([("total", cumsum(col("Q")))]),
        "cumsum_nan_then_na" => data_table!("Q" => [Some(1.0), Some(f64::NAN), Some(3.0), None, Some(5.0)])?
            .mutate([("total", cumsum(col("Q")))]),
        "cumsum_na_then_nan" => data_table!("Q" => [Some(1.0), None, Some(3.0), Some(f64::NAN), Some(5.0)])?
            .mutate([("total", cumsum(col("Q")))]),
        _ => panic!("no Rust mapping for R oracle case {case}"),
    })
}

fn check(case: &str) {
    // These controlled fixtures contain no commas or newlines in scalar values.
    let expected: Vec<Vec<_>> = include_str!("fixtures/r_semantics/golden.csv")
        .lines()
        .skip(1)
        .map(|row| row.split(',').collect::<Vec<_>>())
        .filter(|row| row[0] == case)
        .collect();
    assert!(!expected.is_empty(), "missing R oracle for {case}");
    let frame = frame(case).unwrap();
    if expected.iter().any(|row| row[3] == "error") {
        assert!(
            frame.collect().is_err(),
            "{case}: R rejected this operation"
        );
        return;
    }
    let groups = frame.group_vars().join("|");
    let data = frame.collect().unwrap_or_else(|e| panic!("{case}: {e}"));
    let columns: Vec<_> = expected
        .iter()
        .filter(|r| r[3].starts_with("schema:"))
        .map(|r| r[2])
        .collect();
    let actual_columns: Vec<_> = data
        .get_column_names()
        .iter()
        .map(|name| name.to_string())
        .collect();
    assert_eq!(actual_columns, columns, "{case}: column order");
    for row in expected {
        let index: usize = row[1].parse().unwrap();
        let name = row[2];
        let tag = row[3];
        let value = row[4];
        match tag {
            "height" => assert_eq!(data.height(), value.parse().unwrap(), "{case}: height"),
            "groups" => assert_eq!(groups, value, "{case}: grouping metadata"),
            "schema:integer" | "schema:double" => {
                assert!(
                    data.column(name).unwrap().dtype().is_primitive_numeric(),
                    "{case}: {name} numeric schema"
                );
            }
            "schema:character" => assert_eq!(data.column(name).unwrap().dtype(), &DataType::String),
            "schema:logical" => assert_eq!(data.column(name).unwrap().dtype(), &DataType::Boolean),
            "na" => assert!(
                matches!(
                    data.column(name).unwrap().get(index - 1).unwrap(),
                    AnyValue::Null
                ),
                "{case}: [{index}, {name}] must be NA, not NaN"
            ),
            "character" => assert_eq!(
                data.column(name).unwrap().str().unwrap().get(index - 1),
                Some(value),
                "{case}: [{index}, {name}]"
            ),
            "logical" => assert_eq!(
                data.column(name).unwrap().bool().unwrap().get(index - 1),
                Some(value == "TRUE"),
                "{case}: [{index}, {name}]"
            ),
            "integer" | "double" | "nan" => {
                let column = data.column(name).unwrap().cast(&DataType::Float64).unwrap();
                let actual = column
                    .f64()
                    .unwrap()
                    .get(index - 1)
                    .unwrap_or_else(|| panic!("{case}: [{index}, {name}] unexpected NA"));
                if tag == "nan" {
                    assert!(actual.is_nan(), "{case}: [{index}, {name}] must be NaN");
                } else {
                    let expected: f64 = value.parse().unwrap();
                    assert!(
                        actual == expected
                            || (actual.is_finite()
                                && expected.is_finite()
                                && (actual - expected).abs()
                                    <= 1e-12 * actual.abs().max(expected.abs()).max(1.0)),
                        "{case}: [{index}, {name}] Rust={actual}, R={expected}"
                    );
                }
            }
            _ => panic!("unknown R oracle tag {tag}"),
        }
    }
}

macro_rules! cases {
    ($($name:ident),+ $(,)?) => { $(#[test] fn $name() { check(stringify!($name)); })+ };
}

cases!(
    filter_missing_predicates,
    filter_combines_with_and,
    filter_explicit_missing,
    filter_empty_keeps_schema,
    three_valued_logic,
    select_reorders_columns,
    select_no_columns_keeps_height,
    select_missing_name_errors,
    select_any_of_skips_missing,
    select_keeps_group_keys,
    mutate_new_columns_sequential,
    mutate_replaces_in_place_sequential,
    datatable_assign_rhs_parallel,
    mutate_new_column_before,
    mutate_remove_column,
    mutate_invalid_length_errors,
    group_dplyr_sorted_character,
    group_datatable_first_seen,
    group_datatable_keyby,
    group_dplyr_distinguishes_na_nan,
    group_datatable_distinguishes_na_nan,
    summarise_missing_and_na_rm,
    summarise_mixed_na_nan_dplyr,
    summarise_empty_ungrouped,
    summarise_empty_grouped,
    summarise_sequential_expressions,
    summarise_drops_last_group_only,
    grouped_mutate_restores_row_order,
    arrange_ascending_missing_last,
    arrange_descending_missing_last,
    arrange_multiple_keys,
    arrange_mixed_missing_stable_ascending,
    arrange_mixed_missing_stable_descending,
    comparisons_na_nan_are_unknown,
    lag_lead_and_shift_padding,
    lag_two_fill_zero,
    base_diff_shortens_length,
    cumsum_na_propagates,
    cumsum_nan_then_na,
    cumsum_na_then_nan,
);

#[test]
fn dependent_summaries_require_an_explicit_following_mutate() {
    let result = summary_data()
        .unwrap()
        .group_by(["site"])
        .summarise([
            ("total", sum(col("Q"), true)),
            ("twice", col("total") * 2.0),
        ])
        .collect();
    assert!(result.is_err());
}
