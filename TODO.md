# TODO

## dplyr 上游功能测试

按[功能测试覆盖表](tests/testthat/COVERAGE.md)逐项验收。首轮核对 94 项：45 项仅部分覆盖，49 项未找到直接测试，尚无一项确认完整覆盖。**以 Rust、Julia 各自完整覆盖的功能数为主指标**，不合并两端的测试结果。

### P0：补齐常用动词的语义与边界

- [ ] **分组与汇总**：`group_by` 的空水平及其传递、`ungroup` 部分解组、`.by` 的作用域与冲突、`summarise` 的 `.groups` 和前项引用、`n` 在筛选与切片中的取值。
- [ ] **计数与去重**：`count` / `tally` 的权重表达式、空组及输出分组；`distinct` 的计算列与多列展开；`n_distinct` 的表参数、标量回收和长度错误。
- [ ] **筛选与变换**：`filter` 的 `.preserve`、`mutate` 的 `.keep` 与 `.before` / `.after` 组合，核对空表、缺测和分组键被改写后的结果。
- [ ] **选列与改名**：`select` 的选择器组合及有行无列表；`rename` / `relocate` 的重复源列、移动时改名；`rename_with` 整批列名变换；`pull` 默认末列、负位置和命名向量。
- [ ] **排序与切片**：`arrange` 的 `.locale`、`desc` 独立向量语义、`slice` 的 `.preserve` 与 `.by` 互斥、`slice_head` / `slice_tail` 参数校验、`slice_min` / `slice_max` 多列排序键与长度错误、`slice_sample` 加权抽样。
- [ ] **连接**：`inner_join`、`left_join`、`right_join`、`full_join` 的重复键展开、缺测匹配、行列顺序、重名后缀及 `relationship` 约束；`semi_join` / `anti_join` 的保序与不扩行。
- [ ] **连接条件与拼接**：`join_by` 的非等值、滚动和区间匹配；`bind_rows` 的嵌套输入与 `.id`、`bind_cols` 的 `.name_repair`。

### P1：补齐表达式、窗口函数及两端差异

- [ ] `across` 单次应用多个函数及 `.unpack`；`case_when`、`if_else`、`coalesce`、`na_if` 的类型转换、长度、缺测和未匹配分支。
- [ ] `lag` / `lead`、`first` / `last` 的排序、默认值和缺测处理；`ntile`、`row_number` 的向量与多列排名、并列及省略输入。
- [ ] 核对 `glimpse` 的输出与返回值。逐项复查覆盖表中仅一端有测试的 22 项，在另一端补直接断言或标明尚不支持。

### P2：为尚无直接测试的 49 项建立用例

- [ ] 行与分组：`filter_out`、`add_count`、`add_tally`、`rowwise`、`reframe`、`cur_group`、`cur_group_id`、`cur_group_rows`、`cur_column`。
- [ ] 多列与分组辅助：`if_any`、`if_all`、`c_across`、`pick`、`group_cols`、`group_map`、`group_modify`、`group_walk`、`group_trim`。
- [ ] 集合与行更新：`intersect`、`union`、`union_all`、`setdiff`、`setequal`、`symdiff`、`nest_join`、`cross_join`、`rows_insert`、`rows_append`、`rows_update`、`rows_patch`、`rows_upsert`、`rows_delete`。
- [ ] 向量与排名：`between`、`near`、`replace_when`、`recode_values`、`replace_values`、`when_any`、`when_all`、`consecutive_id`、`cumall`、`cumany`、`cummean`、`nth`、`order_by`、`percent_rank`、`cume_dist`、`min_rank`、`dense_rank`。

**验收**：按[固定版本的上游用例](tests/testthat/README.md)记录来源和适用场景，直接调用本项目接口，核对值、类型、行列顺序、分组和错误。每完成一项，运行对应端测试并更新覆盖表。未实现的行为保留为缺口，不以组合替代、跳过用例或原版 R 自测通过计为完整覆盖。

## Julia 组合查询性能

验收以[整条查询的三方基准](bench/README.md#组合查询文档案例与-huber-回归)为准。首次计入解析、宏展开和 JIT；稳定执行另报。不要以单个算子的耗时或系统镜像启动时间代替。

- [ ] **独立验证首次提速。** 预编译用例中的多条件筛选和整数键连接与 PBC 的部分步骤相似。固定实现后，用未参与调优的查询对照保留与移除这些预编译的版本，分报包加载、首次和稳定耗时；另检验小表去重和整数键稠密度阈值两侧的表现。
- [ ] 先区分高基数字符串编码的工作内存与原生聚合耗时；若仍由输入转换主导，再评估复用描述符的方案，不按可变列地址隐式缓存。
