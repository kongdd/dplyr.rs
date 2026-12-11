# R 原生洪水划分（原型）

在仓库根目录安装（构建时需要 Cargo，使用时不需要）：

```sh
R CMD INSTALL examples/flood-r
```

```r
r <- floodr::flood_divide_rs(d, Q_min = 15, Q_peak = 100, extend = 3)
r$data
r$info_flood
```

`d` 为单站 `data.frame` 或 `data.table`，`time` 为按时间升序、无缺失的整秒 `POSIXct`，`Q_obs` 为数值流量，`P` 为可选数值降水。`extend` 是两端各扩展的小时数，须能换算为整秒。原始观测列按行号在 R 中提取，保留列类型和时区。返回两个 `data.table`。

此原型通过 `.Call()` 在 R 进程内运行，不读写临时 CSV。原 `flood_divide()`、站点配置及绘图保持不变。包的源码构建复用仓库中的 Rust 示例，尚未独立发布。

安装后可运行 `Rscript examples/flood-r/check.R` 对照 R 实现，或加一个站点 `data.table` 的 `.rds` 路径验证同样的阈值和窗口。计时包含 R/Rust 转换及结果组装，不含包加载。
