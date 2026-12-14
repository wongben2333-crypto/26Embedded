// =============================================================================
//  tof_scan_top.v -- I2C bus scanner for the VB22B investigation
//
//  Step 1: report the idle levels of SCL/SDA (open drain released).
//  Step 2: probe every 7-bit address 0x08..0x77 with START + WRITE + STOP and
//          report which ones ACKed as a 112-bit bitmap.
//
//  Telemetry, 115200 8N1 on P19:
//      L=<1 hex> @<10 hex ms> CR LF            levels: bit1 = SCL, bit0 = SDA
//      S=<28 hex> @<10 hex ms> CR LF           bitmap: bit i -> address 0x08+i
//
//  Interpretation:
//      L=3          both lines idle high        -> bus looks healthy
//      L=0 or L=1   SCL or SDA held low         -> wiring / module problem
//      S=all zero   nobody ACKs                 -> right bus, wrong address, or
//                                                  the module is not in I2C mode
//      S=all ones   SDA stuck low               -> every address "ACKs"
//
//  Single-driver discipline: msg_set is written only by the scanner FSM and
//  only read by the byte engine, so no net has two always-block drivers.
// =============================================================================
`default_nettype none

module tof_scan_top #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BAUD      = 115_200,
    parameter integer SCL_HZ    = 10_000,
    parameter integer PERIOD_MS = 1000
)(
    input  wire clk,
    // Single bidirectional pads: the same ball must both drive and sense.
    inout  wire scl_pin,
    inout  wire sda_pin,
    output wire uart_tx_pin
);

    wire scl_in = scl_pin;
    wire sda_in = sda_pin;

    // ---------------------------------------------------------- reset / time
    reg [15:0] por = 16'd0;
    wire       rst_n = &por;
    always @(posedge clk) if (!rst_n) por <= por + 16'd1;

    localparam integer MS_DIV = CLK_HZ / 1000;
    reg [15:0] ms_div;
    reg        tick1ms;
    always @(posedge clk) begin
        if (!rst_n) begin
            ms_div <= 16'd0; tick1ms <= 1'b0;
        end else if (ms_div == MS_DIV - 1) begin
            ms_div <= 16'd0; tick1ms <= 1'b1;
        end else begin
            ms_div <= ms_div + 16'd1; tick1ms <= 1'b0;
        end
    end

    reg [39:0] ms_cnt;
    always @(posedge clk)
        if (!rst_n)       ms_cnt <= 40'd0;
        else if (tick1ms) ms_cnt <= ms_cnt + 40'd1;

    // ----------------------------------------------------------- I2C master
    reg        m_go;
    reg  [1:0] m_cmd;
    reg  [7:0] m_wdata;
    wire       m_busy, m_done, m_ack_err;
    wire [7:0] m_rdata;
    wire       scl_oe, sda_oe;

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_i2c (
        .clk(clk), .rst_n(rst_n), .go(m_go), .cmd(m_cmd), .wdata(m_wdata),
        .ack_bit(1'b0), .sda_in(sda_in),
        .busy(m_busy), .done(m_done), .ack_err(m_ack_err), .rdata(m_rdata),
        .scl_oe(scl_oe), .sda_oe(sda_oe)
    );

    assign scl_pin = scl_oe ? 1'b0 : 1'bz;
    assign sda_pin = sda_oe ? 1'b0 : 1'bz;

    localparam [1:0] C_START = 2'd0, C_WRITE = 2'd1, C_STOP = 2'd3;

    // --------------------------------------------------------- message engine
    reg          msg_set;        // pulse from the scanner FSM (single driver)
    reg          msg_kind;
    reg  [1:0]   msg_lv;
    reg  [111:0] msg_bmp;
    reg  [39:0]  msg_ts;

    reg          sending;
    reg          kind;
    reg  [1:0]   lv_cap;
    reg  [111:0] bmp_cap;
    reg  [39:0]  ts_cap;
    reg  [5:0]   idx;
    reg  [7:0]   tx_data;
    reg          tx_start;
    wire         uart_busy;

    function [7:0] hexc;
        input [3:0] n;
        begin
            hexc = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h37 + {4'd0, n});
        end
    endfunction

    wire [5:0] len_now = (kind == 1'b0) ? 6'd17 : 6'd44;
    wire [6:0] bsel    = 7'd29 - {1'b0, idx};
    wire [8:0] bbase   = {bsel, 2'b00};
    wire [6:0] tsel    = (kind == 1'b0) ? (7'd14 - {1'b0, idx})
                                        : (7'd41 - {1'b0, idx});
    wire [8:0] tbase   = {tsel, 2'b00};

    reg [7:0] ch;
    always @(*) begin
        ch = 8'h20;
        if (kind == 1'b0) begin
            case (idx)
                6'd0: ch = 8'h4C;                                  // 'L'
                6'd1: ch = 8'h3D;                                  // '='
                6'd2: ch = hexc({2'b00, lv_cap});
                6'd3: ch = 8'h20;
                6'd4: ch = 8'h40;                                  // '@'
                6'd5, 6'd6, 6'd7, 6'd8, 6'd9,
                6'd10, 6'd11, 6'd12, 6'd13, 6'd14:
                     ch = hexc(ts_cap[tbase +: 4]);
                6'd15: ch = 8'h0D;
                6'd16: ch = 8'h0A;
                default: ch = 8'h20;
            endcase
        end else begin
            if (idx == 6'd0)      ch = 8'h53;                      // 'S'
            else if (idx == 6'd1) ch = 8'h3D;                      // '='
            else if (idx >= 6'd2 && idx <= 6'd29)
                                  ch = hexc(bmp_cap[bbase +: 4]);
            else if (idx == 6'd30) ch = 8'h20;
            else if (idx == 6'd31) ch = 8'h40;
            else if (idx >= 6'd32 && idx <= 6'd41)
                                  ch = hexc(ts_cap[tbase +: 4]);
            else if (idx == 6'd42) ch = 8'h0D;
            else if (idx == 6'd43) ch = 8'h0A;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            sending  <= 1'b0;
            idx      <= 6'd0;
            tx_data  <= 8'h00;
            tx_start <= 1'b0;
            kind     <= 1'b0;
            lv_cap   <= 2'd0;
            bmp_cap  <= 112'd0;
            ts_cap   <= 40'd0;
        end else begin
            tx_start <= 1'b0;
            if (!sending) begin
                if (msg_set) begin
                    sending <= 1'b1;
                    idx     <= 6'd0;
                    kind    <= msg_kind;
                    lv_cap  <= msg_lv;
                    bmp_cap <= msg_bmp;
                    ts_cap  <= msg_ts;
                end
            end else if (!uart_busy && !tx_start) begin
                tx_data  <= ch;
                tx_start <= 1'b1;
                if (idx == len_now - 6'd1) sending <= 1'b0;
                else                       idx     <= idx + 6'd1;
            end
        end
    end

    // -------------------------------------------------------------- scanner
    localparam [3:0] Q_INIT = 4'd0, Q_LWAIT = 4'd1, Q_START = 4'd2, Q_WR = 4'd3,
                     Q_ACK = 4'd8, Q_STOP = 4'd4, Q_NEXT = 4'd5, Q_SWAIT = 4'd6,
                     Q_HOLD = 4'd7;

    reg [3:0]   q;
    reg [6:0]   ai;
    reg [111:0] bmp;
    reg [39:0]  last_ms;
    reg [1:0]   levels;
    reg         seen;

    // 7-bit address 0x08+ai shifted left; bit0 = 0 (write)
    wire [7:0] addr8 = 8'h08 + {1'b0, ai};
    wire [7:0] waddr = {addr8[6:0], 1'b0};

    always @(posedge clk) begin
        if (!rst_n) begin
            q        <= Q_INIT;
            ai       <= 7'd0;
            bmp      <= 112'd0;
            m_go     <= 1'b0;
            m_cmd    <= C_START;
            m_wdata  <= 8'h00;
            last_ms  <= 40'd0;
            levels   <= 2'b00;
            seen     <= 1'b0;
            msg_set  <= 1'b0;
            msg_kind <= 1'b0;
            msg_lv   <= 2'd0;
            msg_bmp  <= 112'd0;
            msg_ts   <= 40'd0;
        end else begin
            m_go    <= 1'b0;
            msg_set <= 1'b0;

            case (q)
                Q_INIT: if (ms_cnt >= 40'd100 && !sending) begin
                    levels   <= {scl_in, sda_in};
                    msg_kind <= 1'b0;
                    msg_lv   <= {scl_in, sda_in};
                    msg_ts   <= ms_cnt;
                    msg_set  <= 1'b1;
                    seen     <= 1'b0;
                    q        <= Q_LWAIT;
                end

                Q_LWAIT: begin
                    if (sending)      seen <= 1'b1;
                    else if (seen) begin
                        ai  <= 7'd0;
                        bmp <= 112'd0;
                        q   <= Q_START;
                    end
                end

                Q_START: if (!m_busy) begin
                    m_cmd <= C_START; m_go <= 1'b1; q <= Q_WR;
                end

                // START finished -> now actually send the address byte
                Q_WR: if (m_done) begin
                    m_cmd   <= C_WRITE;
                    m_wdata <= waddr;
                    m_go    <= 1'b1;
                    q       <= Q_ACK;
                end

                // address byte finished -> the ACK sample is now valid
                Q_ACK: if (m_done) begin
                    if (!m_ack_err) bmp[ai] <= 1'b1;
                    m_cmd <= C_STOP; m_go <= 1'b1; q <= Q_STOP;
                end

                Q_STOP: if (m_done) q <= Q_NEXT;

                Q_NEXT: if (ai == 7'd111) begin
                    msg_kind <= 1'b1;
                    msg_bmp  <= bmp;
                    msg_ts   <= ms_cnt;
                    msg_set  <= 1'b1;
                    last_ms  <= ms_cnt;
                    seen     <= 1'b0;
                    q        <= Q_SWAIT;
                end else begin
                    ai <= ai + 7'd1;
                    q  <= Q_START;
                end

                Q_SWAIT: begin
                    if (sending)      seen <= 1'b1;
                    else if (seen)    q    <= Q_HOLD;
                end

                Q_HOLD: if ((ms_cnt - last_ms) >= PERIOD_MS) begin
                    ai  <= 7'd0;
                    bmp <= 112'd0;
                    q   <= Q_START;
                end

                default: q <= Q_INIT;
            endcase
        end
    end

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk(clk), .rst_n(rst_n), .data(tx_data), .start(tx_start),
        .busy(uart_busy), .tx(uart_tx_pin)
    );

endmodule

`default_nettype wire
