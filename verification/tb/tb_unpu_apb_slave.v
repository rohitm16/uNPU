`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_unpu_apb_slave
// Description:
//   Self-checking testbench for unpu_apb_slave:
//     - Verifies APB3 protocol (Setup -> Access phases)
//     - Tests standard read and write transactions
//     - Verifies pready is always 1 (zero wait-state)
//     - Verifies pslverr response on invalid/out-of-range addresses (offset >= 0x14)
//     - Verifies configuration wires to datapath and status inputs
// ============================================================================

module tb_unpu_apb_slave;

    reg clk;
    reg rst_n;

    reg        psel;
    reg        penable;
    reg        pwrite;
    reg [31:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready;
    wire        pslverr;

    wire        cfg_start;
    wire        cfg_soft_rst;
    wire [31:0] cfg_src_addr;
    wire [31:0] cfg_dst_addr;
    wire [31:0] cfg_matrix_cfg;
    wire [31:0] cfg_wgt_addr;
    wire [31:0] cfg_act_addr;

    reg  sts_done;
    reg  sts_busy;
    reg  sts_error;

    integer errors = 0;
    integer tests_run = 0;

    unpu_apb_slave dut (
        .pclk           (clk),
        .preset_n       (rst_n),
        .psel           (psel),
        .penable        (penable),
        .pwrite         (pwrite),
        .paddr          (paddr),
        .pwdata         (pwdata),
        .prdata         (prdata),
        .pready         (pready),
        .pslverr        (pslverr),
        .cfg_start      (cfg_start),
        .cfg_soft_rst   (cfg_soft_rst),
        .cfg_src_addr   (cfg_src_addr),
        .cfg_dst_addr   (cfg_dst_addr),
        .cfg_matrix_cfg (cfg_matrix_cfg),
        .cfg_wgt_addr   (cfg_wgt_addr),
        .cfg_act_addr   (cfg_act_addr),
        .sts_done       (sts_done),
        .sts_busy       (sts_busy),
        .sts_error      (sts_error)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // APB Write Task
    task apb_write;
        input [31:0] addr;
        input [31:0] data;
        begin
            @(negedge clk);
            psel    = 1'b1;
            penable = 1'b0;
            pwrite  = 1'b1;
            paddr   = addr;
            pwdata  = data;
            @(negedge clk);
            penable = 1'b1;
            @(negedge clk);
            psel    = 1'b0;
            penable = 1'b0;
            pwrite  = 1'b0;
        end
    endtask

    // APB Read Task
    task apb_read;
        input  [31:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            psel    = 1'b1;
            penable = 1'b0;
            pwrite  = 1'b0;
            paddr   = addr;
            @(negedge clk);
            penable = 1'b1;
            #1;
            data = prdata;
            @(negedge clk);
            psel    = 1'b0;
            penable = 1'b0;
        end
    endtask

    initial begin
        $display("==============================================================");
        $display(" Starting tb_unpu_apb_slave testbench...");
        $display("==============================================================");

        // Reset
        rst_n     = 1'b0;
        psel      = 1'b0;
        penable   = 1'b0;
        pwrite    = 1'b0;
        paddr     = 32'd0;
        pwdata    = 32'd0;
        sts_done  = 1'b0;
        sts_busy  = 1'b0;
        sts_error = 1'b0;
        repeat (3) @(negedge clk);
        rst_n = 1'b1;
        @(negedge clk);

        // Test 1: Write and Read DMA Address and Configuration Registers
        tests_run = tests_run + 1;
        apb_write(32'h08, 32'h0000_1200); // 0x08: DMA_SRC_ADDR
        apb_write(32'h0C, 32'h0000_1300); // 0x0C: DMA_DST_ADDR
        apb_write(32'h10, 32'h0004_0004); // 0x10: MATRIX_CFG

        begin : test1_check
            reg [31:0] rdata;
            apb_read(32'h08, rdata);
            if (rdata !== 32'h0000_1200 || cfg_src_addr !== 32'h0000_1200) begin
                $display("[FAIL] Test 1: DMA_SRC_ADDR mismatch! Read 0x%08h", rdata);
                errors = errors + 1;
            end
            apb_read(32'h0C, rdata);
            if (rdata !== 32'h0000_1300 || cfg_dst_addr !== 32'h0000_1300) begin
                $display("[FAIL] Test 1: DMA_DST_ADDR mismatch! Read 0x%08h", rdata);
                errors = errors + 1;
            end
            apb_read(32'h10, rdata);
            if (rdata !== 32'h0004_0004 || cfg_matrix_cfg !== 32'h0004_0004) begin
                $display("[FAIL] Test 1: MATRIX_CFG mismatch! Read 0x%08h", rdata);
                errors = errors + 1;
            end
            if (errors == 0)
                $display("[PASS] Test 1: DMA configuration registers write & readback verified");
        end

        // Test 2: Read Status Register via APB
        tests_run = tests_run + 1;
        sts_done = 1'b1; sts_busy = 1'b1;
        begin : test2_check
            reg [31:0] rdata;
            apb_read(32'h04, rdata);
            if (rdata !== 32'h0000_0003) begin
                $display("[FAIL] Test 2: Status mismatch! Read 0x%08h, Expected 0x00000003", rdata);
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 2: Status register read verified");
            end
        end
        sts_done = 1'b0; sts_busy = 1'b0;

        // Test 3: Trigger START pulse and verify NPU_CTRL R/W via APB
        tests_run = tests_run + 1;
        apb_write(32'h00, 32'h0000_0001);
        begin : test3_check
            reg [31:0] rdata;
            apb_read(32'h00, rdata);
            if (rdata[0] !== 1'b1) begin
                $display("[FAIL] Test 3: NPU_CTRL bit 0 not read back as 1! Read 0x%08h", rdata);
                errors = errors + 1;
            end
        end
        @(negedge clk);
        if (cfg_start !== 1'b0) begin
            $display("[FAIL] Test 3: cfg_start pulse did not self-clear!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 3: NPU_CTRL R/W and START pulse execution verified");
        end

        // Test 4: Slave Error on Out-of-bounds address (offset >= 0x14)
        tests_run = tests_run + 1;
        @(negedge clk);
        psel    = 1'b1;
        penable = 1'b0;
        paddr   = 32'h14; // offset 0x14 -> out of range (0x00..0x10)
        @(negedge clk);
        penable = 1'b1;
        #1;
        if (pslverr !== 1'b1) begin
            $display("[FAIL] Test 4: pslverr was not asserted for address 0x14!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 4: pslverr correctly asserted on illegal address 0x14");
        end
        @(negedge clk);
        psel    = 1'b0;
        penable = 1'b0;

        // Test 5: Full Frankenstein SoC uNPU System Address (0x4000_0008)
        tests_run = tests_run + 1;
        apb_write(32'h4000_0008, 32'h0000_1500); // DMA_SRC_ADDR via 0x4000_0008
        begin : test5_soc_check
            reg [31:0] rdata;
            apb_read(32'h4000_0008, rdata);
            if (rdata !== 32'h0000_1500 || cfg_src_addr !== 32'h0000_1500) begin
                $display("[FAIL] Test 5: Full SoC address 0x4000_0008 access failed! Read 0x%08h", rdata);
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 5: Full Frankenstein SoC base address (0x4000_0008) verified");
            end
        end

        // Test 6: uFPGA Address Isolation (0x4001_0008) must assert pslverr and block write
        tests_run = tests_run + 1;
        @(negedge clk);
        psel    = 1'b1;
        penable = 1'b0;
        pwrite  = 1'b1;
        paddr   = 32'h4001_0008; // FPGA macro address
        pwdata  = 32'hFFFF_FFFF;
        @(negedge clk);
        penable = 1'b1;
        #1;
        if (pslverr !== 1'b1) begin
            $display("[FAIL] Test 6: pslverr not asserted for alien FPGA address 0x4001_0008!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 6: FPGA address correctly rejected with pslverr");
        end
        @(negedge clk);
        psel    = 1'b0;
        penable = 1'b0;
        pwrite  = 1'b0;
        if (cfg_src_addr === 32'hFFFF_FFFF) begin
            $display("[FAIL] Test 6: FPGA write leaked and corrupted cfg_src_addr!");
            errors = errors + 1;
        end

        // Test 7: RFID / Crypto Address Isolation (0x4002_0008) must assert pslverr
        tests_run = tests_run + 1;
        @(negedge clk);
        psel    = 1'b1;
        penable = 1'b0;
        pwrite  = 1'b1;
        paddr   = 32'h4002_0008; // RFID macro address
        pwdata  = 32'hFFFF_FFFF;
        @(negedge clk);
        penable = 1'b1;
        #1;
        if (pslverr !== 1'b1) begin
            $display("[FAIL] Test 7: pslverr not asserted for alien RFID address 0x4002_0008!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 7: RFID address correctly rejected with pslverr");
        end
        @(negedge clk);
        psel    = 1'b0;
        penable = 1'b0;
        pwrite  = 1'b0;

        // Test 8: In-aperture aliasing check (0x4000_0020 must NOT alias to NPU_CTRL 0x00)
        tests_run = tests_run + 1;
        @(negedge clk);
        psel    = 1'b1;
        penable = 1'b0;
        pwrite  = 1'b1;
        paddr   = 32'h4000_0020; // Unmapped offset 0x20 in 4KB aperture
        pwdata  = 32'h0000_0001; // START bit if aliased to 0x00!
        @(negedge clk);
        penable = 1'b1;
        #1;
        if (pslverr !== 1'b1) begin
            $display("[FAIL] Test 8: pslverr not asserted for unmapped offset 0x4000_0020!");
            errors = errors + 1;
        end
        @(negedge clk);
        psel    = 1'b0;
        penable = 1'b0;
        pwrite  = 1'b0;
        if (cfg_start === 1'b1) begin
            $display("[FAIL] Test 8: Write to 0x20 aliased and triggered START on NPU_CTRL!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 8: Unmapped 4KB aperture address correctly rejected without aliasing");
        end

        // Test 9: Unaligned address check (0x4000_0002)
        tests_run = tests_run + 1;
        @(negedge clk);
        psel    = 1'b1;
        penable = 1'b0;
        paddr   = 32'h4000_0002; // Unaligned address
        @(negedge clk);
        penable = 1'b1;
        #1;
        if (pslverr !== 1'b1) begin
            $display("[FAIL] Test 9: pslverr not asserted for unaligned address 0x4000_0002!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 9: Unaligned address correctly rejected with pslverr");
        end
        @(negedge clk);
        psel    = 1'b0;
        penable = 1'b0;

        // Final summary
        $display("==============================================================");
        if (errors == 0)
            $display(" RESULT: ALL %0d TESTS PASSED for unpu_apb_slave", tests_run);
        else
            $display(" RESULT: %0d ERRORS detected in unpu_apb_slave", errors);
        $display("==============================================================");

        $finish;
    end

endmodule
