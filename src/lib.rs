//! 用 R 风格语法操作 Rust 列式数据；保留 NA/NaN 与分组语义。
mod expr;
mod frame;

pub use expr::*;
pub use frame::*;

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
