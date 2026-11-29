`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_unpu_top
// Description:
//   Comprehensive full-system testbench for unpu_top:
//     - Emulates host processor configuring the uNPU via APB3 register bus
//     - Emulates unified SRAM memory system with native master bus
//     - Executes full end-to-end matrix multiplication flows:
//         * Test 1: Identity Matrix Test (C = A x I = A)
//         * Test 2: Standard Integer Matrix Multiplication (Unsigned UINT8)
//         * Test 3: Saturation Test (0xFF multiplied by 0xFF, carry & accumulator headroom)
//         * Test 4: Memory Wait-State Resilience (SRAM response delay = 2 cycles)
//         * Test 5: Firmware Signoff Test (Exact Page 8 C-code emulation at 0x1200)
//         * Test 6: Memory Map & NPU_CTRL R/W verification (0x00 R/W, 0x08, 0x0C, 0x10)
//     - Self-checking with golden model verification and detailed reporting
// ============================================================================

module tb_unpu_top;

    // Clock and Reset
    reg clk;
    reg rst_n;

    // APB3 Interface (Control Plane)
    reg        psel;
    reg        penable;
    reg        pwrite;
    reg [31:0] paddr;
    reg [31:0] pwdata;
    wire [31:0] prdata;
    wire        pready;
    wire        pslverr;

    // Native Master Interface to SRAM (Data Plane)
    wire [31:0] dma_addr;
    wire [31:0] dma_wdata;
    wire [3:0]  dma_wstrb;
    wire        dma_valid;
    reg  [31:0] dma_rdata;
    reg         dma_ready;

    // Test tracking
    integer errors = 0;
    integer tests_run = 0;

    // Configurable memory wait states
    integer mem_wait_cycles = 0;

    // Instantiate uNPU Top
    unpu_top u_dut (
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
        .dma_addr  (dma_addr),
        .dma_wdata (dma_wdata),
        .dma_rdata (dma_rdata),
        .dma_wstrb (dma_wstrb),
        .dma_valid (dma_valid),
        .dma_ready (dma_ready)
    );

    // 100 MHz Clock (10ns period)
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // -------------------------------------------------------------------------
    // SRAM Memory Model (2048 words = 8KB)
    // -------------------------------------------------------------------------
    reg [31:0] sram [0:2047];
    integer wait_cnt = 0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dma_ready <= 1'b0;
            dma_rdata <= 32'd0;
            wait_cnt  <= 0;
        end else begin
            dma_ready <= 1'b0;
            if (dma_valid && !dma_ready) begin
                if (wait_cnt < mem_wait_cycles) begin
                    wait_cnt <= wait_cnt + 1;
                end else begin
                    wait_cnt  <= 0;
                    dma_ready <= 1'b1;
                    if (|dma_wstrb) begin
                        // Memory Write
                        if (dma_wstrb[0]) sram[dma_addr[12:2]][7:0]   <= dma_wdata[7:0];
                        if (dma_wstrb[1]) sram[dma_addr[12:2]][15:8]  <= dma_wdata[15:8];
                        if (dma_wstrb[2]) sram[dma_addr[12:2]][23:16] <= dma_wdata[23:16];
                        if (dma_wstrb[3]) sram[dma_addr[12:2]][31:24] <= dma_wdata[31:24];
                    end else begin
                        // Memory Read
                        dma_rdata <= sram[dma_addr[12:2]];
                    end
                end
            end else begin
                wait_cnt <= 0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // APB Master Driver Tasks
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

    task wait_for_done;
        reg [31:0] status;
        integer timeout;
        begin
            timeout = 0;
            status  = 32'd0;
            while (!status[0] && timeout < 500) begin
                apb_read(32'h04, status); // Read NPU_STATUS (0x04)
                if (status[2]) begin
                    $display("[ERROR] NPU reported sticky ERROR status (0x%08h)!", status);
                    errors = errors + 1;
                    timeout = 500;
                end
                timeout = timeout + 1;
            end
            if (timeout >= 500) begin
                $display("[ERROR] NPU operation timed out waiting for DONE!");
                errors = errors + 1;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Golden Reference Model (Unsigned INT8 Multiplication & Saturation)
    // -------------------------------------------------------------------------
    reg [7:0] A_mat [0:3][0:3];
    reg [7:0] B_mat [0:3][0:3];
    reg [7:0] C_gold [0:3][0:3];

    function [7:0] sat_u8;
        input [31:0] val;
        begin
            if (val > 32'd255)
                sat_u8 = 8'hFF;       // Unsigned saturation clamp at 255
            else
                sat_u8 = val[7:0];    // In-range UINT8
        end
    endfunction

    task compute_golden;
        integer r, c, k;
        reg [31:0] acc;
        begin
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    acc = 0;
                    for (k = 0; k < 4; k = k + 1) begin
                        acc = acc + (A_mat[r][k] * B_mat[k][c]);
                    end
                    C_gold[r][c] = sat_u8(acc);
                end
            end
        end
    endtask

    // Load matrices into SRAM and configure/run uNPU using Frankenstein spec registers:
    //   0x08: DMA_SRC_ADDR (weights followed by activations)
    //   0x0C: DMA_DST_ADDR (outputs)
    //   0x10: MATRIX_CFG   (0x00040004 for 4x4)
    //   0x00: NPU_CTRL     (0x00000001 for START)
    task run_npu_matmul;
        input [8*48-1:0] test_name;
        input [31:0] src_addr;
        input [31:0] dst_addr;
        integer r, c;
        reg [31:0] word_val;
        reg [7:0]  got_byte;
        integer test_err_before;
        begin
            $display("--- Running: %0s ---", test_name);
            test_err_before = errors;

            // Compute software reference
            compute_golden;

            // Write matrix B (weights) into SRAM at src_addr + 0..15 (4 words)
            for (r = 0; r < 4; r = r + 1) begin
                word_val = {B_mat[r][3], B_mat[r][2], B_mat[r][1], B_mat[r][0]};
                sram[(src_addr >> 2) + r] = word_val;
            end

            // Write matrix A (activations) into SRAM at src_addr + 16..31 (4 words)
            for (r = 0; r < 4; r = r + 1) begin
                word_val = {A_mat[r][3], A_mat[r][2], A_mat[r][1], A_mat[r][0]};
                sram[((src_addr + 32'd16) >> 2) + r] = word_val;
            end

            // Clear destination in SRAM
            for (r = 0; r < 4; r = r + 1) begin
                sram[(dst_addr >> 2) + r] = 32'hDEAD_BEEF;
            end

            // Program CSRs via APB matching Frankenstein Memory Map:
            apb_write(32'h08, src_addr);        // 0x08: DMA_SRC_ADDR
            apb_write(32'h0C, dst_addr);        // 0x0C: DMA_DST_ADDR
            apb_write(32'h10, 32'h0004_0004);   // 0x10: MATRIX_CFG (4 rows, 4 cols)

            // Start NPU
            apb_write(32'h00, 32'h0000_0001);   // 0x00: NPU_CTRL: START

            // Wait for completion
            wait_for_done;

            // Verify result matrix in SRAM
            for (r = 0; r < 4; r = r + 1) begin
                word_val = sram[(dst_addr >> 2) + r];
                for (c = 0; c < 4; c = c + 1) begin
                    got_byte = word_val[c*8 +: 8];
                    if (got_byte !== C_gold[r][c]) begin
                        $display("  [MISMATCH] Row %0d Col %0d: Got 0x%02h (%0d), Expected 0x%02h (%0d)",
                                 r, c, got_byte, got_byte, C_gold[r][c], C_gold[r][c]);
                        errors = errors + 1;
                    end
                end
            end

            tests_run = tests_run + 1;
            if (errors == test_err_before)
                $display("[PASS] %0s completed successfully", test_name);
            else
                $display("[FAIL] %0s encountered mismatches!", test_name);
        end
    endtask

    // -------------------------------------------------------------------------
    // Main Test Sequence
    // -------------------------------------------------------------------------
    initial begin
        $display("==============================================================");
        $display(" Starting tb_unpu_top (Full System Integration Testbench)...");
        $display("==============================================================");

        // Reset system
        rst_n   = 1'b0;
        psel    = 1'b0;
        penable = 1'b0;
        pwrite  = 1'b0;
        paddr   = 32'd0;
        pwdata  = 32'd0;
        mem_wait_cycles = 0;
        repeat (5) @(negedge clk);
        rst_n   = 1'b1;
        repeat (3) @(negedge clk);

        // ---------------------------------------------------------------------
        // Test 1: Identity Matrix (B = I => C = A)
        // ---------------------------------------------------------------------
        begin : test1
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A_mat[r][c] = r * 4 + c + 1; // 1 to 16
                    B_mat[r][c] = (r == c) ? 8'd1 : 8'd0;
                end
            end
            run_npu_matmul("Test 1: The Identity Test (C = A x I)",
                           32'h0000_0100, 32'h0000_0300);
        end

        // ---------------------------------------------------------------------
        // Test 2: Standard Integer Matrix Multiplication
        // ---------------------------------------------------------------------
        begin : test2
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A_mat[r][c] = r + 1;     // rows: 1, 2, 3, 4
                    B_mat[r][c] = c + 1;     // cols: 1, 2, 3, 4
                end
            end
            run_npu_matmul("Test 2: Standard Matrix Multiplication",
                           32'h0000_0140, 32'h0000_0340);
        end

        // ---------------------------------------------------------------------
        // Test 3: The Saturation Test (0xFF multiplied by 0xFF)
        // PDF Spec Page 7: "Simulate the multiplication of a matrix of maximum
        // values (0xFF) by 0xFF to validate accumulator bit-widths and carry logic."
        //   Each element = 4 * (255 * 255) = 260,100 (0x3F804) > 255 => Clamps to 0xFF.
        // ---------------------------------------------------------------------
        begin : test3
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A_mat[r][c] = 8'hFF;
                    B_mat[r][c] = 8'hFF;
                end
            end
            run_npu_matmul("Test 3: The Saturation Test (0xFF x 0xFF)",
                           32'h0000_0180, 32'h0000_0380);
        end

        // ---------------------------------------------------------------------
        // Test 4: Memory Wait-State Resilience (SRAM response delay = 2 cycles)
        // ---------------------------------------------------------------------
        begin : test4
            integer r, c;
            mem_wait_cycles = 2; // 2 wait states per memory beat
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A_mat[r][c] = (r + 1) * 2;
                    B_mat[r][c] = (c == r) ? 8'd2 : 8'd0;
                end
            end
            run_npu_matmul("Test 4: Memory Wait States (2 cycles)",
                           32'h0000_01C0, 32'h0000_03C0);
            mem_wait_cycles = 0;
        end

        // ---------------------------------------------------------------------
        // Test 5: Firmware Signoff Test (Exact Page 8 C-code execution)
        // C Code from Project PDF Page 8:
        //   NPU_DMA_SRC_ADDR = 0x00001200;
        //   NPU_MATRIX_CFG = 0x00040004;
        //   NPU_CTRL_REG = 0x00000001;
        //   while ((NPU_STATUS_REG & 0x00000001) == 0) { }
        // ---------------------------------------------------------------------
        begin : test5_firmware
            integer r, c;
            reg [31:0] word_val;
            reg [7:0] got_byte;
            reg [31:0] status_val;
            integer test_err_before;
            test_err_before = errors;
            $display("--- Running: Test 5: System Firmware Signoff Test (Page 8) ---");

            // Setup input tensors in SRAM at 0x00001200
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A_mat[r][c] = r * 2 + c;
                    B_mat[r][c] = (r == c) ? 8'd3 : 8'd0;
                end
            end
            compute_golden;

            // Write weights at 0x00001200
            for (r = 0; r < 4; r = r + 1) begin
                word_val = {B_mat[r][3], B_mat[r][2], B_mat[r][1], B_mat[r][0]};
                sram[(32'h0000_1200 >> 2) + r] = word_val;
            end

            // Write activations at 0x00001210
            for (r = 0; r < 4; r = r + 1) begin
                word_val = {A_mat[r][3], A_mat[r][2], A_mat[r][1], A_mat[r][0]};
                sram[(32'h0000_1210 >> 2) + r] = word_val;
            end

            // Clear default destination (0x00001220 = src_addr + 32)
            for (r = 0; r < 4; r = r + 1) begin
                sram[(32'h0000_1220 >> 2) + r] = 32'hDEAD_BEEF;
            end

            // Exact C firmware sequence using Frankenstein SoC addresses:
            // (NPU aperture base: 0x4000_0000)
            // 1. Point the DMA to an array residing in SRAM (0x00001200)
            apb_write(32'h4000_0008, 32'h0000_1200); // NPU_DMA_SRC_ADDR (0x4000_0008)

            // 2. Set matrix configuration (4x4 matrix dimensions)
            apb_write(32'h4000_0010, 32'h0004_0004); // NPU_MATRIX_CFG (0x4000_0010)

            // 3. Write 0x01 to control register to initiate MAC array
            apb_write(32'h4000_0000, 32'h0000_0001); // NPU_CTRL_REG (0x4000_0000)

            // 4. Poll status register until DONE bit (bit 0) is asserted
            status_val = 32'd0;
            while ((status_val & 32'h0000_0001) == 0) begin
                apb_read(32'h4000_0004, status_val); // NPU_STATUS_REG (0x4000_0004)
            end

            // 5. Verify computed result at destination (0x00001220)
            for (r = 0; r < 4; r = r + 1) begin
                word_val = sram[(32'h0000_1220 >> 2) + r];
                for (c = 0; c < 4; c = c + 1) begin
                    got_byte = word_val[c*8 +: 8];
                    if (got_byte !== C_gold[r][c]) begin
                        $display("  [MISMATCH] Firmware Output Row %0d Col %0d: Got 0x%02h, Expected 0x%02h",
                                 r, c, got_byte, C_gold[r][c]);
                        errors = errors + 1;
                    end
                end
            end

            tests_run = tests_run + 1;
            if (errors == test_err_before)
                $display("[PASS] Test 5: System Firmware Signoff Test PASSED successfully (via 0x4000_xxxx)!");
            else
                $display("[FAIL] Test 5: System Firmware Signoff Test encountered mismatches!");
        end

        // ---------------------------------------------------------------------
        // Test 6: Memory Map & NPU_CTRL R/W Check (0x00, 0x08, 0x0C, 0x10)
        // ---------------------------------------------------------------------
        begin : test6_csr_check
            reg [31:0] rdata;
            integer test_err_before;
            test_err_before = errors;
            $display("--- Running: Test 6: Specification Memory Map and R/W Check ---");

            // Check 0x10: MATRIX_CFG (R/W)
            apb_read(32'h10, rdata);
            if (rdata !== 32'h0004_0004) begin
                $display("[FAIL] MATRIX_CFG (0x10) default mismatch! Read 0x%08h, Expected 0x00040004", rdata);
                errors = errors + 1;
            end

            // Check 0x08: DMA_SRC_ADDR (R/W)
            apb_read(32'h08, rdata);
            if (rdata !== 32'h0000_1200) begin
                $display("[FAIL] DMA_SRC_ADDR (0x08) mismatch! Read 0x%08h, Expected 0x00001200", rdata);
                errors = errors + 1;
            end

            // Check 0x00: NPU_CTRL (R/W)
            apb_read(32'h00, rdata);
            if (rdata !== 32'h0000_0000) begin
                $display("[FAIL] NPU_CTRL (0x00) should be 0 after completion! Read 0x%08h", rdata);
                errors = errors + 1;
            end

            tests_run = tests_run + 1;
            if (errors == test_err_before)
                $display("[PASS] Test 6: Specification Memory Map & R/W checks PASSED!");
            else
                $display("[FAIL] Test 6: Memory Map check failed!");
        end

        // ---------------------------------------------------------------------
        // Test 7: SoC Macro Address Isolation & Protection (FPGA, RFID, Unmapped)
        // ---------------------------------------------------------------------
        begin : test7_isolation_check
            integer test_err_before;
            test_err_before = errors;
            $display("--- Running: Test 7: SoC Macro Address Isolation & Protection ---");

            // 7A: Write to FPGA Macro Address (0x4001_0008) must assert pslverr
            @(negedge clk);
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 32'h4001_0008; pwdata = 32'hA5A5_A5A5;
            @(negedge clk);
            penable = 1'b1;
            #1;
            if (pslverr !== 1'b1) begin
                $display("[FAIL] Test 7A: FPGA macro address (0x4001_0008) did not assert pslverr!");
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 7A: FPGA macro address correctly rejected with pslverr");
            end
            @(negedge clk);
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;

            // 7B: Write to RFID/Crypto Macro Address (0x4002_0008) must assert pslverr
            @(negedge clk);
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 32'h4002_0008; pwdata = 32'h5A5A_5A5A;
            @(negedge clk);
            penable = 1'b1;
            #1;
            if (pslverr !== 1'b1) begin
                $display("[FAIL] Test 7B: RFID macro address (0x4002_0008) did not assert pslverr!");
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 7B: RFID macro address correctly rejected with pslverr");
            end
            @(negedge clk);
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;

            // 7C: Write to unmapped offset in uNPU 4KB aperture (0x4000_0020) must NOT alias to 0x00
            @(negedge clk);
            psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = 32'h4000_0020; pwdata = 32'h0000_0001;
            @(negedge clk);
            penable = 1'b1;
            #1;
            if (pslverr !== 1'b1) begin
                $display("[FAIL] Test 7C: Unmapped 4KB aperture offset (0x4000_0020) did not assert pslverr!");
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 7C: Unmapped 4KB aperture offset correctly rejected without aliasing");
            end
            @(negedge clk);
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;

            tests_run = tests_run + 1;
        end

        // ---------------------------------------------------------------------
        // Test 8: Native SRAM Bus Address Range & Protocol Protection
        // ---------------------------------------------------------------------
        begin : test8_native_sram_check
            reg [31:0] status_val;
            integer test_err_before;
            test_err_before = errors;
            $display("--- Running: Test 8: Native SRAM Bus Range & Protocol Protection ---");

            // Attempt to point DMA to FPGA space (0x4001_0000)
            apb_write(32'h4000_0008, 32'h4001_0000); // Invalid SRAM address
            apb_write(32'h4000_0000, 32'h0000_0001); // Trigger START
            @(negedge clk);
            #1;
            apb_read(32'h4000_0004, status_val);

            // Verify sticky ERROR bit (bit 2) is asserted and dma_valid is 0
            if (status_val[2] !== 1'b1 || dma_valid !== 1'b0) begin
                $display("[FAIL] Test 8: Illegal SRAM address did not trigger ERROR or leaked dma_valid! status=0x%08h valid=%b",
                         status_val, dma_valid);
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 8: Native SRAM bus safely protected from illegal peripheral address (0x4001_0000)");
            end

            // Clear sticky error via soft reset
            apb_write(32'h4000_0000, 32'h0000_0002); // Soft reset
            @(negedge clk);
            apb_read(32'h4000_0004, status_val);
            if (status_val[2] !== 1'b0) begin
                $display("[FAIL] Test 8: Soft reset failed to clear sticky error!");
                errors = errors + 1;
            end

            tests_run = tests_run + 1;
        end

        // ---------------------------------------------------------------------
        // Test 9: Top-Level Reset Propagation to Systolic Array (PE Array)
        // ---------------------------------------------------------------------
        begin : test9_reset_propagation
            integer test_err_before;
            test_err_before = errors;
            $display("--- Running: Test 9: Top-Level Reset Propagation to Systolic Array ---");

            // Verify PEs currently hold weights from previous tests
            if (u_dut.u_pe_array.g_row[0].g_col[0].pe_inst.weight === 8'd0) begin
                $display("  [INFO] Reloading weights to test reset clearance...");
                // Run a quick matmul to populate weights
                A_mat[0][0] = 8'd2; B_mat[0][0] = 8'd7;
                run_npu_matmul("Pre-Reset Seed", 32'h0000_0100, 32'h0000_0300);
            end

            $display("  [CHECK] Pre-reset sample PE[0][0].weight = 0x%02h",
                     u_dut.u_pe_array.g_row[0].g_col[0].pe_inst.weight);

            // 9A: Test Software Reset via APB (NPU_CTRL bit 1)
            apb_write(32'h4000_0000, 32'h0000_0002); // Soft reset
            @(negedge clk);
            if (u_dut.u_pe_array.g_row[0].g_col[0].pe_inst.weight !== 8'd0) begin
                $display("[FAIL] Test 9A: APB Soft Reset (NPU_CTRL[1]) did not reset PE weight!");
                errors = errors + 1;
            end else begin
                $display("  [PASS] Test 9A: APB Soft Reset (NPU_CTRL[1]) successfully reset PE weight to 0");
            end

            // Re-seed weights for Test 9B (Hardware Reset)
            A_mat[0][0] = 8'd3; B_mat[0][0] = 8'd5;
            run_npu_matmul("Pre-Hardware-Reset Seed", 32'h0000_0100, 32'h0000_0300);

            // 9B: Test Hardware Reset (rst_n = 0) from Top Level
            @(negedge clk);
            rst_n = 1'b0;

            #1; // Combinational check
            if (u_dut.reset_int !== 1'b1 || u_dut.u_pe_array.reset !== 1'b1) begin
                $display("[FAIL] Test 9B: Top-level rst_n did not propagate to u_pe_array.reset!");
                errors = errors + 1;
            end else begin
                $display("  [PASS] Top-level rst_n combinational inversion reaches u_pe_array.reset (reset = 1)");
            end

            // Clock rising edge for synchronous PE reset
            @(posedge clk);
            #1;
            if (u_dut.u_pe_array.g_row[0].g_col[0].pe_inst.weight !== 8'd0 ||
                u_dut.u_pe_array.g_row[0].g_col[0].pe_inst.act_out !== 8'd0 ||
                u_dut.u_pe_array.g_row[0].g_col[0].pe_inst.psum_out !== 20'd0 ||
                u_dut.u_pe_array.psum_bottom_out !== 80'd0) begin
                $display("[FAIL] Test 9B: PE registers did not clear to zero on posedge clk with rst_n=0!");
                errors = errors + 1;
            end else begin
                $display("  [PASS] ALL PE internal registers (weight, act_out, psum_out) cleanly reset to 0!");
            end

            // Release reset
            @(negedge clk);
            rst_n = 1'b1;
            repeat (3) @(negedge clk);

            tests_run = tests_run + 1;
            if (errors == test_err_before)
                $display("[PASS] Test 9: Top-level reset propagation verified successfully!");
            else
                $display("[FAIL] Test 9: Top-level reset verification encountered errors!");
        end

        // ---------------------------------------------------------------------
        // Final Summary
        // ---------------------------------------------------------------------
        $display("==============================================================");
        if (errors == 0) begin
            $display(" RESULT: ALL %0d TOP-LEVEL SYSTEM TESTS PASSED SUCCESSFULLY!", tests_run);
        end else begin
            $display(" RESULT: %0d ERRORS detected in top-level system verification!", errors);
        end
        $display("==============================================================");

        $finish;
    end

endmodule
