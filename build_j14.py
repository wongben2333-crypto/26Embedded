# -*- coding: utf-8 -*-
import os, shutil, subprocess, sys

GW_CANDIDATES = [
    os.environ.get("GW_SH", ""),
    shutil.which("gw_sh") or "",
    r"D:\all soft\Gowin\Gowin_V1.9.12_x64\IDE\bin\gw_sh.exe",
    r"D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe",
    r"F:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe",
    r"C:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe"
]
GW = next((p for p in GW_CANDIDATES if p and os.path.exists(p)), None)
if not GW:
    sys.exit("[FAIL] 未找到 gw_sh.exe；请将 Gowin bin 加入 PATH，或用 GW_SH 指定 gw_sh.exe")

SRC = os.path.dirname(os.path.abspath(__file__))
TCL = os.path.join(SRC, "tools", "gowin", "build.tcl")

print("=" * 60)
print(f" 开始构建 Spark lcd_test 工程 (gw_sh)")
print(f" 工具链: {GW}")
print("=" * 60)
res = subprocess.run([GW, TCL], cwd=SRC)
sys.exit(res.returncode)
