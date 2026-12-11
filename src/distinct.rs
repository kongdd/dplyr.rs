use polars::prelude::*;

pub(crate) fn distinct(
    mut plan: LazyFrame,
    marker: &str,
    groups: &[String],
    keys: &[&str],
    keep_all: bool,
) -> PolarsResult<LazyFrame> {
    if keys.is_empty() {
        // The constant marker also gives a zero-column table its single distinct row.
        return Ok(plan.unique_stable(None, UniqueKeepStrategy::First));
    }
    let schema = plan.collect_schema()?;
    let mut subset: Vec<_> =
        groups.iter().map(String::as_str).filter(|g| !keys.contains(g)).collect();
    for &key in keys {
        polars_ensure!(key != marker, ColumnNotFound: "{}", key);
        schema.try_get(key)?;
        if !subset.contains(&key) {
            subset.push(key);
        }
    }
    let mut subset: Vec<_> = subset.into_iter().map(|key| Expr::Column(key.into())).collect();
    plan = plan.unique_stable_generic(Some(subset.clone()), UniqueKeepStrategy::First);
    if !keep_all {
        subset.push(col(marker));
        plan = plan.select(subset);
    }
    Ok(plan)
}

pub(crate) fn n_distinct_columns(columns: &mut [Column], na_rm: bool) -> PolarsResult<Column> {
    let len = columns.iter().find(|c| c.len() != 1).map_or(1, Column::len);
    for column in columns.iter_mut() {
        if column.len() != len {
            polars_ensure!(column.len() == 1, ShapeMismatch: "incompatible n_distinct inputs");
            *column = column.new_from_index(0, len);
        }
    }
    if na_rm && len > 0 {
        let mut present = BooleanChunked::full(PlSmallStr::EMPTY, true, len);
        for column in columns.iter() {
            present = present & column.is_not_null();
            if column.dtype().is_float() {
                present = present & column.is_not_nan()?;
            }
        }
        for column in columns.iter_mut() {
            *column = column.filter(&present)?;
        }
    }
    let count = match columns {
        [] => 0,
        [first, ..] if first.is_empty() => 0,
        [only] => only.n_unique()?,
        [first, ..] => DataFrame::new(first.len(), vec![])?
            .group_by_with_series(columns.to_vec(), false, false)?
            .get_groups()
            .len(),
    };
    Ok(Column::new_scalar(PlSmallStr::EMPTY, Scalar::from(count as IdxSize), 1))
}
