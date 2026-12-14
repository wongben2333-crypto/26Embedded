// =============================================================================
//  tof_read_top.v -- read the VB22B distance over I2C and report it
//
//  Confirmed on hardware 2026-10-21:
//      address 0x52 ACKs, register 0x03 reads 0x4A  (datasheet device ID)
//  So the module is factory-default in I2C mode; the UART path is unused.
//
//  One sensor, one bus:
//      SCL -> AB22 (J8-10)   module pin 1 (yellow)   + 4.7k to 3V3, 330R series
//      SDA -> Y21  (J8-11)   module pin 2 (green)    + 4.7k to 3V3, 330R series
//      3V3 -> J8-1/2         module pin 3 (red)
//      GND -> J8-3/4         module pin 4 (black)
//      TX  -> P19  (J9-11)   to USB-TTL RX, 115200 8N1
//
//  Telemetry (20 bytes per sample):
//      D=<4 hex mm> @<10 hex ms> CR LF
//      0xFFFF means the transaction was NACKed (sensor missing / wiring).
// =============================================================================
`default_nettype none

module tof_read_top #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BAUD      = 115_200,
    parameter integer SCL_HZ    = 10_000,
    parameter integer PERIOD_MS = 10
)(
    input  wire clk,
    inout  wire scl_pin,
    inout  wire sda_pin,
    output wire uart_tx_pin
);

    wire sda_in = sda_pin;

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
    reg        m_ack_bit;
    wire       m_busy, m_done, m_ack_err;
    wire [7:0] m_rdata;
    wire       scl_oe, sda_oe;

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_i2c (
        .clk(clk), .rst_n(rst_n), .go(m_go), .cmd(m_cmd), .wdata(m_wdata),
        .ack_bit(m_ack_bit), .sda_in(sda_in),
        .busy(m_busy), .done(m_done), .ack_err(m_ack_err), .rdata(m_rdata),
        .scl_oe(scl_oe), .sda_oe(sda_oe)
    );

    assign scl_pin = scl_oe ? 1'b0 : 1'bz;
    assign sda_pin = sda_oe ? 1'b0 : 1'bz;

    localparam [1:0] C_START = 2'd0, C_WRITE = 2'd1, C_READ = 2'd2, C_STOP = 2'd3;

    // ------------------------------------------------------------ sequencer
    localparam [3:0] P_WAIT = 4'd0, P_START = 4'd1, P_ADDR = 4'd2, P_REG = 4'd3,
                     P_RST  = 4'd4, P_RADR = 4'd5, P_RD0  = 4'd6, P_RD1 = 4'd7,
                     P_STOP = 4'd8, P_REP  = 4'd9, P_WAIT2 = 4'd10;

    reg [3:0]  ps;
    reg [39:0] last_ms;
    reg        nack_seen;
    reg [7:0]  d_hi, d_lo;
    localparam [39:0] PERIOD40 = PERIOD_MS;

    always @(posedge clk) begin
        if (!rst_n) begin
            ps        <= P_WAIT;
            m_go      <= 1'b0;
            m_cmd     <= C_START;
            m_wdata   <= 8'h00;
            m_ack_bit <= 1'b0;
            nack_seen <= 1'b0;
            d_hi      <= 8'hFF;
            d_lo      <= 8'hFF;
            last_ms   <= 40'd0;
        end else begin
            m_go <= 1'b0;
            case (ps)
                P_WAIT: if (ms_cnt >= 40'd100) begin
                    nack_seen <= 1'b0;
                    ps        <= P_START;
                end

                P_START: if (!m_busy) begin
                    m_cmd <= C_START; m_go <= 1'b1; ps <= P_ADDR;
                end

                P_ADDR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA4;   // 0x52 << 1 | W
                    m_go  <= 1'b1;    ps      <= P_REG;
                end

                P_REG: if (m_done) begin
                    if (m_ack_err) begin nack_seen <= 1'b1; ps <= P_STOP; end
                    else begin
                        m_cmd <= C_WRITE; m_wdata <= 8'h00;   // distance high
                        m_go  <= 1'b1;    ps      <= P_RST;
                    end
                end

                P_RST: if (m_done) begin
                    if (m_ack_err) begin nack_seen <= 1'b1; ps <= P_STOP; end
                    else begin m_cmd <= C_START; m_go <= 1'b1; ps <= P_RADR; end
                end

                P_RADR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA5;   // 0x52 << 1 | R
                    m_go  <= 1'b1;    ps      <= P_RD0;
                end

                P_RD0: if (m_done) begin
                    if (m_ack_err) begin nack_seen <= 1'b1; ps <= P_STOP; end
                    else begin
                        d_hi      <= m_rdata;
                        m_cmd     <= C_READ;
                        m_ack_bit <= 1'b1;                // ACK: another byte follows
                        m_go      <= 1'b1;
                        ps        <= P_RD1;
                    end
                end

                P_RD1: if (m_done) begin
                    d_lo      <= m_rdata;
                    m_cmd     <= C_READ;
                    m_ack_bit <= 1'b0;                    // NACK: last byte
                    m_go      <= 1'b1;
                    ps        <= P_STOP;
                end

                P_STOP: if (!m_busy) begin
                    m_cmd <= C_STOP; m_go <= 1'b1; ps <= P_REP;
                end

                P_REP: if (!m_busy) begin
                    last_ms <= ms_cnt;
                    ps      <= P_WAIT2;
                end

                P_WAIT2: if ((ms_cnt - last_ms) >= PERIOD40) begin
                    nack_seen <= 1'b0;
                    ps        <= P_START;
                end

                default: ps <= P_WAIT;
            endcase
        end
    end


    // --------------------------------------------------------------- report
    reg        send;
    reg [15:0] dist_mm;
    reg [39:0] ts_cap;

    always @(posedge clk) begin
        if (!rst_n) begin
            send <= 1'b0; dist_mm <= 16'hFFFF; ts_cap <= 40'd0;
        end else begin
            send <= 1'b0;
            if (ps == P_REP && !m_busy) begin
                dist_mm   <= nack_seen ? 16'hFFFF : {d_lo, d_hi};   // device is little-endian
                ts_cap <= ms_cnt;
                send   <= 1'b1;
            end
        end
    end

    // ------------------------------------------------------- message sender
    reg        sending;
    reg [4:0]  idx;
    reg [7:0]  tx_data;
    reg        tx_start;
    wire       uart_busy;

    always @(posedge clk) begin
        if (!rst_n) begin
            sending <= 1'b0; idx <= 5'd0; tx_data <= 8'h00; tx_start <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            if (!sending) begin
                if (send) begin sending <= 1'b1; idx <= 5'd0; end
            end else if (!uart_busy && !tx_start) begin
                tx_data  <= ch;
                tx_start <= 1'b1;
                if (idx == 5'd19) sending <= 1'b0;
                else              idx     <= idx + 5'd1;
            end
        end
    end

    function [7:0] hexc;
        input [3:0] n;
        begin
            hexc = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h37 + {4'd0, n});
        end
    endfunction

    wire [4:0] dsel  = 5'd5 - idx;           // idx 2..5 -> nibble 3..0
    wire [5:0] dbase = {dsel, 2'b00};
    wire [4:0] tsel  = 5'd17 - idx;          // idx 8..17 -> nibble 9..0
    wire [5:0] tbase = {tsel, 2'b00};

    reg [7:0] ch;
    always @(*) begin
        ch = 8'h20;
        case (idx)
            5'd0: ch = 8'h44;                                  // 'D'
            5'd1: ch = 8'h3D;                                  // '='
            5'd2, 5'd3, 5'd4, 5'd5: ch = hexc(dist_mm[dbase +: 4]);
            5'd6: ch = 8'h20;
            5'd7: ch = 8'h40;                                  // '@'
            5'd8, 5'd9, 5'd10, 5'd11, 5'd12,
            5'd13, 5'd14, 5'd15, 5'd16, 5'd17:
                  ch = hexc(ts_cap[tbase +: 4]);
            5'd18: ch = 8'h0D;
            5'd19: ch = 8'h0A;
            default: ch = 8'h20;
        endcase
    end

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk(clk), .rst_n(rst_n), .data(tx_data), .start(tx_start),
        .busy(uart_busy), .tx(uart_tx_pin)
    );

endmodule

`default_nettype wire
