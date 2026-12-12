//! 分组、列选择与管道操作；保留 dplyr / data.table 各自的规则。
use crate::expr::{col, is_na, RExpr};
use polars::prelude::{self as pl, IntoLazy, LazyFrame, Schema, SortMultipleOptions};
pub use polars::prelude::{
    Column, DataFrame, DataType, NamedFrom, PolarsError, PolarsResult, Series,
};

/// 对应 R 的 `name %in% names(data)`，只检查列名，不读取列值。
pub fn has_name(data: &DataFrame, name: &str) -> bool {
    data.get_column_index(name).is_some()
}

pub trait DataFrameExt {
    /// 检查表中是否有该列。
    fn has_name(&self, name: &str) -> bool;
}

impl DataFrameExt for DataFrame {
    fn has_name(&self, name: &str) -> bool {
        has_name(self, name)
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum GroupOrder {
    Dplyr,
    By,
    KeyBy,
}

#[derive(Clone)]
pub struct Frame {
    plan: PolarsResult<LazyFrame>,
    groups: Vec<String>,
    order: GroupOrder,
    row_marker: String,
}

/// 列选择器只匹配用户列；across 不选择分组键。
pub enum Across<'a> {
    Names(&'a [&'a str]),
    Everything,
    Numeric,
}

/// `count` 的权重、排序、结果列名及未出现水平的处理方式。
pub struct CountOptions<'a> {
    pub wt: Option<RExpr>,
    pub sort: bool,
    pub name: Option<&'a str>,
    pub drop: bool,
}

impl Default for CountOptions<'_> {
    fn default() -> Self {
        Self { wt: None, sort: false, name: None, drop: true }
    }
}

pub struct Sort {
    expr: RExpr,
    descending: bool,
}
pub fn asc(name: &str) -> Sort {
    Sort { expr: col(name), descending: false }
}
pub fn desc(name: &str) -> Sort {
    Sort { expr: col(name), descending: true }
}

fn names<I, S>(values: I) -> Vec<String>
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    let mut out = Vec::new();
    for value in values {
        if !out.iter().any(|v| v == value.as_ref()) {
            out.push(value.as_ref().to_owned());
        }
    }
    out
}

fn error(message: &'static str) -> PolarsError {
    PolarsError::InvalidOperation(message.into())
}

fn schema(plan: &mut LazyFrame, hidden: &str) -> PolarsResult<Schema> {
    Ok(plan
        .collect_schema()?
        .iter()
        .filter(|(name, _)| name.as_str() != hidden)
        .map(|(name, dtype)| (name.clone(), dtype.clone()))
        .collect())
}

fn keyby_sort_keys(s: &Schema, groups: &[String]) -> PolarsResult<Vec<pl::Expr>> {
    let mut keys = Vec::new();
    for name in groups {
        let e = pl::col(name);
        if s.try_get(name)?.is_float() {
            keys.push(
                pl::when(e.clone().is_null())
                    .then(pl::lit(0))
                    .when(e.clone().is_nan())
                    .then(pl::lit(1))
                    .otherwise(pl::lit(2)),
            );
        }
        keys.push(e);
    }
    Ok(keys)
}

impl From<DataFrame> for Frame {
    fn from(data: DataFrame) -> Self {
        Self::new(data)
    }
}

impl From<&DataFrame> for Frame {
    fn from(data: &DataFrame) -> Self {
        Self::new(data.clone())
    }
}

impl From<&Frame> for Frame {
    fn from(frame: &Frame) -> Self {
        frame.clone()
    }
}

impl TryFrom<Frame> for DataFrame {
    type Error = PolarsError;

    fn try_from(frame: Frame) -> PolarsResult<Self> {
        frame.collect()
    }
}

impl Frame {
    pub fn new(mut data: DataFrame) -> Self {
        let mut row_marker = "__r_rows".to_owned();
        while data.column(&row_marker).is_ok() {
            row_marker.push('_');
        }
        // Polars 的空列投影丢失行数；内部标记保证 select([]) 和后续 mutate 仍按原行数运行。
        let marker =
            Column::new_scalar(row_marker.clone().into(), pl::Scalar::from(true), data.height());
        let plan = data.with_column(marker).map(|_| ()).map(|_| data.lazy());
        Self { plan, groups: Vec::new(), order: GroupOrder::Dplyr, row_marker }
    }

    pub fn group_vars(&self) -> &[String] {
        &self.groups
    }

    pub fn collect(self) -> PolarsResult<DataFrame> {
        let mut data = self.plan?.collect()?;
        data.drop_in_place(&self.row_marker)?;
        Ok(data)
    }

    pub fn pipe<T>(self, f: impl FnOnce(Self) -> T) -> T {
        f(self)
    }

    fn edit(mut self, f: impl FnOnce(LazyFrame, &str) -> PolarsResult<LazyFrame>) -> Self {
        self.plan = self.plan.and_then(|plan| f(plan, &self.row_marker));
        self
    }

    pub fn filter(self, predicate: RExpr) -> Self {
        let groups = self.groups.clone();
        self.edit(|mut plan, marker| {
            let mut expr = predicate.resolve(&schema(&mut plan, marker)?)?;
            if !groups.is_empty() {
                expr = expr.over(groups.iter().map(pl::col).collect::<Vec<_>>())?;
            }
            Ok(plan.filter(expr))
        })
    }

    /// 按分组键与指定列去重，保留首次出现的行；未指定列时按整行去重。
    pub fn distinct(self, keys: &[&str], keep_all: bool) -> Self {
        let groups = self.groups.clone();
        self.edit(|plan, marker| crate::distinct::distinct(plan, marker, &groups, keys, keep_all))
    }

    pub fn select<I, S>(self, columns: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let mut selected = names(columns);
        let mut required: Vec<_> =
            self.groups.iter().filter(|g| !selected.contains(g)).cloned().collect();
        required.append(&mut selected);
        self.edit(|mut plan, marker| {
            let available = schema(&mut plan, marker)?;
            for name in &required {
                available.try_get(name)?;
            }
            let mut exprs: Vec<_> = required.iter().map(pl::col).collect();
            exprs.push(pl::col(marker));
            Ok(plan.select(exprs))
        })
    }

    pub fn select_any<I, S>(mut self, columns: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let columns = names(columns);
        if let Ok(plan) = self.plan.as_mut() {
            match schema(plan, &self.row_marker) {
                Ok(s) => return self.select(columns.into_iter().filter(|name| s.contains(name))),
                Err(e) => self.plan = Err(e),
            }
        }
        self
    }

    #[doc(hidden)]
    pub fn with_across(
        mut self,
        selection: Across<'_>,
        apply: impl FnOnce(Self, &[String]) -> Self,
    ) -> Self {
        let Ok(plan) = self.plan.as_mut() else {
            return self;
        };
        let selected = schema(plan, &self.row_marker).and_then(|s| {
            if let Across::Names(columns) = selection {
                for &column in columns {
                    s.try_get(column)?;
                    if self.groups.iter().any(|key| key == column) {
                        return Err(error("across cannot select a grouping column"));
                    }
                }
                return Ok(names(columns));
            }
            Ok(s.iter()
                .filter(|(name, dtype)| {
                    !self.groups.iter().any(|key| key == name.as_str())
                        && (matches!(selection, Across::Everything) || dtype.is_primitive_numeric())
                })
                .map(|(name, _)| name.to_string())
                .collect())
        });
        match selected {
            Ok(columns) => apply(self, &columns),
            Err(e) => {
                self.plan = Err(e);
                self
            }
        }
    }

    /// dplyr mutate：新增/替换列按书写顺序求值，组内计算回填原行序。
    pub fn mutate<'a>(self, columns: impl IntoIterator<Item = (&'a str, RExpr)>) -> Self {
        let columns: Vec<_> = columns.into_iter().map(|(name, e)| (name.to_owned(), e)).collect();
        let groups = self.groups.clone();
        self.edit(|mut plan, marker| {
            let initial = schema(&mut plan, marker)?;
            let mut keys = groups.clone();
            let mut frozen = Vec::new();
            // 修改分组键时，本次 mutate 仍使用调用前的组；调用完成后新键才生效。
            if columns.iter().any(|(name, _)| groups.contains(name)) {
                for (i, key) in keys.iter_mut().enumerate() {
                    let mut tmp = format!("{marker}_group_{i}");
                    while initial.contains(&tmp) || columns.iter().any(|(n, _)| n == &tmp) {
                        tmp.push('_');
                    }
                    plan = plan.with_column(pl::col(&*key).alias(&tmp));
                    *key = tmp.clone();
                    frozen.push(tmp);
                }
            }
            for (name, expr) in columns {
                if name == marker {
                    return Err(error("reserved internal column name"));
                }
                let mut expr = expr.resolve(&schema(&mut plan, marker)?)?;
                // 直接传入的常量按整表长度校验，不在各组内重复展开。
                if !keys.is_empty() && !matches!(expr, pl::Expr::Literal(_)) {
                    expr = expr.over(keys.iter().map(pl::col).collect::<Vec<_>>())?;
                }
                plan = plan.with_column(expr.alias(name));
            }
            Ok(if frozen.is_empty() { plan } else { plan.drop(pl::cols(frozen)) })
        })
    }

    /// data.table 的一次批量 :=：所有右侧表达式读取本次赋值前的列。
    pub fn assign<'a>(self, columns: impl IntoIterator<Item = (&'a str, RExpr)>) -> Self {
        let groups = self.groups.clone();
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            let mut exprs = Vec::new();
            for (name, expr) in columns {
                if name == marker {
                    return Err(error("reserved internal column name"));
                }
                let mut expr = expr.resolve(&s)?;
                if !groups.is_empty() {
                    expr = expr.over(groups.iter().map(pl::col).collect::<Vec<_>>())?;
                }
                exprs.push(expr.alias(name));
            }
            Ok(plan.with_columns(exprs))
        })
    }

    pub fn drop<I, S>(self, columns: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let removed = names(columns);
        let groups = self.groups.clone();
        self.edit(|mut plan, marker| {
            if removed.iter().any(|name| groups.contains(name) || name == marker) {
                return Err(error("cannot remove grouping columns; call ungroup first"));
            }
            let s = schema(&mut plan, marker)?;
            for name in &removed {
                s.try_get(name)?;
            }
            Ok(plan.drop(pl::cols(removed)))
        })
    }

    pub fn rename<'a>(mut self, pairs: impl IntoIterator<Item = (&'a str, &'a str)>) -> Self {
        let mut unique: Vec<(&str, &str)> = Vec::new(); // (新名, 旧名)，同一旧名取最后一次。
        for pair in pairs {
            if let Some(existing) = unique.iter_mut().find(|p| p.1 == pair.1) {
                *existing = pair;
            } else {
                unique.push(pair);
            }
        }
        let pairs = unique;
        for group in &mut self.groups {
            if let Some((new, _)) = pairs.iter().find(|(_, old)| *old == group.as_str()) {
                *group = (*new).to_owned();
            }
        }
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            for (new, old) in &pairs {
                s.try_get(old)?;
                if *new == marker {
                    return Err(error("reserved internal column name"));
                }
            }
            Ok(plan.rename(pairs.iter().map(|p| p.1), pairs.iter().map(|p| p.0), true))
        })
    }

    pub fn relocate_before<I, S>(self, columns: I, anchor: &str) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        self.relocate(names(columns), anchor, false)
    }

    pub fn relocate_after<I, S>(self, columns: I, anchor: &str) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        self.relocate(names(columns), anchor, true)
    }

    fn relocate(self, selected: Vec<String>, anchor: &str, after: bool) -> Self {
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            for name in &selected {
                s.try_get(name)?;
            }
            let original: Vec<_> = s.iter_names().map(|n| n.to_string()).collect();
            let anchor_index = original
                .iter()
                .position(|n| n == anchor)
                .ok_or_else(|| error("relocate anchor must be an existing column"))?;
            let index = original[..anchor_index + usize::from(after)]
                .iter()
                .filter(|n| !selected.contains(n))
                .count();
            let mut order: Vec<_> =
                original.into_iter().filter(|n| !selected.contains(n)).collect();
            order.splice(index..index, selected);
            order.push(marker.to_owned());
            Ok(plan.select(order.iter().map(pl::col).collect::<Vec<_>>()))
        })
    }

    pub fn group_by<I, S>(self, keys: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        self.grouped(names(keys), GroupOrder::Dplyr)
    }
    pub fn by<I, S>(self, keys: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        self.grouped(names(keys), GroupOrder::By)
    }
    pub fn keyby<I, S>(self, keys: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        self.grouped(names(keys), GroupOrder::KeyBy)
    }

    fn grouped(mut self, groups: Vec<String>, order: GroupOrder) -> Self {
        self.groups = groups.clone();
        self.order = order;
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            for name in &groups {
                s.try_get(name)?;
            }
            Ok(plan)
        })
    }

    pub fn ungroup(mut self) -> Self {
        self.groups.clear();
        self
    }

    /// 按原有分组与额外键计数，结果仅保留原有分组。
    pub fn count<'a>(self, keys: impl IntoIterator<Item = &'a str>) -> Self {
        self.count_with(keys, CountOptions::default())
    }

    /// 可选权重求和（忽略 NA/NaN）、降序排序和结果列名。
    pub fn count_with<'a>(
        self,
        keys: impl IntoIterator<Item = &'a str>,
        options: CountOptions<'_>,
    ) -> Self {
        self.count_by(keys.into_iter().map(|key| (key, None)), options)
    }

    /// `Some(expr)` 先在未分组数据上计算该键，`None` 直接引用已有列。
    pub fn count_by<'a>(
        mut self,
        keys: impl IntoIterator<Item = (&'a str, Option<RExpr>)>,
        options: CountOptions<'_>,
    ) -> Self {
        let CountOptions { wt, sort, name, drop } = options;
        let original = std::mem::take(&mut self.groups);
        let order = self.order;
        let keys: Vec<_> = keys.into_iter().collect();
        let groups = names(original.iter().map(String::as_str).chain(keys.iter().map(|(k, _)| *k)));
        let mut computed =
            keys.into_iter().filter_map(|(key, expr)| expr.map(|expr| (key, expr))).peekable();
        if computed.peek().is_some() {
            self = self.mutate(computed);
        }
        if !drop {
            self = self.edit(|mut plan, marker| {
                let s = schema(&mut plan, marker)?;
                for key in &groups {
                    let dtype = s.try_get(key)?;
                    if dtype.is_categorical() {
                        return Err(error(
                            "count with .drop = FALSE does not support Polars Categorical: its shared dictionary is not a fixed factor domain",
                        ));
                    }
                    if dtype.is_enum() {
                        return Err(error("count with .drop = FALSE does not expand Polars Enum levels"));
                    }
                }
                Ok(plan)
            });
        }
        let mut default = String::from("n");
        while name.is_none() && groups.contains(&default) {
            default.push('n');
        }
        let name = name.unwrap_or(&default);
        // 显式指定同名列时，先按原键汇总、排序，再用计数替换该键。
        let temporary = groups.iter().any(|key| key == name).then(|| {
            let mut temporary = format!("{}_count", self.row_marker);
            while groups.contains(&temporary) {
                temporary.push('_');
            }
            temporary
        });
        let output = temporary.as_deref().unwrap_or(name);
        let value = wt.map_or_else(crate::n, |wt| crate::sum(wt, true));
        let mut out = self.grouped(groups, GroupOrder::Dplyr).summarise([(output, value)]);
        if sort {
            out = out.arrange([desc(output)]);
        }
        if let Some(temporary) = temporary {
            out = out.ungroup().assign([(name, col(&temporary))]).drop([temporary]);
        }
        out.groups = original;
        out.order = order;
        out
    }

    pub fn summarise<'a>(mut self, columns: impl IntoIterator<Item = (&'a str, RExpr)>) -> Self {
        let groups = self.groups.clone();
        let order = self.order;
        if order == GroupOrder::Dplyr {
            self.groups.pop();
        } else {
            self.groups.clear();
        }
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            let mut seen = Vec::new();
            let mut exprs = Vec::new();
            for (name, expr) in columns {
                if !expr.scalar {
                    return Err(error("summarise requires one value per group"));
                }
                if name == marker || groups.iter().any(|key| key == name) || seen.contains(&name) {
                    return Err(error(
                        "summarise output names must be unique and distinct from group keys",
                    ));
                }
                if expr.columns.iter().any(|c| seen.iter().any(|n| *n == c)) {
                    return Err(error(
                        "dependent summaries are not supported; use a following mutate",
                    ));
                }
                exprs.push(expr.resolve(&s)?.alias(name));
                seen.push(name);
            }
            plan = if groups.is_empty() {
                // 即使后续投影丢弃所有汇总列，标记也须保留汇总后的一行。
                exprs.push(pl::lit(Series::new(marker.into(), [true])).alias(marker));
                plan.select(exprs)
            } else {
                exprs.push(pl::lit(true).alias(marker));
                plan.group_by_stable(groups.iter().map(pl::col).collect::<Vec<_>>()).agg(exprs)
            };
            if order == GroupOrder::Dplyr && !groups.is_empty() {
                plan = plan.sort(
                    groups,
                    SortMultipleOptions::default().with_nulls_last(true).with_maintain_order(true),
                );
            } else if order == GroupOrder::KeyBy && !groups.is_empty() {
                let s = schema(&mut plan, marker)?;
                plan = plan.sort_by_exprs(
                    keyby_sort_keys(&s, &groups)?,
                    SortMultipleOptions::default().with_nulls_last(false).with_maintain_order(true),
                );
            }
            Ok(plan)
        })
    }

    /// dplyr arrange：NA/NaN 同在末尾、相互稳定，升序与降序均如此。
    pub fn arrange(self, order: impl IntoIterator<Item = Sort>) -> Self {
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            let mut keys = Vec::new();
            let mut descending = Vec::new();
            for sort in order {
                let value = sort.expr.resolve(&s)?;
                let missing = is_na(sort.expr).resolve(&s)?;
                keys.push(pl::when(missing).then(pl::lit(pl::NULL)).otherwise(value));
                descending.push(sort.descending);
            }
            Ok(plan.sort_by_exprs(
                keys,
                SortMultipleOptions::default()
                    .with_order_descending_multi(descending)
                    .with_nulls_last(true)
                    .with_maintain_order(true),
            ))
        })
    }

    /// 各组按指定列升序取行；负 n 从组大小扣减，缺测值排在末尾。
    pub fn slice_min(self, order_by: &str, n: i64, with_ties: bool, na_rm: bool) -> Self {
        self.slice_extrema(asc(order_by), n, with_ties, na_rm)
    }

    /// 各组按指定列降序取行；负 n 从组大小扣减，缺测值排在末尾。
    pub fn slice_max(self, order_by: &str, n: i64, with_ties: bool, na_rm: bool) -> Self {
        self.slice_extrema(desc(order_by), n, with_ties, na_rm)
    }

    fn slice_extrema(self, sort: Sort, n: i64, with_ties: bool, na_rm: bool) -> Self {
        let groups = self.groups.clone();
        let order = self.order;
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            let value = sort.expr.resolve(&s)?;
            if n == 0 {
                return Ok(plan.limit(0));
            }
            let missing = is_na(sort.expr).resolve(&s)?;
            let fresh = |suffix| {
                let mut name = format!("{marker}{suffix}");
                while s.contains(&name) {
                    name.push('_');
                }
                name
            };
            let key_name = fresh("_slice_key");
            let pos_name = fresh("_slice_pos");
            let key = pl::col(&key_name);
            let pos = pl::col(&pos_name);
            let mut group_keys: Vec<_> = groups.iter().map(pl::col).collect();
            let over_groups = |e: pl::Expr| {
                if group_keys.is_empty() {
                    Ok(e)
                } else {
                    e.over(&group_keys)
                }
            };

            let mut keys = match order {
                GroupOrder::By if !groups.is_empty() => {
                    plan = plan.with_row_index(&pos_name, None);
                    vec![over_groups(pos.clone().first())?]
                }
                GroupOrder::KeyBy => keyby_sort_keys(&s, &groups)?,
                _ => group_keys.clone(),
            };
            let mut descending = vec![false; keys.len()];
            let mut nulls_last = vec![order != GroupOrder::KeyBy; keys.len()];
            keys.push(key.clone());
            descending.push(sort.descending);
            nulls_last.push(true);
            plan = plan
                .with_column(
                    pl::when(missing).then(pl::lit(pl::NULL)).otherwise(value).alias(&key_name),
                )
                .sort_by_exprs(
                    keys,
                    SortMultipleOptions::default()
                        .with_order_descending_multi(descending)
                        .with_nulls_last_multi(nulls_last)
                        .with_maintain_order(true),
                )
                .with_column(over_groups(pl::col(marker).cum_count(false))?.alias(&pos_name));

            // 负 n 按过滤缺测之前的组大小计算。
            let mut size = pl::lit(n);
            if n < 0 {
                size = over_groups(pl::len())?.cast(DataType::Int64) + size;
            }
            let mut rank = pos;
            if with_ties {
                group_keys.push(key.clone());
                rank = rank.min().over(group_keys)?;
            }
            if na_rm {
                rank = pl::when(key.is_not_null()).then(rank).otherwise(pl::lit(pl::NULL));
            }
            Ok(plan
                .filter(rank.cast(DataType::Int64).lt_eq(size))
                .drop(pl::cols([key_name, pos_name])))
        })
    }

    /// data.table 的 DT[i, j, by]：先筛行，再按首次出现的键分组汇总。
    pub fn dt<'a, I, S>(
        self,
        i: RExpr,
        j: impl IntoIterator<Item = (&'a str, RExpr)>,
        by: I,
    ) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        self.filter(i).by(by).summarise(j)
    }

    /// 单独计算列/向量表达式；例如 data.table 的 DT[, .(delta = diff(Q))]。
    pub fn j<'a>(mut self, columns: impl IntoIterator<Item = (&'a str, RExpr)>) -> Self {
        self.groups.clear();
        self.edit(|mut plan, marker| {
            let s = schema(&mut plan, marker)?;
            let mut exprs = Vec::new();
            for (name, expr) in columns {
                if name == marker {
                    return Err(error("reserved internal column name"));
                }
                exprs.push(expr.resolve(&s)?.alias(name));
            }
            if exprs.is_empty() {
                return Err(error("empty j is unsupported; use select([])"));
            }
            // 在表达式计算后再加标记，不让原行数干扰 diff 等变长结果。
            Ok(plan.select(exprs).with_column(pl::lit(true).alias(marker)))
        })
    }
}
