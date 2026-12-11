# dplyr.jl

输入和输出均为 DataFrames.jl 的表。`@dplyr` 只展开列名和操作；整条查询经一次 `ccall` 进入 Rust，在 `summarise` 时执行，不使用 CSV 或子进程。

```julia
using DataFrames, dplyr

obs = DataFrame(site=["A", "B", "A"], Q=[20., 12., 30.])
@dplyr obs begin
    filter(Q > 15)
    group_by(site)
    summarise(Q_mean = mean(Q, na_rm = true), count = n())
end
```

目前支持零或多个“数值列与字面量比较”的 `filter`、可选的单次 `group_by`（可多键），以及末尾命名的 `summarise`：`n`、`mean`、`sum`、`minimum`、`maximum`。数值归约与缺测处理沿用 Rust 库的 R 语义：归约返回 `Float64`，`na_rm=true` 忽略 `missing` 和 `NaN`。这是受限 DSL，不执行任意 Julia 函数。

**内存边界：**只读取表达式引用的列。连续 `Vector{Int64}`、`Vector{Float64}` 原地借用；非连续视图和可缺测数值列才整理成连续缓冲，可缺测列另用每行 1 位的有效性掩码。`String` 只支持分组：每行存整数编码，不复制字符串内容。结果列由 Julia 持有，组装 `DataFrame` 时不再次复制。执行期间不可并发修改输入；筛选和分组自身仍需要工作内存。

默认使用 Julia 的包预编译缓存：安装时预编译查询计划和结果列转换，日常在任意终端 `using dplyr` 即可，无需自定义镜像或后台服务。

从源码使用时，在仓库根目录运行：

```sh
julia julia/deps/build.jl
julia --project=julia -e 'using Pkg; Pkg.instantiate()'
julia --project=julia julia/examples/analysis.jl
julia --project=julia julia/test/runtests.jl
```

`deps/build.jl` 用 Cargo 构建本平台的动态库；已有动态库时可用 `DPLYR_JL_LIBRARY` 指定绝对路径，运行时不调用 Cargo。参见[三方性能对照](../bench/README.md)。
