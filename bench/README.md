# dplyr 三方性能对照

同一份输入、同一条 `filter(Q > 15) → group_by(site) → summarise(mean(Q), n())` 管道。三个实现分别在 [`dplyr.R`](dplyr.R)、[`tidierdata.jl`](tidierdata.jl)、[`dplyr.jl`](dplyr.jl)。

## 函数调用：包加载后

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

## 当前端到端结果（普通包，无自定义镜像）

同机单线程，7 次中位数；三版使用同一份百万行输入，均值、计数和输出顺序已逐组对照。

| 实现 | 新进程到结果（ms） | 稳定调用（ms） | 首次峰值 RSS（MiB） |
|---|---:|---:|---:|
| R dplyr | 224.7 | 30.0 | 168.1 |
| TidierData.jl | 3316.1 | 9.1 | 614.1 |
| dplyr.jl | 317.7 | 7.3 | 372.8 |

本例 dplyr.jl 稳定查询耗时约为 R 的四分之一；脚本启动仍比 R 慢 93 ms，峰值内存约为 R 的 2.2 倍。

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
- **稳定运行**：在**同一进程、同一份内存表**上，预热一次后重复调用同一查询。包含构造结果表，不含进程启动、读表、网络。衡量常驻服务中的单请求计算，不代表并发吞吐。
- **内存**：记录每次首次运行的进程峰值 RSS，中位数包含语言运行时、输入和中间结果，不等于仅算子的分配量。
- **数据与核对**：三个程序读取同一二进制文件（两列 `Float64`），默认 100 万行、200 组，每 17 行有一个 `NaN`。计时前对 100 行和完整输入检查列名、行序、分组、计数和均值（绝对误差 ≤ `1e-12`）。不在对照时额外排序。Julia、Polars、BLAS 均限制为单线程；报告各 7 次中位数。
