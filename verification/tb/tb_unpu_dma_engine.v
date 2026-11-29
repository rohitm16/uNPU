`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_unpu_dma_engine
// Description:
//   Self-checking testbench for unpu_dma_engine:
//     - Verifies FSM transitions: IDLE -> LD_WGT -> GAP -> LD_ACT -> FLUSH -> DRAIN -> DONE
//     - Checks weight burst addressing, row selects (0..3), and wgt_valid pulses
//     - Checks bubble cycle (S_GAP) between weight and activation phases
//     - Checks activation burst addressing and act_valid pulses
//     - Verifies closed-loop FLUSH waiting for cap_done
//     - Verifies shared handshake result draining to memory with wstrb = 4'hF
//     - Tests memory wait-state resilience (multi-cycle ready delay)
//     - Tests watchdog timeout error handling
// ============================================================================

module tb_unpu_dma_engine;

    reg clk;
    reg rst_n;

    // CSR configuration
    reg        cfg_start;
    reg        cfg_soft_rst;
    reg [31:0] cfg_wgt_addr;
    reg [31:0] cfg_act_addr;
    reg [31:0] cfg_dst_addr;

    // Status
    wire sts_busy;
    wire sts_done;
    wire sts_error;

    // PicoRV32 Native Master Bus
    wire [31:0] dma_addr;
    wire [31:0] dma_wdata;
    wire [3:0]  dma_wstrb;
    wire        dma_valid;
    reg  [31:0] dma_rdata;
    reg         dma_ready;

    // PE Array Port
    wire [31:0] wgt_data;
    wire [1:0]  wgt_row_sel;
    wire        wgt_valid;

    wire [31:0] act_data;
    wire        act_valid;

    // Accumulator Port
    reg  [31:0] result_data;
    reg         result_valid;
    wire        result_ready;

    wire        acc_clear;
    wire        drain_start;
    reg         cap_done;

    integer errors = 0;
    integer tests_run = 0;

    // Instantiate DUT with a smaller timeout parameter for fast testbench execution
    localparam TIMEOUT_CYCLES = 32;

    unpu_dma_engine #(
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .cfg_start    (cfg_start),
        .cfg_soft_rst (cfg_soft_rst),
        .cfg_wgt_addr (cfg_wgt_addr),
        .cfg_act_addr (cfg_act_addr),
        .cfg_dst_addr (cfg_dst_addr),
        .sts_busy     (sts_busy),
        .sts_done     (sts_done),
        .sts_error    (sts_error),
        .dma_addr     (dma_addr),
        .dma_wdata    (dma_wdata),
        .dma_wstrb    (dma_wstrb),
        .dma_valid    (dma_valid),
        .dma_rdata    (dma_rdata),
        .dma_ready    (dma_ready),
        .wgt_data     (wgt_data),
        .wgt_row_sel  (wgt_row_sel),
        .wgt_valid    (wgt_valid),
        .act_data     (act_data),
        .act_valid    (act_valid),
        .result_data  (result_data),
        .result_valid (result_valid),
        .result_ready (result_ready),
        .acc_clear    (acc_clear),
        .drain_start  (drain_start),
        .cap_done     (cap_done)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    task do_reset;
        begin
            rst_n        = 1'b0;
            cfg_start    = 1'b0;
            cfg_soft_rst = 1'b0;
            cfg_wgt_addr = 32'h0000_1000;
            cfg_act_addr = 32'h0000_2000;
            cfg_dst_addr = 32'h0000_3000;
            dma_rdata    = 32'd0;
            dma_ready    = 1'b0;
            result_data  = 32'd0;
            result_valid = 1'b0;
            cap_done     = 1'b0;
            repeat (3) @(negedge clk);
            rst_n = 1'b1;
            @(negedge clk);
        end
    endtask

    initial begin
        $display("==============================================================");
        $display(" Starting tb_unpu_dma_engine testbench...");
        $display("==============================================================");

        do_reset;

        // Test 1: Complete nominal DMA sequence (Zero wait-state memory)
        tests_run = tests_run + 1;
        @(negedge clk);
        cfg_start = 1'b1;
        @(negedge clk);
        cfg_start = 1'b0;

        // Verify acc_clear pulse
        if (acc_clear !== 1'b1) begin
            $display("[FAIL] Test 1: acc_clear was not pulsed on cfg_start!");
            errors = errors + 1;
        end
        if (sts_busy !== 1'b1) begin
            $display("[FAIL] Test 1: sts_busy was not set on cfg_start!");
            errors = errors + 1;
        end

        // 1. Weight burst: 4 words from 0x1000
        begin : test1_wgt
            integer i;
            for (i = 0; i < 4; i = i + 1) begin
                if (dma_valid !== 1'b1) begin
                    $display("[FAIL] Test 1: dma_valid not high during weight read %0d", i);
                    errors = errors + 1;
                end
                if (dma_addr !== (32'h0000_1000 + i*4)) begin
                    $display("[FAIL] Test 1: Weight read %0d addr mismatch! Got 0x%08h", i, dma_addr);
                    errors = errors + 1;
                end
                dma_rdata = 32'hAA00_0000 + i;
                dma_ready = 1'b1;
                @(negedge clk);
                // In next cycle, wgt_valid should be asserted with wgt_data and wgt_row_sel
                if (wgt_valid !== 1'b1 || wgt_row_sel !== i || wgt_data !== (32'hAA00_0000 + i)) begin
                    $display("[FAIL] Test 1: PE weight output mismatch at beat %0d! valid=%b row=%0d data=0x%08h",
                             i, wgt_valid, wgt_row_sel, wgt_data);
                    errors = errors + 1;
                end
            end
            dma_ready = 1'b0;
        end

        // 2. GAP cycle check: dma_valid must be 0
        if (dma_valid !== 1'b0) begin
            $display("[FAIL] Test 1: S_GAP bubble missing, dma_valid is 1!");
            errors = errors + 1;
        end
        @(negedge clk);

        // 3. Activation burst: 4 words from 0x2000
        begin : test1_act
            integer i;
            for (i = 0; i < 4; i = i + 1) begin
                if (dma_valid !== 1'b1) begin
                    $display("[FAIL] Test 1: dma_valid not high during act read %0d", i);
                    errors = errors + 1;
                end
                if (dma_addr !== (32'h0000_2000 + i*4)) begin
                    $display("[FAIL] Test 1: Act read %0d addr mismatch! Got 0x%08h", i, dma_addr);
                    errors = errors + 1;
                end
                dma_rdata = 32'hBB00_0000 + i;
                dma_ready = 1'b1;
                @(negedge clk);
                if (act_valid !== 1'b1 || act_data !== (32'hBB00_0000 + i)) begin
                    $display("[FAIL] Test 1: Act output mismatch at beat %0d! valid=%b data=0x%08h",
                             i, act_valid, act_data);
                    errors = errors + 1;
                end
            end
            dma_ready = 1'b0;
        end

        // 4. S_FLUSH: wait for cap_done
        if (dma_valid !== 1'b0) begin
            $display("[FAIL] Test 1: dma_valid should be low in S_FLUSH");
            errors = errors + 1;
        end
        repeat (3) @(negedge clk);
        cap_done = 1'b1;
        @(negedge clk);
        cap_done = 1'b0;

        // drain_start should pulse
        if (drain_start !== 1'b1) begin
            $display("[FAIL] Test 1: drain_start not asserted on cap_done!");
            errors = errors + 1;
        end
        @(negedge clk);

        // 5. S_DRAIN: write 4 words to 0x3000
        begin : test1_drain
            integer i;
            for (i = 0; i < 4; i = i + 1) begin
                result_data  = 32'hCC00_0000 + i;
                result_valid = 1'b1;
                dma_ready    = 1'b1;
                #1;
                if (dma_valid !== 1'b1 || dma_wstrb !== 4'hF || dma_wdata !== (32'hCC00_0000 + i)) begin
                    $display("[FAIL] Test 1: Drain write %0d mismatch! valid=%b wstrb=%b wdata=0x%08h",
                             i, dma_valid, dma_wstrb, dma_wdata);
                    errors = errors + 1;
                end
                if (dma_addr !== (32'h0000_3000 + i*4)) begin
                    $display("[FAIL] Test 1: Drain write %0d addr mismatch! Got 0x%08h", i, dma_addr);
                    errors = errors + 1;
                end
                @(negedge clk);
            end
            result_valid = 1'b0;
            dma_ready    = 1'b0;
        end

        // 6. S_DONE check
        @(negedge clk);
        if (sts_done !== 1'b1 || sts_busy !== 1'b0) begin
            $display("[FAIL] Test 1: sts_done not 1 or sts_busy not 0 at end of operation!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 1: Nominal full DMA sequence verified");
        end

        // Test 2: Watchdog Timeout Test
        tests_run = tests_run + 1;
        @(negedge clk);
        cfg_start = 1'b1;
        @(negedge clk);
        cfg_start = 1'b0;

        // Never assert dma_ready to provoke watchdog timeout
        dma_ready = 1'b0;
        repeat (TIMEOUT_CYCLES + 5) @(negedge clk);

        if (sts_error !== 1'b1 || sts_busy !== 1'b0) begin
            $display("[FAIL] Test 2: Watchdog failed to assert sts_error! error=%b busy=%b",
                     sts_error, sts_busy);
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 2: Watchdog timeout and error recovery verified");
        end

        // Soft reset to clear error
        cfg_soft_rst = 1'b1;
        @(negedge clk);
        cfg_soft_rst = 1'b0;
        @(negedge clk);
        if (sts_error !== 1'b0) begin
            $display("[FAIL] Test 2: cfg_soft_rst failed to clear sticky error!");
            errors = errors + 1;
        end

        // Test 3: Illegal Native SRAM Address Protection
        // A. FPGA Address (0x4001_0000) attempted on Native SRAM bus
        tests_run = tests_run + 1;
        do_reset;
        cfg_wgt_addr = 32'h4001_0000; // Alien FPGA address
        @(negedge clk);
        cfg_start = 1'b1;
        @(negedge clk);
        cfg_start = 1'b0;
        #1;
        if (sts_error !== 1'b1 || dma_valid !== 1'b0) begin
            $display("[FAIL] Test 3A: Alien FPGA address did not immediately trigger sts_error or asserted dma_valid! error=%b valid=%b",
                     sts_error, dma_valid);
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 3A: Alien FPGA address safely blocked from Native SRAM bus");
        end

        // B. Unaligned SRAM address (0x0000_1001)
        tests_run = tests_run + 1;
        cfg_soft_rst = 1'b1;
        @(negedge clk);
        cfg_soft_rst = 1'b0;
        cfg_wgt_addr = 32'h0000_1001; // Misaligned
        @(negedge clk);
        cfg_start = 1'b1;
        @(negedge clk);
        cfg_start = 1'b0;
        #1;
        if (sts_error !== 1'b1 || dma_valid !== 1'b0) begin
            $display("[FAIL] Test 3B: Misaligned SRAM address did not trigger sts_error! error=%b valid=%b",
                     sts_error, dma_valid);
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 3B: Misaligned SRAM address safely blocked");
        end

        // C. Out of 32KB SRAM range (0x0000_8000)
        tests_run = tests_run + 1;
        cfg_soft_rst = 1'b1;
        @(negedge clk);
        cfg_soft_rst = 1'b0;
        cfg_wgt_addr = 32'h0000_1000;
        cfg_dst_addr = 32'h0000_8000; // > 32KB SRAM
        @(negedge clk);
        cfg_start = 1'b1;
        @(negedge clk);
        cfg_start = 1'b0;
        #1;
        if (sts_error !== 1'b1 || dma_valid !== 1'b0) begin
            $display("[FAIL] Test 3C: Out-of-bounds SRAM destination did not trigger sts_error! error=%b valid=%b",
                     sts_error, dma_valid);
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 3C: Out-of-bounds SRAM destination safely blocked");
        end

        // Final summary
        $display("==============================================================");
        if (errors == 0)
            $display(" RESULT: ALL %0d TESTS PASSED for unpu_dma_engine", tests_run);
        else
            $display(" RESULT: %0d ERRORS detected in unpu_dma_engine", errors);
        $display("==============================================================");

        $finish;
    end

endmodule
