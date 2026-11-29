`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_unpu_csr_bank
// Description:
//   Self-checking testbench for unpu_csr_bank matching Frankenstein SoC specs:
//     - Verifies reset defaults (MATRIX_CFG = 0x00040004)
//     - Tests read and write to all registers (CTRL R/W, STATUS R/O, SRC_ADDR R/W, DST_ADDR R/W, MATRIX_CFG R/W)
//     - Verifies START and RESET pulse generation
//     - Verifies busy-gating on register writes and START pulse
//     - Verifies soft reset is NOT blocked during busy
// ============================================================================

module tb_unpu_csr_bank;

    reg clk;
    reg rst_n;

    reg        wr_en;
    reg [2:0]  reg_idx;
    reg [31:0] wr_data;
    wire [31:0] rd_data;

    reg  sts_done;
    reg  sts_busy;
    reg  sts_error;

    wire        cfg_start;
    wire        cfg_soft_rst;
    wire [31:0] cfg_src_addr;
    wire [31:0] cfg_dst_addr;
    wire [31:0] cfg_matrix_cfg;
    wire [31:0] cfg_wgt_addr;
    wire [31:0] cfg_act_addr;

    integer errors = 0;
    integer tests_run = 0;

    unpu_csr_bank dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .wr_en          (wr_en),
        .reg_idx        (reg_idx),
        .wr_data        (wr_data),
        .rd_data        (rd_data),
        .sts_done       (sts_done),
        .sts_busy       (sts_busy),
        .sts_error      (sts_error),
        .cfg_start      (cfg_start),
        .cfg_soft_rst   (cfg_soft_rst),
        .cfg_src_addr   (cfg_src_addr),
        .cfg_dst_addr   (cfg_dst_addr),
        .cfg_matrix_cfg (cfg_matrix_cfg),
        .cfg_wgt_addr   (cfg_wgt_addr),
        .cfg_act_addr   (cfg_act_addr)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    task do_reset;
        begin
            rst_n     = 1'b0;
            wr_en     = 1'b0;
            reg_idx   = 3'd0;
            wr_data   = 32'd0;
            sts_done  = 1'b0;
            sts_busy  = 1'b0;
            sts_error = 1'b0;
            repeat (3) @(negedge clk);
            rst_n = 1'b1;
            @(negedge clk);
        end
    endtask

    task write_reg;
        input [2:0] idx;
        input [31:0] data;
        begin
            wr_en   = 1'b1;
            reg_idx = idx;
            wr_data = data;
            @(negedge clk);
            wr_en   = 1'b0;
            @(negedge clk);
        end
    endtask

    initial begin
        $display("==============================================================");
        $display(" Starting tb_unpu_csr_bank testbench...");
        $display("==============================================================");

        do_reset;

        // Test 1: Defaults after reset
        tests_run = tests_run + 1;
        reg_idx = 3'd4; #1;
        if (rd_data !== 32'h0004_0004 || cfg_matrix_cfg !== 32'h0004_0004) begin
            $display("[FAIL] Test 1: MATRIX_CFG reset default mismatch! Got 0x%08h, Expected 0x00040004", rd_data);
            errors = errors + 1;
        end
        reg_idx = 3'd0; #1;
        if (rd_data !== 32'd0 || cfg_start !== 1'b0 || cfg_soft_rst !== 1'b0) begin
            $display("[FAIL] Test 1: NPU_CTRL reset mismatch! Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        reg_idx = 3'd2; #1;
        if (rd_data !== 32'd0 || cfg_src_addr !== 32'd0) begin
            $display("[FAIL] Test 1: DMA_SRC_ADDR reset mismatch! Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        if (errors == 0)
            $display("[PASS] Test 1: Reset defaults verified (including MATRIX_CFG=0x00040004)");

        // Test 2: Read/Write Configuration Registers (SRC_ADDR, DST_ADDR, MATRIX_CFG)
        tests_run = tests_run + 1;
        write_reg(3'd2, 32'h0000_1200); // 0x08: DMA_SRC_ADDR
        write_reg(3'd3, 32'h0000_1300); // 0x0C: DMA_DST_ADDR
        write_reg(3'd4, 32'h0004_0004); // 0x10: MATRIX_CFG

        reg_idx = 3'd2; #1;
        if (rd_data !== 32'h0000_1200 || cfg_src_addr !== 32'h0000_1200) begin
            $display("[FAIL] Test 2: DMA_SRC_ADDR write/read mismatch! Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        reg_idx = 3'd3; #1;
        if (rd_data !== 32'h0000_1300 || cfg_dst_addr !== 32'h0000_1300) begin
            $display("[FAIL] Test 2: DMA_DST_ADDR write/read mismatch! Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        reg_idx = 3'd4; #1;
        if (rd_data !== 32'h0004_0004 || cfg_matrix_cfg !== 32'h0004_0004) begin
            $display("[FAIL] Test 2: MATRIX_CFG write/read mismatch! Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        // Check contiguous sub-pointers: weights at src_addr, activations at src_addr+16
        if (cfg_wgt_addr !== 32'h0000_1200 || cfg_act_addr !== 32'h0000_1210) begin
            $display("[FAIL] Test 2: Weight/Activation pointer mapping mismatch!");
            errors = errors + 1;
        end
        if (errors == 0)
            $display("[PASS] Test 2: Registers read/write verified (SRC_ADDR, DST_ADDR, MATRIX_CFG)");

        // Test 3: Status Register Read
        tests_run = tests_run + 1;
        reg_idx = 3'd1; #1;
        sts_done  = 1'b1;
        sts_busy  = 1'b0;
        sts_error = 1'b1;
        #1;
        if (rd_data !== 32'h0000_0005) begin // Bit 0 (done) and bit 2 (error)
            $display("[FAIL] Test 3: Status read failed! Got 0x%08h, Expected 0x00000005", rd_data);
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 3: Status register read verified");
        end
        sts_done  = 1'b0;
        sts_error = 1'b0;

        // Test 4: NPU_CTRL (0x00) R/W and Pulse generation (START & RESET)
        tests_run = tests_run + 1;
        // Write START
        wr_en   = 1'b1;
        reg_idx = 3'd0;
        wr_data = 32'h01; // Bit 0: START
        @(posedge clk);
        #1;
        if (cfg_start !== 1'b1) begin
            $display("[FAIL] Test 4: cfg_start did not assert!");
            errors = errors + 1;
        end
        // Verify NPU_CTRL is readable (R/W)
        if (rd_data[0] !== 1'b1) begin
            $display("[FAIL] Test 4: NPU_CTRL read failed! Bit 0 not asserted. Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        wr_en = 1'b0;
        @(posedge clk);
        #1;
        if (cfg_start !== 1'b0) begin
            $display("[FAIL] Test 4: cfg_start did not self-clear!");
            errors = errors + 1;
        end
        // Completion clears START in ctrl_r
        sts_done = 1'b1;
        @(posedge clk);
        #1;
        if (rd_data[0] !== 1'b0) begin
            $display("[FAIL] Test 4: NPU_CTRL bit 0 did not clear on sts_done! Got 0x%08h", rd_data);
            errors = errors + 1;
        end
        sts_done = 1'b0;

        // Issue SOFT RESET
        wr_en   = 1'b1;
        reg_idx = 3'd0;
        wr_data = 32'h02; // Bit 1: RESET
        @(posedge clk);
        #1;
        if (cfg_soft_rst !== 1'b1) begin
            $display("[FAIL] Test 4: cfg_soft_rst did not assert!");
            errors = errors + 1;
        end
        wr_en = 1'b0;
        @(posedge clk);
        #1;
        if (cfg_soft_rst !== 1'b0) begin
            $display("[FAIL] Test 4: cfg_soft_rst did not self-clear!");
            errors = errors + 1;
        end
        if (errors == 0)
            $display("[PASS] Test 4: NPU_CTRL R/W and START/RESET pulse generation verified");

        // Test 5: Busy gating
        tests_run = tests_run + 1;
        sts_busy = 1'b1;

        // Try writing SRC_ADDR while busy
        write_reg(3'd2, 32'hDEAD_BEEF);
        if (cfg_src_addr === 32'hDEAD_BEEF) begin
            $display("[FAIL] Test 5: Write while busy was not gated!");
            errors = errors + 1;
        end

        // Try writing START while busy
        wr_en   = 1'b1;
        reg_idx = 3'd0;
        wr_data = 32'h01;
        @(posedge clk);
        #1;
        if (cfg_start !== 1'b0) begin
            $display("[FAIL] Test 5: cfg_start was not suppressed while busy!");
            errors = errors + 1;
        end
        wr_en = 1'b0;

        // Try writing SOFT RESET while busy (should NOT be suppressed)
        wr_en   = 1'b1;
        reg_idx = 3'd0;
        wr_data = 32'h02;
        @(posedge clk);
        #1;
        if (cfg_soft_rst !== 1'b1) begin
            $display("[FAIL] Test 5: cfg_soft_rst was unexpectedly blocked while busy!");
            errors = errors + 1;
        end
        wr_en = 1'b0;
        @(posedge clk);
        sts_busy = 1'b0;

        if (errors == 0)
            $display("[PASS] Test 5: Busy gating behavior verified");

        // Final summary
        $display("==============================================================");
        if (errors == 0)
            $display(" RESULT: ALL %0d TESTS PASSED for unpu_csr_bank", tests_run);
        else
            $display(" RESULT: %0d ERRORS detected in unpu_csr_bank", errors);
        $display("==============================================================");

        $finish;
    end

endmodule
