# `hw_bringup` — 独立硬件测试工程（七套固件）

> 本工程**不读也不写 `fpga_hank/`**。它坏了不会影响音乐引擎的构建。
> 全部产物归档到 `_work_60k/out/bitstream/`，索引见 `out/bitstream/INDEX.md`。

---

## 1. 七套固件一览

| # | 构建脚本 | Top 模块 | 约束 | User Code | 用途 | 状态 |
|---|---|---|---|---:|---|---|
| 1 | `build_bringup.tcl` | `bringup_top` | `hw_bringup.cst` | `0x1A2B00B1` | J8/J9 引脚自检（13 输入 + 调试串口） | ✅ 已验收（S1） |
| 2 | `build_sdramprobe.tcl` | `bringup_top` | `hw_sdramprobe.cst` | `0x1A2B00B2` | **J13 引脚自检**（13 个 SDRAM0 脚） | ✅ 13/13 响应 |
| 3 | `build_tofprobe.tcl` | `tof_probe_top` | `hw_tofprobe.cst` | `0x1A2B00B3` | 读 VB22B 寄存器 0x03（器件 ID） | ✅ 读到 0x4A |
| 4 | `build_tofscan.tcl` | `tof_scan_top` | `hw_tofscan.cst` | `0x1A2B00B4` | I2C 总线扫描（0x08–0x77）+ 空闲电平 | ✅ 仅 0x52 应答 |
| 5 | `build_tofread.tcl` | `tof_read_top` | `hw_tofread.cst` | `0x1A2B00B5` | 单只 ToF 距离连续读取 | ✅ 线性验证通过 |
| 6 | `build_tofdual.tcl` | `tof_dual_top` | `hw_tofdual.cst` | `0x1A2B00B6` | 两只 ToF 双总线并行读 | ✅ 两只均有效 |
| 7 | `build_inputs.tcl` | `inputs_top` | `hw_inputs.cst` | `0x1A2B00B7` | **整合**：13 键 + 6 光电 + 2 ToF | ✅ 已验收（10-22，见 INPUTS-WIRING §6） |

> 构建 → 归档后文件名形如 `INPUTS_60K_20261022-173806.fs`，同名 `.usercode` 记录 User Code。

---

## 2. 通用流程

### 构建

```powershell
& "D:\all soft\Gowin\Gowin_V1.9.12_x64\IDE\bin\gw_sh.exe" `
  "E:\26Embedded\_work_60k\hw_bringup\build_inputs.tcl"
```

脚本会打印：
- part / device_version / user_code
- 每条 RTL / 约束文件
- 资源占用表
- 报告里是否出现 `PR1014 / CT1108 / TA1132`
- `archived: <文件名>`

**成功判据**：无 `ERROR`、出现 `archived:`、结尾 `=== DONE ===`。

### 烧录（SRAM，掉电即失）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File `
  "E:\26Embedded\_work_60k\hw_bringup\burn.ps1" -Kind inputs
```

`-Kind` 可选：`inputs` / `tof` / `keys` / `s1` / `sdram` / `tofdual` / `tofread` / `tofscan`。

> 不要用 `--operation_index 4`（本板族回读校验不可用，必然假报 Verify failed）。

### 仿真（Vivado xsim）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File `
  "E:\26Embedded\_work_60k\hw_bringup\sim\run_vivado.ps1"
# 加 -Stub 复现 RED
```

| 测试 | 覆盖 | 结果 |
|---|---|---|
| `tb_bringup_top.sv` | S1 报文格式 / 事件 / 字节时序 / 去抖 | PASS（6 个场景） |
| `tb_i2c_master.sv` | I2C START / 字节序列 A4 03 A5 | PASS |

---

## 3. 各固件细节

### 3.1 `bringup_top` — J8/J9 引脚自检

- 13 个输入脚（内部上拉、非对称去抖 2 ms 按下 / 8 ms 松开）
- 通过 **P19** 每 1000 ms 发一次状态，任何变化立即再发

报文（20 字节）：
```
<X>=<4 hex 状态> @<10 hex 毫秒>\r\n     X = 'S' 周期 / 'E' 变化
```

引脚（bit → 球 → 排针）：`AA19/AB20/AA20/AA21/AB21/AB22/Y21`（J8-5..11），
`R18/T18/P16/R17/T21/R19`（J9-5..9,12）。

**验收**：13 个脚逐一短接 GND，对应 bit 变 0；`tools/check_pinwalk.py --require-all` 输出 PASS。

### 3.2 `hw_sdramprobe` — J13 引脚自检

同一套 RTL，只换约束：13 个输入映射到 J13 的 1–10、13、14、15 脚（SDRAM0 信号）。

**实测**：13/13 全部正确响应 → 确认 J13 可当 38 路 3.3 V GPIO。

> ⚠️ J13-11 = `5V_Peripheral`，绝对不接；J13-12 = GND。

### 3.3 `tof_probe_top` — 读器件 ID

读 VB22B 寄存器 `0x03`，报文 `T=<8 hex> @<ts>`，其中 bit15 = 全部 ACK，bit7:0 = ID。

**实测**：`T=0000804A` → ACK 正常，ID = **0x4A**。

### 3.4 `tof_scan_top` — I2C 总线扫描

先报 SCL/SDA 空闲电平（`L=<1 hex>`），再扫 0x08–0x77，结果打成 112 位位图（`S=<28 hex>`）。

- 全 0 = 没人应答
- 全 F = SDA 被拉死
- **实测**：只有 `0x52` 应答

### 3.5 `tof_read_top` — 单只距离

读寄存器 `0x00`（低字节）/ `0x01`（高字节），报文 `D=<4 hex mm> @<ts>`。

- **实测**：10 cm→144、20 cm→237、40 cm→428（误差在规格 ±5 cm 内）
- `0xFFFF` = NACK

### 3.6 `tof_dual_top` — 双总线

两条独立 I2C 总线，两只都留在 0x52。报文 `A=<4 hex> B=<4 hex> @<ts>`。

### 3.7 `inputs_top` — 整合

13 键 + 6 光电 + 2 ToF。报文：

```
K=1FFF P=3F A=0131 B=00F2 @0000001234        （39 字节）
```

- K bit n = 键 n（按下 = 0）
- P bit n = 光电 n（挡光 = 0）
- A/B = 距离 mm（`FFFF` = NACK）

**接线与验收步骤见 `../hardware/INPUTS-WIRING.md`。**

---

## 4. 目录

```
hw_bringup/
├── README.md              ← 本文件
├── burn.ps1               ← 一键重烧（-Kind 选固件）
├── build_*.tcl            ← 7 个构建脚本
├── constr/
│   ├── hw_bringup.cst     ← J8/J9
│   ├── hw_sdramprobe.cst  ← J13
│   ├── hw_tofprobe.cst    ← I2C（SCL=AB22, SDA=Y21）
│   ├── hw_tofscan.cst     ← 同上
│   ├── hw_tofread.cst     ← 同上
│   ├── hw_tofdual.cst     ← 双总线
│   └── hw_inputs.cst      ← 整合
├── rtl/
│   ├── uart_tx.v          ← 8N1 发送器
│   ├── i2c_master.v       ← 开漏 I2C 主机（START/WRITE/READ/STOP）
│   ├── bringup_top.v      ← 固件 1/2
│   ├── tof_probe_top.v    ← 固件 3
│   ├── tof_scan_top.v     ← 固件 4
│   ├── tof_read_top.v     ← 固件 5
│   ├── tof_dual_top.v     ← 固件 6
│   └── inputs_top.v       ← 固件 7
├── tb/                    ← xsim 自检 testbench
├── sim/                   ← run_vivado.ps1 / run_iverilog.ps1
└── tools/                 ← serial_log.py / check_pinwalk.py
```

---

## 5. 踩过的坑（写下来免得重犯）

1. **`T21 / P19 / R19` 默认是 CPU 专用脚**，P&R 会报 `PR2017`。必须 `set_option -use_cpu_as_gpio 1`。
2. **双向引脚不能拆成"输入端口 + 输出端口"**：输入端口会落到随机球上，ACK/数据全读错。
   必须用 `inout` + 三态，综合后网表里应是 `IOBUF`。
3. **状态机不能在 START 之后直接检查 ACK**：必须 START → WRITE(地址) → 检查 ACK → STOP。
   漏掉 WRITE 会让所有地址看起来都"应答"。
4. **Gowin 综合比 xsim 宽松**：`ch` 先用后声明 Gowin 放过、xsim 报错。**先跑仿真再上板**。
5. **`.tcl` 必须纯 ASCII**（Gowin 按系统 GBK 读），且不能带 BOM。
6. **`.sv` testbench 不能带 BOM**（xvlog 报 `non-printable character 0xef`）。
