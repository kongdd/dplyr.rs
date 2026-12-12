# data.table / dplyr → Rust

日常迁移使用 `R! { ... }` 管道和 `dt!` 汇总；底层是 `dplyr` 的列式接口。
宏只在编译时展开为已有操作，不改变数值计算。输入用 `data_table!`，输出用 `collect()`。

这是一份有明确范围和真实 R 对照的接口，不是 R 解释器或两个 R 包的完整复刻。
R 原文件仍需翻译；常用列名、运算符和动词可以保留，兼容边界见下文。

## 1. 同一段代码如何翻译

R：

```r
d |>
  filter(Q > 2) |>
  mutate(Q2 = Q * 2, Q3 = Q2 + 1) |>
  group_by(site) |>
  summarise(n = n(), Q_max = max(Q, na.rm = TRUE),
            Q3_mean = mean(Q3, na.rm = TRUE), .groups = "drop")
```

Rust：

```rust
use dplyr::{data_table, R};

let d = data_table!(
    site = ["B", "A", "A", "B", "C"],
    Q = [Some(1.0), Some(5.0), None, Some(f64::NAN), Some(9.0)],
)?;
let result = R! {
    d |>
        filter(Q > 2) |>
        mutate(Q2 = Q * 2, Q3 = Q2 + 1) |>
        group_by(site) |>
        summarise(n = n(), Q_max = max(Q, na_rm = true),
                  Q3_mean = mean(Q3, na_rm = true)) |>
        ungroup() |>
        collect()
}?;
```

结果为两行，依次是 `A: n=1,Q_max=5,Q3_mean=11` 和
`C: n=1,Q_max=9,Q3_mean=19`。完整可执行例子在 `examples/pipeline.rs`。
`|>` 推荐放在行尾，延续 R 的管道排版；换行与缩进不影响宏解析。

data.table 的三个位置也有直接对应：

```r
DT[Q > 2, .(Q_max = max(Q, na.rm = TRUE)), by = site]
```

```rust
use dplyr::dt;

dt!(d, Q > 2, [Q_max = max(Q, na_rm = true)], by = site).collect()?;
```

`dt!` 当前用于按组的单行汇总，多个分组键写 `by = (site, year)`，也支持 `keyby`。
无分组的向量 `j` 使用 `R! { d |> j(delta = diff(Q)) }`。

### 列与外部变量

普通裸名称表示列；`@name` 或 `@(Rust表达式)` 表示外部值。这样同名列与变量不会混淆：

```rust
let q_min = 2.0;
let result = R! { d |> filter(Q > @q_min) |> collect() }?;
// 结构体字段或其他 Rust 运算：filter(Q > @(config.q_min))。
```

非标准列名可写 `col("Q obs")`，选择和分组也允许字符串名称。
宏外仍可使用原来的显式方法，适合动态构造列名和查询。

宏内 `+ - * /`、比较、`! & |` 使用 **R 的优先级**，例如
`Q > 2 & P > 0` 和 `!Q > 2` 分别表示 `(Q > 2) & (P > 0)` 和 `!(Q > 2)`。
不支持的语法直接报编译错误；`&&/||` 的标量短路行为不映射成逐行逻辑。
`true/false`、`TRUE/FALSE`、`Inf/NaN` 可作常量；`NA`、`NA_real_` 等缺测常量
及 `NULL` 不作通用表达式常量；`count` 的 `wt` 和 `name` 参数可以写 `NULL`。
输入缺测仍用 `None`，检查缺测用 `is_na`。
若真实列名恰好为 `NA`，用 `col("NA")` 明确引用。

## 2. 已对接的操作

| R 写法 | `R!` 内写法 | 已处理的语义 |
|---|---|---|
| `tibble(Q = values)` | 宏外 `tibble!(Q = values)` | 按名称建表，仅长度为 1 的列自动重复；重复列名报错 |
| `data.table(Q=values)` | 宏外 `data_table!(Q = values)` | 列名、混合类型、等长列 |
| `filter(Q > 2)` / `DT[Q > 2]` | `filter(Q > 2)` | 仅保留 TRUE，逻辑 NA 丢弃 |
| `slice_min(Q, n=2)` / `slice_max(Q, n=2)` | 同名；排序键为单列 | 每组返回极值行，默认保留边界并列；`with_ties = false` 时同值取原表靠前的行 |
| `distinct(site, .keep_all=TRUE)` | `distinct(site, keep_all = true)` | 按分组键与所选列的组合保留首次出现的行；不指定列则按整行去重 |
| `select(P, Q)` | `select(P, Q)` | 重排、检查列名、保留必要分组键 |
| `select(any_of(c("P","Q")))` | `select_any(P, Q)` | 忽略不存在的名称 |
| `mutate(Q2=Q*2)` | `mutate(Q2 = Q * 2)` | 新增列、顺序求值、修改列保留位置 |
| `DT[, :=(Q=Q+1,Q2=Q*2)]` | `assign(Q = Q + 1, Q2 = Q * 2)` | 一次批量赋值的 RHS 读取原列 |
| `mutate(P=NULL)` | `drop(P)` | 删除普通列；删除分组键前先 ungroup |
| `rename(Q_obs=Q)` | `rename(Q_obs = Q)` | 新名在前，同时更新分组键元数据 |
| `group_by(site)` | `group_by(site)` | 汇总结果按键升序，字符按 C 顺序 |
| `DT[,j,by=site]` | `by(site) \|> summarise(...)` | 按键首次出现顺序输出 |
| `DT[,j,keyby=site]` | `keyby(site) \|> summarise(...)` | 键升序，缺测键在前 |
| `summarise(...)` | `summarise(name = expr, ...)` | 每组一行；dplyr 默认去掉最后一层分组 |
| `count(site, wt = Q, sort = TRUE)` | 同名；可指定 `name` 和 `.drop` | 临时增加分组键；权重求和忽略 NA/NaN；降序排序时同值保序 |
| `ungroup()` | `ungroup()` | 移除分组元数据 |
| `arrange(site,desc(Q))` | `arrange(site, desc(Q))` | NA/NaN 稳定置后，升降序都一样 |

需要动态列名、`.before/.after` 或任意 Rust 函数时，继续使用
`Frame::select`、`relocate_before/relocate_after`、`pipe` 等显式方法；两种写法可以衔接。

分组 `mutate/filter/lag` 按组计算后回填原始行位置。
同一次 `mutate` 修改分组键时，后续表达式仍使用调用前的组；下一次调用采用新分组。
空输入和空列选择均保留正确的行数与列结构。

### count

`count(wet = Q > 0)` 先在未分组数据上计算 `wet`，再将其加入计数键；可用的表达式见下节。
加权结果沿用 `sum` 的 `Float64` 类型，不保证 R 的整数权重类型。

只按普通列分组时，`.drop = FALSE` 不补行。若任一分组键是 Polars `Categorical` 或 `Enum`，即使输入为空，也会明确报错。默认构建不启用这两种类型。
`Categorical` 的共享、可增长字典不能代表单列声明的因子水平；`Enum` 虽有固定顺序，但尚未实现按分组键顺序展开空组。
Polars 0.55.2 的 `dtype-categorical` 也不会自动启用小型 `Enum` 使用的 `dtype-u8` / `dtype-u16`。
例如因子 `f` 的水平依次为 `b, a`，输入只有 `(b, 1)`：R 的 `count(f, x, .drop = FALSE)` 补 `(a, NA)`，而 `count(x, f, .drop = FALSE)` 补 `(1, a)`。两种空组计数（含加权）均为零，不能用全局笛卡尔积代替。

## 3. 表达式与缺测

| R | `R!` / `dt!` 内写法 |
|---|---|
| 列 `Q` | `Q` |
| 外部变量 `q_min` | `@q_min`；复杂 Rust 表达式用 `@(expr)` |
| 数值/字符串常量 | 直接写 `2.0`、`"A"` |
| `Q > x`, `Q != x` | `Q > x`、`Q != x`（x 是列）；外部值写 `@x` |
| `+ - * /`, `& \| !` | 同名运算符及 R 优先级；`/` 使用浮点除法 |
| `is.na(Q)`, `is.nan(Q)` | `is_na(Q)`、`is_nan(Q)` |
| `sum(Q,na.rm=TRUE)` | `sum(Q, na_rm = true)` |
| `mean(Q)` | `mean(Q)`；默认不删除缺测，sum/min/max 同理 |
| `pmin(x, y)`, `pmax(x, y)` | 逐元素取最小值、最大值；支持等长列和标量，保留缺测 |
| 本库扩展 | `offset(x, @delta)` 平移 Int64 列；超出范围时取边界，保留缺测 |
| `n()` / `.N` | `n()` |
| `n_distinct(x, y, na.rm=TRUE)` | `n_distinct(x, y, na_rm = true)` | 统计不同组合；移除缺测时，任一输入缺测即排除该行 |
| `lag(Q,n=1)` / `shift(Q)` | `lag(Q)` 或 `lag(Q, n = 1)` |
| `lead(Q,n=1)` | `lead(Q)` 或 `lead(Q, n = 1)` |
| `lag(Q,n=2,default=0)` | `lag(Q, n = 2, default = 0)` |
| `diff(Q)` | `diff(Q)`，长度会缩短 |
| `cumsum(Q)` | `cumsum(Q)` |
| `paste(id,collapse=":")` | `paste(id, collapse = ":")`，字符串/整数用途已验证 |
| `sprintf("%.1f days", days)` | 同名；支持单个 `%f` 或 `%.Nf`（`N` 为 0–99） |
| `format(as_datetime(time), "%Y.%m.%d")` | 同名；`as_datetime()` 按 Unix 秒转为 UTC 日期时间（毫秒精度） |

`None` 保存 R 的 `NA`，`Some(f64::NAN)` 保存 `NaN`。
`is_na` 同时识别二者，`is_nan` 只识别后者。它们参与比较时均产生逻辑 NA。
默认归约传播缺测；`na_rm=true` 同时排除 NA 和 NaN。
移除后没有有效值时，sum/mean/min/max 分别返回 `0/NaN/Inf/-Inf`。

`cumsum` 也按 R 规则传播缺测。例如 `[1,NaN,3,NA,5]` 的结果为
`[1,NaN,NaN,NA,NA]`。`lag_default` 只填位移新产生的空位，保留原有缺测。

## 4. 已知边界与迁移规则

- **summarise 中依赖前一个结果**：先汇总，再 mutate。直接依赖会返回错误，
  不会继续使用原列产生错误结果。例如 R 的
  `summarise(total=sum(Q,na.rm=TRUE), twice=total*2)` 对应：

  ```rust
  R! {
      d |>
          summarise(total = sum(Q, na_rm = true)) |>
          ungroup() |>
          mutate(twice = total * 2)
  }
  ```

- **数值类型**：统计归约和 cumsum 使用 Float64，计数使用 Polars 的整型。
  `R!`/`dt!` 表达式内无后缀整数常量（例如 `Q + 2` 中的 `2`）按 R 默认 numeric 转为 Float64；
  显式后缀 `2i32/2i64` 保留所选整数类型。lag/diff 的步长参数仍使用整数。
  对照保证有效数值与缺测状态，允许机器整型宽度不同。
  整数加减乘的溢出警告/NA、R/vctrs 的全部类型转换、NaN 的二进制载荷不在本轮契约内。
- **data.table 优化器**：基础统计表达式采用本次 base R/dplyr 的规则。
  同组同时含 NA、NaN 时，data.table GForce 可能选择不同的缺测类型；本轮没有复刻其特例。
- **across**：可作为 `mutate` 或 `summarise` 的唯一参数。支持单列、`c(Q, P)`、
  `everything()`、`where(is_numeric)`；后两者自动排除分组键。函数可写作 `mean` 或
  `~mean(.x, na_rm = true)`，输出沿用列名；不支持函数列表、`.names` 或完整 tidyselect。
- **表连接**：`join_left(x, y, by)`、`join_right(x, y, by)` 和 `semi_join(x, y, by)` 支持单个同名键，缺测键相匹配。左右连接展开重复匹配；同名非键列保留左列名，右列加 `_right`。`slice_ranges!(x, ranges, ("point", "start", "end"))` 支持升序 Int64 坐标与闭区间，重叠取首次匹配；区间表中除边界外的列附到结果中。
- **尚未对接**：其余通用 join、完整 tidyselect/.SD、因子与 S3 属性、完整
  Date/POSIXct 与时区转换、lag(order_by)、data.table setorder/DT[order] 的全部规则。
  keyby 只保证输出次序，不建立 data.table 的物理索引。
- **文本与索引**：paste 的浮点/逻辑格式不保证与 R 完全相同；Rust 侧显式行号从 0 开始。
  rename 和表达式使用确切列名。内部保留的行数标记名称不能被用户表达式读取或覆盖。
- **对象行为**：管道返回新的查询对象，assign 对应 RHS 的数值求值规则；
  不复制 R data.table 多个变量共享同一对象时的引用副作用。

实际迁移碰到上面的功能时，应先加入原 R 的小型对照用例，再实现或明确改写。

## 5. 如何验证与 R 一致

```sh
cargo run --example pipeline
cargo test --workspace --all-targets
cargo clippy --workspace --all-targets -- -D warnings
cargo test -p dplyr-macros
```

Rust 和 Julia 另从 [dplyr 上游测试](../tests/testthat/README.md) 移植了适用的断言。
分别用 `cargo test --test testthat` 和 `julia --project=julia julia/test/testthat.jl` 运行，无需 R。

`tests/r_semantics.rs` 对照 **40 个真实 R 案例**，逐项检查单元格、NA/NaN/Inf、
行列顺序、空表结构和分组元数据；另有错误与边界回归。
`tests/r_syntax.rs` 验证宏的运算优先级、外部值、顺序赋值、分组及缺测规则，
宏 crate 的测试检查不支持的语法能否明确报错。
版本记录为 R 4.6.2、dplyr 1.2.1、data.table 1.18.6.1。

原 R 生成脚本和输出均随代码保存：

```sh
Rscript tests/fixtures/r_semantics/generate_oracle.R
cargo test --test r_semantics
```

这些验收不等于任意 R 文件可以自动、逐字翻译，也不保证浮点二进制逐位相同。

## 官方语义参考

- [dplyr mutate](https://dplyr.tidyverse.org/reference/mutate.html)
- [dplyr group_by](https://dplyr.tidyverse.org/reference/group_by.html)
- [dplyr summarise](https://dplyr.tidyverse.org/reference/summarise.html)
- [dplyr arrange](https://dplyr.tidyverse.org/reference/arrange.html)
- [data.table assignment](https://rdatatable.gitlab.io/data.table/reference/assign.html)
- [Polars 0.55.2](https://docs.rs/polars/0.55.2/polars/)
- [R 运算符优先级](https://stat.ethz.ch/R-manual/R-devel/library/base/html/Syntax.html)
