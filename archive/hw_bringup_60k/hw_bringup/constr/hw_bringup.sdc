// hw_bringup.sdc -- 50 MHz board oscillator on ball V22
create_clock -name clk -period 20 -waveform {0 10} [get_ports {clk}]
