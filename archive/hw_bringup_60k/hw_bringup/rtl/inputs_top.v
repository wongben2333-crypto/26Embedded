// =============================================================================
//  inputs_top.v -- integrated input bring-up: 13 keys + 6 photo + 2 ToF
//
//  All switch inputs are ACTIVE LOW at the FPGA pin:
//      key[n]   internal pull-up,    pressed = LOW
//      photo[n] S9012 level shifter, beam blocked = LOW
//
//  Wiring
//      key[0..12]  J13 pins 1..10,13,14,15
//                  balls E14 E13 C15 C14 B13 C13 A14 A13 B16 B15 A16 A15 A20
//      photo[0..5] J13 pins 16..21
//                  balls B20 A21 B21 B18 B17 C17
//      ToF A       I2C @0x52   SCL=AB22 (J8-10)  SDA=Y21  (J8-11)
//      ToF B       I2C @0x52   SCL=AA21 (J8-8)   SDA=AB21 (J8-9)
//      telemetry   P19 (J9-11), 115200 8N1
//
//  Telemetry, one line per ToF sample pair (39 bytes incl. CRLF):
//      K=<4 hex> P=<2 hex> A=<4 hex mm> B=<4 hex mm> @<10 hex ms> CR LF
//      K bit n    = debounced level of key[n]   (1 = released)
//      P bit n    = debounced level of photo[n] (1 = beam clear)
//      A/B 0xFFFF = that bus was NACKed (sensor missing)
// =============================================================================
`default_nettype none

module inputs_top #(
    parameter integer CLK_HZ    = 50_000_000,
    parameter integer BAUD      = 115_200,
    parameter integer SCL_HZ    = 10_000,
    parameter integer PERIOD_MS = 20,
    parameter integer DB_ON_MS  = 2,
    parameter integer DB_OFF_MS = 8
)(
    input  wire        clk,
    input  wire [24:0] in_raw,        // [18:0]={photo,key}, [22:19]=enc A/B, [24:23]=enc push
    inout  wire        scl_a, sda_a,
    inout  wire        scl_b, sda_b,
    output wire        uart_tx_pin
);

    wire sda_a_in = sda_a;
    wire sda_b_in = sda_b;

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

    // ------------------------------------------------- 19x sync + debounce
    wire [24:0] stable;

    genvar gi;
    generate
        for (gi = 0; gi < 25; gi = gi + 1) begin : g_db
            reg       meta, s1, st;
            reg [3:0] cnt;
            always @(posedge clk) begin
                if (!rst_n) begin
                    meta <= 1'b1; s1 <= 1'b1; st <= 1'b1; cnt <= 4'd0;
                end else begin
                    meta <= in_raw[gi];
                    s1   <= meta;
                    if (tick1ms) begin
                        if (s1 == st) cnt <= 4'd0;
                        else if (cnt >= ((st == 1'b1) ? DB_ON_MS[3:0] - 4'd1
                                                      : DB_OFF_MS[3:0] - 4'd1)) begin
                            st  <= s1;
                            cnt <= 4'd0;
                        end else cnt <= cnt + 4'd1;
                    end
                end
            end
            assign stable[gi] = st;
        end
    endgenerate

    wire [12:0] key_state   = stable[12:0];
    wire [5:0]  photo_state = stable[18:13];

    // ------------------------------------------------- EC11 quadrature x2
    // A/B are sampled at 1 kHz and decoded by state adjacency only: any jump
    // that is not a single quadrature step is discarded, which is what makes a
    // bouncing mechanical encoder count correctly without an RC filter.
    wire e1a = in_raw[19];
    wire e1b = in_raw[20];
    wire e2a = in_raw[21];
    wire e2b = in_raw[22];

    reg ea1_1, ea1_2, eb1_1, eb1_2;
    reg ea2_1, ea2_2, eb2_1, eb2_2;
    always @(posedge clk) begin
        if (!rst_n) begin
            ea1_1 <= 1'b1; ea1_2 <= 1'b1; eb1_1 <= 1'b1; eb1_2 <= 1'b1;
            ea2_1 <= 1'b1; ea2_2 <= 1'b1; eb2_1 <= 1'b1; eb2_2 <= 1'b1;
        end else begin
            ea1_1 <= e1a; ea1_2 <= ea1_1;
            eb1_1 <= e1b; eb1_2 <= eb1_1;
            ea2_1 <= e2a; ea2_2 <= ea2_1;
            eb2_1 <= e2b; eb2_2 <= eb2_1;
        end
    end

    wire [1:0] q1 = {ea1_2, eb1_2};      // {A,B}
    wire [1:0] q2 = {ea2_2, eb2_2};
    reg  [1:0] q1_d = 2'b11, q2_d = 2'b11;

    reg signed [15:0] enc1 = 16'sd0;
    reg signed [15:0] enc2 = 16'sd0;

    // one quadrature step only; everything else is bounce
    function signed [1:0] qstep;
        input [1:0] prev;
        input [1:0] cur;
        reg [3:0] p;
        begin
            p = {prev, cur};
            case (p)
                4'b00_01, 4'b01_11, 4'b11_10, 4'b10_00: qstep = 2'sd1;
                4'b01_00, 4'b11_01, 4'b10_11, 4'b00_10: qstep = -2'sd1;
                default:                                qstep = 2'sd0;
            endcase
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n) begin
            q1_d <= 2'b11; q2_d <= 2'b11;
            enc1 <= 16'sd0; enc2 <= 16'sd0;
        end else if (tick1ms) begin
            enc1 <= enc1 + qstep(q1_d, q1);
            enc2 <= enc2 + qstep(q2_d, q2);
            q1_d <= q1;
            q2_d <= q2;
        end
    end

    // ----------------------------------------------------------- I2C masters
    reg        m_go;
    reg  [1:0] m_cmd;
    reg  [7:0] m_wdata;
    reg        m_ack_bit;
    reg        sel;                       // 0 = bus A, 1 = bus B

    wire a_busy, a_done, a_ack_err, b_busy, b_done, b_ack_err;
    wire [7:0] a_rdata, b_rdata;
    wire a_scl_oe, a_sda_oe, b_scl_oe, b_sda_oe;

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_a (
        .clk(clk), .rst_n(rst_n),
        .go(m_go & ~sel), .cmd(m_cmd), .wdata(m_wdata),
        .ack_bit(m_ack_bit), .sda_in(sda_a_in),
        .busy(a_busy), .done(a_done), .ack_err(a_ack_err), .rdata(a_rdata),
        .scl_oe(a_scl_oe), .sda_oe(a_sda_oe)
    );

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_b (
        .clk(clk), .rst_n(rst_n),
        .go(m_go &  sel), .cmd(m_cmd), .wdata(m_wdata),
        .ack_bit(m_ack_bit), .sda_in(sda_b_in),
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
            ps <= P_WAIT; m_go <= 1'b0; m_cmd <= C_START; m_wdata <= 8'h00;
            m_ack_bit <= 1'b0; sel <= 1'b0; nack <= 1'b0;
            d_lo <= 8'hFF; d_hi <= 8'hFF;
            dist_a <= 16'hFFFF; dist_b <= 16'hFFFF; last_ms <= 40'd0;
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
                    m_cmd <= C_WRITE; m_wdata <= 8'hA4; m_go <= 1'b1; ps <= P_REG;
                end
                P_REG: if (m_done) begin
                    if (m_ack_err) begin nack <= 1'b1; ps <= P_STOP; end
                    else begin
                        m_cmd <= C_WRITE; m_wdata <= 8'h00; m_go <= 1'b1; ps <= P_RST;
                    end
                end
                P_RST: if (m_done) begin
                    if (m_ack_err) begin nack <= 1'b1; ps <= P_STOP; end
                    else begin m_cmd <= C_START; m_go <= 1'b1; ps <= P_RADR; end
                end
                P_RADR: if (m_done) begin
                    m_cmd <= C_WRITE; m_wdata <= 8'hA5; m_go <= 1'b1; ps <= P_RD0;
                end
                P_RD0: if (m_done) begin
                    if (m_ack_err) begin nack <= 1'b1; ps <= P_STOP; end
                    else begin
                        d_lo <= m_rdata; m_cmd <= C_READ; m_ack_bit <= 1'b1;
                        m_go <= 1'b1; ps <= P_RD1;
                    end
                end
                P_RD1: if (m_done) begin
                    d_hi <= m_rdata; m_cmd <= C_READ; m_ack_bit <= 1'b0;
                    m_go <= 1'b1; ps <= P_STOP;
                end
                P_STOP: if (!m_busy) begin
                    m_cmd <= C_STOP; m_go <= 1'b1; ps <= P_REP;
                end
                P_REP: if (!m_busy) begin
                    if (sel == 1'b0) begin
                        dist_a <= nack ? 16'hFFFF : {d_hi, d_lo};
                        sel <= 1'b1; nack <= 1'b0; ps <= P_START;
                    end else begin
                        dist_b <= nack ? 16'hFFFF : {d_hi, d_lo};
                        last_ms <= ms_cnt; ps <= P_HOLD;
                    end
                end
                P_HOLD: if ((ms_cnt - last_ms) >= PERIOD40) begin
                    sel <= 1'b0; nack <= 1'b0; ps <= P_START;
                end
                default: ps <= P_WAIT;
            endcase
        end
    end

    // --------------------------------------------------------------- report
    reg        send;
    reg [15:0] ra, rb;
    reg [15:0] e1_cap, e2_cap;
    reg [3:0]  sw_cap;
    reg [18:0] st_cap;
    reg [39:0] ts_cap;

    always @(posedge clk) begin
        if (!rst_n) begin
            send <= 1'b0; ra <= 16'hFFFF; rb <= 16'hFFFF;
            e1_cap <= 16'd0; e2_cap <= 16'd0; sw_cap <= 4'hF;
            st_cap <= 19'h7FFFF; ts_cap <= 40'd0;
        end else begin
            send <= 1'b0;
            if (ps == P_REP && sel == 1'b1 && !m_busy) begin
                ra     <= dist_a;
                rb     <= nack ? 16'hFFFF : {d_hi, d_lo};
                e1_cap <= enc1;
                e2_cap <= enc2;
                sw_cap <= {ea1_2, eb1_2, ea2_2, eb2_2};   // raw A1 B1 A2 B2 (diagnostic)
                st_cap <= stable[18:0];
                ts_cap <= ms_cnt;
                send   <= 1'b1;
            end
        end
    end

    // ------------------------------------------------------- message sender
    // 39 bytes: 'K' '=' k3 k2 k1 k0 ' ' 'P' '=' p1 p0 ' ' 'A' '=' a3..a0
    //           ' ' 'B' '=' b3..b0 ' ' '@' t9..t0 CR LF      (idx 0..38)
    reg        sending;
    reg [5:0]  idx;
    reg [7:0]  tx_data;
    reg        tx_start;
    reg [7:0]  ch;               // declared before the sender uses it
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
                if (idx == 6'd58) sending <= 1'b0;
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

    // variable nibble selectors (declared before use)
    wire [3:0] a_nib  = 4'd17 - idx[4:0];   // idx 14..17 -> nibble 3..0
    wire [5:0] a_base = {a_nib, 2'b00};
    wire [3:0] b_nib  = 4'd24 - idx[4:0];   // idx 21..24 -> nibble 3..0
    wire [5:0] b_base = {b_nib, 2'b00};
    wire [3:0] e1_nib = 4'd32 - idx[5:0];   // idx 29..32 -> nibble 3..0
    wire [5:0] e1_base= {e1_nib, 2'b00};
    wire [3:0] e2_nib = 4'd40 - idx[5:0];   // idx 37..40 -> nibble 3..0
    wire [5:0] e2_base= {e2_nib, 2'b00};
    wire [5:0] t_nib  = 6'd56 - idx[5:0];   // idx 47..56 -> nibble 9..0
    wire [7:0] t_base = {t_nib, 2'b00};

    always @(*) begin
        ch = 8'h20;
        case (idx)
            6'd0 : ch = 8'h4B;                              // 'K'
            6'd1 : ch = 8'h3D;                              // '='
            6'd2 : ch = hexc({3'b000, key_state[12]});
            6'd3 : ch = hexc(key_state[11:8]);
            6'd4 : ch = hexc(key_state[7:4]);
            6'd5 : ch = hexc(key_state[3:0]);
            6'd6 : ch = 8'h20;                              // ' '
            6'd7 : ch = 8'h50;                              // 'P'
            6'd8 : ch = 8'h3D;                              // '='
            6'd9 : ch = hexc({2'b00, photo_state[5:4]});
            6'd10: ch = hexc(photo_state[3:0]);
            6'd11: ch = 8'h20;                              // ' '
            6'd12: ch = 8'h41;                              // 'A'
            6'd13: ch = 8'h3D;                              // '='
            6'd14, 6'd15, 6'd16, 6'd17:
                   ch = hexc(ra[a_base +: 4]);
            6'd18: ch = 8'h20;                              // ' '
            6'd19: ch = 8'h42;                              // 'B'
            6'd20: ch = 8'h3D;                              // '='
            6'd21, 6'd22, 6'd23, 6'd24:
                   ch = hexc(rb[b_base +: 4]);
            6'd25: ch = 8'h20;                              // ' '
            6'd26: ch = 8'h45;                              // 'E'
            6'd27: ch = 8'h31;                              // '1'
            6'd28: ch = 8'h3D;                              // '='
            6'd29, 6'd30, 6'd31, 6'd32:
                   ch = hexc(e1_cap[e1_base +: 4]);
            6'd33: ch = 8'h20;                              // ' '
            6'd34: ch = 8'h45;                              // 'E'
            6'd35: ch = 8'h32;                              // '2'
            6'd36: ch = 8'h3D;                              // '='
            6'd37, 6'd38, 6'd39, 6'd40:
                   ch = hexc(e2_cap[e2_base +: 4]);
            6'd41: ch = 8'h20;                              // ' '
            6'd42: ch = 8'h53;                              // 'S'
            6'd43: ch = 8'h3D;                              // '='
            6'd44: ch = hexc({2'b00, sw_cap});
            6'd45: ch = 8'h20;                              // ' '
            6'd46: ch = 8'h40;                              // '@'
            6'd47, 6'd48, 6'd49, 6'd50, 6'd51,
            6'd52, 6'd53, 6'd54, 6'd55, 6'd56:
                   ch = hexc(ts_cap[t_base +: 4]);
            6'd57: ch = 8'h0D;
            6'd58: ch = 8'h0A;
            default: ch = 8'h20;
        endcase
    end

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk(clk), .rst_n(rst_n), .data(tx_data), .start(tx_start),
        .busy(uart_busy), .tx(uart_tx_pin)
    );

endmodule

`default_nettype wire
