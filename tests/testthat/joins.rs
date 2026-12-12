use dplyr::{join_left, join_right, semi_join, PolarsResult};
use polars::df;

// test-join.R:3,32 — keep x's order, even when the key is last in y.
#[test]
fn joins_preserve_row_and_column_order() -> PolarsResult<()> {
    let x = df!("a" => [1, 2, 3])?;
    let y = df!("b" => [1; 4], "c" => [2; 4], "a" => [4, 3, 2, 1])?;
    let expected = df!("a" => [1, 2, 3, 4], "b" => [1; 4], "c" => [2; 4])?;
    assert_eq!(join_left(&x, &y, "a")?, expected.head(Some(3)));
    assert_eq!(join_right(&x, &y, "a")?, expected);

    let x = df!("a" => [4, 3, 2, 1], "b" => [1; 4])?;
    let y = df!("b" => [1, 1], "c" => [2, 2], "a" => [2, 3])?;
    assert_eq!(semi_join(&x, &y, "a")?, x.slice(1, 2));
    Ok(())
}

// test-join.R:161,451 — null keys match, including all-null inputs.
#[test]
fn semi_join_matches_missing_keys() -> PolarsResult<()> {
    let x = df!("x" => [None, Some("1")])?;
    let y = df!("x" => [None, Some("2")])?;
    assert_eq!(semi_join(&x, &y, "x")?, x.head(Some(1)));
    let null = df!("x" => [None::<bool>])?;
    assert_eq!(semi_join(&null, &null, "x")?, null);
    Ok(())
}

// test-join-rows.R:1 — enumerate all matches in left-major order.
#[test]
fn duplicate_keys_expand_in_input_order() -> PolarsResult<()> {
    let x = df!("k" => [1, 1], "x" => [1, 2])?;
    let y = df!("k" => [1, 1], "y" => [1, 2])?;
    let expected = df!("k" => [1; 4], "x" => [1, 1, 2, 2], "y" => [1, 2, 1, 2])?;
    assert_eq!(join_left(&x, &y, "k")?, expected);
    assert_eq!(join_right(&x, &y, "k")?, expected);
    Ok(())
}

// test-join-rows.R:54,64 — append unmatched right rows after the matches.
#[test]
fn unmatched_rows_keep_their_keys() -> PolarsResult<()> {
    let x = df!("k" => [2, 1], "x" => [1, 2])?;
    let y = df!("k" => [3, 4, 1], "y" => [1, 2, 3])?;
    let left = df!("k" => [2, 1], "x" => [1, 2], "y" => [None, Some(3)])?;
    let right = df!("k" => [1, 3, 4], "x" => [Some(2), None, None], "y" => [3, 1, 2])?;
    assert_eq!(join_left(&x, &y, "k")?, left);
    assert_eq!(join_right(&x, &y, "k")?, right);
    Ok(())
}
