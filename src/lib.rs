//! 用 R 风格语法操作 Rust 列式数据；保留 NA/NaN 与分组语义。
/// 分析脚本的入口返回类型；可用 `?` 传递读写、解析和计算错误。
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

mod copy;
mod distinct;
mod expr;
mod frame;
mod io;
mod join;

pub use copy::{copy, deepcopy};
pub use expr::*;
pub use frame::*;
pub use io::{auto_read as fread, auto_write as fwrite};
pub use io::{auto_read, auto_write, read_csv_with, write_csv_with, CsvReadOptions, NullValues};
pub use join::{join_left, join_right, semi_join, slice_ranges};

#[doc(hidden)]
pub use dplyr_macros::{dt_impl as __dt_impl, r_impl as __r_impl};
#[doc(hidden)]
pub use polars::df as __df;

/// R 风格管道：裸名称引用列，`@name` 引用外部 Rust 值。
#[macro_export]
macro_rules! R {
    ($($tokens:tt)*) => { $crate::__r_impl!($crate; $($tokens)*) };
}

/// data.table 风格的 i / j / by 分组汇总。
#[macro_export]
macro_rules! dt {
    ($($tokens:tt)*) => { $crate::__dt_impl!($crate; $($tokens)*) };
}

/// 按闭区间取行：传入两张表和（坐标列，起点列，终点列），原表仍可使用。
#[macro_export]
macro_rules! slice_ranges {
    ($data:expr, $ranges:expr, $by:expr $(,)?) => {
        $crate::slice_ranges(&$data, &$ranges, $by)
    };
}

/// 按同名键筛选左表；调用后仍可使用两张原表。
#[macro_export]
macro_rules! semi_join {
    ($left:expr, $right:expr, $by:expr $(,)?) => {
        $crate::semi_join(&$left, &$right, $by)
    };
}

/// 以 `name = values` 构建表；仅长度为 1 的列按其他列的长度循环填充。
#[macro_export]
macro_rules! tibble {
    ($($name:ident = $values:expr),* $(,)?) => {
        $crate::DataFrame::new_infer_broadcast(vec![$(
            $crate::Column::new(
                stringify!($name).strip_prefix("r#").unwrap_or(stringify!($name)).into(),
                $values,
            )
        ),*]).map($crate::Frame::new)
    };
}

/// 构建列式数据表，支持 `name = values` 与 Polars 的字符串列名形式。
#[macro_export]
macro_rules! data_table {
    ($($name:ident = $values:expr),+ $(,)?) => {
        $crate::__df!($(
            stringify!($name).strip_prefix("r#").unwrap_or(stringify!($name)) => $values
        ),+).map($crate::Frame::new)
    };
    ($($tokens:tt)*) => { $crate::__df!($($tokens)*).map($crate::Frame::new) };
}
