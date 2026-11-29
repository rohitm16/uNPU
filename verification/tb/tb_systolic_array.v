// =============================================================================
// tb_systolic_array.v
// Self-checking testbench for systolic_array (weight-stationary, N x N)
//
// What it does
//   For each test it:
//     1. Fills A (NUM_ROWS x N) and B (N x N) with test data
//     2. Computes the golden result  C = A x B  in behavioural code
//     3. Loads B into the array, one row per cycle (weight_load / weight_row_sel)
//     4. Streams the rows of A into act_col_in, one row per cycle
//        (pre-skewed inside this testbench when SKEW_EN = 0)
//     5. Checks psum_bottom_out (and optionally every PE's psum, via
//        psum_array_out) EVERY cycle against the expected value
//
// Output timing being checked (t = index of the A row / output row)
//     A row t is presented at cycle t (row 0 edge), so:
//       C[t][c]  appears on psum_bottom_out column c after clock edge
//                k = t + (N-1) + c            -> columns are skewed by c cycles
//       PE[r][c] holds the partial sum of row t through PE row r
//                after clock edge k = t + r + c
//     Whenever no valid row is in flight the expected value is 0, so the
//     testbench also catches stray/garbage data and wrong skew.
//
// Run examples
//   Icarus Verilog:
//     iverilog -g2005-sv -o sim tb_systolic_array.v systolic_array.v
//     vvp sim
//   Other configs:
//     iverilog -g2005-sv -P tb_systolic_array.N=8 -P tb_systolic_array.SKEW_EN=0 \
//              -o sim tb_systolic_array.v systolic_array.v && vvp sim
//   (systolic_array.v must contain both systolic_array and PE modules)
//
// Notes
//   - All values are UNSIGNED (the PE uses unsigned multiply-accumulate).
//   - PSUM_W default (2*DATA_W+4) is enough for N <= 16 with 8-bit data.
// =============================================================================

`timescale 1ns/1ps

module tb_systolic_array;

    // -------------------------------------------------------------------------
    // Parameters (override from the command line / simulator)
    // -------------------------------------------------------------------------
    parameter N              = 4;
    parameter DATA_W         = 8;
    parameter PSUM_W         = DATA_W * 2 + 4;
    parameter SKEW_EN        = 1;      // must match how the DUT is configured
    parameter NUM_ROWS       = 8;      // rows of A streamed per test (>= 1)
    parameter NUM_RANDOM     = 20;     // number of random tests
    parameter CHECK_INTERNAL = 1;      // 1: also check psum_array_out (every PE)
    parameter MAX_PRINT      = 20;     // max mismatch messages printed per test
    parameter CLK_PERIOD     = 10;

    localparam SEL_W        = ($clog2(N) > 0) ? $clog2(N) : 1;
    localparam TOTAL_CYCLES = NUM_ROWS + 2*N;   // stream + drain

    // -------------------------------------------------------------------------
    // DUT signals
    // -------------------------------------------------------------------------
    reg                       clk;
    reg                       reset;
    reg                       weight_load;
    reg  [SEL_W-1:0]          weight_row_sel;
    reg  [N*DATA_W-1:0]       weight_data;
    reg  [N*DATA_W-1:0]       act_col_in;
    wire [N*PSUM_W-1:0]       psum_bottom_out;
    wire [N*N*PSUM_W-1:0]     psum_array_out;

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

    // -------------------------------------------------------------------------
    // Clock
    // -------------------------------------------------------------------------
    initial clk = 1'b0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // -------------------------------------------------------------------------
    // Test data and bookkeeping
    // -------------------------------------------------------------------------
    reg [DATA_W-1:0] A     [0:NUM_ROWS-1][0:N-1];
    reg [DATA_W-1:0] B     [0:N-1][0:N-1];
    reg [PSUM_W-1:0] C_exp [0:NUM_ROWS-1][0:N-1];

    integer errors;          // mismatches in the current test
    integer total_errors;    // mismatches over all tests
    integer tests_run;
    integer tests_failed;
    integer seed;
    integer i_rnd;

    // -------------------------------------------------------------------------
    // Waveform dump (optional)
    // -------------------------------------------------------------------------
    initial begin
        $dumpfile("tb_systolic_array.vcd");
        $dumpvars(0, tb_systolic_array);
    end

    // -------------------------------------------------------------------------
    // Watchdog
    // -------------------------------------------------------------------------
    initial begin
        #(CLK_PERIOD * 2000000);
        $display("[TIMEOUT] simulation did not finish");
        $finish;
    end

    // =========================================================================
    // Tasks
    // =========================================================================

    // Golden model: C_exp = A x B  (truncated to PSUM_W like the hardware)
    task compute_expected;
        integer i, j, k;
        reg [PSUM_W-1:0] acc;
        begin
            for (i = 0; i < NUM_ROWS; i = i + 1) begin
                for (j = 0; j < N; j = j + 1) begin
                    acc = {PSUM_W{1'b0}};
                    for (k = 0; k < N; k = k + 1)
                        acc = acc + A[i][k] * B[k][j];
                    C_exp[i][j] = acc;
                end
            end
        end
    endtask

    // Apply reset (ends aligned to a falling clock edge)
    task do_reset;
        begin
            reset          = 1'b1;
            weight_load    = 1'b0;
            weight_row_sel = {SEL_W{1'b0}};
            weight_data    = {N*DATA_W{1'b0}};
            act_col_in     = {N*DATA_W{1'b0}};
            repeat (3) @(negedge clk);
            reset = 1'b0;
            @(negedge clk);
        end
    endtask

    // Load B into the array, one row per cycle. Call right after a negedge.
    task load_weights;
        integer r, c;
        begin
            for (r = 0; r < N; r = r + 1) begin
                weight_load    = 1'b1;
                weight_row_sel = r;
                for (c = 0; c < N; c = c + 1)
                    weight_data[c*DATA_W +: DATA_W] = B[r][c];
                @(negedge clk);
            end
            weight_load    = 1'b0;
            weight_row_sel = {SEL_W{1'b0}};
            weight_data    = {N*DATA_W{1'b0}};
        end
    endtask

    // Drive act_col_in for stream cycle `cyc`.
    //   SKEW_EN=1: row r gets A[cyc][r]        (DUT skews internally)
    //   SKEW_EN=0: row r gets A[cyc-r][r]      (skew done here)
    task drive_inputs;
        input integer cyc;
        integer r, s;
        begin
            act_col_in = {N*DATA_W{1'b0}};
            for (r = 0; r < N; r = r + 1) begin
                s = (SKEW_EN != 0) ? cyc : (cyc - r);
                if (s >= 0 && s < NUM_ROWS)
                    act_col_in[r*DATA_W +: DATA_W] = A[s][r];
            end
        end
    endtask

    // Compare DUT outputs after clock edge number `k`
    task check_cycle;
        input integer k;
        integer r, c, kk, t;
        reg [PSUM_W-1:0] exp_val;
        reg [PSUM_W-1:0] got_val;
        begin
            // ---- bottom edge: final results C[t][c] ------------------------
            for (c = 0; c < N; c = c + 1) begin
                t = k - (N-1) - c;
                if (t >= 0 && t < NUM_ROWS) exp_val = C_exp[t][c];
                else                        exp_val = {PSUM_W{1'b0}};
                got_val = psum_bottom_out[c*PSUM_W +: PSUM_W];
                if (got_val !== exp_val) begin
                    errors = errors + 1;
                    if (errors <= MAX_PRINT)
                        $display("  [MISMATCH] edge %0d  bottom col %0d (C[%0d][%0d]): got %0d, expected %0d",
                                 k, c, t, c, got_val, exp_val);
                end
            end

            // ---- every PE: partial sum through PE row r --------------------
            if (CHECK_INTERNAL != 0) begin
                for (r = 0; r < N; r = r + 1) begin
                    for (c = 0; c < N; c = c + 1) begin
                        t = k - r - c;
                        exp_val = {PSUM_W{1'b0}};
                        if (t >= 0 && t < NUM_ROWS) begin
                            for (kk = 0; kk <= r; kk = kk + 1)
                                exp_val = exp_val + A[t][kk] * B[kk][c];
                        end
                        got_val = psum_array_out[(r*N + c)*PSUM_W +: PSUM_W];
                        if (got_val !== exp_val) begin
                            errors = errors + 1;
                            if (errors <= MAX_PRINT)
                                $display("  [MISMATCH] edge %0d  PE[%0d][%0d] psum (row-sample %0d): got %0d, expected %0d",
                                         k, r, c, t, got_val, exp_val);
                        end
                    end
                end
            end
        end
    endtask

    // Run one complete test with whatever is currently in A and B
    task run_test;
        input [8*28-1:0] name;
        integer cyc;
        begin
            errors = 0;
            compute_expected;
            load_weights;

            for (cyc = 0; cyc < TOTAL_CYCLES; cyc = cyc + 1) begin
                drive_inputs(cyc);      // set inputs just after a negedge
                @(negedge clk);         // posedge #cyc has happened, outputs settled
                check_cycle(cyc);
            end
            act_col_in = {N*DATA_W{1'b0}};

            tests_run    = tests_run + 1;
            total_errors = total_errors + errors;
            if (errors == 0)
                $display("[PASS] %0s", name);
            else begin
                tests_failed = tests_failed + 1;
                $display("[FAIL] %0s  (%0d mismatches)", name, errors);
            end
        end
    endtask

    // ---- data generators ----------------------------------------------------
    task fill_A_random;
        integer i, j;
        begin
            for (i = 0; i < NUM_ROWS; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    A[i][j] = $random(seed);
        end
    endtask

    task fill_B_random;
        integer i, j;
        begin
            for (i = 0; i < N; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    B[i][j] = $random(seed);
        end
    endtask

    task fill_B_identity;
        integer i, j;
        begin
            for (i = 0; i < N; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    B[i][j] = (i == j) ? 1 : 0;
        end
    endtask

    task fill_A_const;
        input [DATA_W-1:0] v;
        integer i, j;
        begin
            for (i = 0; i < NUM_ROWS; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    A[i][j] = v;
        end
    endtask

    task fill_B_const;
        input [DATA_W-1:0] v;
        integer i, j;
        begin
            for (i = 0; i < N; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    B[i][j] = v;
        end
    endtask

    task fill_A_sequential;     // A[i][j] = i*N + j + 1
        integer i, j;
        begin
            for (i = 0; i < NUM_ROWS; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    A[i][j] = i*N + j + 1;
        end
    endtask

    task fill_B_sequential;     // B[i][j] = (i+1) * (j+2)
        integer i, j;
        begin
            for (i = 0; i < N; i = i + 1)
                for (j = 0; j < N; j = j + 1)
                    B[i][j] = (i + 1) * (j + 2);
        end
    endtask

    // =========================================================================
    // Main sequence
    // =========================================================================
    initial begin
        errors       = 0;
        total_errors = 0;
        tests_run    = 0;
        tests_failed = 0;
        seed         = 32'hC0FFEE;

        $display("==============================================================");
        $display(" systolic_array testbench : N=%0d DATA_W=%0d PSUM_W=%0d SKEW_EN=%0d",
                 N, DATA_W, PSUM_W, SKEW_EN);
        $display(" rows of A per test = %0d, random tests = %0d", NUM_ROWS, NUM_RANDOM);
        $display("==============================================================");

        do_reset;

        // 1. Identity weights: C must equal A
        fill_A_random;  fill_B_identity;
        run_test("identity weights (C = A)");

        // 2. All ones: every C element must equal N
        fill_A_const(1);  fill_B_const(1);
        run_test("all ones (C = N)");

        // 3. Sequential pattern (easy to eyeball in a waveform)
        fill_A_sequential;  fill_B_sequential;
        run_test("sequential pattern");

        // 4. Maximum values: largest possible partial sums (overflow check)
        fill_A_const({DATA_W{1'b1}});  fill_B_const({DATA_W{1'b1}});
        run_test("max values");

        // 5. Zero weights: all outputs must be 0
        fill_A_random;  fill_B_const(0);
        run_test("zero weights");

        // 6. Random tests (weights reloaded every time)
        for (i_rnd = 0; i_rnd < NUM_RANDOM; i_rnd = i_rnd + 1) begin
            fill_A_random;  fill_B_random;
            run_test("random A x random B");
        end

        // 7. Reset in the middle of operation, then run again
        do_reset;
        fill_A_random;  fill_B_random;
        run_test("after mid-run reset");

        // ---- summary --------------------------------------------------------
        $display("==============================================================");
        if (total_errors == 0)
            $display(" RESULT: ALL %0d TESTS PASSED", tests_run);
        else
            $display(" RESULT: %0d of %0d TESTS FAILED (%0d total mismatches)",
                     tests_failed, tests_run, total_errors);
        $display("==============================================================");
        $finish;
    end

endmodule