# Run the S1 self-checking testbench with Vivado xsim (free, installed here).
#
#   .\run_vivado.ps1            # GREEN run against the real RTL  -> RESULT: PASS
#   .\run_vivado.ps1 -Stub      # RED run against the stub        -> RESULT: FAIL
#
# Exit code 0 when the run ends with "RESULT: PASS".

param([switch]$Stub)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
$X    = "D:\Vivado\Vivado\2018.3\bin"

if (-not (Test-Path "$X\xvlog.bat")) { throw "Vivado xsim not found at $X" }

$work = if ($Stub) { Join-Path $here "vivado\red" } else { Join-Path $here "vivado\green" }
New-Item -ItemType Directory -Force -Path $work | Out-Null
Push-Location $work
Remove-Item -Recurse -Force xsim.dir -ErrorAction SilentlyContinue

if ($Stub) {
    & "$X\xvlog.bat" -sv "$root\tb\tb_bringup_top.sv" "bringup_top.v"
} else {
    & "$X\xvlog.bat" -sv "$root\tb\tb_bringup_top.sv" "$root\rtl\uart_tx.v" "$root\rtl\bringup_top.v"
}
& "$X\xelab.bat" tb_bringup_top -s sim
$out = & "$X\xsim.bat" sim -R 2>&1
$out | Select-String -Pattern "PASS|FAIL|RESULT|RX:"
Pop-Location

if ($out -match "RESULT: PASS") { exit 0 } else { exit 1 }
