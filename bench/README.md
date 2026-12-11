# dplyr 三方性能对照

直接比较 [R dplyr](dplyr.R)、[TidierData.jl](tidierdata.jl) 和 [dplyr.jl](dplyr.jl)。dplyr.jl 的多步查询使用 `@dplyr 表 |> …`。默认普通包、无自定义镜像，Apple M5 Max、单线程。各实现读取同一输入，先核对结果，再计时。

## 真实数据工作流

- **纽约臭氧观测**：R 内置 `airquality`，153 行。筛选气温 ≥80 °F 且臭氧 >15 ppb 的观测，按月统计条数、臭氧均值和峰值。
- **纽约航班延误**：[nycflights13](https://github.com/tidyverse/nycflights13) 的 336,776 条记录。筛选起飞延误 >15 分钟的航班，按航空公司和出发机场统计条数、平均延误和累计延误。

脚本按固定提交下载航班数据，可传 `--fixtures <目录>` 复用原始 CSV：

```sh
python3 bench/workflows.py --flight-copies 1 3 9 --reps 7
python3 bench/workflows.py --case mutate --reps 7
```

规模对照将原始行完整重复至 336,776、1,010,328 和 3,030,984 行，保留约 21% 的筛选比例和 35 个输出组；重复数据不代表新增真实航班。`mutate` 工作流在三种实现中均调用自定义函数：`center` 对组内延误去均值，`square` 计算离差平方，最后汇总各组的平均平方离差。

三方的列名、组序和数值均一致。首次执行从解析查询代码到返回结果表，计入宏展开、首次 JIT 和结果排序，不计包加载与建表。TidierData 在计时内对齐 R 的组序；航班结果也解除剩余分组。首次与峰值 RSS 各取 7 个进程的中位数；稳定执行取同一进程 41 次单次查询的中位数。各格依次为首次执行（ms）／稳定执行（ms）／进程峰值（MiB）。

| 工作流 | R dplyr | TidierData.jl | dplyr.jl |
|---|---:|---:|---:|
| 臭氧，5 组 | 5.52 / 0.92 / 89.5 | 2573.23 / 0.12 / 449.1 | 12.25 / 0.11 / 344.5 |
| 航班筛选分组，33.7 万行 | 8.81 / 2.98 / 136.1 | 2934.85 / 1.68 / 526.4 | 15.78 / 1.99 / 395.4 |
| 航班筛选分组，101 万行 | 26.57 / 7.97 / 176.1 | 2928.96 / 7.89 / 626.2 | 22.50 / 6.82 / 530.0 |
| 航班筛选分组，303 万行 | 46.63 / 20.15 / 400.1 | 3081.24 / 35.81 / 1004.1 | 41.24 / 21.96 / 868.8 |
| 航班分组 `mutate` 后汇总，33.7 万行 | 14.96 / 4.81 / 232.3 | 3438.85 / 3.67 / 527.3 | 59.83 / 2.44 / 403.5 |

另在固定代码快照上仅切换 `mutate` 的参数解析、逐行计算和行数处理路径，交替启动新进程，各取 5 次中位数：航班工作流首次执行为 76.11／77.17 ms（改动前／后）。该工作流走分组自定义函数与汇总路径，不能将上表整包复测的变化归因于这项改动。

<details>
<summary>开发记录：改用管道语法前的航班工作流剖析</summary>

航班本地 A/B（9 次中位数）：跳过淘汰行的字符串编码后，dplyr.jl 首次执行 **22.34 → 14.67 ms**、稳定执行 **9.29 → 3.38 ms**，结果不变。峰值 RSS **386.1 → 385.8 MiB**，基本不变。分阶段独立进程的峰值为：空 Julia **204 MiB**，加载包 **313 MiB**，读表后 **366 MiB**，执行查询后 **386 MiB**。这是各阶段全进程峰值，不是查询自身分配量。

303 万行中有 636,966 行通过筛选。单独剖析发现瓶颈是两个字符串键的字典编码；改用保序整数后，两列合计编码时间从 36.07 降至 8.86 ms。这是阶段计时，不能替代整条查询：后者首次从 107.5 降至 43.9 ms，稳定从 56.54 降至 26.34 ms，仍比当时的 R 慢 3.80 ms。进程峰值 RSS 从 848.2 增至 883.4 MiB，并未降低。

分组 `mutate` 后汇总仍复用已有分组，数值结果直接写入输出列；同一查询首次从 77.5 降至 66.7 ms，稳定从 1.85 降至 1.83 ms。另测无分组 `mutate` 的 Julia 堆分配：10 万行加 16 个未引用 `Float64` 列，稳定每次分配由 **1.54 MiB** 增至 **13.79 MiB**，主要来自输入列复制；此数字不是进程 RSS。

</details>

## dplyr 文档案例：组合查询

以下查询独立于单动词基准，未纳入包预编译。直接使用 R dplyr 1.2.1 随包数据，不扩增行数；三方读同一份 CSV，逐行核对列名、缺失位置、数值和顺序，结果应为未分组表。

- **物种身高**：改编自 [dplyr 分组教程](https://dplyr.tidyverse.org/articles/grouping.html)。在 `starwars` 的 87 个角色中，按物种计数并计算平均身高；忽略缺失身高，但保留未知物种，只报告至少两人的组。
- **强飓风清单**：对 [`storms`](https://dplyr.tidyverse.org/reference/storms.html) 的 20,778 条观测，按年份和风暴名汇总最高风速与最低气压，筛选峰值至少 96 节的组，按年份、强度和名称排序。
- **年度最强风暴**：沿用 [dplyr 双表操作](https://dplyr.tidyverse.org/articles/two-table.html)的思路。按年计算风速峰值，再连接回全部观测，保留达到峰值的风暴。重复观测去重，并列风暴全部保留。聚合和连接均在计时内。

各格为首次 ms／稳定 ms／峰值 MiB。首次和峰值取 5 个新进程的中位数，稳定取同进程 41 次的中位数。末列是本轮改动前保存的工作树快照（基于 `794045e`，含当时未提交的优化），与当前版在同一轮交替计时，使用相同依赖与输入。现有聚合 ABI 不变；另增的 Rust 字符串编码入口在旧库上会自动回退。

| 查询 | R dplyr | TidierData.jl | dplyr.jl | 本轮优化前 dplyr.jl |
|---|---:|---:|---:|---:|
| `species`（9 行） | 6.713 / 1.492 / 90.8 | 2824.558 / 0.095 / 462.5 | 81.414 / 0.047 / 360.4 | 82.714 / 0.048 / 359.2 |
| `hurricanes`（140 行） | 9.700 / 3.314 / 92.3 | 3028.041 / 0.453 / 467.5 | 76.859 / 0.424 / 369.5 | 91.474 / 0.425 / 368.8 |
| `annual_peaks`（57 行） | 8.752 / 2.486 / 93.8 | 3672.988 / 0.358 / 497.7 | 146.823 / 0.192 / 372.2 | 162.966 / 0.281 / 371.3 |

本轮主要优化大表。原三项的稳定耗时仍低于两个对照；年度峰值少物化一张连接表，但其首次执行仍有编译开销。

复测：`python3 bench/workflows.py --case examples --reps 5`；只核对结果用 `--verify-only`。对照旧版时可给单项查询加 `--baseline-project <旧版 bench 环境>`，旧版也须先通过相同的结果校验。

## 航班大表回归

两条航班查询在上一轮是留出查询，本轮用于定位大表热点，不再作为独立验收。输入为同一份 336,776 行 `flights.csv`。`flight_delays` 排除缺失延误，按机场和航司汇总，筛选后排序；`flight_peaks` 将机场最大延误回连，按原始行序保留所有并列航班。三方逐行一致。与上表同轮次、同口径（首次 ms／稳定 ms／峰值 MiB）：

| 查询 | R dplyr | TidierData.jl | dplyr.jl | 本轮优化前 dplyr.jl |
|---|---:|---:|---:|---:|
| `flight_delays`（23 行） | 16.927 / 9.145 / 141.5 | 3266.724 / 9.633 / 548.2 | 109.252 / 8.089 / 443.4 | 400.762 / 17.929 / 463.4 |
| `flight_peaks`（3 行） | 37.984 / 15.569 / 147.8 | 3492.777 / 17.093 / 579.2 | 84.687 / 9.151 / 429.9 | 277.384 / 16.815 / 462.0 |

首次耗时分别下降 73% 和 69%，仍慢于 R。稳定耗时分别下降 55% 和 46%，本轮均低于 R 和 TidierData.jl。主要改动是复用筛选器的编译结果、短字符串键直接编码，以及在右键唯一时先筛选再物化连接结果。

## 独立验收：PBC 随访

未用本案例调优。`survival::pbcseq` 有 1,945 次访视，`pbc` 有 418 位患者；排除入组日及胆固醇或血小板缺失的访视，再按患者关联基线表，分期、分性别汇总次数与平均胆固醇。三方均保留 837 次访视，得到相同的 8 组及行序。计时口径与航班相同。

| 查询 | R dplyr | TidierData.jl | dplyr.jl | 本轮优化前 dplyr.jl |
|---|---:|---:|---:|---:|
| `pbc` | 8.123 / 1.890 / 91.5 | 4119.323 / 0.208 / 488.2 | 170.305 / 0.135 / 373.0 | 347.260 / 0.137 / 389.4 |

## 表操作：10 万行三方对照

![三方首次和稳定耗时（ms，对数轴）：虚线左侧为 11 项单动词，右侧为 3 项真实数据组合查询。](verbs.svg)

虚线左侧沿用原 10 万行基准，右侧为本轮[文档案例实测](#dplyr-文档案例组合查询)。两类数据规模不同，不宜横向比较不同任务的耗时。

[Full-size chart](verbs.svg) · [Plot script](plot_verbs.R) (`Rscript bench/plot_verbs.R` from the repository root)

`python3 bench/verbs.py --rows 100000 --reps 3 --warm-reps 21`。Apple M5 Max，单线程，R 4.5.3 / dplyr 1.2.1，Julia 1.13.4 / DataFrames 1.8.3 / TidierData 0.17.2。各格依次为首次执行 ms／稳定执行 ms／新进程峰值 MiB。首次取 3 个新进程的中位数，包含解析、宏展开、首次 JIT 和结果构造，不含包加载和输入准备；稳定取同一进程 21 次单次查询的中位数。

| 查询 | R dplyr | TidierData.jl | dplyr.jl |
|---|---:|---:|---:|
| `mutate`，逐行新增列 total = x + y | 2.699 / 0.400 / 202.8 | 880.275 / 0.303 / 400.1 | 3.042 / 0.146 / 360.3 |
| 分组 `across`，两列求和 | 14.938 / 3.405 / 209.5 | 2152.077 / 1.049 / 447.1 | 24.727 / 0.864 / 353.8 |
| `select` 三列 | 3.366 / 0.261 / 200.0 | 581.518 / 0.183 / 384.4 | 11.879 / 0.133 / 350.6 |
| `summarize`，对 x 列求和 | 2.982 / 0.231 / 202.8 | 923.772 / 0.012 / 398.7 | 2.852 / 0.022 / 359.5 |
| `rename` 两列 | 3.415 / 0.226 / 205.5 | 622.372 / 0.300 / 385.9 | 13.768 / 0.155 / 353.6 |
| `arrange`，按 x、y 升序排列 | 4.634 / 1.582 / 205.5 | 965.706 / 8.385 / 431.3 | 10.812 / 0.954 / 363.1 |
| `relocate`，将 w 移到首列 | 3.240 / 0.193 / 206.9 | 420.854 / 0.105 / 375.8 | 0.605 / 0.100 / 363.3 |
| 两键加权 `count` | 8.004 / 2.652 / 209.8 | 2758.394 / 1.720 / 466.0 | 15.709 / 1.133 / 352.1 |
| 独立 `group_by`，两键 | 4.426 / 1.632 / 207.5 | 985.805 / 1.126 / 431.0 | 8.405 / 0.845 / 352.2 |
| `left_join`，连接 37 行查找表 | 5.181 / 3.058 / 209.0 | 1307.057 / 2.161 / 434.7 | 20.996 / 1.625 / 358.4 |
| `bind_rows`，追加 1 000 行 | 0.965 / 0.560 / 204.5 | 130.898 / 0.433 / 365.8 | 3.085 / 0.130 / 360.4 |

十一项结果的列名、数值及行顺序均逐行一致；独立分组另核对分组键、组顺序及组内行号。为保证同序，TidierData 查询对 `across`、`count` 的结果和分组视图按键排序，连接结果按输入行号排序。十一项操作中，dplyr.jl 首次执行均快于 TidierData；`summarize` 和 `relocate` 的首次中位数也低于 R。本次稳定执行十项快于 TidierData，仅 `summarize` 落后；`relocate` 只相差 0.005 ms。`across` 对编码范围紧凑的定宽短字符串键直接分组汇总；`rename` 复制表后一次改名，不共享输入列。普通向量上的无分组逐行 `mutate` 直接广播计算；普通向量表的 `bind_rows` 按列名取并集，一次分配结果列，再按行段复制或补缺失。

上一轮仅优化简单算子时，另用未写入预编译的表达式核对改动（非当前执行器结果）：行号 `i=1:100000`，`high=sin(i)`、`low=cos(i)`，每 20 行循环分配站点。逐项校验输出，每个版本取 5 个新进程的首次执行中位数。将 `high` 每第 17 个值设为 `missing` 后，先减 `low` 再取绝对值，由 152.0 降至 92.8 ms；按 20 个站点调用自定义函数去均值并计算 `n()`，由 398.1 降至 224.6 ms；单列公式 `high * 1.8 + 32` 为 132.8／135.1 ms，未见改善。

## 汇总、排序与列移动：执行路径

无分组 `summarize` 在共享执行器按规约计划选路，单动词和组合查询使用相同规则。普通及定步长视图中的 `Int64` 列可直接求极值；对求和与均值，只有能保证中间和可用 `Float64` 精确表示时才走整数快路径。浮点列、可缺失列及存在精度风险的整数仍用原规约，避免改变结果。

`arrange` 在间接索引的行视图上只收集排序键，避免每次比较都回查父表；不复制整张输入表来排序。对值域紧凑的整数键作稳定计数排序。混排重复字符串时，先按字典序给不同标签编号，再使用同一排序路径；标签过多或键含缺失值时不强制编码。一般内置类型只在前序键并列的行中比较下一键，自定义类型保留原比较逻辑。`relocate` 只解析一次字面列名，再按输入表的列号排出目标顺序，一次复制所有列，不与输入共享列。宽表对照（16 行、512 列，移动每四列中的一列）中，稳定耗时由 114.7 降至 71.8 µs，单次分配由 211 降至 154 kB。窄而长的表主要耗时在列复制，不能按此比例外推。

下表为另外三条未预编译的查询（首次／稳定，ms）。设置同上；列名、数值和行序均与另两方一致。

| 查询 | R dplyr | TidierData.jl | dplyr.jl |
|---|---:|---:|---:|
| `summarize_multi`：三列分别求最小值、和、最大值 | 3.607 / 0.422 | 1065.885 / 0.044 | 4.195 / 0.044 |
| `arrange_mixed`：整数升序、整数降序、字符串升序 | 6.181 / 2.852 | 1162.605 / 16.785 | 15.595 / 2.459 |
| `relocate_after`：两列移至指定列之后 | 3.410 / 0.303 | 449.955 / 0.186 | 6.282 / 0.102 |

同机复测改动前版本（`734ab48`），这三条查询的首次中位数分别为 17.368、184.836、52.908 ms；三个基础案例分别为 66.551、180.667、44.424 ms。改动前，基础与带锚点 `relocate` 的稳定耗时分别为 0.144、0.134 ms；本次复测为 0.100、0.102 ms。复测命令如 `python3 bench/verbs.py --case arrange_mixed --rows 100000 --reps 3 --warm-reps 21`。

## 复杂查询：10 万行，首次与稳定执行

以下四条查询均未写入包的预编译工作负载。数据和计时边界同上；每格为首次／稳定中位数（ms）。`mutate_nested` 分两步计算 `(x - y) * (w + 1)`、`abs(score) + x * x`；`mutate_grouped` 先减去组内最小值，再按行加权并解除分组；`mutate_mixed` 换用整数分组键，分别求两列的组内极值，再混合浮点与整数运算；`bind_union` 追加 1 000 行，两侧各有独有列，须填补缺失并将一列从整数提升为浮点数。三方均逐行核对列名、行序、数值和缺失位置。

| 查询 | R dplyr | TidierData.jl | dplyr.jl |
|---|---:|---:|---:|
| `mutate_nested` | 3.538 / 1.082 | 1448.567 / 0.728 | 13.414 / 0.851 |
| `mutate_grouped` | 8.070 / 3.116 | 2313.468 / 3.066 | 28.602 / 5.408 |
| `mutate_mixed` | 7.644 / 2.801 | 2358.256 / 2.960 | 22.750 / 3.050 |
| `bind_union` | 1.262 / 0.700 | 295.615 / 0.625 | 3.936 / 0.205 |

新执行器将列引用、常量和运算表示为数据，同一执行器可组合已编译的算子，无须为每个新公式编译一遍。对固定数值类型和不会改变异常顺序的算术，可只按组求规约，再按原行序计算其余表达式。自定义函数和不满足条件的分组表达式保留原语义；首次遇到的新函数或参数类型仍可能触发 JIT。

复测：`python3 bench/verbs.py --case mutate_nested --reps 3 --warm-reps 21`，替换 `--case` 即可复现其余三项。

## 三方对照：数值键，筛选后分组求均值和计数

`filter(Q > 15) → group_by(site) → summarise(mean(Q), n())`，200 组，7 次中位数。

| 实现 | 新进程到结果（ms） | 首次查询（ms） | 稳定查询（ms） | 首次峰值 RSS（MiB） |
|---|---:|---:|---:|---:|
| R dplyr | 228.2 | 37.0 | 29.5 | 168.3 |
| TidierData.jl | 2889.3 | 2387.2 | 7.9 | 501.2 |
| dplyr.jl | 365.6 | 13.9 | 7.1 | 383.5 |

新进程到结果以 R 最快；数据已在内存中时，dplyr.jl 首次最快，稳定执行与 TidierData 接近。

同一百万行查询，交替测试预编译前后的两种语法（各 7 个新进程，稳定执行每进程 41 次）。显式预编译管道宏后，`|>` 的首次宏展开从 **8.60 ms** 降至 **1.10 ms**，整条查询的首次执行从 **24.35 ms** 降至 **16.88 ms**，稳定执行从 **7.30 ms** 到 **7.11 ms**。块语法作对照：首次 **19.15 → 18.68 ms**，稳定 **7.19 → 7.18 ms**。

历史函数调用测量不含解析与宏展开：补充预编译后，dplyr.jl 的数值管道首次调用 **10.5 ms**，R 为 **36.0 ms**；新进程分别为 **331.0 ms** 和 **223.8 ms**（7 次中位数）。当时仅启动 Julia 并加载 DataFrames 就约 **242 ms**，已超过 R 的端到端耗时。

单独执行 `summarise(rows = n())` 时，百万行、9 次交替复测：绕过 Polars 查询计划后，dplyr.jl 首次执行从 **4.94 ms** 降到 **4.52 ms**，R 为 **2.00 ms**。该次计时从解析查询代码开始，包含宏展开和首次编译，不含包加载和输入构造。

## 三方对照：字符串键，分组计数和求和

`group_by(site) → summarise(rows = n(), total = sum(value))`。报告 7 次中位数；新进程包括启动、加载、读入组号和构造字符串表，首次查询从输入表已就绪算起。三版均使用默认组序，不把额外排序计入任何一方。`dplyr.jl + group_key` 的首次查询包含编码，稳定查询复用已经编码的列。

| 输入 | 实现 | 新进程到结果（ms） | 首次查询（ms） | 稳定查询（ms） | 首次峰值 RSS（MiB） |
|---|---|---:|---:|---:|---:|
| 200 组，有序 | R dplyr | 201.6 | 8.6 | 4.7 | 125.4 |
| | TidierData.jl | 2371.8 | 1842.2 | 8.8 | 508.0 |
| | dplyr.jl | 427.9 | 29.0 | 11.4 | 386.1 |
| | dplyr.jl + `group_key` | 424.5 | 29.4 | 9.2 | 386.4 |
| 200 组，乱序 | R dplyr | 214.7 | 21.0 | 16.6 | 145.2 |
| | TidierData.jl | 2384.2 | 1849.9 | 6.3 | 506.4 |
| | dplyr.jl | 430.2 | 32.0 | 15.0 | 392.5 |
| | dplyr.jl + `group_key` | 431.7 | 33.1 | 7.7 | 392.5 |
| 10 万组，乱序 | R dplyr | 626.6 | 419.5 | 412.3 | 232.2 |
| | TidierData.jl | 2396.2 | 1844.4 | 16.2 | 504.3 |
| | dplyr.jl（Rust 编码） | 509.2 | 75.9 | 36.2 | 434.4 |
| | dplyr.jl（下沉前，Julia 编码） | 516.7 | 80.9 | 40.5 | 423.9 |
| | dplyr.jl（本轮优化前） | 518.6 | 87.3 | 49.1 | 421.6 |
| | dplyr.jl + `group_key` | 504.0 | 74.6 | 14.5 | 434.7 |

本轮仅复测百万行、10 万个乱序键。将建字典、不同键排序和逐行编号移入 Rust 后，**完整查询**相对已优化的 Julia 编码由 80.9 / 40.5 ms 降至 **75.9 / 36.2 ms**（首次／稳定），峰值 RSS 增加 10.5 MiB；这才是下沉本身的净收益。仍不能把预先编码后的 14.5 ms 当作普通字符串的成绩。200 组两项沿用旧测量。两种乱序输入中 TidierData 的输出行序与 R 不同，按键核对后的计数、总和完全相同；额外排序的成本不在表内。

<details>
<summary>开发记录：改用管道语法前的 dplyr.jl 优化对照</summary>

### 函数调用

普通包模式，无镜像。每个函数用新进程加载包并建好百万行输入，再计第一次调用（含函数首次 JIT 和结果表构造）；同进程再调用 9 次取中位数。引用实现核对放在计时之外。单列归约跳过 `NaN`，分组管道一次计算计数、和、均值、最小值、最大值。

```sh
for f in n sum mean minimum maximum grouped; do
  POLARS_MAX_THREADS=1 julia --startup-file=no --threads=1 --project=julia bench/kernels.jl "$f"
done
```

Apple M5 Max，Julia 1.13.4，Polars 单线程。新旧版交替测试 5 轮，表中为毫秒中位数。`n()` 直接使用行数，不扫描列。

| 查询 | 首次调用：优化前 → 后 | 稳定调用：优化前 → 后 |
|---|---:|---:|
| `n` | 17.03 → 5.04 | 0.02 → 0.02 |
| `sum` | 12.75 → 2.47 | 0.45 → 0.43 |
| `mean` | 12.73 → 2.46 | 0.46 → 0.43 |
| `minimum` | 12.45 → 2.56 | 0.49 → 0.48 |
| `maximum` | 12.56 → 2.63 | 0.51 → 0.47 |
| 筛选、分组、五项汇总 | 52.78 → 20.57 | 14.16 → 12.91 |

### 字符串编码

单线程，百万行 `String` 键，`group_by(site)` 后同时求 `n()` 和整数列的 `sum()`。每个结果都与 DataFrames.jl 的排序分组输出对照。新旧版交替运行 5 轮，每轮查询预热后再运行 9 次，取中位数。

| 输入 | 首次调用（ms） | 稳定调用（ms） | 稳定调用的 Julia 堆分配（MiB） | 首次进程峰值 RSS（MiB） |
|---|---:|---:|---:|---:|
| 200 组，按键排序 | 23.52 → 18.24 | 16.17 → 11.44 | 7.67 → 7.65 | 384.2 → 383.4 |
| 200 组，随机打散 | 27.18 → 21.95 | 17.67 → 14.01 | 7.68 → 7.67 | 390.2 → 389.7 |
| 10 万组，随机打散 | 63.36 → 59.19 | 57.72 → 53.32 | 19.31 → 17.53 | 401.0 → 398.3 |

箭头表示优化前 → 后。`--once` 只执行一次查询：首次调用不含加载包和构造输入；另测的进程峰值 RSS 包含这两项和 Rust 分配，并非仅算子的内存。

```sh
for layout in ordered shuffled high; do
  POLARS_MAX_THREADS=1 julia --startup-file=no --threads=1 --project=julia bench/string_keys.jl "$layout"
done
```

</details>

## 系统镜像对照（本轮包预编译优化之前）

Apple M5 Max，单线程，100 万行、200 组，7 次中位数。R 4.6.2（dplyr 1.2.1），Julia 1.13.4（DataFrames 1.8.3、TidierData 0.17.2）。三版输出已核对一致。

| 实现 | 首次运行（ms） | 稳定运行（ms） | 首次峰值 RSS（MiB） |
|---|---:|---:|---:|
| R dplyr | 241.8 | 31.0 | 167.8 |
| TidierData.jl | 3477.9 | 7.0 | 614.3 |
| dplyr.jl | 370.2 | 8.0 | 372.9 |
| dplyr.jl + 系统镜像 | **141.8** | 7.8 | 365.9 |

镜像将 dplyr.jl 首次耗时降低 62%，比 R 少用 41% 时间；稳定运行约为 R 的四分之一。峰值内存只减少 7 MiB，仍是 R 的 2.18 倍。作为参照，本机不带自定义镜像、只执行 `nothing` 的 Julia 进程峰值已约 182 MiB。

## 复现

### 从干净环境复现 `verbs.svg`

从**包含本图和对应脚本的仓库根目录**运行以下 Bash 命令。仅检出 `794045e` 没有这三项新案例；交接未提交的工作区时，须一并交接改动。图左是原 11 个合成数据单动词，图右才是本轮 3 条真实工作流；`bench/run.py` 不是本图的入口。

**1. 准备环境。** macOS 或 Linux，`PATH` 中需有 `cargo`、`rustc`、`julia`、`Rscript`、`python3`（Python 只用标准库）。参照环境为 Apple M5 Max、Julia 1.13.4、DataFrames 1.8.3、TidierData 0.17.2、R dplyr 1.2.1。不要使用自定义 Julia 系统镜像，不要更新 `bench/Manifest.toml`。在空闲机器上顺序运行；驱动已将 Julia、Polars 和 BLAS 等限制为单线程。

```bash
set -euo pipefail
out=$(mktemp -d); echo "基准输出：$out"
# 若 R 包在非默认库，先 export R_LIBS=/实际库目录；驱动调用 Rscript --vanilla。
# 空 R 库可先执行（需要联网及可写的 R 包库）：
# Rscript --vanilla -e 'options(repos=c(CRAN="https://cloud.r-project.org")); install.packages(c("remotes","ggplot2","scales","xml2","svglite")); remotes::install_version("dplyr", "1.2.1", upgrade="never")'
Rscript --vanilla -e 'for (p in c("dplyr","ggplot2","scales","xml2","svglite")) print(packageVersion(p)); stopifnot(packageVersion("dplyr") == "1.2.1")'
unset DPLYR_JL_LIBRARY  # 避免误用其他检出的原生库
julia julia/deps/build.jl
julia --startup-file=no --project=bench -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --project=bench -e 'using dplyr; println(pathof(dplyr))'  # 应为本仓库 julia/src/dplyr.jl
{ git rev-parse HEAD; git status --short; uname -sm; julia --version; Rscript --version; rustc --version; python3 --version; } > "$out/environment.txt" 2>&1
```

**2. 先验结果，再测图右。** 输入取自 `dplyr::starwars`（87 行）和 `dplyr::storms`（20,778 行），无需下载航班数据。三方使用同一份 CSV；查询定义分别在 `workflows.R` 和 `workflows.jl`。首次为 5 个新进程的查询耗时中位数，稳定为同一进程 41 次的中位数；不含读表和包加载。

```bash
mkdir "$out/data"
Rscript --vanilla bench/workflows.R prepare_examples "$out/data"
python3 bench/workflows.py --fixtures "$out/data" --case examples --verify-only
python3 bench/workflows.py --fixtures "$out/data" --case examples --reps 5 | tee "$out/workflows.log"
```

应依次得到 `species: 9`、`hurricanes: 140`、`annual_peaks: 57` 行，列名、行序、缺失值和数值与 R 对齐。校验失败先排查，不用该轮耗时。要测单项，将 `examples` 换成案例名。

航班回归和 PBC 独立验收单列，不计入图右。航班沿用 `--case holdout` 参数；使用已有 `flights.csv` 时，将 `--fixtures` 指向其目录，否则由驱动准备固定版本的 `nycflights13` 数据。PBC 数据来自 R 的 `survival` 包，无需下载航班数据。

```bash
python3 bench/workflows.py --case holdout --fixtures "$out/data" --reps 5  # 该目录须已有 flights.csv
python3 bench/workflows.py --case pbc --reps 5
```

**3. 复测图左（只测新案例可跳过）。** 固定种子、10 万行，每项先校验再取 3 次首次与 21 次稳定执行的中位数。不要用 `--case all` 代替下列清单，它还会运行图外案例。

```bash
for verb in mutate across select summarize rename arrange relocate count group_by left_join bind_rows; do
  python3 bench/verbs.py --case "$verb" --rows 100000 --reps 3 --warm-reps 21
done | tee "$out/verbs.log"
```

**4. 与历史版本对照（可选）。** 下例取 `f3b7493`，不是上表的工作树快照；沿用当前驱动、锁定依赖和输入，仅替换 Julia 包源码。旧版本仅使用 `dj_run`、`dj_free_error`，其 ABI 未变，可共用第 1 步构建的库；旧代码不会调用新增的 `dj_rank_strings`。比较其他版本时须重新确认兼容性。物种查询在该旧版不支持，不计时。

```bash
ref="$out/reference"; mkdir -p "$ref/bench"
git archive f3b7493 julia | tar -x -C "$ref"
cp bench/{Project,Manifest}.toml "$ref/bench/"  # Manifest 以 ../julia 定位待测包
cp julia/deps/libdplyr_jl.* "$ref/julia/deps/"
for case in hurricanes annual_peaks; do
  python3 bench/workflows.py --case "$case" --fixtures "$out/data" --reps 5 \
    --baseline-project "$ref/bench"
done | tee "$out/baseline.log"
```

**5. 更新图。** 将日志中的首次 ms／稳定 ms／进程峰值 MiB 填回本页对应表格，保留未复测项，并注明样本数或环境变化。`Rscript --vanilla bench/plot_verbs.R` 从这两张表生成 `bench/verbs.svg`，**不会运行基准**。检查图中 11＋3 项和两个面板，再运行 `git diff --check`。复现要求语义和计时边界一致，不要求毫秒数完全相同。

### 其他基准：数值、字符串与系统镜像

完成上述环境准备后运行：

```sh
python3 bench/run.py --rows 1000000 --reps 7
for layout in ordered shuffled high; do
  python3 bench/run.py --keys "$layout" --rows 1000000 --reps 7
done
```

可选：预先生成包含 DataFrames 和 dplyr 的本机系统镜像，再把镜像版加入同一轮对照（下例为 macOS，Linux 后缀为 `.so`）：

```sh
julia --project=julia -e 'using Pkg; Pkg.instantiate()'
julia --project=bench/sysimage -e 'using Pkg; Pkg.instantiate()'
julia --project=bench/sysimage bench/sysimage/build.jl
python3 bench/run.py --sysimage dist/dplyr-small.dylib
```

日常脚本用 `julia -J dist/dplyr-small.dylib --project=julia analysis.jl`。镜像约 264 MiB，构建和预编译成本前移到部署阶段；更换 Julia 版本、包版本或 CPU 目标需重建。镜像用独立的字符串分组样例预热，不包含基准脚本或测试数据，也不替代 Rust 动态库。

- **首次运行**：每轮启动新进程，包含语言启动、加载包、脚本首次编译、读取输入及执行一次查询。依赖已安装，Julia 包已预编译；由于先做正确性对照，磁盘缓存通常已热，不代表下载安装后第一次打开镜像的耗时。各实现轮换测试顺序。
- **表中的首次查询**：包已加载、输入表已建好，从解析查询代码到结果表构造完成，计入宏展开和首次 JIT；与[用户首次执行](../AGENTS.md#用户体验的性能口径)一致。历史的函数调用对照不计解析和宏展开。
- **稳定运行**：在**同一进程、同一份内存表**上，预热一次后重复调用同一查询。包含构造结果表，不含进程启动、读表、网络。衡量常驻服务中的单请求计算，不代表并发吞吐。
- **内存**：记录每次首次运行的进程峰值 RSS，中位数包含语言运行时、输入和中间结果，不等于仅算子的分配量。
- **数据与核对**：数值基准读两列 `Float64`，每 17 行有一个 `NaN`。字符串基准读同一份 `Int32` 组号，三版均还原为普通字符串列而非分类列，另一列为行号模 13 的整数。输入构造计入端到端，不计入查询。对 100 行和全量输入检查列名、分组、计数及汇总值。dplyr.jl 还要求与 R 的行序一致；TidierData 的乱序字符串组按键核对，不在查询中额外排序。
