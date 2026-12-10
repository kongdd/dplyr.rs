# dplyr.rs

在 Rust 中使用接近 R 的 dplyr / data.table 写法：裸列名、命名赋值和连续管道。
`R! { ... }` 在编译时展开为列式计算，底层使用 Polars，并补齐本库明确支持的 R 语义。

## 使用

```toml
[dependencies]
dplyr = { git = "https://github.com/kongdd/dplyr.rs" }
```

```rust
use dplyr::{data_table, R};

let d = data_table!(site = ["A", "A", "B"], Q = [1.0, 5.0, 9.0])?;
let q_min = 2.0;

let result = R! {
    d |>
        filter(Q > @q_min) |>
        mutate(Q2 = Q * 2, Q3 = Q2 + 1) |>
        group_by(site) |>
        summarise(Q_max = max(Q, na_rm = true), Q_mean = mean(Q3)) |>
        collect()
}?;
```

`Q`、`site` 等普通名称表示列；`@q_min` 表示外部 Rust 值，复杂外部表达式写
`@(config.q_min)`。默认统计保留缺测，需要忽略时写 `na_rm = true`。
`collect()` 放在管道最后；省略它时返回可继续组合的 `Frame`。
管道统一采用 R 常用的行尾 `|>` 排版，后续操作缩进一级；换行和缩进不改变计算含义。

## data.table 风格与混用

```rust
use dplyr::{dt, R};

let result = R! {
    dt!(d, Q > 2, [Q_max = max(Q, na_rm = true)], by = site) |>
        mutate(Q_max2 = Q_max * 2) |>
        arrange(desc(Q_max)) |>
        collect()
}?;
```

`dt!` 对应 `i / j / by`，多个分组键写 `by = (site, year)`，排序分组写 `keyby`。
其结果直接接入 `R!`，无需转换表类型。批量赋值使用管道中的 `assign(...)`。

| 操作 | 宏内写法 |
|---|---|
| 筛选、选择 | `filter(Q > 2)`、`select(site, Q)` |
| 新增、替换列 | `mutate(Q2 = Q * 2, Q3 = Q2 + 1)` |
| 批量赋值读取旧列 | `assign(Q = Q + 1, Q2 = Q * 2)` |
| 重命名、删除列 | `rename(Q_obs = Q)`、`drop(P)` |
| 分组与汇总 | `group_by(site)`、`summarise(n = n(), peak = max(Q))` |
| data.table 分组顺序 | `by(site)`、`keyby(site)` |
| 排序 | `arrange(site, desc(Q))` |
| 解除分组 | `ungroup()` |
| 位移、差分、累积 | `lag(Q)`、`lead(Q)`、`diff(Q)`、`cumsum(Q)` |

显式接口仍可用，如 `Frame::select`、`mutate`、`summarise`、`pipe`，便于动态构造查询。

## 语义与边界

- `mutate` 按书写顺序求值；`assign` 的所有右侧读取赋值前的列。
- `None` 和 `Some(f64::NAN)` 分别保留 NA 与 NaN；比较、逻辑和统计按已验证的 R 规则处理。
- 比较、`! & |` 与算术采用 R 的优先级；宏表达式中无后缀数字按 R 默认 numeric 处理。
- `group_by` 按键排序，`by` 保留分组首次出现顺序，`keyby` 按键排序并将缺测键置前。
- R 代码需要少量改写：`%>%` 改为宏内的 `|>`，`na.rm` 改为 `na_rm`，外部值加 `@`。
- 尚未覆盖 join、across、完整 tidyselect / .SD、日期与 S3 属性、完整整数溢出及引用副作用。
  同一次 summarise 依赖前一结果时，拆成 summarise → mutate。
- `NA/NULL` 常量、`&&/||`、比较链和未支持的函数会明确报错；缺测输入使用 `None`。

完整操作对照和限制见 [R_COMPAT.md](R_COMPAT.md)。

## 验证

```sh
cargo run --example pipeline
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --all-targets
```

60 个测试包括 40 个真实 R 对照案例，以及接口边界、11 个宏前端测试和 3 个解析器测试。
对照检查单元格、NA/NaN/Inf、行列顺序和分组元数据；允许数值存储宽度不同，有限浮点数
使用容差比较。参考输出已保存，正常测试不需要安装 R。Windows、macOS 和 Linux 运行同一套 CI。

需要重新生成 R 参考输出时，安装 dplyr、data.table 后运行：

```sh
Rscript tests/fixtures/r_semantics/generate_oracle.R
cargo test --test r_semantics
```

## 来源

通用列式适配层及宏抽取自
[HydroFloods.R 的 Rust 实现](https://github.com/jl-pkgs/HydroFloods.R/tree/932df57035df6070a84c3ad67e6efefe6c9270dd/rust)。
本仓库独立维护数据操作接口；洪水划分算法仍由 HydroFloods.R 维护。沿用 MIT 许可证。
