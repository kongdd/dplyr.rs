# dplyr 功能测试覆盖表

**94 项本地数据处理功能中，两端都还没有一项能证明已完整覆盖上游测试。** 45 项至少在一端有直接测试，其中 23 项两端都有，2 项仅 Rust 有，20 项仅 Julia 有。其余 49 项未找到直接测试。这里衡量的是测试证据，不是实现率，也不是代码行覆盖率。

| 范围 | 已证实完整 | 部分覆盖 | 未找到直接测试 |
|---|---:|---:|---:|
| Rust | 0 | 25 | 69 |
| Julia | 0 | 43 | 51 |
| 至少一端 | 0 | 45 | 49 |

## 如何计数

- **分母**：以 [dplyr `819c99f` 官方索引](https://github.com/tidyverse/dplyr/blob/819c99f7284b3a413b391c60bea49ae7bfb8bafc/_pkgdown.yml#L38-L130) 的 Data frame verbs、Vector functions、Grouping helpers 为范围。按对应 `man/*.Rd` 的 `alias` 与 `NAMESPACE` 的 `export` 交集去重，共 94 个名字。合并 `summarise` / `summarize`，另计临时分组 `.by` 一项。不是全部导出符号；不含数据集、远程表、已被替代的接口（如 `transmute`）和 tidyr 动词。
- **完整**：逐项核对[上游用例](https://github.com/tidyverse/dplyr/tree/819c99f7284b3a413b391c60bea49ae7bfb8bafc/tests/testthat)，每个适用的用户可见行为都有同一端通过的直接断言，包括参数组合、行列顺序、分组、类型、缺测、空输入及错误。不能因为暂未实现某个选项就把它排除。未核清全部场景前不标完整。两端的结果不能拼成一个完整功能。
- **部分**：至少一个直接行为有断言。表中链接指向代表性测试，不表示覆盖了整个上游文件。`—` 表示未找到直接测试，不等于断定未实现。仅用其他动词组合得到同一结果不计入，如 `bind_rows` + `distinct` 不算测试了 `union`。
- **证据范围**：检查了本仓库 `tests/` 和 `julia/test/`。其中 Rust 的 `ungroup` 和 Julia 的 `glimpse` 使用既有本地测试。若只看这轮 `testthat` 移植，两端分别为 24 和 42 项，去重后 44 项。原版 R 自测、测试文件数和断言数均不参与以上计数。

## 有直接测试的功能

同一行列出多个函数时，各函数分别计数。最后一列列出阻止判为完整的代表性行为，包含已知差异和仍需验证的场景。

| 功能 | Rust | Julia | 已检查的行为；仍缺的验证或已知差异 |
|---|---|---|---|
| `arrange` | [部分][ro] | [部分][jo] | 多键和缺测排序；未覆盖 `.locale` 的多语言排序 |
| `distinct` | [部分][ro] | [部分][jo] | 保留首行、分组键、列序；未完整核对计算列和自动展开多列 |
| `filter` | [部分][rc] | [部分][je] | 条件组合、缺测、组内筛选；缺 `.preserve` 保留空组的行为 |
| `slice` | — | [部分][jo] | 正负下标、越界和分组；缺 `.preserve` 与 `.by` 的互斥校验 |
| `slice_head`、`slice_tail` | — | [部分][jo] | 正负 `n` / `prop`、分组和截断；Julia 允许位置参数，R 要求显式命名 |
| `slice_min`、`slice_max` | [部分][ro] | [部分][jo] | 并列、负数和组内极值；未完整核对多列排序键以及键长度错误 |
| `slice_sample` | — | [部分][jo] | 抽样大小和放回；缺 `weight_by` 加权抽样 |
| `glimpse` | — | [部分](../../julia/test/inspect.jl) | 输出宽度和返回表；未逐项比对上游转导出的打印格式 |
| `mutate` | [部分][rc] | [部分][je] | 顺序赋值、替换、分组和空表；缺 `.keep` 与 `.before` / `.after` 组合 |
| `pull` | — | [部分][jc] | 按列名和正位置取值；缺默认末列、负位置和命名向量 |
| `relocate` | [部分][rc] | [部分][jc] | 锚点和移动顺序；缺移动时同时改名、重复源列取最后一次命名 |
| `rename` | [部分][rc] | [部分][jc] | 字符列名、分组键改名；缺重复源列取最后一次命名的兼容性 |
| `rename_with` | — | [部分][jc] | 选列、改名和非法返回值；Julia 逐列调用，未覆盖整组列名一次变换 |
| `select` | [部分][rc] | [部分][jc] | 选列、保留键和重排；Rust 缺完整选择器组合，Julia 不能保留有行无列的表 |
| `count` | [部分][rg] | [部分][jg] | 加权、排序、命名冲突、临时分组；未完整核对权重表达式、属性保留及空水平组合 |
| `tally` | — | [部分][jg] | 已核对权重缺测、排序、只去掉最后一层分组；`wt` 限列名，未覆盖 `wt=n()` 的弃用行为 |
| `group_by` | [部分][rg] | [部分][jg] | 键类型、空组和行序；缺因子空水平在后续各动词间的完整传递验证 |
| `ungroup` | [部分](../count.rs) | [部分][jg] | 完全解除分组；缺只解除指定分组键 |
| `.by` | [部分][rg] | [部分][jg] | 按首次出现顺序汇总；Rust 用 `by`，两端均未核对全部动词与 `rowwise` 的冲突 |
| `summarise` | [部分][rg] | [部分][jg] | 空组、标量输出、按组汇总；缺 `.groups` 各策略和同次汇总引用前项 |
| `n` | [部分][rg] | [部分][jg] | 总行数、组大小和空组；未直接覆盖 `slice(n(), .by=...)` 等上下文 |
| `bind_cols` | — | [部分][jb] | 横向拼接及重名处理；缺 `.name_repair` 的全部策略 |
| `bind_rows` | — | [部分][jb] | 纵向拼接、补缺和类型提升；缺嵌套列表输入及 `.id` 的完整行为 |
| `left_join`、`right_join` | [部分][rj] | [部分][jb] | 行列顺序、重复键和未匹配行；重名后缀不同，缺 `relationship` 约束 |
| `inner_join`、`full_join` | — | [部分][jb] | 匹配、未匹配行和分组；缺非等值条件与匹配关系校验 |
| `semi_join` | [部分][rj] | [部分][jb] | 保序、缺测键和重复匹配；缺非等值匹配 |
| `anti_join` | — | [部分][jb] | 未匹配行和分组；缺非等值匹配 |
| `join_by` | — | [部分][jb] | 同名、异名和多键等值连接；缺不等式、滚动及区间匹配 |
| `across` | [部分][rc] | [部分][jc] | 选列、空选择、命名和赋值顺序；缺单次应用多个函数和 `.unpack` |
| `case_when` | — | [部分][je] | 首个真值、缺测和兜底分支；缺 `.unmatched`、`.ptype`、`.size` |
| `coalesce` | — | [部分][je] | 标量与多列补缺；缺整行缺测的表输入、显式公共类型和长度 |
| `desc` | [部分][ro] | [部分][jo] | 作为排序修饰符；未覆盖独立向量函数的语义 |
| `if_else` | — | [部分][je] | 标量、向量、缺测和空条件；缺分支公共类型与显式 `ptype` |
| `lag`、`lead` | [部分][ro] | [部分][jo] | 位移、填充、类型和空输入；缺 `order_by`，Rust 的 `lead` 也缺默认填充值 |
| `n_distinct` | [部分][ro] | [部分][jg] | 多列组合、缺测剔除；缺表参数展开、标量回收及不兼容长度 |
| `na_if` | — | [部分][je] | Julia `missing_if` 检查标量、列和 NaN；缺按左值类型转换及长度约束 |
| `first`、`last` | [部分][ro] | — | 取首尾、空输入和列表；缺 `order_by`、`default`、`na_rm` 全部组合 |
| `ntile` | — | [部分][jo] | 分桶大小、并列、缺测和溢出；缺表排序键及省略 `x` 的直接接口 |
| `row_number` | — | [部分][jo] | 无参数的组内行号；缺按向量或多列键排名 |

## 未找到两端直接测试的功能

| 范围 | 功能 |
|---|---|
| 行与分组 | `filter_out`、`add_count`、`add_tally`、`rowwise`、`reframe`、`cur_group`、`cur_group_id`、`cur_group_rows`、`cur_column` |
| 集合 | `intersect`、`union`、`union_all`、`setdiff`、`setequal`、`symdiff` |
| 连接与更新 | `nest_join`、`cross_join`、`rows_insert`、`rows_append`、`rows_update`、`rows_patch`、`rows_upsert`、`rows_delete` |
| 多列 | `if_any`、`if_all`、`c_across`、`pick` |
| 向量与排名 | `between`、`replace_when`、`consecutive_id`、`cumall`、`cumany`、`cummean`、`near`、`nth`、`order_by`、`percent_rank`、`cume_dist`、`recode_values`、`replace_values`、`min_rank`、`dense_rank`、`when_any`、`when_all` |
| 分组辅助 | `group_cols`、`group_map`、`group_modify`、`group_walk`、`group_trim` |

例如，`test-reframe.R` 中的标量示例借助 `summarise` 验证，不能说明任意行数的 `reframe` 已经测过。`groupcols`、`first` 等宿主库函数仅用来构造输入或核对输出时，同样不计入。

[rc]: columns.rs
[rg]: groups.rs
[ro]: order.rs
[rj]: joins.rs
[jc]: ../../julia/test/testthat/columns.jl
[je]: ../../julia/test/testthat/expressions.jl
[jg]: ../../julia/test/testthat/groups.jl
[jo]: ../../julia/test/testthat/order.jl
[jb]: ../../julia/test/testthat/combine.jl
