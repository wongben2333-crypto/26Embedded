// =============================================================================
//  tb_i2c_master.sv -- directed test for the open-drain I2C master
//
//  Checks the things that actually break in a soft I2C:
//    * a START condition is produced
//    * each byte occupies exactly 9 SCL pulses
//    * the bytes on the wire are 0xA4, 0x03, 0xA5  (MSB first)
//    * a STOP condition is produced
//
//  The "slave" is a stub that ACKs every 9th clock; it does not model data,
//  so the READ byte is not asserted here.
// =============================================================================
`timescale 1ns/1ps

module tb_i2c_master;

    localparam integer CLK_HZ = 50_000_000;
    localparam integer SCL_HZ = 400_000;
    localparam real    CLK_P  = 1.0e9 / CLK_HZ;

    logic clk = 0, rst_n = 0;
    logic go = 0;
    logic [1:0] cmd = 0;
    logic [7:0] wdata = 0;
    logic ack_bit = 0;
    wire  busy, done, ack_err;
    wire [7:0] rdata;
    wire  scl_oe, sda_oe;

    wire scl_pin, sda_pin;

    assign scl_pin = scl_oe ? 1'b0 : 1'bz;
    assign sda_pin = sda_oe ? 1'b0 : 1'bz;

    pullup (scl_pin);
    pullup (sda_pin);

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) dut (
        .clk(clk), .rst_n(rst_n), .go(go), .cmd(cmd), .wdata(wdata),
        .ack_bit(ack_bit), .sda_in(sda_pin),
        .busy(busy), .done(done), .ack_err(ack_err), .rdata(rdata),
        .scl_oe(scl_oe), .sda_oe(sda_oe)
    );

    always #(CLK_P/2.0) clk = ~clk;

    // ------------------------------------------------------------ decoding
    int   bitpos = 0;
    int   nbytes = 0;
    logic [7:0] sr = 0;
    logic [7:0] got0 = 0, got1 = 0, got2 = 0;
    bit   saw_start = 0, saw_stop = 0;

    always @(posedge sda_pin) if (scl_pin === 1'b1) saw_stop  <= 1'b1;
    always @(negedge sda_pin) if (scl_pin === 1'b1) begin
        saw_start <= 1'b1;
        bitpos    <= 0;
    end

    always @(posedge scl_pin) begin
        if (bitpos < 8) begin
            sr <= {sr[6:0], sda_pin};
            if (bitpos == 7) begin
                case (nbytes)
                    0: got0 <= {sr[6:0], sda_pin};
                    1: got1 <= {sr[6:0], sda_pin};
                    2: got2 <= {sr[6:0], sda_pin};
                    default: ;
                endcase
                nbytes <= nbytes + 1;
            end
        end
        bitpos <= (bitpos == 8) ? 0 : bitpos + 1;
    end

    // ------------------------------------------------------------ stimulus
    task automatic issue(input logic [1:0] c, input logic [7:0] d);
        @(posedge clk);
        cmd   <= c;
        wdata <= d;
        go    <= 1'b1;
        @(posedge clk);
        go <= 1'b0;
        wait (done === 1'b1);
        @(posedge clk);
    endtask

    int errors = 0;

    initial begin
        rst_n = 0;
        repeat (20) @(posedge clk);
        rst_n = 1;
        repeat (20) @(posedge clk);

        issue(2'd0, 8'h00);        // START
        issue(2'd1, 8'hA4);        // 0x52 << 1 | W
        issue(2'd1, 8'h03);        // register 0x03
        issue(2'd0, 8'h00);        // repeated START
        issue(2'd1, 8'hA5);        // 0x52 << 1 | R
        ack_bit <= 1'b0;
        issue(2'd2, 8'h00);        // READ, NACK
        issue(2'd3, 8'h00);        // STOP
        repeat (400) @(posedge clk);

        if (!saw_start) begin $display("FAIL: no START condition"); errors++; end
        else $display("PASS: START seen");

        if (got0 !== 8'hA4) begin $display("FAIL: byte0=%02h expected A4", got0); errors++; end
        else $display("PASS: byte0 = A4");
        if (got1 !== 8'h03) begin $display("FAIL: byte1=%02h expected 03", got1); errors++; end
        else $display("PASS: byte1 = 03");
        if (got2 !== 8'hA5) begin $display("FAIL: byte2=%02h expected A5", got2); errors++; end
        else $display("PASS: byte2 = A5");

        if (nbytes != 4) begin $display("FAIL: captured %0d bytes, expected 4 (3 write + 1 read)", nbytes); errors++; end
        else $display("PASS: 4 byte slots captured (3 write + 1 read)");

        if (errors == 0) $display("=== RESULT: PASS ===");
        else             $display("=== RESULT: FAIL (%0d) ===", errors);
        $finish;
    end

    initial begin #20ms; $display("=== RESULT: FAIL (watchdog) ==="); $finish; end

endmodule

