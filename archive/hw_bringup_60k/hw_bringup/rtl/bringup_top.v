// =============================================================================
//  bringup_top.v -- S1 pin-walk / telemetry bitstream
//
//  No hank RTL is used here.  This exists only to prove, on the real board,
//  that every J8/J9 pin reads the physical ball we think it does.
//
//  Telemetry (115200 8N1, TX on P19):
//      <K>=<4 hex state> @<10 hex ms> CR LF          (20 bytes)
//      K = 'S' every PERIOD_MS,  'E' on any debounced change
//      state bit n = level of pin[n]; pin[n] has an internal pull-up, so an
//      untouched pin reads 1.
//
//  Pin index -> ball (see constr/hw_bringup.cst):
//      0 AA19  1 AB20  2 AA20  3 AA21  4 AB21  5 AB22  6 Y21
//      7 R18   8 T18   9 P16  10 R17  11 T21  12 R19
//
//  Debounce: 2 consecutive 1 ms samples (2 ms).  A static walk test does not
//  need the asymmetric press/release debounce used by the key scanner.
// =============================================================================
`default_nettype none

module bringup_top #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BAUD      = 115_200,
    parameter integer PERIOD_MS = 1000,
    // Asymmetric debounce: a piano key must sound fast (2 ms) but must not
    // chatter on release (8 ms).  Both are counted in 1 ms samples.
    parameter integer DB_ON_MS  = 2,
    parameter integer DB_OFF_MS = 8
)(
    input  wire        clk,
    input  wire [12:0] pin,
    output wire        uart_tx_pin
);

    // ---------------------------------------------------------- power-on reset
    reg [15:0] por = 16'd0;
    wire       rst_n = &por;
    always @(posedge clk)
        if (!rst_n) por <= por + 16'd1;

    // ------------------------------------------------------------- 1 ms tick
    localparam integer MS_DIV = CLK_HZ / 1000;

    reg [15:0] ms_div;
    reg        tick1ms;
    always @(posedge clk) begin
        if (!rst_n) begin
            ms_div  <= 16'd0;
            tick1ms <= 1'b0;
        end else if (ms_div == MS_DIV - 1) begin
            ms_div  <= 16'd0;
            tick1ms <= 1'b1;
        end else begin
            ms_div  <= ms_div + 16'd1;
            tick1ms <= 1'b0;
        end
    end

    // ------------------------------------------------------- millisecond counter
    reg [39:0] ms_cnt;
    always @(posedge clk)
        if (!rst_n)       ms_cnt <= 40'd0;
        else if (tick1ms) ms_cnt <= ms_cnt + 40'd1;

    // -------------------------------------------------- per-pin sync + debounce
    wire [12:0] stable;

    genvar gi;
    generate
        for (gi = 0; gi < 13; gi = gi + 1) begin : g_db
            reg        meta, s1, st;
            reg [3:0]  cnt;
            always @(posedge clk) begin
                if (!rst_n) begin
                    meta <= 1'b1;  s1 <= 1'b1;
                    st   <= 1'b1;  cnt <= 4'd0;
                end else begin
                    meta <= pin[gi];
                    s1   <= meta;
                    if (tick1ms) begin
                        if (s1 == st) begin
                            cnt <= 4'd0;
                        end else if (cnt >= ((st == 1'b1) ? DB_ON_MS[3:0] - 4'd1
                                                          : DB_OFF_MS[3:0] - 4'd1)) begin
                            st  <= s1;
                            cnt <= 4'd0;
                        end else begin
                            cnt <= cnt + 4'd1;
                        end
                    end
                end
            end
            assign stable[gi] = st;
        end
    endgenerate

    wire [15:0] state_w = {3'b000, stable};

    // -------------------------------------------------------------- change detect
    reg [15:0] state_d;
    always @(posedge clk)
        if (!rst_n)       state_d <= 16'h1FFF;
        else if (tick1ms) state_d <= state_w;

    // `changed_raw` stays high for the whole 1 ms window until state_d catches
    // up, so it must be edge-detected: otherwise one level change would queue a
    // second, identical 'E' message.
    wire changed_raw = (state_w != state_d);

    reg  changed_d;
    always @(posedge clk)
        if (!rst_n) changed_d <= 1'b0;
        else        changed_d <= changed_raw;

    wire changed = changed_raw & ~changed_d;

    // ------------------------------------------------------------- pending flags
    reg        ev_pend;
    reg [15:0] ev_state;
    reg [39:0] ev_ts;

    reg [15:0] per_cnt;
    reg        per_pend;

    // ------------------------------------------------------------ message sender
    reg        sending;
    reg [4:0]  idx;
    reg        kind;          // 0 = periodic 'S', 1 = event 'E'
    reg [15:0] snap;
    reg [39:0] snap_ts;
    reg [7:0]  tx_data;
    reg        tx_start;
    reg [7:0]  ch;            // declared here: consumed by the sender below

    wire uart_busy;

    wire start_ev  = !sending &&  ev_pend;
    wire start_per = !sending && !ev_pend && per_pend;

    always @(posedge clk) begin
        if (!rst_n) begin
            ev_pend  <= 1'b0;
            ev_state <= 16'h1FFF;
            ev_ts    <= 40'd0;
        end else begin
            if (changed) begin
                ev_state <= state_w;
                ev_ts    <= ms_cnt;
                ev_pend  <= 1'b1;
            end else if (start_ev) begin
                ev_pend  <= 1'b0;       // latest-wins if two changes collide
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            per_cnt  <= 16'd0;
            per_pend <= 1'b0;
        end else if (tick1ms) begin
            if (per_cnt >= PERIOD_MS[15:0] - 16'd1) begin
                per_cnt  <= 16'd0;
                per_pend <= 1'b1;
            end else begin
                per_cnt  <= per_cnt + 16'd1;
            end
        end else if (start_per) begin
            per_pend <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            sending  <= 1'b0;
            idx      <= 5'd0;
            kind     <= 1'b0;
            snap     <= 16'h1FFF;
            snap_ts  <= 40'd0;
            tx_data  <= 8'h00;
            tx_start <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            if (!sending) begin
                if (start_ev) begin
                    sending <= 1'b1;
                    idx     <= 5'd0;
                    kind    <= 1'b1;
                    snap    <= ev_state;
                    snap_ts <= ev_ts;
                end else if (start_per) begin
                    sending <= 1'b1;
                    idx     <= 5'd0;
                    kind    <= 1'b0;
                    snap    <= state_w;
                    snap_ts <= ms_cnt;
                end
            end else if (!uart_busy && !tx_start) begin
                tx_data  <= ch;
                tx_start <= 1'b1;
                if (idx == 5'd19) sending <= 1'b0;
                else              idx     <= idx + 5'd1;
            end
        end
    end

    // ------------------------------------------------------------ byte selector
    function [7:0] hexc;
        input [3:0] n;
        begin
            hexc = (n < 4'd10) ? (8'h30 + {4'd0, n})
                               : (8'h37 + {4'd0, n});
        end
    endfunction

    wire [4:0] nsel  = 5'd17 - idx;        // idx 8..17 -> 9..0
    wire [6:0] nbase = {nsel, 2'b00};      // nibble index * 4

    always @(*) begin
        ch = 8'h20;
        case (idx)
            5'd0 : ch = kind ? 8'h45 : 8'h53;      // 'E' / 'S'
            5'd1 : ch = 8'h3D;                     // '='
            5'd2 : ch = hexc(snap[15:12]);
            5'd3 : ch = hexc(snap[11:8]);
            5'd4 : ch = hexc(snap[7:4]);
            5'd5 : ch = hexc(snap[3:0]);
            5'd6 : ch = 8'h20;                     // ' '
            5'd7 : ch = 8'h40;                     // '@'
            5'd8, 5'd9, 5'd10, 5'd11, 5'd12,
            5'd13, 5'd14, 5'd15, 5'd16, 5'd17:
                   ch = hexc(snap_ts[nbase +: 4]);
            5'd18: ch = 8'h0D;
            5'd19: ch = 8'h0A;
            default: ch = 8'h20;
        endcase
    end

    uart_tx #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (BAUD)
    ) u_tx (
        .clk   (clk),
        .rst_n (rst_n),
        .data  (tx_data),
        .start (tx_start),
        .busy  (uart_busy),
        .tx    (uart_tx_pin)
    );

endmodule

`default_nettype wire

