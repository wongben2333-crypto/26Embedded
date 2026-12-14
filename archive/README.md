# 最终交付补充归档

本目录用于补齐统一交付目录之外、但仍有复现或追溯价值的工程资料。当前正式构建入口仍是仓库根目录的 `build_j14.py`，最终文档仍以 `docs/technical_report/` 为准。

## `fpga_hardware/`

该目录从统一整理前的最终硬件提交 `41f5e14` 恢复了完整的 `fpga_hardware` 工作区快照，并保留原相对路径，包含：

- `rtl/`、`constr/`、`sim/`、`build.tcl`：硬件接入版 RTL、约束、自检与构建入口；
- `docs/`：硬件总体规格、PCB、制造验收、ToF 协议及已归档的迭代记录；
- `enclosure/src/`：参数化外壳建模源码；
- `enclosure/STEP/`、`STL/`、`3MF/`、`DXF/`：最终 CAD 与交换格式；
- `enclosure/exports/jlc_2026-10-28/`：面向打印/加工的拆分零件；
- `enclosure/checks/`、`reports/2026-10-28/`：几何、装配和制造一致性检查及结果；
- `enclosure/references/`：建模所用的原始 STL 与 Gerber 参考件；
- `3D_PCB1_2026-10-27.step`、Gerber、BOM、原理图与器件资料：硬件制造及外壳装配引用件。

根目录的 `rtl/`、`hardware/pcb/` 等是统一整理后的当前交付入口；`fpga_hardware/` 快照用于保留硬件工作区自身的构建和外壳建模相对路径，二者内容重叠时不改变根目录的交付口径。

外壳建模的入口说明见 `fpga_hardware/enclosure/src/README.md`，验证结果索引见 `fpga_hardware/enclosure/reports/2026-10-28/README.md`。

## `archive/hw_bringup_60k/`

这是 Tang Mega 60K 阶段的硬件联调历史档案，不属于当前 138K 最终位流的构建依赖。它保留了七套联调固件的 RTL、约束、构建脚本、测试台、串口工具，以及当时的硬件工作文档。

该档案只收录文本源码与文档，不包含虚拟环境、EDA 中间产物和约 530 MiB 的历史 60K 位流。`hw_bringup/burn.ps1` 与 Vivado 运行脚本保留了原始本机工具路径，复用时需按实际环境调整。

## 未纳入版本库的生成物

- `assembly_with_pcb.step`（约 224 MiB）：旧仓库规则已注明其排针朝向过时，可由上述源码与 `3D_PCB1_2026-10-27.step` 重新生成；
- `.venv/`、`.codegraph/`、`.omo/`、编译器缓存及 EDA 中间目录：可由源码或工具重新产生。
