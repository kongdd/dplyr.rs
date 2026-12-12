# dplyr 上游测试

用例取自 [tidyverse/dplyr `819c99f` 的 tests/testthat](https://github.com/tidyverse/dplyr/tree/819c99f7284b3a413b391c60bea49ae7bfb8bafc/tests/testthat)，遵循[上游 MIT 许可](LICENSE.md)。Rust 和 Julia 按各自的公开接口重写断言，不依赖 R 或网络。源码注释和 Julia 测试组标明原文件及行号。

[按功能查看两端的覆盖情况和缺口](COVERAGE.md)。上游 R 原始测试的通过数不计入本项目的功能覆盖。

在仓库根目录单独运行：

```sh
cargo test --test testthat
julia --project=julia julia/test/testthat.jl
```

两组也分别随 `cargo test -p dplyr` 和 Julia 的 `Pkg.test()` 执行。Julia 需先按[安装说明](../../julia/README.md#安装)准备本地库。

**覆盖范围**：从 39 个上游文件选取适用用例，检查行列顺序、类型、缺测、分组、空表和错误边界。部分用例通过组合已有动词验证等价结果，例如用 `bind_rows` 和 `distinct` 验证同构表的并集。文件数不代表完整移植；不涵盖 R 特有的求值环境、S3 分派、报错快照及未实现的接口。

## 可选：复跑原始 R 测试

`upstream.R` 从两套测试的源码提取文件名，调用 `testthat` 在独立的 dplyr 源码目录中运行对应的完整 R 文件。它只核对上游基线，不执行或替代本项目测试。

- 复现环境：R 4.6.2、testthat 3.3.2、rlang 1.2.0。rlang 1.3.0 更改了因子类型标签中的哈希值，会使三条错误消息快照不匹配。
- 除构建依赖外，还要安装 `lobstr`、`dbplyr`、`RSQLite`，否则上游会跳过部分测试。dbplyr 2.6.0 起，上游两处 `src_memdb()` 调用会触发弃用警告。

```sh
git clone https://github.com/tidyverse/dplyr.git /tmp/dplyr-upstream
git -C /tmp/dplyr-upstream checkout 819c99f7284b3a413b391c60bea49ae7bfb8bafc
Rscript tests/testthat/upstream.R /tmp/dplyr-upstream
```
