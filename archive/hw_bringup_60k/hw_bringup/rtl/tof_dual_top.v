// =============================================================================
//  tof_dual_top.v -- two VB22B sensors, one private I2C bus each
//
//  Both modules ship at address 0x52, so instead of re-addressing them we give
//  each its own bus.  Four FPGA pins total, no address games, no power
//  sequencing.
//
//      bus A : SCL AB22 (J8-10) / SDA Y21  (J8-11)
//      bus B : SCL AA21 (J8-8)  / SDA AB21 (J8-9)
//      TX    : P19 (J9-11) -> USB-TTL RX, 115200 8N1
//
//  Each module also needs 4.7k pull-ups to 3V3 and 330R series resistors.
//
//  Telemetry (27 bytes):
//      A=<4 hex mm> B=<4 hex mm> @<10 hex ms> CR LF
//      0xFFFF = that bus was NACKed (sensor missing)
//
//  Register map (measured, NOT the datasheet order):
//      0x00 = distance LOW byte, 0x01 = distance HIGH byte, unit mm
// =============================================================================
`default_nettype none

module tof_dual_top #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BAUD      = 115_200,
    parameter integer SCL_HZ    = 10_000,
    parameter integer PERIOD_MS = 20
)(
    input  wire clk,
    inout  wire scl_a, sda_a,
    inout  wire scl_b, sda_b,
    output wire uart_tx_pin
);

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

    // -------------------------------------------------------------- two buses
    reg        m_go;
    reg  [1:0] m_cmd;
    reg  [7:0] m_wdata;
    reg        m_ack_bit;
    reg        sel;                 // 0 = bus A, 1 = bus B

    wire a_busy, a_done, a_ack_err, b_busy, b_done, b_ack_err;
    wire [7:0] a_rdata, b_rdata;
    wire a_scl_oe, a_sda_oe, b_scl_oe, b_sda_oe;

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_a (
        .clk(clk), .rst_n(rst_n),
        .go(m_go & ~sel), .cmd(m_cmd), .wdata(m_wdata),
        .ack_bit(m_ack_bit), .sda_in(sda_a),
        .busy(a_busy), .done(a_done), .ack_err(a_ack_err), .rdata(a_rdata),
        .scl_oe(a_scl_oe), .sda_oe(a_sda_oe)
    );

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_b (
        .clk(clk), .rst_n(rst_n),
        .go(m_go &  sel), .cmd(m_cmd), .wdata(m_wdata),
        .ack_bit(m_ack_bit), .sda_in(sda_b),
        .busy(b_busy), .done(b_done), .ack_err(b_ack_err), .rdata(b_rdata),
        .scl_oe(b_scl_oe), .sda_oe(b_sda_oe)
    );

    assign scl_a = a_scl_oe ? 1'b0 : 1'bz;
    assign sda_a = a_sda_oe ? 1'b0 : 1'bz;
    assign scl_b = b_scl_oe ? 1'b0 : 1'bz;
    assign sda_b = b_sda_oe ? 1'b0 : 1'bz;

    wire       m_busy    = sel ? b_busy    : a_busy;
    wire       m_done    = sel ? b_done    : a_done;
    wire       m_ack_err = sel ? b_ack_err : a_ack_err;
    wire [7:0] m_rdata   = sel ? b_rdata   : a_rdata;

    localparam [1:0] C_START = 2'd0, C_WRITE = 2'd1, C_READ = 2'd2, C_STOP = 2'd3;

    // ------------------------------------------------------------ sequencer
    localparam [3:0] P_WAIT = 4'd0, P_START = 4'd1, P_ADDR = 4'd2, P_REG = 4'd3,
                     P_RST = 4'd4, P_RADR = 4'd5, P_RD0 = 4'd6, P_RD1 = 4'd7,
                     P_STOP = 4'd8, P_REP = 4'd9, P_HOLD = 4'd10;

    reg [3:0]  ps;
    reg        nack;
    reg [7:0]  d_lo, d_hi;
    reg [15:0] dist_a, dist_b;
    reg [39:0] last_ms;
    localparam [39:0] PERIOD40 = PERIOD_MS;

    always @(posedge clk) begin
        if (!rst_n) begin
            ps       <= P_WAIT;
            m_go     <= 1'b0;
            m_cmd    <= C_START;
            m_wdata  <= 8'h00;
            m_ack_bit<= 1'b0;
            sel      <= 1'b0;
            nack     <= 1'b0;
            d_lo     <= 8'hFF;
            d_hi     <= 8'hFF;
            dist_a   <= 16'hFFFF;
            dist_b   <= 16'hFFFF;
            last_ms  <= 40'd0;
        end else begin
            m_go <= 1'b0;
            case (ps)
                P_WAIT: if (ms_cnt >= 40'd100) begin
                    sel <= 1'b0; nack <= 1'b0; ps <= P_START;
                end

                P_START: if (!m_busy) begin
                    m_cmd <= C_START; m_go <= 1'b1; ps <= P_ADDR;
                end

                P_ADDR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA4;
                    m_go  <= 1'b1;    ps      <= P_REG;
                end

                P_REG: if (m_done) begin
                    if (m_ack_err) begin nack <= 1'b1; ps <= P_STOP; end
                    else begin
                        m_cmd <= C_WRITE; m_wdata <= 8'h00;
                        m_go  <= 1'b1;    ps      <= P_RST;
                    end
                end

                P_RST: if (m_done) begin
                    if (m_ack_err) begin nack <= 1'b1; ps <= P_STOP; end
                    else begin m_cmd <= C_START; m_go <= 1'b1; ps <= P_RADR; end
                end

                P_RADR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA5;
                    m_go  <= 1'b1;    ps      <= P_RD0;
                end

                P_RD0: if (m_done) begin
                    if (m_ack_err) begin nack <= 1'b1; ps <= P_STOP; end
                    else begin
                        d_lo      <= m_rdata;
                        m_cmd     <= C_READ;
                        m_ack_bit <= 1'b1;
                        m_go      <= 1'b1;
                        ps        <= P_RD1;
                    end
                end

                P_RD1: if (m_done) begin
                    d_hi      <= m_rdata;
                    m_cmd     <= C_READ;
                    m_ack_bit <= 1'b0;
                    m_go      <= 1'b1;
                    ps        <= P_STOP;
                end

                P_STOP: if (!m_busy) begin
                    m_cmd <= C_STOP; m_go <= 1'b1; ps <= P_REP;
                end

                P_REP: if (!m_busy) begin
                    if (sel == 1'b0) begin
                        dist_a <= nack ? 16'hFFFF : {d_hi, d_lo};
                        sel    <= 1'b1;
                        nack   <= 1'b0;
                        ps     <= P_START;
                    end else begin
                        dist_b  <= nack ? 16'hFFFF : {d_hi, d_lo};
                        last_ms <= ms_cnt;
                        ps      <= P_HOLD;
                    end
                end

                P_HOLD: if ((ms_cnt - last_ms) >= PERIOD40) begin
                    sel  <= 1'b0;
                    nack <= 1'b0;
                    ps   <= P_START;
                end

                default: ps <= P_WAIT;
            endcase
        end
    end

    // --------------------------------------------------------------- report
    reg        send;
    reg [15:0] ra, rb;
    reg [39:0] ts_cap;

    always @(posedge clk) begin
        if (!rst_n) begin
            send <= 1'b0; ra <= 16'hFFFF; rb <= 16'hFFFF; ts_cap <= 40'd0;
        end else begin
            send <= 1'b0;
            if (ps == P_REP && sel == 1'b1 && !m_busy) begin
                ra     <= dist_a;
                rb     <= nack ? 16'hFFFF : {d_hi, d_lo};
                ts_cap <= ms_cnt;
                send   <= 1'b1;
            end
        end
    end

    // ------------------------------------------------------- message sender
    reg        sending;
    reg [5:0]  idx;
    reg [7:0]  ch;          // declared before the sender uses it
    reg [7:0]  tx_data;
    reg        tx_start;
    wire       uart_busy;

    always @(posedge clk) begin
        if (!rst_n) begin
            sending <= 1'b0; idx <= 6'd0; tx_data <= 8'h00; tx_start <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            if (!sending) begin
                if (send) begin sending <= 1'b1; idx <= 6'd0; end
            end else if (!uart_busy && !tx_start) begin
                tx_data  <= ch;
                tx_start <= 1'b1;
                if (idx == 6'd26) sending <= 1'b0;
                else              idx     <= idx + 6'd1;
            end
        end
    end

    function [7:0] hexc;
        input [3:0] n;
        begin
            hexc = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h37 + {4'd0, n});
        end
    endfunction

    wire [6:0] asel  = 7'd5  - {1'b0, idx};     // idx 2..5  -> nibble 3..0
    wire [8:0] abase = {asel, 2'b00};
    wire [6:0] bsel  = 7'd12 - {1'b0, idx};     // idx 9..12 -> nibble 3..0
    wire [8:0] bbase = {bsel, 2'b00};
    wire [6:0] tsel  = 7'd24 - {1'b0, idx};     // idx 15..24 -> nibble 9..0
    wire [8:0] tbase = {tsel, 2'b00};

    reg [7:0] ch;
    always @(*) begin
        ch = 8'h20;
        case (idx)
            6'd0 : ch = 8'h41;                                  // 'A'
            6'd1 : ch = 8'h3D;
            6'd2, 6'd3, 6'd4, 6'd5: ch = hexc(ra[abase +: 4]);
            6'd6 : ch = 8'h20;
            6'd7 : ch = 8'h42;                                  // 'B'
            6'd8 : ch = 8'h3D;
            6'd9, 6'd10, 6'd11, 6'd12: ch = hexc(rb[bbase +: 4]);
            6'd13: ch = 8'h20;
            6'd14: ch = 8'h40;                                  // '@'
            6'd15, 6'd16, 6'd17, 6'd18, 6'd19,
            6'd20, 6'd21, 6'd22, 6'd23, 6'd24:
                   ch = hexc(ts_cap[tbase +: 4]);
            6'd25: ch = 8'h0D;
            6'd26: ch = 8'h0A;
            default: ch = 8'h20;
        endcase
    end

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk(clk), .rst_n(rst_n), .data(tx_data), .start(tx_start),
        .busy(uart_busy), .tx(uart_tx_pin)
    );

endmodule

`default_nettype wire
