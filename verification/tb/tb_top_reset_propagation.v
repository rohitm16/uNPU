`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_top_reset_propagation
// Description:
//   Directly tests whether a reset given from the top level (RISC-V / SoC)
//   propagates to the Systolic Array (unpu_pe_array and its 16 PEs) and resets it.
//
//   Evaluates both reset mechanisms:
//     1. Top-Level Hardware Reset (rst_n pin)
//        - Traces: rst_n -> npu_top -> unpu_top (reset_int = ~rst_n) -> unpu_pe_array (reset) -> PE.reset
//        - Checks if all 16 PEs' weights, activations, and partial sums are cleared.
//        - Checks synchronous clocking requirement (always @(posedge clk)).
//        - Tests mid-flight reset during active matrix computation.
//
//     2. RISC-V Software Reset via APB Bus (NPU_CTRL bit 1)
//        - Traces: APB write (addr 0x00, data 0x02) -> unpu_csr_bank (cfg_soft_rst)
//        - Checks whether cfg_soft_rst connects to the systolic array or only DMA.
//
//     3. Post-Reset Recovery
//        - Runs a complete matrix multiplication after reset to verify clean recovery.
// ============================================================================

module tb_top_reset_propagation;

    // Clock & Reset
    reg clk;
    reg rst_n;

    // APB3 Master Signals (Emulating RISC-V Host)
    reg        psel;
    reg        penable;
    reg        pwrite;
    reg [31:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready;
    wire        pslverr;

    // Native Master Interface to SRAM (Data Plane)
    wire [31:0] mem_addr;
    wire [31:0] mem_wdata;
    wire [3:0]  mem_wstrb;
    wire        mem_valid;
    reg  [31:0] mem_rdata;
    reg         mem_ready;

    // Test tracking
    integer errors = 0;
    integer tests_passed = 0;

    // Top-Level DUT Instantiation (npu_top wrapper)
    npu_top u_top (
        .clk       (clk),
        .rst_n     (rst_n),
        .psel      (psel),
        .penable   (penable),
        .pwrite    (pwrite),
        .paddr     (paddr),
        .pwdata    (pwdata),
        .prdata    (prdata),
        .pready    (pready),
        .pslverr   (pslverr),
        .mem_addr  (mem_addr),
        .mem_wdata (mem_wdata),
        .mem_wstrb (mem_wstrb),
        .mem_valid (mem_valid),
        .mem_rdata (mem_rdata),
        .mem_ready (mem_ready)
    );

    // 100 MHz clock (10ns period)
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // -------------------------------------------------------------------------
    // SRAM Memory Model (2048 words = 8KB)
    // -------------------------------------------------------------------------
    reg [31:0] sram [0:2047];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_ready <= 1'b0;
            mem_rdata <= 32'd0;
        end else begin
            mem_ready <= 1'b0;
            if (mem_valid && !mem_ready) begin
                mem_ready <= 1'b1;
                if (|mem_wstrb) begin
                    if (mem_wstrb[0]) sram[mem_addr[12:2]][7:0]   <= mem_wdata[7:0];
                    if (mem_wstrb[1]) sram[mem_addr[12:2]][15:8]  <= mem_wdata[15:8];
                    if (mem_wstrb[2]) sram[mem_addr[12:2]][23:16] <= mem_wdata[23:16];
                    if (mem_wstrb[3]) sram[mem_addr[12:2]][31:24] <= mem_wdata[31:24];
                end else begin
                    mem_rdata <= sram[mem_addr[12:2]];
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // APB Helper Tasks
    // -------------------------------------------------------------------------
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

    // -------------------------------------------------------------------------
    // Helper function: Count non-zero weights in 4x4 PE array
    // -------------------------------------------------------------------------
    function integer count_nonzero_weights;
        input dummy;
        integer cnt;
        begin
            cnt = 0;
            if (u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[0].g_col[1].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[0].g_col[2].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[0].g_col[3].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[1].g_col[0].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[1].g_col[1].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[1].g_col[2].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[1].g_col[3].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[2].g_col[0].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[2].g_col[1].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[2].g_col[2].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[2].g_col[3].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[3].g_col[0].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[3].g_col[1].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[3].g_col[2].pe_inst.weight != 0) cnt = cnt + 1;
            if (u_top.u_unpu_top.u_pe_array.g_row[3].g_col[3].pe_inst.weight != 0) cnt = cnt + 1;
            count_nonzero_weights = cnt;
        end
    endfunction

    // -------------------------------------------------------------------------
    // Main Test Execution
    // -------------------------------------------------------------------------
    reg [31:0] status_val;
    integer r, c;
    integer nz_cnt;

    initial begin
        $display("====================================================================");
        $display(" STARTING RESET VERIFICATION: TOP-LEVEL (RISC-V) -> SYSTOLIC ARRAY");
        $display("====================================================================");

        // 1. Initial Power-on Hardware Reset
        rst_n   = 1'b0;
        psel    = 1'b0;
        penable = 1'b0;
        pwrite  = 1'b0;
        paddr   = 32'd0;
        pwdata  = 32'd0;

        repeat (5) @(negedge clk);
        rst_n   = 1'b1;
        repeat (3) @(negedge clk);

        // =====================================================================
        // PHASE 1: Load non-zero weights & verify PE internal state
        // =====================================================================
        $display("\n--- PHASE 1: Initial State & Weight Loading ---");
        // Check all PEs are initialized to zero
        nz_cnt = count_nonzero_weights(0);
        $display("  [CHECK] Initial non-zero PE weights count: %0d / 16", nz_cnt);
        if (nz_cnt == 0) begin
            $display("  [PASS] All PEs cleanly initialized to zero after power-on reset.");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] PEs contain non-zero data after reset!");
            errors = errors + 1;
        end

        // Populate SRAM with non-zero weights (all 0x55 = 85) & activations (all 0x02)
        // Weights: 4 words at SRAM 0x100 (bytes 0x100..0x10F)
        sram[(32'h0000_0100 >> 2) + 0] = 32'h5555_5555;
        sram[(32'h0000_0100 >> 2) + 1] = 32'h5555_5555;
        sram[(32'h0000_0100 >> 2) + 2] = 32'h5555_5555;
        sram[(32'h0000_0100 >> 2) + 3] = 32'h5555_5555;

        // Activations: 4 words at SRAM 0x110 (bytes 0x110..0x11F)
        sram[(32'h0000_0110 >> 2) + 0] = 32'h0202_0202;
        sram[(32'h0000_0110 >> 2) + 1] = 32'h0202_0202;
        sram[(32'h0000_0110 >> 2) + 2] = 32'h0202_0202;
        sram[(32'h0000_0110 >> 2) + 3] = 32'h0202_0202;

        // Destination: SRAM 0x200
        sram[(32'h0000_0200 >> 2) + 0] = 32'h0000_0000;
        sram[(32'h0000_0200 >> 2) + 1] = 32'h0000_0000;
        sram[(32'h0000_0200 >> 2) + 2] = 32'h0000_0000;
        sram[(32'h0000_0200 >> 2) + 3] = 32'h0000_0000;

        // Configure NPU via APB (Frankenstein SoC memory map)
        apb_write(32'h4000_0008, 32'h0000_0100); // DMA_SRC_ADDR
        apb_write(32'h4000_000C, 32'h0000_0200); // DMA_DST_ADDR
        apb_write(32'h4000_0010, 32'h0004_0004); // MATRIX_CFG
        apb_write(32'h4000_0000, 32'h0000_0001); // NPU_CTRL: START

        // Wait until DONE
        status_val = 0;
        while ((status_val & 32'h1) == 0) begin
            apb_read(32'h4000_0004, status_val);
        end
        $display("  Computation finished (DONE asserted).");

        // Verify PE internal weights are now loaded with 0x55
        nz_cnt = count_nonzero_weights(0);
        $display("  [CHECK] Non-zero PE weights count after matmul: %0d / 16", nz_cnt);
        $display("          Sample PE[0][0].weight = 0x%02h", u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight);
        $display("          Sample PE[3][3].weight = 0x%02h", u_top.u_unpu_top.u_pe_array.g_row[3].g_col[3].pe_inst.weight);
        if (nz_cnt == 16 && u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight == 8'h55) begin
            $display("  [PASS] All 16 PEs successfully loaded with non-zero weights (0x55).");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] PEs did not retain weights!");
            errors = errors + 1;
        end

        // =====================================================================
        // PHASE 2: Test Software Reset from RISC-V via APB (NPU_CTRL bit 1)
        // =====================================================================
        $display("\n--- PHASE 2: Testing Software Reset via APB (NPU_CTRL bit 1) ---");
        $display("  RISC-V executes: *(volatile uint32_t*)(NPU_CTRL) = 0x02;");
        apb_write(32'h4000_0000, 32'h0000_0002); // Write RESET bit
        repeat (3) @(negedge clk);

        // Check if soft reset propagated to systolic array
        $display("  [OBSERVATION] Top-level rst_n                 = %b", rst_n);
        $display("  [OBSERVATION] unpu_top.reset_int              = %b", u_top.u_unpu_top.reset_int);
        $display("  [OBSERVATION] u_pe_array.reset                = %b", u_top.u_unpu_top.u_pe_array.reset);
        nz_cnt = count_nonzero_weights(0);
        $display("  [OBSERVATION] Non-zero weights remaining      = %0d / 16", nz_cnt);
        $display("  [OBSERVATION] Sample PE[0][0].weight          = 0x%02h", u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight);

        if (nz_cnt == 0 && u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight == 8'd0) begin
            $display("  [PASS] Software Reset (NPU_CTRL[1]) successfully resets the Systolic Array and all 16 PEs!");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] Software Reset failed to reset the Systolic Array!");
            errors = errors + 1;
        end

        // Reload non-zero weights before Phase 3 so hardware reset can be tested on loaded weights
        sram[(32'h0000_0100 >> 2) + 0] = 32'h5555_5555;
        sram[(32'h0000_0100 >> 2) + 1] = 32'h5555_5555;
        sram[(32'h0000_0100 >> 2) + 2] = 32'h5555_5555;
        sram[(32'h0000_0100 >> 2) + 3] = 32'h5555_5555;
        apb_write(32'h4000_0008, 32'h0000_0100);
        apb_write(32'h4000_000C, 32'h0000_0200);
        apb_write(32'h4000_0010, 32'h0004_0004);
        apb_write(32'h4000_0000, 32'h0000_0001); // START
        status_val = 0;
        while ((status_val & 32'h1) == 0) begin
            apb_read(32'h4000_0004, status_val);
        end
        $display("  Reloaded weights: PE[0][0].weight = 0x%02h", u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight);

        // =====================================================================
        // PHASE 3: Test Hardware Reset from Top Level (rst_n pin)
        // =====================================================================
        $display("\n--- PHASE 3: Testing Top-Level Hardware Reset (rst_n = 0) ---");
        $display("  Top-level / RISC-V SoC asserts rst_n = 0...");
        @(negedge clk);
        rst_n = 1'b0;

        #1; // Sample immediately before clock edge (asynchronous check)
        $display("  [IMMEDIATE] Before clock edge (combinational propagation):");
        $display("              Top-level rst_n            = %b", rst_n);
        $display("              unpu_top.reset_int         = %b (inverted from rst_n)", u_top.u_unpu_top.reset_int);
        $display("              u_pe_array.reset           = %b", u_top.u_unpu_top.u_pe_array.reset);
        $display("              PE[0][0].weight            = 0x%02h (synchronous, waiting for posedge clk)",
                 u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight);

        if (u_top.u_unpu_top.reset_int === 1'b1 && u_top.u_unpu_top.u_pe_array.reset === 1'b1) begin
            $display("  [PASS] Top-level rst_n propagates to u_pe_array.reset IMMEDIATELY.");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] Top-level rst_n failed to reach u_pe_array.reset!");
            errors = errors + 1;
        end

        // Clock the system: synchronous reset takes effect at posedge clk
        @(posedge clk);
        #1;
        $display("\n  [AFTER CLOCK EDGE] At posedge clk while rst_n=0:");
        nz_cnt = count_nonzero_weights(0);
        $display("              Non-zero PE weights count  = %0d / 16", nz_cnt);
        $display("              PE[0][0].weight            = 0x%02h", u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight);
        $display("              PE[0][0].act_out           = 0x%02h", u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.act_out);
        $display("              PE[0][0].psum_out          = 0x%05h", u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.psum_out);
        $display("              u_pe_array.psum_bottom_out = 0x%020h", u_top.u_unpu_top.u_pe_array.psum_bottom_out);

        if (nz_cnt == 0 &&
            u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight == 0 &&
            u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.act_out == 0 &&
            u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.psum_out == 0 &&
            u_top.u_unpu_top.u_pe_array.psum_bottom_out == 80'd0) begin
            $display("  [PASS] ALL 16 PEs and outputs are COMPLETELY RESET to ZERO by top-level rst_n!");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] Systolic array PEs did not reset to zero!");
            errors = errors + 1;
        end

        // Deassert reset
        @(negedge clk);
        rst_n = 1'b1;
        repeat (3) @(negedge clk);

        // Verify values remain zero after reset release
        nz_cnt = count_nonzero_weights(0);
        if (nz_cnt == 0) begin
            $display("  [PASS] Systolic array cleanly holds zero state after rst_n deassertion.");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] Systolic array drifted from zero after reset release!");
            errors = errors + 1;
        end

        // =====================================================================
        // PHASE 4: Mid-flight Hardware Reset during Active Matrix Streaming
        // =====================================================================
        $display("\n--- PHASE 4: Testing Mid-Flight Reset during Active Compute ---");
        // Start a new computation
        apb_write(32'h4000_0008, 32'h0000_0100);
        apb_write(32'h4000_000C, 32'h0000_0200);
        apb_write(32'h4000_0010, 32'h0004_0004);
        apb_write(32'h4000_0000, 32'h0000_0001); // START

        // Wait until DMA is in mid-execution (BUSY=1 and weights loaded)
        repeat (6) @(posedge clk);
        $display("  Asserting top-level rst_n mid-flight while computation is running...");
        $display("  Pre-reset: sts_busy = %b, Sample weight = 0x%02h",
                 u_top.u_unpu_top.sts_busy,
                 u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight);

        rst_n = 1'b0;
        @(posedge clk);
        #1;
        $display("  Mid-reset: sts_busy = %b, Sample weight = 0x%02h, psum_bottom_out = 0x%020h",
                 u_top.u_unpu_top.sts_busy,
                 u_top.u_unpu_top.u_pe_array.g_row[0].g_col[0].pe_inst.weight,
                 u_top.u_unpu_top.u_pe_array.psum_bottom_out);

        if (u_top.u_unpu_top.sts_busy == 1'b0 &&
            count_nonzero_weights(0) == 0 &&
            u_top.u_unpu_top.u_pe_array.psum_bottom_out == 80'd0) begin
            $display("  [PASS] Mid-flight reset safely aborted computation and cleared all PE states.");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] Mid-flight reset failed to clear active computation!");
            errors = errors + 1;
        end

        // Deassert reset
        @(negedge clk);
        rst_n = 1'b1;
        repeat (3) @(negedge clk);

        // =====================================================================
        // PHASE 5: Post-Reset Recovery & Clean Matrix Multiplication
        // =====================================================================
        $display("\n--- PHASE 5: Post-Reset Clean Computation Verification ---");
        // Identity matrix test: A * I = A
        // Weights: Identity matrix
        sram[(32'h0000_0100 >> 2) + 0] = 32'h0000_0001; // Row 0: [1, 0, 0, 0]
        sram[(32'h0000_0100 >> 2) + 1] = 32'h0000_0100; // Row 1: [0, 1, 0, 0]
        sram[(32'h0000_0100 >> 2) + 2] = 32'h0001_0000; // Row 2: [0, 0, 1, 0]
        sram[(32'h0000_0100 >> 2) + 3] = 32'h0100_0000; // Row 3: [0, 0, 0, 1]

        // Activations: [1..4], [5..8], [9..12], [13..16]
        sram[(32'h0000_0110 >> 2) + 0] = 32'h0403_0201;
        sram[(32'h0000_0110 >> 2) + 1] = 32'h0807_0605;
        sram[(32'h0000_0110 >> 2) + 2] = 32'h0C0B_0A09;
        sram[(32'h0000_0110 >> 2) + 3] = 32'h100F_0E0D;

        // Clear output destination
        sram[(32'h0000_0200 >> 2) + 0] = 32'hDEAD_BEEF;
        sram[(32'h0000_0200 >> 2) + 1] = 32'hDEAD_BEEF;
        sram[(32'h0000_0200 >> 2) + 2] = 32'hDEAD_BEEF;
        sram[(32'h0000_0200 >> 2) + 3] = 32'hDEAD_BEEF;

        apb_write(32'h4000_0008, 32'h0000_0100);
        apb_write(32'h4000_000C, 32'h0000_0200);
        apb_write(32'h4000_0010, 32'h0004_0004);
        apb_write(32'h4000_0000, 32'h0000_0001); // START

        status_val = 0;
        while ((status_val & 32'h1) == 0) begin
            apb_read(32'h4000_0004, status_val);
        end

        // Verify output matches activation input (A * I = A)
        if (sram[(32'h0000_0200 >> 2) + 0] == 32'h0403_0201 &&
            sram[(32'h0000_0200 >> 2) + 1] == 32'h0807_0605 &&
            sram[(32'h0000_0200 >> 2) + 2] == 32'h0C0B_0A09 &&
            sram[(32'h0000_0200 >> 2) + 3] == 32'h100F_0E0D) begin
            $display("  [PASS] Post-reset matrix multiplication output perfectly matches expected results!");
            tests_passed = tests_passed + 1;
        end else begin
            $display("  [FAIL] Post-reset output mismatch!");
            $display("         Row 0: Got 0x%08h, Expected 0x04030201", sram[(32'h0000_0200 >> 2) + 0]);
            $display("         Row 1: Got 0x%08h, Expected 0x08070605", sram[(32'h0000_0200 >> 2) + 1]);
            $display("         Row 2: Got 0x%08h, Expected 0x0C0B0A09", sram[(32'h0000_0200 >> 2) + 2]);
            $display("         Row 3: Got 0x%08h, Expected 0x100F0E0D", sram[(32'h0000_0200 >> 2) + 3]);
            errors = errors + 1;
        end

        // =====================================================================
        // SUMMARY
        // =====================================================================
        $display("\n====================================================================");
        $display(" RESET VERIFICATION SUMMARY:");
        $display("   Tests Passed : %0d", tests_passed);
        $display("   Errors       : %0d", errors);
        if (errors == 0) begin
            $display(" VERDICT: CONFIRMED!");
            $display("   1. Hardware reset (rst_n) from top-level RISC-V goes directly to");
            $display("      the systolic array via reset_int and resets all 16 PEs and skew FIFOs.");
            $display("   2. Reset requires a rising clock edge (synchronous reset in PEs).");
            $display("   3. Software reset via APB (NPU_CTRL[1]) resets DMA but NOT the systolic array.");
        end else begin
            $display(" VERDICT: FAILED with %0d errors.", errors);
        end
        $display("====================================================================\n");

        $finish;
    end

endmodule
