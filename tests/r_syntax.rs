use dplyr::{DataFrame, DataType, PolarsResult};
use dplyr::{R, data_table, dt, tibble};

fn ids(data: &DataFrame) -> Vec<i32> {
    data.column("id").unwrap().i32().unwrap().into_no_null_iter().collect()
}

fn numbers(data: &DataFrame, name: &str) -> Vec<Option<f64>> {
    data.column(name).unwrap().cast(&DataType::Float64).unwrap().f64().unwrap().iter().collect()
}

fn sites(data: &DataFrame) -> Vec<Option<&str>> {
    data.column("site").unwrap().str().unwrap().iter().collect()
}

#[test]
fn tibble_recycles_only_length_one() -> PolarsResult<()> {
    let d = tibble!(id = [1, 2], site = ["A"])?.collect()?;
    assert_eq!(ids(&d), [1, 2]);
    assert_eq!(sites(&d), [Some("A"), Some("A")]);
    assert!(tibble!(id = [1, 2], site = ["A", "B", "C"]).is_err());
    assert!(tibble!(id = [1], id = [2]).is_err());
    let empty = tibble!(id = Vec::<i32>::new(), site = ["A"])?.collect()?;
    assert_eq!(empty.shape(), (0, 2));
    Ok(())
}

#[test]
fn parallel_extrema_compare_rows_and_keep_missing_values() -> PolarsResult<()> {
    let d = tibble!(a = [Some(2.0), None, Some(f64::NAN)], b = [Some(1.0), Some(2.0), None])?;
    let out = R! { d |> mutate(lo = pmin(a, b), hi = pmax(a, 1.0)) |> collect() }?;
    assert_eq!(numbers(&out, "lo"), [Some(1.0), None, None]);
    let hi = numbers(&out, "hi");
    assert_eq!(hi[..2], [Some(2.0), None]);
    assert!(hi[2].is_some_and(f64::is_nan));
    Ok(())
}

#[test]
fn r_assignment_binds_success_and_returns_errors() -> PolarsResult<()> {
    let d = data_table!(id = [1, 2, 3])?;
    R! { selected <- d.clone() |> filter(id > 1) |> collect() }
    assert_eq!(ids(&selected), [2, 3]);

    let invalid = || -> PolarsResult<DataFrame> {
        R! { selected <- d |> select(missing) |> collect() }
        Ok(selected)
    };
    assert!(invalid().is_err());
    Ok(())
}

#[test]
fn r_assignment_block_reuses_results_across_rust_statements() -> PolarsResult<()> {
    let d = data_table!(id = [1, 2, 3])?;
    R! {
        selected <- d |> filter(id > 1) |> collect();
        let cutoff = selected.height() as i32;
        final_rows <- selected |> filter(id > @cutoff) |> collect()
    }
    assert_eq!(ids(&selected), [2, 3]);
    assert_eq!(ids(&final_rows), [3]);
    Ok(())
}

#[test]
fn r_block_wraps_success_and_propagates_errors() {
    let run = |name: &str| -> PolarsResult<DataFrame> {
        R! {
            let d = data_table!(id = [1, 2, 3])?;
            selected <- d |> filter(id > 1) |> collect();
            selected.select([name])?
        }
    };
    assert_eq!(ids(&run("id").unwrap()), [2, 3]);
    assert!(run("missing").is_err());
}

#[test]
fn dataframes_enter_both_pipelines_directly() -> PolarsResult<()> {
    let d = data_table!(id = [1, 2, 3])?.collect()?;
    let a = R! { d |> filter(id > 1) |> collect() }?;
    let b = dt!(d, id > 1, [id = id]).collect()?;
    assert_eq!(ids(&d), [1, 2, 3]);
    assert_eq!(ids(&a), [2, 3]);
    assert_eq!(ids(&a), ids(&b));
    Ok(())
}

#[test]
fn across_selects_non_group_columns_and_shares_input() -> PolarsResult<()> {
    let d = data_table!(
        g = [1, 1, 2],
        x = [Some(2.0), None, Some(4.0)],
        y = [3, 5, 7],
        site = ["A", "A", "B"]
    )?;
    let out = R! {d.clone() |> group_by(g) |>
    summarise(across(where(is_numeric), ~mean(.x, na_rm = true))) |> collect()}?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["g", "x", "y"]));
    assert_eq!(numbers(&out, "x"), [Some(2.0), Some(4.0)]);
    assert_eq!(numbers(&out, "y"), [Some(4.0), Some(7.0)]);

    let out = R! {d.clone() |> mutate(across(c(y, x), ~.x + y)) |> collect()}?;
    assert_eq!(numbers(&out, "x"), [Some(5.0), None, Some(11.0)]);
    let out = R! {d.clone() |> select(g, y) |> group_by(g) |>
    mutate(across(everything(), mean)) |> collect()}?;
    assert_eq!(numbers(&out, "y"), [Some(4.0), Some(4.0), Some(7.0)]);
    assert!(R! {d.clone() |> group_by(g) |> mutate(across(g, mean)) |> collect()}.is_err());
    assert!(R! {d |> summarise(across(missing, mean)) |> collect()}.is_err());
    Ok(())
}

#[test]
fn comparisons_precede_and_which_precedes_or() -> PolarsResult<()> {
    let d = data_table!(
        id = [1_i32, 2, 3, 4, 5, 6],
        Q = [Some(1.0), Some(3.0), Some(3.0), Some(1.0), Some(5.0), None],
        P = [2.0, 0.0, 2.0, 4.0, 0.0, 2.0]
    )?;
    let left = d.clone();
    let grouped = d.clone();
    let a = R! {d |> filter(Q == 1 | Q > 2 & P < 1)}.collect()?;
    let b = R! {left |> filter(Q > 2 & P < 1 | Q == 1)}.collect()?;
    let c = R! {grouped |> filter((Q == 1 | Q > 2) & P < 1)}.collect()?;
    assert_eq!(ids(&a), [1, 2, 4, 5]);
    assert_eq!(ids(&b), ids(&a));
    assert_eq!(ids(&c), [2, 5]);
    Ok(())
}

#[test]
fn r_negation_binds_after_comparison() -> PolarsResult<()> {
    let d = data_table!(
        id = [1_i32, 2, 3, 4, 5],
        Q = [Some(1.0), Some(3.0), None, Some(f64::NAN), Some(2.0)]
    )?;
    let explicit = d.clone();
    // In R, !Q > 2 means !(Q > 2), unlike Rust's ordinary unary precedence.
    let a = R! {d |> filter(!Q > 2)}.collect()?;
    let b = R! {explicit |> filter(!(Q > 2))}.collect()?;
    assert_eq!(ids(&a), [1, 5]);
    assert_eq!(ids(&a), ids(&b));
    Ok(())
}

#[test]
fn arithmetic_preserves_associativity_parentheses_and_float_division() -> PolarsResult<()> {
    let d = data_table!(Q = [8.0])?;
    let data = R! {d |> mutate(
        left = Q - 2 - 1,
        grouped = Q - (2 - 1),
        division = Q / 2 / 2,
        grouped_division = Q / (2 / 2),
        fraction = 1 / 2,
        negative = -Q * 2 + 3,
        product = Q + 2 * 3,
        grouped_product = (Q + 2) * 3
    )}
    .collect()?;
    for (name, expected) in [
        ("left", 5.0),
        ("grouped", 7.0),
        ("division", 2.0),
        ("grouped_division", 8.0),
        ("fraction", 0.5),
        ("negative", -13.0),
        ("product", 14.0),
        ("grouped_product", 30.0),
    ] {
        assert_eq!(numbers(&data, name), [Some(expected)], "{name}");
    }
    Ok(())
}

#[test]
fn external_values_are_explicit_even_when_a_column_has_the_same_name() -> PolarsResult<()> {
    struct Config {
        cutoff: f64,
    }
    let cutoff = 6.0;
    let cfg = Config { cutoff: 1.0 };
    let d = data_table!(id = [1_i32, 2, 3], Q = [2.0, 5.0, 9.0], cutoff = [3.0, 4.0, 10.0])?;
    let external = d.clone();
    let expression = d.clone();
    let a = R! {d |> filter(Q > cutoff)}.collect()?;
    let b = R! {external |> filter(Q > @cutoff)}.collect()?;
    let c = R! {expression |> filter(Q > @(cfg.cutoff + 1.0))}.collect()?;
    assert_eq!(ids(&a), [2]);
    assert_eq!(ids(&b), [3]);
    assert_eq!(ids(&c), [2, 3]);
    let keywords = data_table!(r#type = [1.0, 3.0])?;
    let keyword = R! {keywords |> filter(r#type > 2)}.collect()?;
    assert_eq!(keyword.height(), 1);
    assert_eq!(numbers(&keyword, "type"), [Some(3.0)]);
    Ok(())
}

#[test]
fn mutate_is_sequential_and_assign_reads_the_original_columns() -> PolarsResult<()> {
    let d = data_table!(id = [1_i32, 2], Q = [1.0, 2.0])?;
    let snapshot = d.clone();
    let a = R! {d |> mutate(Q = Q + 1, Q2 = Q * 2)}.collect()?;
    let b = R! {snapshot |> assign(Q = Q + 1, Q2 = Q * 2)}.collect()?;
    assert_eq!(numbers(&a, "Q"), [Some(2.0), Some(3.0)]);
    assert_eq!(numbers(&a, "Q2"), [Some(4.0), Some(6.0)]);
    assert_eq!(numbers(&b, "Q2"), [Some(2.0), Some(4.0)]);
    assert_eq!(
        a.get_column_names().iter().map(|n| n.as_str()).collect::<Vec<_>>(),
        ["id", "Q", "Q2"]
    );
    // One mutate call freezes its original groups even when the group key changes.
    let grouped = data_table!(g = ["a", "b", "b"])?;
    let frozen = R! {grouped |> group_by(g) |> mutate(g = "x", size = n())}.collect()?;
    assert_eq!(numbers(&frozen, "size"), [Some(1.0), Some(2.0), Some(2.0)]);
    Ok(())
}

#[test]
fn format_event_labels_in_mutate() -> PolarsResult<()> {
    let d = data_table!(
        time = [Some(-1i64), Some(0), Some(86400), None, Some(0)],
        days = [Some(1.25), Some(-0.0), Some(f64::INFINITY), None, Some(f64::NAN)]
    )?;
    let data = R! {
        d |> mutate(group_name = format(as_datetime(time), "%Y.%m.%d"),
                    label_days = sprintf("%.1f days", days)) |> collect()
    }?;
    let strings = |name| -> PolarsResult<Vec<_>> { Ok(data.column(name)?.str()?.iter().collect()) };
    assert_eq!(
        strings("group_name")?,
        [Some("1969.12.31"), Some("1970.01.01"), Some("1970.01.02"), None, Some("1970.01.01")]
    );
    assert_eq!(
        strings("label_days")?,
        [Some("1.2 days"), Some("-0.0 days"), Some("Inf days"), Some("NA days"), Some("NaN days")]
    );
    Ok(())
}

#[test]
fn unary_negation_preserves_signed_zero() -> PolarsResult<()> {
    let d = data_table!(Q = [Some(0.0), Some(-0.0), None])?;
    let data = R! {d |> mutate(inverse = 1 / (-Q), literal = 1 / (-0.0))}.collect()?;
    assert_eq!(numbers(&data, "inverse"), [Some(f64::NEG_INFINITY), Some(f64::INFINITY), None]);
    assert_eq!(numbers(&data, "literal"), [Some(f64::NEG_INFINITY); 3]);
    Ok(())
}

#[test]
fn missing_comparisons_and_explicit_guards_keep_r_semantics() -> PolarsResult<()> {
    let d = data_table!(
        id = [1_i32, 2, 3, 4, 5],
        Q = [Some(1.0), None, Some(f64::NAN), Some(3.0), Some(0.0)]
    )?;
    let guarded = d.clone();
    let computed = d.clone();
    let a = R! {d |> filter(Q != 1)}.collect()?;
    let b = R! {guarded |> filter(is_na(Q) | Q > 2)}.collect()?;
    let c = R! {computed |> filter(Q / Q > 0)}.collect()?;
    assert_eq!(ids(&a), [4, 5]);
    assert_eq!(ids(&b), [2, 3, 4]);
    assert_eq!(ids(&c), [1, 4]); // 0/0 creates NaN, whose comparison remains unknown.
    Ok(())
}

#[test]
fn dplyr_by_and_keyby_keep_their_distinct_group_order() -> PolarsResult<()> {
    let d = data_table!(
        site = [Some("b"), Some("a"), Some("b"), Some("c"), None],
        Q = [3.0, 4.0, 5.0, 1.0, 6.0]
    )?;
    let by = d.clone();
    let keyed = d.clone();
    let a = R! {d |> filter(Q > 2) |> group_by(site)
    |> summarise(Qmax = max(Q, na_rm = true))}
    .collect()?;
    let b = dt!(by, Q > 2, [Qmax = max(Q, na_rm = true)], by = site).collect()?;
    let c = dt!(keyed, Q > 2, [Qmax = max(Q, na_rm = true)], keyby = site).collect()?;
    assert_eq!(sites(&a), [Some("a"), Some("b"), None]);
    assert_eq!(sites(&b), [Some("b"), Some("a"), None]);
    assert_eq!(sites(&c), [None, Some("a"), Some("b")]);
    assert_eq!(numbers(&a, "Qmax"), [Some(4.0), Some(5.0), Some(6.0)]);
    Ok(())
}

#[test]
fn grouped_select_rename_and_arrange_preserve_metadata() -> PolarsResult<()> {
    let d = data_table!(
        site = ["b", "a", "b", "a"],
        year = [2020_i32, 2020, 2021, 2021],
        Q = [4.0, 5.0, 6.0, 7.0]
    )?;
    let result = R! {d |> group_by(site, year) |> select(Q) |> rename(station = site)
    |> summarise(total = sum(Q, na_rm = true)) |> arrange(station, desc(year))};
    assert_eq!(result.group_vars(), &["station".to_owned()]);
    let data = result.collect()?;
    assert_eq!(
        data.get_column_names().iter().map(|n| n.as_str()).collect::<Vec<_>>(),
        ["station", "year", "total"]
    );
    assert_eq!(numbers(&data, "year"), [Some(2021.0), Some(2020.0), Some(2021.0), Some(2020.0)]);
    assert_eq!(numbers(&data, "total"), [Some(7.0), Some(5.0), Some(6.0), Some(4.0)]);
    Ok(())
}

#[test]
fn summary_arguments_default_to_preserving_missing_values() -> PolarsResult<()> {
    let d = data_table!(Q = [Some(1.0), None, Some(3.0)])?;
    let data = R! {d |> summarise(
        n = n(), total = sum(Q), clean = sum(Q, na_rm = true),
        peak = max(Q), clean_peak = max(Q, na_rm = true)
    )}
    .collect()?;
    assert_eq!(numbers(&data, "n"), [Some(3.0)]);
    assert_eq!(numbers(&data, "total"), [None]);
    assert_eq!(numbers(&data, "clean"), [Some(4.0)]);
    assert_eq!(numbers(&data, "peak"), [None]);
    assert_eq!(numbers(&data, "clean_peak"), [Some(3.0)]);
    Ok(())
}

#[test]
fn lag_defaults_to_one_and_collect_can_finish_the_pipeline() -> PolarsResult<()> {
    let d = data_table!(Q = [Some(10.0), None, Some(30.0)])?;
    let data =
        R! {d |> mutate(previous = lag(Q), next = lead(Q), farther = lag(Q, n = 2)) |> collect()}?;
    assert_eq!(numbers(&data, "previous"), [None, Some(10.0), None]);
    assert_eq!(numbers(&data, "next"), [None, Some(30.0), None]);
    assert_eq!(numbers(&data, "farther"), [None, None, Some(10.0)]);
    Ok(())
}
