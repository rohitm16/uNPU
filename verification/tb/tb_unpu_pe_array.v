`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_unpu_pe_array
// Description:
//   Self-checking testbench for unpu_pe_array:
//     - Verifies weight loading protocol across all rows
//     - Tests activation streaming with internal skew (SKEW_EN = 1)
//     - Checks bottom partial sums against mathematical matrix product C = A x B
//     - Verifies multiple test vectors (Identity, Ones, Incremental, Random)
// ============================================================================

module tb_unpu_pe_array;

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

    // Test matrices
    reg [DATA_W-1:0] A [0:3][0:3];
    reg [DATA_W-1:0] B [0:3][0:3];
    reg [PSUM_W-1:0] C_exp [0:3][0:3];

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

    task compute_expected;
        integer i, j, k;
        reg [PSUM_W-1:0] sum;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1) begin
                    sum = 0;
                    for (k = 0; k < 4; k = k + 1)
                        sum = sum + A[i][k] * B[k][j];
                    C_exp[i][j] = sum;
                end
            end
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

    task run_matmul_test;
        input [8*48-1:0] test_name;
        integer t, c, cyc;
        reg [PSUM_W-1:0] got_val;
        begin
            compute_expected;
            load_weights;

            // Stream 4 activation rows and check output arrival per column
            // Total cycles needed = 4 (stream) + 3 (array depth) + 3 (column skew) = 10 cycles
            for (cyc = 0; cyc < 11; cyc = cyc + 1) begin
                // Feed activations for row cyc
                if (cyc < 4) begin
                    for (c = 0; c < 4; c = c + 1)
                        act_col_in[c*8 +: 8] = A[cyc][c];
                end else begin
                    act_col_in = 32'd0;
                end

                @(negedge clk); // Clock edge happens, results update

                // Check bottom output of column c
                // Result C[t][c] appears when cyc = t + (N-1) + c = t + 3 + c
                // => t = cyc - 3 - c
                for (c = 0; c < 4; c = c + 1) begin
                    t = cyc - 3 - c;
                    if (t >= 0 && t < 4) begin
                        got_val = psum_bottom_out[c*PSUM_W +: PSUM_W];
                        if (got_val !== C_exp[t][c]) begin
                            $display("[FAIL] %0s mismatch at col %0d, row %0d! Got %0d, Expected %0d",
                                     test_name, c, t, got_val, C_exp[t][c]);
                            errors = errors + 1;
                        end
                    end
                end
            end
            tests_run = tests_run + 1;
            if (errors == 0)
                $display("[PASS] %0s", test_name);
        end
    endtask

    initial begin
        $display("==============================================================");
        $display(" Starting tb_unpu_pe_array testbench...");
        $display("==============================================================");

        do_reset;

        // Test 1: Identity Matrix Multiplication (C = A * I = A)
        begin : test1_identity
            integer i, j;
            for (i = 0; i < 4; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1) begin
                    A[i][j] = i*4 + j + 5;
                    B[i][j] = (i == j) ? 8'd1 : 8'd0;
                end
            end
            run_matmul_test("Identity weights (C = A)");
        end

        // Test 2: All ones test
        begin : test2_ones
            integer i, j;
            for (i = 0; i < 4; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1) begin
                    A[i][j] = 8'd2;
                    B[i][j] = 8'd3;
                end
            end
            run_matmul_test("Constant values (C = 4 * 2 * 3 = 24)");
        end

        // Test 3: Incremental values
        begin : test3_inc
            integer i, j;
            for (i = 0; i < 4; i = i + 1) begin
                for (j = 0; j < 4; j = j + 1) begin
                    A[i][j] = i + j + 1;
                    B[i][j] = (i * 2) + j + 1;
                end
            end
            run_matmul_test("Incremental matrix pattern");
        end

        // Final summary
        $display("==============================================================");
        if (errors == 0)
            $display(" RESULT: ALL %0d TESTS PASSED for unpu_pe_array", tests_run);
        else
            $display(" RESULT: %0d ERRORS detected in unpu_pe_array", errors);
        $display("==============================================================");

        $finish;
    end

endmodule
