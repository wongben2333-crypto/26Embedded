# =============================================================================
#  build_bringup.tcl -- standalone hardware bring-up build (Tang Mega 60K)
#
#  Independent of fpga_hank/: it never reads or writes that tree, so a broken
#  bring-up experiment cannot disturb the music engine build.
#
#  ASCII only: Gowin's Tcl parser reads this file as the system ANSI code page
#  (GBK here), and non-ASCII bytes can swallow the following newline.
#
#  Usage:
#    & "D:\all soft\Gowin\Gowin_V1.9.12_x64\IDE\bin\gw_sh.exe" `
#        "E:\26Embedded\_work_60k\hw_sdramprobe\build_bringup.tcl"
# =============================================================================

set PRJ_NAME   hw_sdramprobe
set TOP_MODULE bringup_top
set PART       GW5AT-LV60PG484AC1/I0
set DEVICE_VER B
set USER_CODE  1A2B00B2

set WORK      [file normalize [file dirname [info script]]]
set RTL_DIR   [file join $WORK rtl]
set CONST_DIR [file join $WORK constr]
set PRJ_DIR   [file join $WORK eda_proj]
set OUT_DIR   [file normalize [file join $WORK .. out]]

puts "\[bringup\] work=$WORK"
puts "\[bringup\] part=$PART  device_version=$DEVICE_VER"
puts "\[bringup\] user_code=0x$USER_CODE"

# ---- collect RTL (top level only; the testbench lives in tb/ and is excluded)
proc collect_v {dir} {
    set out {}
    if {[file isdirectory $dir]} {
        foreach f [lsort [glob -nocomplain -directory $dir *.v *.sv]] {
            lappend out $f
        }
    }
    return $out
}

set V_FILES [collect_v $RTL_DIR]
if {[llength $V_FILES] == 0} {
    error "\[bringup\] no Verilog sources under $RTL_DIR"
}
foreach f $V_FILES { puts "\[bringup\] + rtl: [file tail $f]" }

set CST_FILE [file join $CONST_DIR "$PRJ_NAME.cst"]
set SDC_FILE [file join $CONST_DIR "$PRJ_NAME.sdc"]
if {![file exists $CST_FILE]} { error "\[bringup\] missing cst: $CST_FILE" }

# ---- create project ---------------------------------------------------------
file mkdir $PRJ_DIR
cd $PRJ_DIR
create_project -name $PRJ_NAME -dir $PRJ_DIR -pn $PART -device_version $DEVICE_VER -force

foreach f $V_FILES { add_file -type verilog $f }
add_file -type cst $CST_FILE
if {[file exists $SDC_FILE]} { add_file -type sdc $SDC_FILE }

set_option -top_module      $TOP_MODULE
set_option -synthesis_tool  gowinsynthesis
set_option -output_base_name $PRJ_NAME
set_option -verilog_std     sysv2017
set_option -show_all_warn   1
# J9 (PMOD0) pins T21 / U21 / P19 / R19 are wired to the hard CPU block and P&R
# rejects them with PR2017 "dedicated pin (CPU)" unless the CPU is released.
# This project uses no CPU, so the pins are reclaimed as plain GPIO.
if {[catch {set_option -use_cpu_as_gpio 1} em]} {
    puts "\[bringup\] WARN: use_cpu_as_gpio failed: $em"
}
if {[catch {set_option -user_code $USER_CODE} em]} {
    puts "\[bringup\] WARN: user_code failed: $em"
}

# ---- run --------------------------------------------------------------------
set STAGE "all"
if {[info exists ::env(GOWIN_STAGE)]} { set STAGE $::env(GOWIN_STAGE) }
switch -- $STAGE {
    syn { run syn }
    pnr { run pnr }
    default { run syn ; run pnr }
}

# ---- report -----------------------------------------------------------------
set IMPL [file join $PRJ_DIR $PRJ_NAME impl]
puts "--------------------------------------------------------------"
foreach f [lsort [glob -nocomplain [file join $IMPL gwsynthesis *.vg] \
                                   [file join $IMPL pnr *.fs] \
                                   [file join $IMPL pnr *.rpt.txt] \
                                   [file join $IMPL pnr *.pin.html]]] {
    puts [format "\[bringup\]   %-28s %10d bytes" [file tail $f] [file size $f]]
}

set RPT [file join $IMPL pnr "$PRJ_NAME.rpt.txt"]
if {[file exists $RPT]} {
    set fh [open $RPT r]
    set txt [read $fh]
    close $fh
    if {[regexp {Resource Usage Summary(.*?)(?:=====|I/O Bank)} $txt -> seg]} {
        puts "\[bringup\] --- resources ---"
        foreach line [split $seg \n] {
            set line [string trim $line]
            if {$line ne ""} { puts "\[bringup\]   $line" }
        }
    }
    foreach pat {{TA1132} {PR1014} {CT1108}} {
        if {[string first $pat $txt] >= 0} {
            puts "\[bringup\] WARN: report contains $pat"
        }
    }
}

# ---- archive ----------------------------------------------------------------
if {[catch {
    set SRC_FS [file join $IMPL pnr "$PRJ_NAME.fs"]
    if {[file exists $SRC_FS]} {
        set ARCH_DIR [file join $OUT_DIR bitstream]
        file mkdir $ARCH_DIR
        set STAMP [clock format [clock seconds] -format {%Y%m%d-%H%M%S}]
        set DST_FS [file join $ARCH_DIR "SDRAMPROBE_60K_${STAMP}.fs"]
        file copy $SRC_FS $DST_FS
        puts "\[bringup\] archived: [file tail $DST_FS] ([file size $DST_FS] bytes)"
        set fh [open "${DST_FS}.usercode" w]
        puts $fh $USER_CODE
        close $fh
    } else {
        puts "\[bringup\] no .fs this run"
    }
} em]} {
    puts "\[bringup\] WARN: archive failed: $em"
}

run close
puts "\[bringup\] === DONE (stage=$STAGE) ==="


