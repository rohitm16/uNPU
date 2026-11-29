`default_nettype none
`timescale 1ns / 1ps

// ============================================================================
// Module:  npu_top
// Description:
//   Top-level wrapper module mapping npu_top to unpu_top.
// ============================================================================

module npu_top (
    // Clock & Reset
    input  wire        clk,
    input  wire        rst_n,

    // APB3 Slave Interface
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [31:0] paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    // PicoRV32 Native Master Interface
    output wire [31:0] mem_addr,
    output wire [31:0] mem_wdata,
    output wire [3:0]  mem_wstrb,
    output wire        mem_valid,
    input  wire [31:0] mem_rdata,
    input  wire        mem_ready
);

    unpu_top u_unpu_top (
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
        .dma_addr  (mem_addr),
        .dma_wdata (mem_wdata),
        .dma_wstrb (mem_wstrb),
        .dma_valid (mem_valid),
        .dma_rdata (mem_rdata),
        .dma_ready (mem_ready)
    );

endmodule

`default_nettype wire
