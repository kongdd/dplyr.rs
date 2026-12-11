use dplyr::{col, data_table, CountOptions, PolarsResult, R};

#[test]
fn counts_rows_and_resolves_output_names() -> PolarsResult<()> {
    let d = data_table!(n = ["b", "a", "b"], nn = [1, 1, 1], nnn = [0, 0, 0])?;
    let out = d.clone().count(["n", "nn", "n"]).collect()?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["n", "nn", "nnn"]));
    assert_eq!(out.column("n")?.str()?.get(0), Some("a"));
    assert_eq!(out.column("nnn")?.u32()?.into_no_null_iter().collect::<Vec<_>>(), [1, 2]);

    let out = d.clone().count([]).collect()?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["n"]));
    assert_eq!(out.column("n")?.u32()?.get(0), Some(3));
    assert_eq!(d.clone().count([]).count([]).collect()?.column("n")?.u32()?.get(0), Some(1));

    let out = d
        .count_with(["n"], CountOptions { name: Some("n"), sort: true, ..Default::default() })
        .collect()?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["n"]));
    assert_eq!(out.column("n")?.u32()?.into_no_null_iter().collect::<Vec<_>>(), [2, 1]);
    Ok(())
}

#[test]
fn weighted_count_skips_missing_and_sorts_stably() -> PolarsResult<()> {
    let d = data_table!(
        g = [Some("b"), Some("a"), Some("c"), Some("b"), Some("a"), Some("c"), None],
        w = [Some(5.0), Some(5.0), Some(f64::NAN), None, Some(-2.0), None, Some(3.0)]
    )?;
    let name = "total";
    let out = R! { d |> count(g, wt = w, sort = TRUE, name = @name, .drop = FALSE,) |> collect() }?;
    assert_eq!(
        out.column("g")?.str()?.iter().collect::<Vec<_>>(),
        [Some("b"), Some("a"), None, Some("c")]
    );
    assert_eq!(
        out.column(name)?.f64()?.into_no_null_iter().collect::<Vec<_>>(),
        [5.0, 3.0, 3.0, 0.0]
    );
    Ok(())
}

#[test]
fn extra_groups_are_transient_and_computed_on_ungrouped_input() -> PolarsResult<()> {
    let d = data_table!(g = ["b", "a", "a"], x = [1, 2, 2])?.group_by(["g"]);
    let out = R! { d |> count(x, rows = n(), g, wt = NULL, name = NULL) };
    assert_eq!(out.group_vars(), ["g"]);
    let out = out.collect()?;
    assert!(out.get_column_names().iter().map(|n| n.as_str()).eq(["g", "x", "rows", "n"]));
    assert_eq!(out.column("rows")?.u32()?.into_no_null_iter().collect::<Vec<_>>(), [3, 3]);
    assert_eq!(out.column("n")?.u32()?.into_no_null_iter().collect::<Vec<_>>(), [2, 1]);
    assert_eq!(R! { d |> count() }.group_vars(), ["g"]);
    assert!(R! { d |> ungroup() |> count(x) }.group_vars().is_empty());
    Ok(())
}

#[test]
fn empty_and_invalid_counts() -> PolarsResult<()> {
    let d = data_table!(g = Vec::<&str>::new(), w = Vec::<f64>::new())?;
    for drop in [true, false] {
        assert_eq!(
            d.clone()
                .count_with(["g"], CountOptions { drop, ..Default::default() })
                .collect()?
                .height(),
            0
        );
        assert_eq!(
            d.clone()
                .count_with([], CountOptions { drop, ..Default::default() })
                .collect()?
                .column("n")?
                .u32()?
                .get(0),
            Some(0)
        );
        let weighted = d
            .clone()
            .count_with([], CountOptions { wt: Some(col("w")), drop, ..Default::default() });
        assert_eq!(weighted.collect()?.column("n")?.f64()?.get(0), Some(0.0));
    }
    assert!(d.clone().count(["missing"]).collect().is_err());
    assert!(R! { d |> count(wt = g) |> collect() }.is_err());
    assert_eq!(R! { d |> count() |> count() |> collect() }?.column("n")?.u32()?.get(0), Some(1));
    Ok(())
}
