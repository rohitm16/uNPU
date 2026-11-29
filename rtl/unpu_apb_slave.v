// ============================================================================
// Module:  unpu_apb_slave  (V3 - Simplified)
// Project: uNPU - Micro Neural Processing Unit (180nm Hard Macro)
// Description:
//   APB3 slave wrapper for the V3 CSR bank (5 registers).
//   Zero wait-state. Combinational reads, sequential writes.
// ============================================================================

`default_nettype none
`timescale 1ns / 1ps

module unpu_apb_slave (
    // ?? APB3 Bus ????????????????????????????????????????????????????????
    input  wire        pclk,
    input  wire        preset_n,
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [31:0] paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // Configuration outputs to datapath
    output wire        cfg_start,
    output wire        cfg_soft_rst,
    output wire [31:0] cfg_src_addr,
    output wire [31:0] cfg_dst_addr,
    output wire [31:0] cfg_matrix_cfg,
    output wire [31:0] cfg_wgt_addr,
    output wire [31:0] cfg_act_addr,

    // Status inputs from datapath
    input  wire        sts_done,
    input  wire        sts_busy,
    input  wire        sts_error
);

// Zero wait-state
assign pready  = 1'b1;

// Address decode & validity:
// 1. Base must be 0x0000_0xxx (local offset) or 0x4000_0xxx (Frankenstein SoC uNPU 4KB aperture)
// 2. Offset within 4KB aperture must have paddr[11:5] == 7'd0 (only 0x00..0x13 allocated)
// 3. Word-aligned: paddr[1:0] == 2'b00
// 4. Register index <= 4 (0x00: CTRL, 0x04: STATUS, 0x08: SRC, 0x0C: DST, 0x10: MATRIX_CFG)
wire addr_base_ok   = (paddr[31:12] == 20'h00000) || (paddr[31:12] == 20'h40000);
wire addr_offset_ok = (paddr[11:5] == 7'd0) && (paddr[4:2] <= 3'd4) && (paddr[1:0] == 2'b00);
wire addr_valid     = addr_base_ok && addr_offset_ok;
wire addr_invalid   = !addr_valid;

wire [2:0] reg_idx  = paddr[4:2];   // Word-aligned index (0-4 used)

// Slave error on illegal, unaligned, out-of-range, or alien peripheral addresses
assign pslverr      = psel & penable & addr_invalid;

// Write enable gated by address validity (prevents corrupting registers on unmapped addresses)
wire apb_write_en   = psel & penable & pwrite & addr_valid;

// Internal read data from CSR bank
wire [31:0] csr_rd_data;
assign prdata       = (psel && addr_valid) ? csr_rd_data : 32'd0;

// CSR Bank Instance
unpu_csr_bank u_csr_bank (
    .clk          (pclk),
    .rst_n        (preset_n),

    // APB write path
    .wr_en        (apb_write_en),
    .reg_idx      (reg_idx),
    .wr_data      (pwdata),
    .rd_data      (csr_rd_data),

    // Status from datapath
    .sts_done     (sts_done),
    .sts_busy     (sts_busy),
    .sts_error    (sts_error),

    // Config to datapath
    .cfg_start      (cfg_start),
    .cfg_soft_rst   (cfg_soft_rst),
    .cfg_src_addr   (cfg_src_addr),
    .cfg_dst_addr   (cfg_dst_addr),
    .cfg_matrix_cfg (cfg_matrix_cfg),
    .cfg_wgt_addr   (cfg_wgt_addr),
    .cfg_act_addr   (cfg_act_addr)
);

endmodule

`default_nettype wire
