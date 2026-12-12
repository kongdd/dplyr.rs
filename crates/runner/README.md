# dplyr-run：脱离 R 执行 dplyr 脚本

下载或复制对应系统的 `dplyr-run` 可执行文件后，在数据所在目录运行：

```sh
./dplyr-run analysis.R
```

运行时不需要 R、R 包或 Cargo。脚本仍是普通 R，例如：

```r
library(dplyr)
obs <- readr::read_csv("obs.csv")
out <- obs |>
  filter(Q_obs > 15) |>
  group_by(site) |>
  summarise(Q_mean = mean(Q_obs, na.rm = TRUE), count = n())
readr::write_csv(out, "out.csv")
```

当前支持：

- 表赋值 `<-`、管道 `|>` 和 `%>%`。`library(dplyr)`、`library(readr)`、`library(magrittr)` 只声明内置接口，不启动 R。
- `select`、`rename`、`filter`、`mutate`、`group_by`、`summarise`、`arrange`、`ungroup`。选择、分组和排序使用显式列名；计算列需命名。
- 常量、列引用、基础四则运算、比较和向量逻辑，以及 `sum`、`mean`、`min`、`max`、`n`、`first`、`last`、`is.na`。归约的 `na.rm` 支持字面量 `TRUE`/`FALSE`。
- `readr` 的 `read_csv`/`write_csv` 和 `data.table::fread`/`data.table::fwrite` 的本地 CSV 子集。路径用引号，按当前目录解析；空字段和 `NA` 视为缺测，写表作为单独语句或管道末步。

这不是完整 R。暂不支持标量变量、用户自定义函数、控制流、跨包代码、tidyselect 辅助函数、`.by` 及其他命名选项；不支持的语法会报文件、行、列。CSV 不保留 R 的日期等对象类型。现有洪水脚本依赖这些未实现的能力，不能直接运行。

开发端构建和对照（对照才需要 R）：

```sh
cargo build --release -p dplyr-run
Rscript crates/runner/tests/compare.R /path/to/release/dplyr-run
```

对照脚本读取同一份 [analysis.R](tests/fixtures/analysis.R)，使用 `dplyr` 和 `data.table` 执行，再逐列核对 Rust 的结果。
