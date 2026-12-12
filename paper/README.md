# dplyr.jl 与 dplyr.rs：兼顾代码可读性、计算效率与交互体验的数据分析框架

[论文 PDF](Paper.pdf) · [正文](Paper.typ) · [技术附录](appendix.typ) · [Julia 接口](../julia/README.md) · [Rust 接口](../README.md#使用)

## 先试一条查询

[安装 dplyr.jl](../julia/README.md#安装) 后，下面的 Julia 代码可以直接运行。每个测站的流量列分别传给自定义函数 `amplitude`，A 站的极差为 985，B 站为 10。

```julia
using DataFrames, dplyr

obs = DataFrame(site=["A", "A", "B", "B"], flow=[5, 990, 80, 90])
amplitude(x) = maximum(x) - minimum(x)

@dplyr obs |>
    group_by(site) |>
    summarise(peak = maximum(flow), span = amplitude(flow)) |>
    arrange(site)
```

### Rust：独立运行站年查询

将以下依赖加入 `Cargo.toml` 的 `[dependencies]`。

```toml
dplyr = { git = "https://github.com/CUG-hydro/dplyr.rs" }
```

将以下代码保存为 `src/main.rs`，执行 `cargo run`。结果应只有 A 站一行，最高流量 990，最低流量 5。

```rust
use dplyr::{R, tibble};

fn main() -> dplyr::PolarsResult<()> {
    let data = tibble!(
        site = ["A", "A", "B"],
        year = [2016, 2016, 2016],
        flow = [5, 990, 80]
    )?;
    let level = 990;
    let out = R! {
        data |>
            group_by(site, year) |>
            summarise(peak = max(flow), low = min(flow)) |>
            filter(peak >= @level) |>
            arrange(site, year) |>
            collect()
    }?;
    println!("{out}");
    Ok(())
}
```

## 运行随文示例

以下命令均从仓库根目录运行。按 [基准环境说明](../bench/README.md#从干净环境复现-verbssvg) 构建原生库并安装 `bench` 的 Julia 依赖。运行 Julia 示例不需要 R；独立的 Rust 示例不需要 Julia 或 R。

```sh
julia --project=bench -L paper/code/stations.jl -e 'display(result)'
```

[七条观测](code/stations.jl)中，站点 A 的达标比例为 0.5，B 为 0，C 没有有效观测，返回 `missing`。把阈值改为 101，检查 A 的结果是否变成 0：

```sh
julia --project=bench -L paper/code/stations.jl -e 'display(report(obs, 101.0))'
```

[独立 Rust 示例](code/station_peaks.rs)接受带 `site,year,flow` 表头的整数 CSV，输出峰值不低于 990 的站年组合。示例还会核对直接使用 Polars 的结果，计时记录写到标准输出。

```sh
out=$(mktemp -d)
printf 'site,year,flow\n1,2020,990\n1,2020,50\n2,2020,80\n' > "$out/input.csv"
cargo run --profile julia --example station_peaks -- "$out/input.csv" "$out/peaks.csv" > "$out/times.csv"
```

`peaks.csv` 应仅含站点 1 的一行，峰值 990、最低值 50。`julia` 是本仓库的 Cargo 优化配置名，不代表该程序调用 Julia。

### 库存补货模拟

第 5 节使用 [f8e4899 的独立基准](https://github.com/CUG-hydro/dplyr.rs/blob/f8e4899/bench/README.md#蒙特卡洛模拟库存补货策略)，不并入 16 项汇总。模拟函数见 [Julia](../bench/inventory.jl) 和 [R](../bench/inventory.R)。在仓库根目录运行：

```sh
python3 bench/workflows.py --case inventory --verify-only
python3 bench/workflows.py --case inventory --reps 5
```

第一条命令核对 120 种商品的策略与行序；第二条重新核对并测量首次执行（5 个进程）和稳定执行（同一进程 15 次），两者均取中位数。

## 文件与统计口径

| 目录 | 内容 |
|---|---|
| `code/` | Julia、Rust、R 示例，正确性核验与实验驱动。驱动在临时目录生成输入，不向源码目录写数据。 |
| [`verbs.svg`](verbs.svg) | 图 3，沿用 [README 主图](../bench/verbs.svg) 的标记和双面板布局，数据取自本次复测，图例移至顶部以适应 A4 纵版。 |
| [`data/queries.csv`](data/queries.csv) | 11 项单动词与 5 项工作流的三方复测结果（`f8e4899` 加本次 Julia 标量筛选与预编译修改）。`first`、`warm` 为毫秒，`rss` 为 MiB；`dplyr` 指 Julia 接口。 |
| `results/` | 论文补充实验的进程级记录。`packed_keys.csv` 为每对进程的批次中位数（µs），`session.csv` 为每步耗时（ms），`rust.csv` 为进程内中位数（ns）。 |

优化列重排后，按原规程运行 `python3 -B bench/verbs.py --case relocate --rows 100000 --reps 3 --warm-reps 21`，仅更新 `relocate` 一行的三方数据。附录 C 的 7 对进程复测不并入图 3。

在仓库根目录运行 `Rscript --vanilla bench/plot_verbs.R --paper`，从 `paper/data/queries.csv` 重绘图 3。正文和附录读取同一份快照。省略 `--paper` 时仍从 `bench/README.md` 绘制 README 主图。

主基准使用各项时间比的几何平均，不能将补充实验并入 16 项总体加速比。`references.bib` 是参考文献库。使用 Typst 0.15.1 编译，中文字体为宋体和苹方：

```sh
typst compile paper/Paper.typ paper/Paper.pdf
```

## 复核与复测

使用 Python 3 标准库、Julia 和 R dplyr。检查 R 库路径、`bench/Manifest.toml` 及当前原生库，然后在空闲机器上串行运行。复测输出另存，保留论文数据。

```sh
out=$(mktemp -d)
julia --startup-file=no --project=bench --threads=1 paper/code/check_results.jl
python3 -B paper/code/session.py > "$out/session.csv"
cargo build --profile julia --example station_peaks
target_dir=$(cargo metadata --no-deps --format-version 1 | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')
python3 -B paper/code/rust.py "$target_dir/julia/examples/station_peaks" > "$out/rust.csv"
```

- `check_results.jl` 先核验七条观测的达标比例，再用 5 和 990 两个值检验函数绑定：内置 `maximum` 返回 990，同名局部极差函数返回 985。随后使用固定种子 7081 生成数据，调用 `check_results.R`。100 个输入分别验证达标率、分组汇总、并列峰值与重复键左连接。对照按数值和缺失位置核查，不要求 Julia 与 R 的底层类型一致。
- `session.py` 固定种子 7361。运行四步查询时，每轮轮换四种条件的启动次序。无显式预编译的对照使用临时副本，不改动工作树。`rust.py` 复用同一数据生成器，测量第三步对应的独立 Rust 查询，不能与 Julia 首次执行直接比较。
- 多键实验使用同一套 Julia 依赖和两个独立的 Rust 动态库。按 `julia/deps/compile.jl` 的方法构建，控制其他条件不变；对照和实验的 `julia/native/src/lib.rs` 分别取自 `558ddb2` 和 `f6db250`。将绝对路径赋给 `OLD_LIB`、`NEW_LIB`，再运行：

```sh
julia --startup-file=no --project=bench --threads=1 paper/code/packed_keys.jl \
  "$OLD_LIB" "$NEW_LIB" > "$out/packed_keys.csv"
```

主基准采样和输出校验见 [bench/README.md](../bench/README.md#复现)。更新数据后须重新检查正文数字、图表和分页，不能仅替换 CSV。
