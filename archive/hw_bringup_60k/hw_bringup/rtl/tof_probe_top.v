// =============================================================================
//  tof_probe_top.v -- I2C probe for the VB22B DTOF modules
//
//  Hypothesis under test: the modules are factory-default in I2C mode
//  (7-bit address 0x52) and therefore never emit UART.  This bitstream reads
//  register 0x03, which the datasheet says must return 0x4A.
//
//  Wiring (SCL/SDA are open drain, external 4.7k pull-ups to 3V3 required):
//      SCL -> AB22  (J8 pin 10)      module pin 1 (yellow)
//      SDA -> Y21   (J8 pin 11)      module pin 2 (green)
//      GND -> J8 pin 3/4             module pin 4 (black)
//      3V3 -> J8 pin 1/2             module pin 3 (red)
//      telemetry TX -> P19 (J9-11)   to USB-TTL RX
//  Put 330 R in series with SCL and SDA: the module idles those lines at ~3.7 V.
//
//  Telemetry, 26 bytes, 115200 8N1:
//      T=<8 hex word> @<10 hex ms> CR LF
//      word[15]   = 1 when every I2C byte was ACKed (probe success)
//      word[7:0]  = register 0x03 contents (expect 0x4A)
//      word[31:16]= 0
// =============================================================================
`default_nettype none

module tof_probe_top #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BAUD      = 115_200,
    parameter integer SCL_HZ    = 10_000,
    parameter integer PERIOD_MS = 200
)(
    input  wire clk,
    inout  wire sda_pin,        // open drain; also read back for ACK/data
    output wire scl_pin,
    output wire uart_tx_pin
);

    // SDA is a real bidirectional pad.  Reading a separate input port would put
    // that input on an unconstrained ball and every ACK would read as 1.
    wire sda_in = sda_pin;

    // ---------------------------------------------------------- power-on reset
    reg [15:0] por = 16'd0;
    wire       rst_n = &por;
    always @(posedge clk) if (!rst_n) por <= por + 16'd1;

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
        .clk     (clk),
        .rst_n   (rst_n),
        .go      (m_go),
        .cmd     (m_cmd),
        .wdata   (m_wdata),
        .ack_bit (m_ack_bit),
        .sda_in  (sda_in),
        .busy    (m_busy),
        .done    (m_done),
        .ack_err (m_ack_err),
        .rdata   (m_rdata),
        .scl_oe  (scl_oe),
        .sda_oe  (sda_oe)
    );

    assign scl_pin = scl_oe ? 1'b0 : 1'bz;
    assign sda_pin = sda_oe ? 1'b0 : 1'bz;

    localparam [1:0] C_START = 2'd0, C_WRITE = 2'd1, C_READ = 2'd2, C_STOP = 2'd3;

    // ------------------------------------------------------------ sequencer
    localparam [3:0] P_WAIT = 4'd0, P_START = 4'd1, P_ADDR = 4'd2, P_REG = 4'd3,
                     P_RST  = 4'd4, P_RADR  = 4'd5, P_READ = 4'd6, P_STOP = 4'd7,
                     P_REP  = 4'd8, P_HOLD  = 4'd9;

    reg [3:0]  pstep;
    reg [39:0] last_ms;
    reg        nack_seen;
    reg [7:0]  id_cap;
    localparam [39:0] PERIOD40 = PERIOD_MS;

    always @(posedge clk) begin
        if (!rst_n) begin
            pstep     <= P_WAIT;
            m_go      <= 1'b0;
            m_cmd     <= C_START;
            m_wdata   <= 8'h00;
            m_ack_bit <= 1'b0;
            nack_seen <= 1'b0;
            id_cap    <= 8'h00;
            last_ms   <= 40'd0;
        end else begin
            m_go <= 1'b0;
            case (pstep)
                P_WAIT: if (ms_cnt >= 40'd100) begin
                    nack_seen <= 1'b0;
                    pstep     <= P_START;
                end

                P_START: if (!m_busy) begin
                    m_cmd <= C_START; m_go <= 1'b1; pstep <= P_ADDR;
                end

                P_ADDR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA4;   // 0x52 << 1 | W
                    m_go  <= 1'b1;    pstep   <= P_REG;
                end

                P_REG: if (m_done) begin
                    if (m_ack_err) begin
                        nack_seen <= 1'b1; pstep <= P_STOP;
                    end else begin
                        m_cmd <= C_WRITE; m_wdata <= 8'h03;  // register 0x03 = ID
                        m_go  <= 1'b1;    pstep   <= P_RST;
                    end
                end

                P_RST: if (m_done) begin
                    if (m_ack_err) begin
                        nack_seen <= 1'b1; pstep <= P_STOP;
                    end else begin
                        m_cmd <= C_START; m_go <= 1'b1; pstep <= P_RADR;
                    end
                end

                P_RADR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA5;   // 0x52 << 1 | R
                    m_go  <= 1'b1;    pstep   <= P_READ;
                end

                P_READ: if (m_done) begin
                    if (m_ack_err) begin
                        nack_seen <= 1'b1;
                    end else begin
                        id_cap <= m_rdata;
                    end
                    m_cmd <= C_READ; m_ack_bit <= 1'b0;   // NACK the last byte
                    m_go  <= 1'b1;   pstep     <= P_STOP;
                end

                P_STOP: if (!m_busy) begin
                    m_cmd <= C_STOP; m_go <= 1'b1; pstep <= P_REP;
                end

                P_REP: if (!m_busy) begin
                    last_ms <= ms_cnt;
                    pstep   <= P_HOLD;
                end

                P_HOLD: if ((ms_cnt - last_ms) >= PERIOD40) pstep <= P_START;

                default: pstep <= P_WAIT;
            endcase
        end
    end

    // --------------------------------------------------------------- report
    reg        send;
    reg [31:0] word;
    reg [39:0] ts_cap;

    always @(posedge clk) begin
        if (!rst_n) begin
            send   <= 1'b0;
            word   <= 32'd0;
            ts_cap <= 40'd0;
        end else begin
            send <= 1'b0;
            if (pstep == P_REP && !m_busy) begin
                word   <= {16'h0000, ~nack_seen, 7'b0, id_cap};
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
            sending  <= 1'b0;
            idx      <= 5'd0;
            tx_data  <= 8'h00;
            tx_start <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            if (!sending) begin
                if (send) begin
                    sending <= 1'b1;
                    idx     <= 5'd0;
                end
            end else if (!uart_busy && !tx_start) begin
                tx_data  <= ch;
                tx_start <= 1'b1;
                if (idx == 5'd23) sending <= 1'b0;
                else              idx     <= idx + 5'd1;
            end
        end
    end

    function [7:0] hexc;
        input [3:0] n;
        begin
            hexc = (n < 4'd10) ? (8'h30 + {4'd0, n})
                               : (8'h37 + {4'd0, n});
        end
    endfunction

    // idx 0..23: 'T' '=' 8 hex ' ' '@' 10 hex CR LF
    wire [4:0] wsel  = 5'd9  - idx;          // idx 2..9  -> nibble 7..0
    wire [5:0] wbase = {wsel, 2'b00};
    wire [4:0] tsel  = 5'd21 - idx;          // idx 12..21 -> nibble 9..0
    wire [5:0] tbase = {tsel, 2'b00};

    reg [7:0] ch;
    always @(*) begin
        ch = 8'h20;
        case (idx)
            5'd0 : ch = 8'h54;                       // 'T'
            5'd1 : ch = 8'h3D;                       // '='
            5'd2, 5'd3, 5'd4, 5'd5,
            5'd6, 5'd7, 5'd8, 5'd9 :
                   ch = hexc(word[wbase +: 4]);
            5'd10: ch = 8'h20;
            5'd11: ch = 8'h40;                       // '@'
            5'd12, 5'd13, 5'd14, 5'd15, 5'd16,
            5'd17, 5'd18, 5'd19, 5'd20, 5'd21 :
                   ch = hexc(ts_cap[tbase +: 4]);
            5'd22: ch = 8'h0D;
            5'd23: ch = 8'h0A;
            default: ch = 8'h20;
        endcase
    end

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk   (clk),
        .rst_n (rst_n),
        .data  (tx_data),
        .start (tx_start),
        .busy  (uart_busy),
        .tx    (uart_tx_pin)
    );

endmodule

`default_nettype wire
