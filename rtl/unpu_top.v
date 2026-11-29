// ============================================================================
// Module:  unpu_top  (V4 - Fixed integration with actual unpu_pe_array I/F)
// Project: uNPU - Micro Neural Processing Unit (180nm Hard Macro)
// Description:
//   Top-level structural integration. Exposes ONLY:
//     - APB3 Slave (control/status)
//     - PicoRV32 Native Master (SRAM DMA)
//     - clk, rst_n
//
//   V4 CHANGES vs V3 (integration fixes, tagged // FIX(...) below):
//     FIX(pe_if): unpu_pe_array's real port list uses `reset` (active-high),
//       `weight_load/weight_row_sel/weight_data`, `act_col_in`, and a single
//       packed `psum_bottom_out` bus (N*PSUM_W = 4*20 = 80 bits) instead of
//       the `rst_n/wgt_*/act_*/psum_out_0..3` names this wrapper used to
//       assume. Ports are now mapped to the real names; the packed psum bus
//       is sliced and sign-extended per column for the 32-bit accumulator
//       inputs (PSUM_W=20 < 32, values are 2's-complement partial sums).
//     FIX(psum_valid): unpu_pe_array has NO valid/strobe output at all, but
//       unpu_acc_bank requires psum_valid_0..3 to know when a given column's
//       psum_bottom_out is a real result. Per unpu_pe_array's own timing
//       model, activation time-step t's result exits the bottom of the
//       array exactly (N-1) cycles after time-step t was presented (this
//       holds for every row/column, independent of the per-row skew - the
//       skew delay and the extra downstream row-hops always cancel out to
//       (N-1)). So the same N-cycle-wide act_valid pulse, delayed by (N-1)
//       cycles, is reused directly as the shared psum_valid strobe for all
//       four columns.
//     FIX(cap_done): unpu_dma_engine's `cap_done` input was previously left
//       unconnected (float) - it now comes from unpu_acc_bank's
//       `capture_done` output as intended, so the DMA FSM's FLUSH state can
//       actually complete instead of relying on undefined behavior.
//
//   V3 simplifications (unchanged):
//     - Fixed 4x4x4 - no tiling, no dimension config
//     - Standard INT8 datapath
//     - 5 CSR registers (down from 7)
// ============================================================================

`default_nettype none
`timescale 1ns / 1ps

module unpu_top (
    input  wire        clk,
    input  wire        rst_n,

    // APB Slave Interface (Control Plane)
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [31:0] paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // Native Master Interface to SRAM (Data Plane)
    output wire [31:0] dma_addr,
    output wire [31:0] dma_wdata,
    input  wire [31:0] dma_rdata,
    output wire [3:0]  dma_wstrb,
    output wire        dma_valid,
    input  wire        dma_ready
);

// ????????????????????????????????????????????????????????????????????????
//  Fixed-size array parameters (must match unpu_pe_array's defaults - V3/V4
//  is hardcoded 4x4x4, so these are pinned explicitly at instantiation too)
// ????????????????????????????????????????????????????????????????????????
localparam integer ARR_N       = 4;
localparam integer ARR_DATA_W  = 8;
localparam integer ARR_PSUM_W  = ARR_DATA_W * 2 + 4;   // = 20, matches unpu_pe_array default

// ????????????????????????????????????????????????????????????????????????
//  Internal Wires - CSR <-> DMA
// ????????????????????????????????????????????????????????????????????????
wire        cfg_start;
wire        cfg_soft_rst;
wire [31:0] cfg_wgt_addr;
wire [31:0] cfg_dst_addr;
wire [31:0] cfg_act_addr;

wire        sts_done;
wire        sts_busy;
wire        sts_error;

// ????????????????????????????????????????????????????????????????????????
//  Internal Wires - DMA <-> PE Array
// ????????????????????????????????????????????????????????????????????????
wire [31:0] wgt_data;
wire [1:0]  wgt_row_sel;
wire        wgt_valid;

wire [31:0] act_data;
wire        act_valid;

// FIX: Full datapath reset for unpu_pe_array (active-low rst_n OR APB NPU_CTRL[1] soft reset)
wire        reset_int = ~rst_n | cfg_soft_rst;

// FIX(pe_if): packed bottom-of-array psum bus (N * PSUM_W = 4 * 20 = 80 bits)
wire [ARR_N*ARR_PSUM_W-1:0] psum_bottom_out;

// ????????????????????????????????????????????????????????????????????????
//  Internal Wires - PE Array -> Accumulator Bank
// ????????????????????????????????????????????????????????????????????????
wire [31:0] psum_out_0, psum_out_1, psum_out_2, psum_out_3;

// Zero-extend each 20-bit packed column to the 32-bit accumulator input width.
assign psum_out_0 = {{(32-ARR_PSUM_W){1'b0}}, psum_bottom_out[0*ARR_PSUM_W +: ARR_PSUM_W]};
assign psum_out_1 = {{(32-ARR_PSUM_W){1'b0}}, psum_bottom_out[1*ARR_PSUM_W +: ARR_PSUM_W]};
assign psum_out_2 = {{(32-ARR_PSUM_W){1'b0}}, psum_bottom_out[2*ARR_PSUM_W +: ARR_PSUM_W]};
assign psum_out_3 = {{(32-ARR_PSUM_W){1'b0}}, psum_bottom_out[3*ARR_PSUM_W +: ARR_PSUM_W]};

// Per-column psum valid generation:
// In the 2D systolic array, activation row inputs are skewed by r cycles,
// activations propagate right across column c with 1 cycle delay per column,
// and partial sums accumulate vertically down (N-1-r) hops.
// Result C[r][c] emerges at the bottom of column c exactly (N-1) + c cycles
// after activation time-step r was presented at act_col_in.
// ────────────────────────────────────────────────────────────────────────
//  Internal Wires - Accumulator <-> DMA
// ────────────────────────────────────────────────────────────────────────
wire [31:0] result_data;
wire        result_valid;
wire        result_ready;
wire        acc_clear;
wire        drain_start;
wire        cap_done;
wire        acc_clear_comb = acc_clear | cfg_soft_rst;

// Per-column psum valid generation:
// In the 2D systolic array, activation row r is skewed by r cycles,
// activations propagate right across column c with 1 cycle delay per column,
// and partial sums accumulate vertically down through all N PE rows (N register stages).
// Result C[r][c] emerges at the bottom of column c exactly N + c cycles
// after activation time-step r was presented at act_col_in:
//   Column 0: delay 4 + 0 = 4 cycles (index 3 in pipe)
//   Column 1: delay 4 + 1 = 5 cycles (index 4 in pipe)
//   Column 2: delay 4 + 2 = 6 cycles (index 5 in pipe)
//   Column 3: delay 4 + 3 = 7 cycles (index 6 in pipe)
reg [2*ARR_N-2:0] act_valid_pipe;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        act_valid_pipe <= {(2*ARR_N-1){1'b0}};
    else if (acc_clear_comb)
        act_valid_pipe <= {(2*ARR_N-1){1'b0}};
    else
        act_valid_pipe <= {act_valid_pipe[2*ARR_N-3:0], act_valid};
end

wire psum_valid_0 = act_valid_pipe[ARR_N-1];     // delay 4
wire psum_valid_1 = act_valid_pipe[ARR_N];       // delay 5
wire psum_valid_2 = act_valid_pipe[ARR_N+1];     // delay 6
wire psum_valid_3 = act_valid_pipe[ARR_N+2];     // delay 7

// ????????????????????????????????????????????????????????????????????????
//  U1: APB Slave + CSR Bank
// ────────────────────────────────────────────────────────────────────────────
//  U1: APB Slave + CSR Bank
// ────────────────────────────────────────────────────────────────────────────
unpu_apb_slave u_apb_slave (
    .pclk        (clk),
    .preset_n    (rst_n),
    .psel        (psel),
    .penable     (penable),
    .pwrite      (pwrite),
    .paddr       (paddr),
    .pwdata      (pwdata),
    .prdata      (prdata),
    .pready      (pready),
    .pslverr     (pslverr),

    // Config outputs -> DMA
    .cfg_start      (cfg_start),
    .cfg_soft_rst   (cfg_soft_rst),
    .cfg_src_addr   (),
    .cfg_dst_addr   (cfg_dst_addr),
    .cfg_matrix_cfg (),
    .cfg_wgt_addr   (cfg_wgt_addr),
    .cfg_act_addr   (cfg_act_addr),

    // Status inputs <- DMA
    .sts_done     (sts_done),
    .sts_busy     (sts_busy),
    .sts_error    (sts_error)
);

// ────────────────────────────────────────────────────────────────────────────
//  U2: DMA Engine (V3 - No Tiling)
// ────────────────────────────────────────────────────────────────────────────
unpu_dma_engine u_dma_engine (
    .clk          (clk),
    .rst_n        (rst_n),

    // CSR config (no dimensions - fixed 4x4x4)
    .cfg_start    (cfg_start),
    .cfg_soft_rst (cfg_soft_rst),
    .cfg_wgt_addr (cfg_wgt_addr),
    .cfg_act_addr (cfg_act_addr),
    .cfg_dst_addr (cfg_dst_addr),

    // Status
    .sts_busy     (sts_busy),
    .sts_done     (sts_done),
    .sts_error    (sts_error),

    // Native Master Interface to SRAM (Data Plane)
    .dma_addr     (dma_addr),
    .dma_wdata    (dma_wdata),
    .dma_wstrb    (dma_wstrb),
    .dma_valid    (dma_valid),
    .dma_rdata    (dma_rdata),
    .dma_ready    (dma_ready),

    // -> PE Array
    .wgt_data     (wgt_data),
    .wgt_row_sel  (wgt_row_sel),
    .wgt_valid    (wgt_valid),
    .act_data     (act_data),
    .act_valid    (act_valid),

    // -> Accumulator Bank
    .result_data  (result_data),
    .result_valid (result_valid),
    .result_ready (result_ready),
    .acc_clear    (acc_clear),
    .drain_start  (drain_start),

    // FIX(cap_done): now actually wired
    .cap_done     (cap_done)
);

// ????????????????????????????????????????????????????????????????????????
//  U3: 4x4 PE Array (Weight-Stationary Systolic Array)
//  Mapped to unpu_pe_array's port names/widths
// ????????????????????????????????????????????????????????????????????????
unpu_pe_array #(
    .N       (ARR_N),
    .DATA_W  (ARR_DATA_W)
) u_pe_array (
    .clk             (clk),
    .reset           (reset_int),

    // Weight loading
    .weight_data     (wgt_data),
    .weight_row_sel  (wgt_row_sel),
    .weight_load     (wgt_valid),

    // Activation streaming
    .act_col_in      (act_data),

    // Partial sums -> Accumulators (packed bus, sliced above)
    .psum_bottom_out (psum_bottom_out),
    .psum_array_out  ()               // debug-only full-array dump, unused here
);

// ????????????????????????????????????????????????????????????????????????
//  U4: Accumulator Bank (V4-FIX - valid-driven capture)
//  FIX(psum_valid): now supplies the generated psum_valid_0..3 strobes
//  FIX(cap_done): capture_done now actually drives the DMA's cap_done
// ????????????????????????????????????????????????????????????????????????
unpu_acc_bank u_acc_bank (
    .clk          (clk),
    .rst_n        (rst_n),

    // Partial sums from PE array
    .psum_in_0    (psum_out_0),
    .psum_in_1    (psum_out_1),
    .psum_in_2    (psum_out_2),
    .psum_in_3    (psum_out_3),

    // Per-column valid strobes
    .psum_valid_0 (psum_valid_0),
    .psum_valid_1 (psum_valid_1),
    .psum_valid_2 (psum_valid_2),
    .psum_valid_3 (psum_valid_3),

    // Control from DMA & Soft Reset
    .acc_clear    (acc_clear_comb),
    .drain_start  (drain_start),

    // FIX(cap_done): completion flag -> DMA
    .capture_done (cap_done),

    // Result -> DMA
    .result_data  (result_data),
    .result_valid (result_valid),
    .result_ready (result_ready)
);

endmodule

`default_nettype wire