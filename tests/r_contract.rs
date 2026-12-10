use dplyr::*;

#[test]
fn mutate_freezes_current_groups_until_the_call_finishes() -> PolarsResult<()> {
    let data = data_table!("g" => ["a", "b", "a", "b"], "x" => [1.0, 10.0, 3.0, 20.0])?
        .group_by(["g"])
        .mutate([("g", lit("merged")), ("old_total", sum(col("x"), true))])
        .mutate([("new_total", sum(col("x"), true))])
        .collect()?;
    assert_eq!(
        data.column("old_total")?.f64()?.iter().collect::<Vec<_>>(),
        [Some(4.0), Some(30.0), Some(4.0), Some(30.0)]
    );
    assert_eq!(
        data.column("new_total")?.f64()?.iter().collect::<Vec<_>>(),
        vec![Some(34.0); 4]
    );
    Ok(())
}

#[test]
fn empty_projection_remains_a_table_for_later_operations() -> PolarsResult<()> {
    let empty = data_table!("x" => [1, 2, 3])?.select([] as [&str; 0]);
    assert_eq!(empty.clone().collect()?.shape(), (3, 0));
    let filled = empty.mutate([("constant", lit(7_i32))]).collect()?;
    assert_eq!(
        filled.column("constant")?.i32()?.iter().collect::<Vec<_>>(),
        [Some(7); 3]
    );
    let zero = data_table!("x" => Vec::<f64>::new())?
        .select([] as [&str; 0])
        .mutate([("constant", lit(7_i32))])
        .collect()?;
    assert_eq!(zero.shape(), (0, 1));
    Ok(())
}

#[test]
fn rename_updates_group_metadata_and_all_keys_are_atomic() -> PolarsResult<()> {
    let data = data_table!("site" => ["b", "a"], "x" => [1.0, 2.0])?
        .group_by(["site"])
        .rename([("station", "site")]);
    assert_eq!(data.group_vars(), ["station"]);
    let data = data
        .summarise([("total", sum(col("x"), false))])
        .collect()?;
    assert_eq!(
        data.get_column_names()
            .iter()
            .map(|n| n.as_str())
            .collect::<Vec<_>>(),
        ["station", "total"]
    );
    assert_eq!(
        data.column("station")?.str()?.iter().collect::<Vec<_>>(),
        [Some("a"), Some("b")]
    );
    let swapped = data_table!("a" => [1_i32], "b" => [2_i32])?
        .rename([("b", "a"), ("a", "b")])
        .collect()?;
    assert_eq!(swapped.column("a")?.i32()?.get(0), Some(2));
    let renamed = data_table!("g" => ["a", "b"])?
        .group_by(["g"])
        .rename([("first", "g"), ("last", "g")]);
    assert_eq!(renamed.group_vars(), ["last"]);
    assert_eq!(renamed.collect()?.get_column_names()[0].as_str(), "last");
    let relocated = data_table!("a" => [1], "b" => [2], "c" => [3], "d" => [4])?
        .relocate_before(["b", "d"], "d")
        .relocate_after(["a"], "a")
        .collect()?;
    assert_eq!(
        relocated
            .get_column_names()
            .iter()
            .map(|n| n.as_str())
            .collect::<Vec<_>>(),
        ["a", "c", "b", "d"]
    );
    Ok(())
}

#[test]
fn short_vectors_and_inline_nan_comparisons_are_safe() -> PolarsResult<()> {
    let data = data_table!("x" => [0.0, 1.0])?;
    let short = data.clone().j([("delta", diff(col("x"), 100))]).collect()?;
    assert_eq!(short.shape(), (0, 1));
    let compared = data
        .clone()
        .mutate([("valid", (col("x") / col("x")).gt(0.0))])
        .collect()?;
    assert_eq!(
        compared.column("valid")?.bool()?.iter().collect::<Vec<_>>(),
        [None, Some(true)]
    );
    assert!(data
        .clone()
        .mutate([("bad", lag(col("x"), -1))])
        .collect()
        .is_err());
    assert!(data.j([("__r_rows", lit(1_i32))]).collect().is_err());
    Ok(())
}

#[test]
fn numeric_keyby_orders_na_then_nan_then_finite_keys() -> PolarsResult<()> {
    let result = data_table!("key" => [Some(1.0), Some(f64::NAN), None, Some(-2.0)])?
        .keyby(["key"])
        .summarise([("n", n())])
        .collect()?;
    let keys = result.column("key")?.f64()?.iter().collect::<Vec<_>>();
    assert_eq!(keys[0], None);
    assert!(keys[1].unwrap().is_nan());
    assert_eq!(&keys[2..], &[Some(-2.0), Some(1.0)]);
    Ok(())
}
