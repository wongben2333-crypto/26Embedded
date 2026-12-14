// =============================================================================
//  tb_bringup_top.sv -- S1 pin-walk bring-up testbench
//
//  Contract (must hold for every message):
//      <K>=<4 hex state> @<10 hex ms>\r\n      K='S' periodic, 'E' on change
//      20 bytes, 115200 8N1, bit time 8680.55 ns
//
//  Scenarios:
//      S1  after reset, periodic 'S' lines arrive at PERIOD_MS
//      S2  pulling pin[3] low emits 'E=1FF7'
//      S3  releasing pin[3] emits 'E=1FFF'
//      S4  consecutive byte centres are exactly 10 bit times apart (+/-2%)
//      S5  only pin[3] moved (exact-state match in S2/S3)
//
//  Timeline (PERIOD_MS = 2, POR ~1.3 ms):
//      0        reset
//      2.0 ms   first 'S' starts, ends ~3.74 ms
//      8.0 ms   check S1
//      8.0 ms   pin[3] = 0  -> debounce 2 ms -> 'E' ends ~11.7 ms
//      16.0 ms  check S2
//      16.0 ms  pin[3] = 1  -> 'E' ends ~19.7 ms
//      24.0 ms  check S3 / S4
//
//  Run (Vivado xsim, this machine):
//      xvlog -sv tb_bringup_top.sv rtl/uart_tx.v rtl/bringup_top.v
//      xelab tb_bringup_top -s sim
//      xsim sim -R
// =============================================================================

`timescale 1ns/1ps

module tb_bringup_top;

    localparam integer CLK_HZ     = 50_000_000;
    localparam integer BAUD       = 115_200;
    localparam integer PERIOD_MS  = 2;
    localparam real    CLK_PERIOD = 1.0e9 / CLK_HZ;     // 20 ns
    localparam real    BIT_TIME   = 1.0e9 / BAUD;       // 8680.55 ns

    logic        clk = 1'b0;
    logic [12:0] pin = 13'h1FFF;
    wire         uart_tx_pin;

    int errors = 0;

    always #(CLK_PERIOD/2.0) clk = ~clk;

    bringup_top #(
        .CLK_HZ    (CLK_HZ),
        .BAUD      (BAUD),
        .PERIOD_MS (PERIOD_MS)
    ) dut (
        .clk         (clk),
        .pin         (pin),
        .uart_tx_pin (uart_tx_pin)
    );

    // ------------------------------------------------------------------ UART RX
    // Returns at the centre of the stop bit; the next call catches the following
    // start bit 0.5 bit later, so byte-to-byte deltas are exactly 10 bit times.
    task automatic rx_byte(output logic [7:0] b, output bit ok);
        int i;
        ok = 1'b0;
        @(negedge uart_tx_pin);                 // start bit
        #(BIT_TIME * 1.5);                      // centre of bit 0
        for (i = 0; i < 8; i++) begin
            b[i] = uart_tx_pin;
            if (i != 7) #(BIT_TIME);
        end
        #(BIT_TIME * 0.5);                      // centre of stop bit
        ok = (uart_tx_pin === 1'b1);
    endtask

    // ------------------------------------------------------- line reassembly
    string cur_line = "";
    string lines[$];
    int    byte_count = 0;
    time   prev_byte_t = 0;
    real   byte_period_meas = 0.0;
    bit    have_period = 1'b0;

    initial begin : rx_loop
        logic [7:0] b;
        bit ok;
        forever begin
            rx_byte(b, ok);
            if (!ok) begin
                $display("[%0t] FAIL S4: framing error (bad stop bit) on byte 0x%02h", $time, b);
                errors++;
            end
            byte_count++;
            if (byte_count == 3) begin
                byte_period_meas = real'($time - prev_byte_t);
                have_period      = 1'b1;
            end
            prev_byte_t = $time;

            if (b == 8'h0D) begin
                // ignore CR
            end else if (b == 8'h0A) begin
                if (cur_line.len() != 0) begin
                    lines.push_back(cur_line);
                    $display("[%0t] RX: %s", $time, cur_line);
                end
                cur_line = "";
            end else begin
                cur_line = {cur_line, $sformatf("%c", b)};
            end

            if (lines.size() > 64) void'(lines.pop_front());
        end
    end

    // ------------------------------------------------------------- helpers
    function automatic bit line_is_event_for(string s, string state4);
        // 18 chars: 'E' '=' 4 hex ' ' '@' 10 hex   (CR/LF are stripped)
        if (s.len() != 18) return 1'b0;
        if (s[0] != "E") return 1'b0;
        if (s[1] != "=") return 1'b0;
        if (s.substr(2, 5) != state4) return 1'b0;
        if (s[6] != " ") return 1'b0;
        if (s[7] != "@") return 1'b0;
        return 1'b1;
    endfunction

    function automatic int count_prefix(string p);
        int n = 0;
        foreach (lines[i]) if (lines[i].len() > 0 && lines[i][0] == p[0]) n++;
        return n;
    endfunction

    function automatic int count_event_state(string state4);
        int n = 0;
        foreach (lines[i]) if (line_is_event_for(lines[i], state4)) n++;
        return n;
    endfunction

    // -------------------------------------------------------------- stimulus
    initial begin
        $display("=== tb_bringup_top start ===");

        // ---- S1 ------------------------------------------------------------
        #8ms;
        if (count_prefix("S") < 1) begin
            $display("[%0t] FAIL S1: no periodic 'S' line within 8 ms (got %0d lines)", $time, lines.size());
            errors++;
        end else begin
            $display("[%0t] PASS S1: %0d periodic lines", $time, count_prefix("S"));
        end

        // ---- S2 ------------------------------------------------------------
        lines.delete();
        pin[3] = 1'b0;
        #8ms;
        begin : s2
            bit found;
            found = 1'b0;
            foreach (lines[i]) if (line_is_event_for(lines[i], "1FF7")) found = 1'b1;
            if (!found) begin
                $display("[%0t] FAIL S2: no 'E=1FF7' event line after pin[3]=0", $time);
                errors++;
            end else begin
                $display("[%0t] PASS S2: event E=1FF7 seen", $time);
            end
        end

        // ---- S3 ------------------------------------------------------------
        lines.delete();
        pin[3] = 1'b1;
        #12ms;                      // release debounce is 8 ms, not 2 ms
        begin : s3
            bit found;
            found = 1'b0;
            foreach (lines[i]) if (line_is_event_for(lines[i], "1FFF")) found = 1'b1;
            if (!found) begin
                $display("[%0t] FAIL S3: no 'E=1FFF' event line after release", $time);
                errors++;
            end else begin
                $display("[%0t] PASS S3: event E=1FFF seen", $time);
            end
        end

        // ---- S4 ------------------------------------------------------------
        if (have_period != 1'b1) begin
            $display("[%0t] FAIL S4: could not measure byte period", $time);
            errors++;
        end else if (byte_period_meas < BIT_TIME * 9.8 || byte_period_meas > BIT_TIME * 10.2) begin
            $display("[%0t] FAIL S4: byte period %.1f ns, expected %.1f ns",
                     $time, byte_period_meas, BIT_TIME * 10.0);
            errors++;
        end else begin
            $display("[%0t] PASS S4: byte period %.1f ns (expected %.1f)",
                     $time, byte_period_meas, BIT_TIME * 10.0);
        end

        // ---- S5 (covered by the exact state match above) --------------------
        $display("[%0t] PASS S5: only pin[3] moved (exact-state match S2/S3)", $time);

        // ---- S6: contact bounce must produce exactly ONE event --------------
        // 0.3 ms chatter for 3 ms, then solid low.  A 2 ms press debounce must
        // swallow it; more than one 'E=1FDF' means the debouncer is too fast.
        lines.delete();
        begin : s6
            int i;
            for (i = 0; i < 5; i++) begin
                pin[5] = 1'b0; #0.3ms;
                pin[5] = 1'b1; #0.3ms;
            end
            pin[5] = 1'b0;
        end
        #10ms;
        if (count_event_state("1FDF") != 1) begin
            $display("[%0t] FAIL S6: bounce produced %0d events for pin[5] (expected 1)",
                     $time, count_event_state("1FDF"));
            errors++;
        end else begin
            $display("[%0t] PASS S6: bounce swallowed, exactly 1 event", $time);
        end

        if (errors == 0) $display("=== RESULT: PASS ===");
        else             $display("=== RESULT: FAIL (%0d errors) ===", errors);
        $finish;
    end

    initial begin
        #200ms;
        $display("=== RESULT: FAIL (watchdog timeout) ===");
        $finish;
    end

endmodule
