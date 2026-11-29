`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_pe_array_edge_cases
// Description:
//   Exhaustive edge-case testbench for unpu_pe_array / npu_pe_array:
//     - Edge Case 1: All Zeros (A=0, B=0, also A=0, B!=0 and A!=0, B=0)
//     - Edge Case 2: Max Stress (All elements 0xFF, testing max 20-bit headroom: 260,100)
//     - Edge Case 3: Dual Identity Tests:
//                      * C = A x I => C = A
//                      * C = I x B => C = B
//     - Edge Case 4: Single Impulse / One-hot Matrix (One single non-zero element)
//     - Edge Case 5: Orthogonal Checkerboards (A & B disjoint, product = 0)
//     - Edge Case 6: Continuous Back-to-Back Batches (Stream batch 1, immediately batch 2, no reset)
//     - Edge Case 7: In-Flight Reset & Rapid Recovery (Mid-cycle reset assertion)
//     - Edge Case 8: Weight Reload without Reset (Hot weight update)
//     - Edge Case 9: Long Matrix Streaming (M=16 rows through 4x4 array)
// ============================================================================

module tb_pe_array_edge_cases;

    localparam N       = 4;
    localparam DATA_W  = 8;
    localparam PSUM_W  = DATA_W * 2 + 4; // 20
    localparam SKEW_EN = 1;

    reg clk;
    reg reset;

    reg                        weight_load;
    reg [1:0]                  weight_row_sel;
    reg [N*DATA_W-1:0]         weight_data;
    reg [N*DATA_W-1:0]         act_col_in;
    wire [N*PSUM_W-1:0]        psum_bottom_out;
    wire [N*N*PSUM_W-1:0]      psum_array_out;

    integer errors = 0;
    integer tests_run = 0;

    // DUT Instantiation
    unpu_pe_array #(
        .N       (N),
        .DATA_W  (DATA_W),
        .PSUM_W  (PSUM_W),
        .SKEW_EN (SKEW_EN)
    ) dut (
        .clk             (clk),
        .reset           (reset),
        .weight_load     (weight_load),
        .weight_row_sel  (weight_row_sel),
        .weight_data     (weight_data),
        .act_col_in      (act_col_in),
        .psum_bottom_out (psum_bottom_out),
        .psum_array_out  (psum_array_out)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Dynamic Matrix Storage (supports up to M=32 rows)
    reg [DATA_W-1:0] A [0:31][0:3];
    reg [DATA_W-1:0] B [0:3][0:3];
    reg [PSUM_W-1:0] C_exp [0:31][0:3];

    task do_reset;
        begin
            reset          = 1'b1;
            weight_load    = 1'b0;
            weight_row_sel = 2'd0;
            weight_data    = 32'd0;
            act_col_in     = 32'd0;
            repeat (3) @(negedge clk);
            reset = 1'b0;
            @(negedge clk);
        end
    endtask

    task load_weights;
        integer r, c;
        begin
            for (r = 0; r < 4; r = r + 1) begin
                weight_load    = 1'b1;
                weight_row_sel = r;
                for (c = 0; c < 4; c = c + 1)
                    weight_data[c*8 +: 8] = B[r][c];
                @(negedge clk);
            end
            weight_load    = 1'b0;
            weight_row_sel = 2'd0;
            weight_data    = 32'd0;
        end
    endtask

    task compute_expected;
        input integer num_rows;
        integer i, j, k;
        reg [PSUM_W-1:0] sum;
        begin
            for (i = 0; i < num_rows; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1) begin
                    sum = 0;
                    for (k = 0; k < 4; k = k + 1)
                        sum = sum + (A[i][k] * B[k][j]);
                    C_exp[i][j] = sum;
                end
            end
        end
    endtask

    task stream_and_check;
        input [8*48-1:0] test_name;
        input integer num_rows;
        integer cyc, c, t;
        integer total_cycles;
        reg [PSUM_W-1:0] got_val;
        integer local_err;
        begin
            local_err = 0;
            compute_expected(num_rows);
            load_weights;

            total_cycles = num_rows + 4 + 3; // stream + latency + column skew
            for (cyc = 0; cyc < total_cycles; cyc = cyc + 1) begin
                if (cyc < num_rows) begin
                    for (c = 0; c < 4; c = c + 1)
                        act_col_in[c*8 +: 8] = A[cyc][c];
                end else begin
                    act_col_in = 32'd0;
                end

                @(negedge clk);

                // Column c arrival at cyc = t + (N-1) + c = t + 3 + c
                for (c = 0; c < 4; c = c + 1) begin
                    t = cyc - 3 - c;
                    if (t >= 0 && t < num_rows) begin
                        got_val = psum_bottom_out[c*PSUM_W +: PSUM_W];
                        if (got_val !== C_exp[t][c]) begin
                            $display("  [MISMATCH] %0s | Row %0d Col %0d: Got %0d (0x%05h), Expected %0d (0x%05h)",
                                     test_name, t, c, got_val, got_val, C_exp[t][c], C_exp[t][c]);
                            errors = errors + 1;
                            local_err = local_err + 1;
                        end
                    end
                end
            end
            tests_run = tests_run + 1;
            if (local_err == 0)
                $display("[PASS] %0s", test_name);
            else
                $display("[FAIL] %0s (%0d mismatches)", test_name, local_err);
        end
    endtask

    initial begin
        $display("==============================================================");
        $display(" Starting Exhaustive Edge-Case Verification for npu_pe_array");
        $display("==============================================================");

        do_reset;

        // ---------------------------------------------------------------------
        // Edge Case 1: All Zeros (A=0, B=0)
        // ---------------------------------------------------------------------
        begin : ec1
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'd0;
                    B[r][c] = 8'd0;
                end
            end
            stream_and_check("Edge Case 1a: All Zeros (A=0, B=0)", 4);

            // A!=0, B=0
            for (r = 0; r < 4; r = r + 1)
                for (c = 0; c < 4; c = c + 1)
                    A[r][c] = 8'hAA;
            stream_and_check("Edge Case 1b: Zero Weights (A!=0, B=0)", 4);

            // A=0, B!=0
            for (r = 0; r < 4; r = r + 1)
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'd0;
                    B[r][c] = 8'h55;
                end
            stream_and_check("Edge Case 1c: Zero Activations (A=0, B!=0)", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 2: Maximum Value Stress (0xFF * 0xFF * 4 = 260,100)
        // ---------------------------------------------------------------------
        begin : ec2
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'hFF; // 255
                    B[r][c] = 8'hFF; // 255
                end
            end
            stream_and_check("Edge Case 2: Max Stress (0xFF * 0xFF * 4 = 260,100)", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 3: Dual Identity Tests
        // ---------------------------------------------------------------------
        begin : ec3
            integer r, c;
            // C = A * I = A
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = r * 16 + c + 7;
                    B[r][c] = (r == c) ? 8'd1 : 8'd0;
                end
            end
            stream_and_check("Edge Case 3a: Right Identity (C = A x I)", 4);

            // C = I * B = B
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = (r == c) ? 8'd1 : 8'd0;
                    B[r][c] = r * 30 + c + 3;
                end
            end
            stream_and_check("Edge Case 3b: Left Identity (C = I x B)", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 4: Single Impulse (Single non-zero element in A and B)
        // ---------------------------------------------------------------------
        begin : ec4
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'd0;
                    B[r][c] = 8'd0;
                end
            end
            A[2][1] = 8'd42; // Row 2, Col 1
            B[1][3] = 8'd10; // Row 1, Col 3
            // Result should only have non-zero at C[2][3] = 42 * 10 = 420
            stream_and_check("Edge Case 4: Single Impulse Element (C[2][3]=420)", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 5: Orthogonal Checkerboards (Disjoint non-zeros, C = 0)
        // ---------------------------------------------------------------------
        begin : ec5
            integer r, c;
            // A has non-zeros only at even column indices (k=0, 2)
            // B has non-zeros only at odd row indices (k=1, 3)
            // Since sum is over k: A[r][k] * B[k][c] is always (val * 0) or (0 * val) = 0!
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = (c % 2 == 0) ? 8'd77 : 8'd0;
                    B[r][c] = (r % 2 == 1) ? 8'd99 : 8'd0;
                end
            end
            stream_and_check("Edge Case 5: Orthogonal Matrices (Product = 0)", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 6: Back-to-Back Consecutive Computations (No Reset Between)
        // ---------------------------------------------------------------------
        begin : ec6
            integer r, c;
            // Batch 1
            for (r = 0; r < 4; r = r + 1)
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'd3;
                    B[r][c] = 8'd5;
                end
            stream_and_check("Edge Case 6a: Back-to-back Batch 1 (No Reset)", 4);

            // Batch 2 immediately following without any reset
            for (r = 0; r < 4; r = r + 1)
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'd7;
                    B[r][c] = 8'd2;
                end
            stream_and_check("Edge Case 6b: Back-to-back Batch 2 (No Reset)", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 7: Mid-Flight Reset & Clean Recovery
        // ---------------------------------------------------------------------
        begin : ec7
            integer cyc;
            // Start streaming data
            for (cyc = 0; cyc < 3; cyc = cyc + 1) begin
                act_col_in = 32'hFFFF_FFFF;
                @(negedge clk);
            end
            // Assert reset right in the middle of active calculation
            reset = 1'b1;
            repeat (2) @(negedge clk);
            reset = 1'b0;
            @(negedge clk);

            // Check that all outputs are immediately zeroed
            if (psum_bottom_out !== 80'd0) begin
                $display("[FAIL] Edge Case 7: psum_bottom_out not zero after mid-flight reset!");
                errors = errors + 1;
            end else begin
                $display("[PASS] Edge Case 7a: Mid-flight reset correctly clears all registers");
            end

            // Run a clean test right after the recovery
            for (cyc = 0; cyc < 4; cyc = cyc + 1) begin
                A[cyc][0] = 1; A[cyc][1] = 2; A[cyc][2] = 3; A[cyc][3] = 4;
                B[cyc][0] = 1; B[cyc][1] = 0; B[cyc][2] = 0; B[cyc][3] = 0;
            end
            stream_and_check("Edge Case 7b: Post-Reset Clean Computation", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 8: Weight Reload without Reset (Hot Weight Swap)
        // ---------------------------------------------------------------------
        begin : ec8
            integer r, c;
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1) begin
                    A[r][c] = 8'd10;
                    B[r][c] = 8'd1;
                end
            end
            stream_and_check("Edge Case 8a: Initial Weights B=1", 4);

            // Overwrite weights to B=4 without touching reset
            for (r = 0; r < 4; r = r + 1)
                for (c = 0; c < 4; c = c + 1)
                    B[r][c] = 8'd4;
            stream_and_check("Edge Case 8b: Hot-Reloaded Weights B=4", 4);
        end

        // ---------------------------------------------------------------------
        // Edge Case 9: Long Matrix Streaming (M = 16 rows through 4x4 array)
        // ---------------------------------------------------------------------
        begin : ec9
            integer r, c;
            for (r = 0; r < 16; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1)
                    A[r][c] = (r + 1) * (c + 1);
            end
            for (r = 0; r < 4; r = r + 1) begin
                for (c = 0; c < 4; c = c + 1)
                    B[r][c] = (r == c) ? 8'd2 : 8'd1;
            end
            stream_and_check("Edge Case 9: Long Matrix Streaming (16x4 x 4x4)", 16);
        end

        // ---------------------------------------------------------------------
        // Summary
        // ---------------------------------------------------------------------
        $display("==============================================================");
        if (errors == 0)
            $display(" RESULT: ALL %0d EXHAUSTIVE EDGE-CASE TESTS PASSED!", tests_run);
        else
            $display(" RESULT: %0d ERRORS detected across edge-case testing!", errors);
        $display("==============================================================");

        $finish;
    end

endmodule
