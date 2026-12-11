# dplyr.jl

`@dplyr` 直接读写 DataFrames.jl 的表，不使用 CSV 或子进程。`mutate` 在 Julia 调用用户函数；常规数值汇总经一次 `ccall` 进入 Rust。

```julia
using DataFrames, dplyr

obs = DataFrame(site=["A", "B", "A"], Q=[20., 12., 30.])
@dplyr obs |>
    filter(Q > 15) |>
    group_by(site) |>
    summarise(Q_mean = mean(Q, na_rm = true), count = n())
```

`|>` 与下文的 `@dplyr obs begin … end` 等价，使用同一套查询计划。

`mutate` 可直接调用自己编写的 Julia 函数，无需注册。`f(Q)` 传入整列（分组后传入组内列），`f.(Q)` 逐元素调用，两种写法都可传入多个列名。标量结果在组内重复，向量结果须与组内行数相同。赋值按书写顺序执行，返回新表，不修改输入。

```julia
center(x) = x .- sum(x) / length(x)
square(x) = x^2
@dplyr obs begin
    group_by(site)
    mutate(anomaly = center(Q), energy = square.(anomaly))
end
```

`filter` 支持数值列与字面量比较，`group_by` 可指定多个键。查询可在 `mutate` 结束，也可继续 `summarise`。常规 `summarise` 支持 `n`、`mean`、`sum`、`minimum`、`maximum`。数值归约与缺测处理沿用 Rust 库的 R 语义：归约返回 `Float64`，`na_rm=true` 忽略 `missing` 和 `NaN`。

若 `mutate` 与随后的 `summarise` 使用相同的普通字符串分组键，且用户函数没有读取、改写这些键，汇总可复用已有分组。各键定长且合计不超过 7 字节时，用单个整数无损表示键组合；变长、较长或含 `missing` 的键仍按原值分组。这条路径上，单列数值函数若能推断出固定的数值结果类型，可直接写入结果列；不预先试调用用户函数，也不缓存查询结果。

### 选列、批量变换与计数

```julia
g = @dplyr obs group_by(site)             # GroupedDataFrame，可用于下一次查询
@dplyr g begin
    rename(flow = Q)
    select(flow)                          # 自动保留分组键 site
    summarise(across(where(is_numeric), mean; na_rm=true, names="{col}_mean"))
end
@dplyr obs count(site; wt=Q, sort=true, name="total")
```

- `select` 支持列名、`new = old`、`-column` 和 `everything()`；`rename` 同时改名，不改变列顺序。两者均保留分组键。非空表若不保留任何列，`select` 报错：DataFrames 无法表示有行无列的表。
- `group_by(a, b)` 建立或替换分组，`add=true` 追加，`ungroup()` 解除。`across` 用于 `mutate` 或 `summarise`，接受一个列名、`c(x, y)`、`everything()` 或 `where(is_numeric)`，每次对每个所选列调用一个函数。自动选列排除分组键。
- `count()` 统计总行数，`count(a, b)` 临时增加计数键，再恢复输入的分组；计算键（如 `count(odd = isodd.(x))`）在未分组的输入上求值。`wt` 指定权重列，求和时跳过 `missing` 和 `NaN`；`sort=true` 按结果降序。默认输出列名为 `n`，与分组键冲突则依次用 `nn`、`nnn`。`drop=false`（R 的 `.drop = FALSE`）保留分类列的未观测水平；也可从前面的 `group_by(...; drop=false)` 继承。

### 取极值行与去重

```julia
@dplyr obs |> group_by(site) |> slice_max(Q; n=1, with_ties=false)
@dplyr obs |> arrange(site, desc(Q)) |> distinct(site; keep_all=true)
@dplyr obs |> group_by(site) |> summarise(n_flow=n_distinct(Q; na_rm=true))
```

`slice_min/max` 默认保留边界并列，可用 `na_rm=true` 排除缺测。`arrange` 对整表排序，即使输入已分组。`distinct` 保留每个组合首次出现的行；`n_distinct` 只返回组合数。两者均将正负零视为相等，区分 `missing` 和 `NaN`。切片和含 `n_distinct` 的汇总也将分组键中的正负零视为同组；返回的 `GroupedDataFrame` 自身仍按 DataFrames 规则区分正负零。

**内存边界：**`mutate` 复制输入表；Rust 汇总只读取表达式引用的列。连续 `Vector{Int64}`、`Vector{Float64}` 原地借用；非连续视图和可缺测数值列才整理成连续缓冲，可缺测列另用每行 1 位的有效性掩码。`String` 只支持分组：每行存整数编码，不复制字符串内容。结果列由 Julia 持有，组装 `DataFrame` 时不再次复制。执行期间不可并发修改输入；筛选和分组自身仍需要工作内存。

同一张表反复按**字符串列**分组时，可提前编码一次：

```julia
obs[!, :site] = group_key(obs[!, :site])
```

编码后的列仍可按字符串读取，保留 `missing` 和原有分组顺序；它是只读快照，原字符串列发生变化后应重新编码。查询直接借用每行一个 `Int64` 的编码，不再扫描字符串。单次查询直接用普通字符串即可。若首个 `Float64` 大于正数的筛选淘汰大部分行，只为候选行编码；普通字符串键均不超过 7 字节时，用字节与长度生成保序整数，避免逐行查字典。候选键过长或列可含 `missing` 时仍用字典编码。

默认使用 Julia 的包预编译缓存：安装时预编译常用查询、选列与改名、加权计数、分组 `across`、`mutate` 的通用变换和结果表构造。用户函数仍在首次调用时按实际列类型编译。同一 Julia 环境的各个终端都可复用缓存，不需要自定义镜像或后台服务。每个新进程仍需加载 DataFrames。

## 安装

发布后可从 [GitHub Releases](https://github.com/kongdd/dplyr.rs/releases) 下载 `dplyr-jl-<平台>.tar.gz`。发布包内置 Rust 动态库，无需 Cargo；支持 macOS arm64、Linux x86_64（Ubuntu 22.04 或兼容系统）和 Windows x86_64。在解压出的 `dplyr-jl` 目录运行：

```sh
julia --project=. -e 'using Pkg; Pkg.instantiate()'
julia --project=. examples/analysis.jl
```

如需在常用 Julia 环境中直接 `using dplyr`，用 `Pkg.develop(path="/解压目录/dplyr-jl")` 加入该环境，并保留解压目录。

其他平台或修改源码后，在仓库根目录运行：

```sh
julia julia/deps/build.jl
julia --project=julia -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'
julia --project=julia julia/examples/analysis.jl
```

`deps/build.jl` 用 Cargo 构建本平台的动态库，仅需构建一次；已有动态库时可用 `DPLYR_JL_LIBRARY` 指定绝对路径，跳过构建。运行脚本时不调用 Cargo。包的测试入口为 `julia --project=julia -e 'using Pkg; Pkg.test()'`；参见[三方性能对照](../bench/README.md)。
