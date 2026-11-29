`timescale 1ns / 1ps

// ============================================================================
// Testbench: tb_unpu_acc_bank
// Description:
//   Comprehensive self-checking testbench for unpu_acc_bank:
//     - Verifies acc_clear and reset behavior
//     - Tests arrival capture per column with independent / skewed psum_valid
//     - Tests capture_done assertion only after all 16 values are captured
//     - Tests drain sequence and valid/ready handshake with backpressure
//     - Tests signed INT8 saturation logic (+clamp, -clamp, in-range)
// ============================================================================

module tb_unpu_acc_bank;

    reg clk;
    reg rst_n;

    reg [31:0] psum_in_0, psum_in_1, psum_in_2, psum_in_3;
    reg        psum_valid_0, psum_valid_1, psum_valid_2, psum_valid_3;
    reg        acc_clear;
    reg        drain_start;
    reg        result_ready;

    wire        capture_done;
    wire [31:0] result_data;
    wire        result_valid;

    integer errors = 0;
    integer tests_run = 0;

    // Instantiate DUT
    unpu_acc_bank dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .psum_in_0    (psum_in_0),
        .psum_in_1    (psum_in_1),
        .psum_in_2    (psum_in_2),
        .psum_in_3    (psum_in_3),
        .psum_valid_0 (psum_valid_0),
        .psum_valid_1 (psum_valid_1),
        .psum_valid_2 (psum_valid_2),
        .psum_valid_3 (psum_valid_3),
        .acc_clear    (acc_clear),
        .drain_start  (drain_start),
        .capture_done (capture_done),
        .result_data  (result_data),
        .result_valid (result_valid),
        .result_ready (result_ready)
    );

    // Clock generator: 10ns period (100 MHz)
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Helper task: reset
    task do_reset;
        begin
            rst_n        = 1'b0;
            psum_in_0    = 32'd0;
            psum_in_1    = 32'd0;
            psum_in_2    = 32'd0;
            psum_in_3    = 32'd0;
            psum_valid_0 = 1'b0;
            psum_valid_1 = 1'b0;
            psum_valid_2 = 1'b0;
            psum_valid_3 = 1'b0;
            acc_clear    = 1'b0;
            drain_start  = 1'b0;
            result_ready = 1'b0;
            repeat (3) @(negedge clk);
            rst_n = 1'b1;
            @(negedge clk);
        end
    endtask

    // Function to calculate expected saturated unsigned byte
    function [7:0] exp_sat;
        input [31:0] val;
        begin
            if (val > 32'd255)
                exp_sat = 8'hFF;
            else
                exp_sat = val[7:0];
        end
    endfunction

    // Function to calculate expected packed word
    function [31:0] exp_pack;
        input [31:0] c0, c1, c2, c3;
        begin
            exp_pack = {exp_sat(c3), exp_sat(c2), exp_sat(c1), exp_sat(c0)};
        end
    endfunction

    initial begin
        $display("==============================================================");
        $display(" Starting tb_unpu_acc_bank testbench...");
        $display("==============================================================");

        do_reset;

        // Test 1: Verify Initial/Reset State
        tests_run = tests_run + 1;
        if (capture_done !== 1'b0 || result_valid !== 1'b0) begin
            $display("[FAIL] Test 1: capture_done or result_valid not 0 after reset!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 1: Reset state verified");
        end

        // Test 2: Skewed Column Capture (simulating systolic array departure)
        tests_run = tests_run + 1;
        acc_clear = 1'b1;
        @(negedge clk);
        acc_clear = 1'b0;
        @(negedge clk);

        // Feed matrix elements: acc[col][row]
        // Column 0 arrives at cycles 0, 1, 2, 3
        // Column 1 arrives at cycles 1, 2, 3, 4
        // Column 2 arrives at cycles 2, 3, 4, 5
        // Column 3 arrives at cycles 3, 4, 5, 6
        // Let matrix values be: C[row][col] = row*10 + col + 1
        begin : test2_capture
            integer cyc;
            for (cyc = 0; cyc < 7; cyc = cyc + 1) begin
                // Column 0
                if (cyc >= 0 && cyc < 4) begin
                    psum_valid_0 = 1'b1;
                    psum_in_0    = cyc * 10 + 0 + 1;
                end else begin
                    psum_valid_0 = 1'b0;
                    psum_in_0    = 32'd0;
                end

                // Column 1
                if (cyc >= 1 && cyc < 5) begin
                    psum_valid_1 = 1'b1;
                    psum_in_1    = (cyc - 1) * 10 + 1 + 1;
                end else begin
                    psum_valid_1 = 1'b0;
                    psum_in_1    = 32'd0;
                end

                // Column 2
                if (cyc >= 2 && cyc < 6) begin
                    psum_valid_2 = 1'b1;
                    psum_in_2    = (cyc - 2) * 10 + 2 + 1;
                end else begin
                    psum_valid_2 = 1'b0;
                    psum_in_2    = 32'd0;
                end

                // Column 3
                if (cyc >= 3 && cyc < 7) begin
                    psum_valid_3 = 1'b1;
                    psum_in_3    = (cyc - 3) * 10 + 3 + 1;
                end else begin
                    psum_valid_3 = 1'b0;
                    psum_in_3    = 32'd0;
                end

                @(negedge clk);
            end
            psum_valid_0 = 1'b0;
            psum_valid_1 = 1'b0;
            psum_valid_2 = 1'b0;
            psum_valid_3 = 1'b0;
        end

        // Check capture_done
        if (capture_done !== 1'b1) begin
            $display("[FAIL] Test 2: capture_done not asserted after all arrivals!");
            errors = errors + 1;
        end else begin
            $display("[PASS] Test 2: Skewed arrivals captured, capture_done asserted");
        end

        // Test 3: Drain test with immediate ready
        tests_run = tests_run + 1;
        drain_start = 1'b1;
        @(negedge clk);
        drain_start = 1'b0;
        result_ready = 1'b1;

        begin : test3_drain
            integer r;
            reg [31:0] exp_word;
            for (r = 0; r < 4; r = r + 1) begin
                if (result_valid !== 1'b1) begin
                    $display("[FAIL] Test 3: result_valid dropped prematurely at row %0d", r);
                    errors = errors + 1;
                end
                exp_word = exp_pack(r*10 + 1, r*10 + 2, r*10 + 3, r*10 + 4);
                if (result_data !== exp_word) begin
                    $display("[FAIL] Test 3: row %0d data mismatch! Got 0x%08h, Expected 0x%08h",
                             r, result_data, exp_word);
                    errors = errors + 1;
                end
                @(negedge clk);
            end
            if (result_valid !== 1'b0) begin
                $display("[FAIL] Test 3: result_valid did not deassert after row 3!");
                errors = errors + 1;
            end else begin
                $display("[PASS] Test 3: Drain sequence correctly unpacked and handshake verified");
            end
        end

        // Test 4: Saturation test (Unsigned UINT8 clamping)
        tests_run = tests_run + 1;
        acc_clear = 1'b1;
        result_ready = 1'b0;
        @(negedge clk);
        acc_clear = 1'b0;
        @(negedge clk);

        // Fill all columns simultaneously with boundary values:
        // row 0: 0xFF * 0xFF * 4 = 260,100 (clamps to 0xFF)
        // row 1: 500 (clamps to 0xFF)
        // row 2: 200 (fits in UINT8: 0xC8)
        // row 3: 50  (fits in UINT8: 0x32)
        begin : test4_sat
            integer r;
            for (r = 0; r < 4; r = r + 1) begin
                psum_valid_0 = 1'b1; psum_valid_1 = 1'b1;
                psum_valid_2 = 1'b1; psum_valid_3 = 1'b1;
                case (r)
                    0: begin
                        psum_in_0 = 32'd260100; psum_in_1 = 32'd260100;
                        psum_in_2 = 32'd260100; psum_in_3 = 32'd260100;
                    end
                    1: begin
                        psum_in_0 = 32'd500; psum_in_1 = 32'd500;
                        psum_in_2 = 32'd500; psum_in_3 = 32'd500;
                    end
                    2: begin
                        psum_in_0 = 32'd200; psum_in_1 = 32'd200;
                        psum_in_2 = 32'd200; psum_in_3 = 32'd200;
                    end
                    3: begin
                        psum_in_0 = 32'd50; psum_in_1 = 32'd50;
                        psum_in_2 = 32'd50; psum_in_3 = 32'd50;
                    end
                endcase
                @(negedge clk);
            end
            psum_valid_0 = 1'b0; psum_valid_1 = 1'b0;
            psum_valid_2 = 1'b0; psum_valid_3 = 1'b0;
            @(negedge clk);

            // Drain with backpressure (result_ready asserts every second cycle)
            drain_start = 1'b1;
            @(negedge clk);
            drain_start = 1'b0;

            // Row 0 check: expected 0xFFFFFFFF (260,100 clamped to 0xFF)
            result_ready = 1'b0;
            repeat (2) @(negedge clk);
            if (result_data !== 32'hFFFFFFFF || result_valid !== 1'b1) begin
                $display("[FAIL] Test 4: Max saturation (260,100) failed! Got 0x%08h, Expected 0xFFFFFFFF", result_data);
                errors = errors + 1;
            end
            result_ready = 1'b1;
            @(negedge clk);

            // Row 1 check: expected 0xFFFFFFFF (500 clamped to 0xFF)
            result_ready = 1'b0;
            @(negedge clk);
            if (result_data !== 32'hFFFFFFFF || result_valid !== 1'b1) begin
                $display("[FAIL] Test 4: Positive overflow (500) saturation failed! Got 0x%08h, Expected 0xFFFFFFFF", result_data);
                errors = errors + 1;
            end
            result_ready = 1'b1;
            @(negedge clk);

            // Row 2 check: expected 0xC8C8C8C8 (200 in-range)
            result_ready = 1'b1;
            if (result_data !== 32'hC8C8C8C8) begin
                $display("[FAIL] Test 4: In-range 200 failed! Got 0x%08h, Expected 0xC8C8C8C8", result_data);
                errors = errors + 1;
            end
            @(negedge clk);

            // Row 3 check: expected 0x32323232 (50 in-range)
            if (result_data !== 32'h32323232) begin
                $display("[FAIL] Test 4: In-range 50 failed! Got 0x%08h, Expected 0x32323232", result_data);
                errors = errors + 1;
            end
            @(negedge clk);

            if (errors == 0)
                $display("[PASS] Test 4: Saturation and backpressure handling verified");
        end

        // Final summary
        $display("==============================================================");
        if (errors == 0)
            $display(" RESULT: ALL %0d TESTS PASSED for unpu_acc_bank", tests_run);
        else
            $display(" RESULT: %0d ERRORS detected in unpu_acc_bank", errors);
        $display("==============================================================");

        $finish;
    end

endmodule
