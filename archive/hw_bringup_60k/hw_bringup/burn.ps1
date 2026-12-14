# Re-burn the most recent bitstream of a given kind to SRAM (volatile).
#
# SRAM is lost on every power cycle, so after restarting the board run this.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File burn.ps1 -Kind inputs
#   powershell -NoProfile -ExecutionPolicy Bypass -File burn.ps1 -Kind tofdual
#   powershell -NoProfile -ExecutionPolicy Bypass -File burn.ps1 -Kind s1
#
# Kinds map to the archive prefix:
#   inputs  -> INPUTS_60K_*       integrated: 13 keys + 6 photo + 2 ToF  (current)
#   tofdual -> TOFDUAL_60K_*      two ToF on two I2C buses
#   tofread -> TOFREAD_60K_*      single ToF distance
#   tofscan -> TOFSCAN_60K_*      I2C bus scanner
#   tof     -> TOFPROBE_60K_*     ToF device-ID probe
#   keys    -> SDRAMPROBE_60K_*   13 inputs on J13
#   sdram   -> SDRAMPROBE_60K_*   alias of keys
#   s1      -> HWBRINGUP_60K_*    J8/J9 pin walk
#   hank    -> MODE*_60K_*.fs     hank engine baseline (PC piano)

param(
    [ValidateSet('inputs', 'tofdual', 'tofread', 'tofscan', 'tof', 'keys', 'sdram', 's1', 'hank')]
    [string]$Kind = 'inputs'
)

$ErrorActionPreference = 'Stop'
$CLI = 'D:\all soft\Gowin\Gowin_V1.9.12_x64\Programmer\bin\programmer_cli.exe'
$DIR = 'E:\26Embedded\_work_60k\out\bitstream'

$pattern = switch ($Kind) {
    'inputs'  { 'INPUTS_60K_*.fs' }
    'tofdual' { 'TOFDUAL_60K_*.fs' }
    'tofread' { 'TOFREAD_60K_*.fs' }
    'tofscan' { 'TOFSCAN_60K_*.fs' }
    'tof'     { 'TOFPROBE_60K_*.fs' }
    'keys'    { 'SDRAMPROBE_60K_*.fs' }
    'sdram'   { 'SDRAMPROBE_60K_*.fs' }
    's1'      { 'HWBRINGUP_60K_*.fs' }
    'hank'    { 'MODE*_60K_*.fs' }
}

$fs = Get-ChildItem -LiteralPath $DIR -Filter $pattern | Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $fs) { throw "no bitstream matching $pattern in $DIR" }

Write-Host ("burning {0}  ({1:N0} bytes, {2})" -f $fs.Name, $fs.Length, $fs.LastWriteTime)
& $CLI --scan | Select-String -Pattern 'ID:|found'
if ($LASTEXITCODE -ne 0) { throw 'scan failed - is the board powered and DEBUG-USB2 connected?' }

& $CLI --device GW5AT-60B --fsFile $fs.FullName --operation_index 2 --frequency 2.5MHz |
    Select-String -Pattern 'User Code|Status Code|Finished|mismatch|Error'

if ($LASTEXITCODE -ne 0) { throw 'programming failed' }
Write-Host 'done'
