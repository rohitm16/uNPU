// ============================================================================
// Module:  unpu_csr_bank
// Project: uNPU - Micro Neural Processing Unit (180nm Hard Macro)
// Description:
//   Configuration and Status Register (CSR) bank matching Frankenstein SoC specs:
//     0x00  NPU_CTRL           R/W   Bit 0: START, Bit 1: RESET
//     0x04  NPU_STATUS         R/O   Bit 0: DONE, Bit 1: BUSY, Bit 2: ERROR
//     0x08  DMA_SRC_ADDR       R/W   32-bit SRAM pointer to weights/input activations
//     0x0C  DMA_DST_ADDR       R/W   32-bit SRAM pointer for outputs
//     0x10  MATRIX_CFG         R/W   Bits [15:0]: Rows, Bits [31:16]: Columns (default 4x4)
// ============================================================================

`default_nettype none
`timescale 1ns / 1ps

module unpu_csr_bank (
    input  wire        clk,
    input  wire        rst_n,

    // APB write interface
    input  wire        wr_en,
    input  wire [2:0]  reg_idx,       // paddr[4:2]
    input  wire [31:0] wr_data,
    output reg  [31:0] rd_data,

    // Status inputs from datapath
    input  wire        sts_done,
    input  wire        sts_busy,
    input  wire        sts_error,

    // Configuration outputs to datapath
    output wire        cfg_start,
    output wire        cfg_soft_rst,
    output wire [31:0] cfg_src_addr,
    output wire [31:0] cfg_dst_addr,
    output wire [31:0] cfg_matrix_cfg,
    output wire [31:0] cfg_wgt_addr,
    output wire [31:0] cfg_act_addr
);

// ────────────────────────────────────────────────────────────────────────────
//  Register Storage
// ────────────────────────────────────────────────────────────────────────────
reg [31:0] ctrl_r;          // 0x00: NPU_CTRL (R/W)
reg [31:0] src_addr_r;      // 0x08: DMA_SRC_ADDR (R/W)
reg [31:0] dst_addr_r;      // 0x0C: DMA_DST_ADDR (R/W)
reg [31:0] matrix_cfg_r;    // 0x10: MATRIX_CFG (R/W) - default 0x00040004

// Control pulse generation
reg start_pulse_r;
reg soft_rst_pulse_r;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        ctrl_r           <= 32'd0;
        start_pulse_r    <= 1'b0;
        soft_rst_pulse_r <= 1'b0;
    end else begin
        // Clear pulses after 1 cycle
        start_pulse_r    <= 1'b0;
        soft_rst_pulse_r <= 1'b0;

        // Auto-clear START bit in ctrl_r when execution finishes
        if (sts_done)
            ctrl_r[0] <= 1'b0;

        // Auto-clear RESET bit in ctrl_r
        ctrl_r[1] <= 1'b0;

        if (wr_en && reg_idx == 3'd0) begin
            // START: trigger pulse if not busy
            if (wr_data[0] && !sts_busy) begin
                start_pulse_r <= 1'b1;
                ctrl_r[0]     <= 1'b1;
            end else if (!wr_data[0]) begin
                ctrl_r[0]     <= 1'b0;
            end

            // RESET: trigger soft reset pulse immediately
            if (wr_data[1]) begin
                soft_rst_pulse_r <= 1'b1;
                ctrl_r           <= 32'd0;
            end
        end
    end
end

assign cfg_start    = start_pulse_r;
assign cfg_soft_rst = soft_rst_pulse_r;

// ────────────────────────────────────────────────────────────────────────────
//  Config Register Writes (busy-gated)
// ────────────────────────────────────────────────────────────────────────────
reg dst_set_r;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        src_addr_r   <= 32'd0;
        dst_addr_r   <= 32'd0;
        matrix_cfg_r <= 32'h0004_0004; // 4 rows, 4 columns
        dst_set_r    <= 1'b0;
    end else if (cfg_soft_rst) begin
        dst_set_r    <= 1'b0;
    end else if (wr_en && !sts_busy) begin
        case (reg_idx)
            3'd2: begin
                src_addr_r <= wr_data;   // 0x08: DMA_SRC_ADDR
                dst_set_r  <= 1'b0;      // New source clears previous custom destination
            end
            3'd3: begin
                dst_addr_r <= wr_data;   // 0x0C: DMA_DST_ADDR
                dst_set_r  <= 1'b1;      // Explicit destination set
            end
            3'd4: matrix_cfg_r <= wr_data;   // 0x10: MATRIX_CFG
            default: ;
        endcase
    end
end

// ────────────────────────────────────────────────────────────────────────────
//  Config Outputs (Word-aligned for PicoRV32 Native SRAM bus)
// ────────────────────────────────────────────────────────────────────────────
wire [31:0] aligned_src_addr = {src_addr_r[31:2], 2'b00};
wire [31:0] aligned_dst_addr = {dst_addr_r[31:2], 2'b00};

assign cfg_src_addr   = aligned_src_addr;
// If dst_addr wasn't explicitly programmed after src_addr, default to following activations (+32 bytes)
assign cfg_dst_addr   = dst_set_r ? aligned_dst_addr : (aligned_src_addr + 32'd32);
assign cfg_matrix_cfg = matrix_cfg_r;

// Contiguous layout at src_addr: 16B weights (0..15), followed by 16B activations (16..31)
assign cfg_wgt_addr   = aligned_src_addr;
assign cfg_act_addr   = aligned_src_addr + 32'd16;

// ────────────────────────────────────────────────────────────────────────────
//  Read Mux (combinational)
// ────────────────────────────────────────────────────────────────────────────
wire [31:0] status_assembled = {29'b0, sts_error, sts_busy, sts_done};

always @(*) begin
    case (reg_idx)
        3'd0:    rd_data = ctrl_r;            // 0x00: NPU_CTRL (R/W)
        3'd1:    rd_data = status_assembled;  // 0x04: NPU_STATUS (R/O)
        3'd2:    rd_data = src_addr_r;        // 0x08: DMA_SRC_ADDR (R/W)
        3'd3:    rd_data = dst_addr_r;        // 0x0C: DMA_DST_ADDR (R/W)
        3'd4:    rd_data = matrix_cfg_r;      // 0x10: MATRIX_CFG (R/W)
        default: rd_data = 32'd0;
    endcase
end

endmodule

`default_nettype wire
