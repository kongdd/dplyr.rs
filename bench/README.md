# dplyr 三方性能对照

直接比较 [R dplyr](dplyr.R)、[TidierData.jl](tidierdata.jl) 和 [dplyr.jl](dplyr.jl)。默认普通包、无自定义镜像，Apple M5 Max、单线程。各实现读取同一输入，先逐组核对输出，再计时。

## 真实数据工作流

- **纽约臭氧观测**：R 内置 `airquality`，153 行。筛选气温 ≥80 °F 且臭氧 >15 ppb 的观测，按月统计条数、臭氧均值和峰值。
- **纽约航班延误**：[nycflights13](https://github.com/tidyverse/nycflights13) 的 336,776 条记录。筛选起飞延误 >15 分钟的航班，按航空公司和出发机场统计条数、平均延误和累计延误。

环境配置见下文。运行 `python3 bench/workflows.py`，脚本按固定提交下载航班数据。首次执行从解析用户代码开始，到返回排好序的结果表为止，计入宏展开和 JIT，不计包加载与建表。TidierData 在计时内对齐 R 的分组顺序；航班结果也解除剩余分组。稳定执行为每批重复 20 次的平均耗时；首次、稳定和峰值 RSS 分别取 7 次中位数。RSS 是全进程峰值，包含包和输入数据。

| 数据 | 实现 | 首次执行（ms） | 稳定执行（ms） | 进程峰值 RSS（MiB） |
|---|---|---:|---:|---:|
| 臭氧，5 组 | R dplyr | 6.00 | 0.85 | 89.7 |
| | TidierData.jl | 2588.76 | 0.11 | 446.7 |
| | dplyr.jl | 6.15 | 0.11 | 336.5 |
| 航班，35 组 | R dplyr | 9.00 | 4.05 | 136.2 |
| | TidierData.jl | 2995.33 | 1.89 | 525.3 |
| | dplyr.jl | 16.48 | 9.35 | 386.1 |

两条工作流的分组、顺序和汇总值均一致。臭氧查询首次执行与 R 接近；航班查询首次仍慢于 R，重复执行慢于另外两种实现。

## 三方对照：数值键，筛选后分组求均值和计数

`filter(Q > 15) → group_by(site) → summarise(mean(Q), n())`，200 组，7 次中位数。

| 实现 | 新进程到结果（ms） | 首次查询（ms） | 稳定查询（ms） | 首次峰值 RSS（MiB） |
|---|---:|---:|---:|---:|
| R dplyr | 224.7 | 37.0 | 31.0 | 168.3 |
| TidierData.jl | 3349.1 | 1348.1 | 11.0 | 615.1 |
| dplyr.jl | 334.5 | 14.3 | 7.0 | 373.1 |

新开终端只执行一次，R 最快；数据已在内存中时，无论首次还是重复调用，dplyr.jl 最快。

补充预编译后，同机交替复测：dplyr.jl 的数值管道首次查询 **10.5 ms**，R 为 **36.0 ms**；新进程分别为 **331.0 ms** 和 **223.8 ms**（7 次中位数）。仅启动 Julia 并加载 DataFrames 就约 **242 ms**，已超过本例 R 的端到端耗时。这里的首次查询不含包加载和建表。

单独执行 `summarise(rows = n())` 时，百万行、9 次交替复测：绕过 Polars 查询计划后，dplyr.jl 首次执行从 **4.94 ms** 降到 **4.52 ms**，R 为 **2.00 ms**。该次计时从解析查询代码开始，包含宏展开和首次编译，不含包加载和输入构造。

## 三方对照：字符串键，分组计数和求和

`group_by(site) → summarise(rows = n(), total = sum(value))`。报告 7 次中位数；新进程包括启动、加载、读入组号和构造字符串表，首次查询从输入表已就绪算起。三版均使用默认组序，不把额外排序计入任何一方。`dplyr.jl + group_key` 的首次查询包含编码，稳定查询复用已经编码的列。

| 输入 | 实现 | 新进程到结果（ms） | 首次查询（ms） | 稳定查询（ms） | 首次峰值 RSS（MiB） |
|---|---|---:|---:|---:|---:|
| 200 组，有序 | R dplyr | 204.3 | 9.0 | 5.0 | 125.4 |
| | TidierData.jl | 3269.5 | 1227.2 | 7.4 | 553.0 |
| | dplyr.jl | 395.6 | 18.7 | 11.1 | 378.5 |
| | dplyr.jl + `group_key` | 410.0 | 34.6 | 8.5 | 378.6 |
| 200 组，乱序 | R dplyr | 213.5 | 21.0 | 15.0 | 145.2 |
| | TidierData.jl | 3264.5 | 1226.5 | 4.9 | 552.0 |
| | dplyr.jl | 409.2 | 22.0 | 14.5 | 384.4 |
| | dplyr.jl + `group_key` | 413.8 | 37.9 | 7.7 | 384.8 |
| 10 万组，乱序 | R dplyr | 637.9 | 427.0 | 406.0 | 232.2 |
| | TidierData.jl | 3300.6 | 1262.7 | 15.2 | 567.6 |
| | dplyr.jl | 457.6 | 74.8 | 51.6 | 401.8 |
| | dplyr.jl + `group_key` | 472.4 | 92.0 | 14.4 | 401.7 |

200 组时，稳定查询有序以 R 最快、乱序以 TidierData 最快；10 万组时，普通 dplyr.jl 单次脚本最快，复用键后稳定查询与 TidierData 接近。两种乱序输入中 TidierData 的输出行序与 R 不同，按键核对后的计数、总和完全相同。TidierData 另行排序的成本不在表内。

<details>
<summary>开发记录：dplyr.jl 自身的优化前后对照</summary>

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

从仓库根目录运行（R 需安装 `dplyr`，基准环境需要 Julia ≥ 1.11、Python 3、macOS 或 Linux）：

```sh
julia julia/deps/build.jl
julia --project=bench -e 'using Pkg; Pkg.instantiate()'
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
- **表中的首次查询**：包已加载、输入表已建好，首次调用已定义的查询函数，含 JIT 和结果表构造，不含脚本解析与宏展开。它不等同于 [用户首次执行](../AGENTS.md#用户体验的性能口径)，后者还计入执行一行或一块代码时的解析和宏展开。
- **稳定运行**：在**同一进程、同一份内存表**上，预热一次后重复调用同一查询。包含构造结果表，不含进程启动、读表、网络。衡量常驻服务中的单请求计算，不代表并发吞吐。
- **内存**：记录每次首次运行的进程峰值 RSS，中位数包含语言运行时、输入和中间结果，不等于仅算子的分配量。
- **数据与核对**：数值基准读两列 `Float64`，每 17 行有一个 `NaN`。字符串基准读同一份 `Int32` 组号，三版均还原为普通字符串列而非分类列，另一列为行号模 13 的整数。输入构造计入端到端，不计入查询。对 100 行和全量输入检查列名、分组、计数及汇总值。dplyr.jl 还要求与 R 的行序一致；TidierData 的乱序字符串组按键核对，不在查询中额外排序。
