# Run the S1 self-checking testbench.
#
# This machine has NO simulator installed (Questa FSE has no license, no
# iverilog/verilator, no internet, no WSL), so this script is for a future
# machine or a future install.  It is expected to be the RED/GREEN gate that
# the bring-up bitstream currently lacks.
#
# iverilog portable Windows build: https://bleyer.org/icarus/
#   iverilog -V              -> should print "Icarus Verilog version 12.x"
#
# Expected result:
#   PASS S1 / PASS S2 / PASS S3 / PASS S4 / PASS S5 / RESULT: PASS
# With the stub RTL (no messages) it must FAIL at S1:
#   FAIL S1: no periodic 'S' line within 3 ms

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here

if (-not (Get-Command iverilog -ErrorAction SilentlyContinue)) {
    Write-Host "iverilog not found - install it first (see header)." -ForegroundColor Yellow
    exit 2
}

$out = Join-Path $here "sim.vvp"
& iverilog -g2012 -o $out `
    (Join-Path $root "rtl\uart_tx.v") `
    (Join-Path $root "rtl\bringup_top.v") `
    (Join-Path $root "tb\tb_bringup_top.sv")
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& vvp $out
exit $LASTEXITCODE
