// ============================================================================
// Module:  unpu_acc_bank  (V4-FIX - valid-driven capture, no open-loop timing)
// Project: uNPU - Micro Neural Processing Unit (180nm Hard Macro)
//
// CHANGES vs V3 (tagged // FIX(...) in the code):
//   FIX(bug3): capture is now CLOSED-LOOP. V3 armed a master counter at
//     acc_clear (operation START - during the weight load!) and captured at
//     fixed cycle offsets, so it filled with zeros and disarmed before the
//     real psums existed. Now each column simply counts its own psum VALID
//     strobes (new inputs psum_valid_0..3 from the PE array): the r-th valid
//     on column c IS C[r][c] by construction, so it is written to acc[c][r]
//     - capture doubles as the de-skew (arrival index = row address).
//   FIX(bug3b): new output `capture_done` (all 16 cells captured). The DMA
//     waits on this instead of a fixed timer before draining.
//   Saturation/packing and the drain handshake are kept from V3 (they were
//     correct); the drain now only ever starts on a full matrix.
// ============================================================================

`timescale 1ns / 1ps

module unpu_acc_bank (
    input  wire        clk,
    input  wire        rst_n,

    // ?? Partial sums from PE array bottom row ???????????????????????????
    input  wire [31:0] psum_in_0,     // Column 0
    input  wire [31:0] psum_in_1,     // Column 1
    input  wire [31:0] psum_in_2,     // Column 2
    input  wire [31:0] psum_in_3,     // Column 3

    // ?? FIX(bug3): per-column valid strobes from the PE array ???????????
    input  wire        psum_valid_0,
    input  wire        psum_valid_1,
    input  wire        psum_valid_2,
    input  wire        psum_valid_3,

    // ?? Control from DMA ????????????????????????????????????????????????
    input  wire        acc_clear,
    input  wire        drain_start,

    // ?? FIX(bug3b): completion flag to the DMA ??????????????????????????
    output wire        capture_done,

    // ?? Result output (valid/ready handshake) ???????????????????????????
    output reg  [31:0] result_data,
    output reg         result_valid,
    input  wire        result_ready
);

// ????????????????????????????????????????????????????????????????????????
//  Accumulator Storage: 4 columns ? 4 M-rows ? 32-bit
// ????????????????????????????????????????????????????????????????????????
reg [31:0] acc [0:3][0:3];   // acc[col][m_row]

// ????????????????????????????????????????????????????????????????????????
//  FIX(bug3): per-column arrival counting - capture IS the de-skew.
//    The 1st valid on column c is C[0][c], the 2nd is C[1][c], ... so the
//    write address is simply the arrival count. No master timer, no fixed
//    start offsets; correct under any activation timing (SRAM wait states
//    only stretch the schedule, never break it).
// ????????????????????????????????????????????????????????????????????????
reg [1:0] col_cnt  [0:3];     // arrivals captured per column (0..3)
reg       col_done[0:3];     // column finished (4 captured)

wire [31:0] psum_in [0:3];
wire        psum_val [0:3];
assign psum_in[0]  = psum_in_0;   assign psum_val[0] = psum_valid_0;
assign psum_in[1]  = psum_in_1;   assign psum_val[1] = psum_valid_1;
assign psum_in[2]  = psum_in_2;   assign psum_val[2] = psum_valid_2;
assign psum_in[3]  = psum_in_3;   assign psum_val[3] = psum_valid_3;

assign capture_done = col_done[0] & col_done[1] & col_done[2] & col_done[3];

integer ci;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        for (ci = 0; ci < 4; ci = ci + 1) begin
            col_cnt[ci]   <= 2'd0;
            col_done[ci]  <= 1'b0;
        end
    end else if (acc_clear) begin
        for (ci = 0; ci < 4; ci = ci + 1) begin
            col_cnt[ci]   <= 2'd0;
            col_done[ci]  <= 1'b0;
        end
    end else begin
        for (ci = 0; ci < 4; ci = ci + 1) begin
            if (psum_val[ci] && !col_done[ci]) begin
                acc[ci][col_cnt[ci]] <= psum_in[ci];   // r-th arrival = row r
                if (col_cnt[ci] == 2'd3)
                    col_done[ci] <= 1'b1;              // column complete
                else
                    col_cnt[ci]  <= col_cnt[ci] + 2'd1;
            end
        end
    end
end

// ????????????????????????????????????????????????????????????????????????
//  Drain Logic  (kept from V3 - correct once capture is guaranteed done)
//  One handshake per result word, counted on (result_valid && result_ready),
//  which during DRAIN is the SAME event as the bus handshake (pass-through
//  in the DMA) - no double counting possible.
//  FIX(M11): acc_clear now ALSO tears down an in-flight drain. Before, an
//  operation soft-reset mid-DRAIN left draining=1 / result_valid=1 (stale)
//  on the output until the next drain_start re-initialised it - it
//  self-healed only by accident. Now the next op's START (acc_clear)
//  guarantees a clean slate, matching the capture-counter reset above.
// ????????????????????????????????????????????????????????????????????????
reg       draining;
reg [1:0] drain_row;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        draining     <= 1'b0;
        drain_row    <= 2'd0;
        result_valid <= 1'b0;
        result_data  <= 32'd0;
    end else if (acc_clear) begin                    // FIX(M11): drain teardown
        draining     <= 1'b0;
        drain_row    <= 2'd0;
        result_valid <= 1'b0;
    end else if (drain_start) begin
        draining     <= 1'b1;
        drain_row    <= 2'd0;
        result_valid <= 1'b1;
        result_data  <= pack_row(2'd0);
    end else if (draining) begin
        if (result_valid && result_ready) begin
            if (drain_row == 2'd3) begin
                draining     <= 1'b0;
                result_valid <= 1'b0;
            end else begin
                drain_row   <= drain_row + 2'd1;
                result_data <= pack_row(drain_row + 2'd1);
            end
        end
    end else begin
        result_valid <= 1'b0;
    end
end

// ── Unsigned INT32 -> Unsigned UINT8 Saturation + Packing ──────────────────
function [31:0] pack_row;
    input [1:0] row;
    begin
        pack_row = { saturate_u8(acc[3][row]),
                     saturate_u8(acc[2][row]),
                     saturate_u8(acc[1][row]),
                     saturate_u8(acc[0][row]) };
    end
endfunction

function [7:0] saturate_u8;
    input [31:0] val;
    begin
        if (val > 32'd255)
            saturate_u8 = 8'hFF;        // Clamp unsigned overflow to 255
        else
            saturate_u8 = val[7:0];     // Fits in UINT8
    end
endfunction

endmodule
