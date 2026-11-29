`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 25.09.2026 23:38:47
// Design Name: 
// Module Name: dma_engine
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

`timescale 1ns / 1ps

module unpu_dma_engine #(
    parameter integer TIMEOUT_CYCLES  = 256,  // FIX(M5): per-state watchdog
    parameter integer SRAM_SIZE_BYTES = 32768 // Frankenstein SoC 32KB SRAM
)(
    input  wire        clk,
    input  wire        rst_n,

    // ?? CSR configuration ???????????????????????????????????????????????
	// inputs from csr bank
	
	// 1.to start DMA FSM out of idel state
    input  wire        cfg_start,
	// 2. forces FSM to idle state, drops dma_valid and dma_wstrb and clears error/busy flags
    input  wire        cfg_soft_rst,
	// 3. Points to start of 16-bit wgt block in SRAM
    input  wire [31:0] cfg_wgt_addr,
	// 4. automatically derived by hardware wgt_addr + 16
    input  wire [31:0] cfg_act_addr,
	// comes from dma_dst_addr, if cpu does not writes the addr, it takes wgt_addr + 32
    input  wire [31:0] cfg_dst_addr,

    // ?? Status outputs ??????????????????????????????????????????????????
	// level signal high for ld_wgt,gap,ld_act,flush and drain state
	//	& it locks the CSR Bank and shown as NPU_Status[1] 
    output reg         sts_busy,
	// sticky flag: asserted in s_done & remain asserted until next cfg_start or cfg_soft_reset
    output reg         sts_done,
    output reg         sts_error,      // FIX(M5): real sticky error now

    // ?? PicoRV32 Native Master Bus ??????????????????????????????????????
    output reg  [31:0] dma_addr,
    output wire [31:0] dma_wdata,      // FIX(bug4): now pass-through wire
    output reg  [3:0]  dma_wstrb,
    output wire        dma_valid,      // FIX(bug4): muxed (burst vs drain)
    input  wire [31:0] dma_rdata,
    input  wire        dma_ready,

    // ?? Weight port ? PE Array ??????????????????????????????????????????
    output reg  [31:0] wgt_data,
    output reg  [1:0]  wgt_row_sel,
    output reg         wgt_valid,

    // ?? Activation port ? Skew FIFOs ????????????????????????????????????
    output reg  [31:0] act_data,
    output reg         act_valid,

    // ?? Result port ? Accumulator Bank ??????????????????????????????????
    input  wire [31:0] result_data,
    input  wire        result_valid,
    output wire        result_ready,

    // ?? Accumulator control / status ????????????????????????????????????
    output reg         acc_clear,
    output reg         drain_start,
    input  wire        cap_done        // FIX(bug3): all 16 results captured
);

// ????????????????????????????????????????????????????????????????????????
//  FSM States
// ????????????????????????????????????????????????????????????????????????
localparam [2:0] S_IDLE       = 3'd0,
                 S_LD_WGT     = 3'd1,
                 S_GAP        = 3'd2,   // FIX(bug2): bubble between phases
                 S_LD_ACT     = 3'd3,
                 S_FLUSH      = 3'd4,   // FIX(bug3): waits cap_done, not a timer
                 S_DRAIN      = 3'd5,
                 S_DONE       = 3'd6;

reg [2:0] state_r;
reg [1:0] word_cnt_r;
reg [7:0] wait_cnt_r;                 // FIX(M5): watchdog counter

reg [31:0] wgt_addr_r;
reg [31:0] act_addr_r;
reg [31:0] dst_addr_r;

reg dma_valid_r;                      // burst-phase valid (LD_WGT / LD_ACT)

// ?? FIX(bug4): single shared handshake during DRAIN ?????????????????????
//    The bus beat and the acc_bank beat are THE SAME event now.
assign dma_valid     = (state_r == S_DRAIN) ? result_valid : dma_valid_r;
assign dma_wdata     = result_data;                  // wstrb=0 during reads
assign result_ready  = (state_r == S_DRAIN) ? dma_ready : 1'b0;

wire rd_phase        = (state_r == S_LD_WGT) || (state_r == S_LD_ACT);
wire rd_accept       = rd_phase && dma_valid_r && dma_ready;   // one word in
wire drain_accept    = (state_r == S_DRAIN) && result_valid && dma_ready;
// FIX(M5b): honor the TIMEOUT_CYCLES parameter; the counter measures time
// since the LAST progress (state entry or handshake), so a slow-but-alive
// bus can never false-trigger it (see TB test T4b, +slowws).
localparam [7:0] WD_LIMIT = TIMEOUT_CYCLES[7:0] - 8'd1;
wire watchdog_hit    = (wait_cnt_r >= WD_LIMIT);  // FIX(M5)

// ────────────────────────────────────────────────────────────────────────
//  Native SRAM Address Validation
//  - Memory size: 32 KB (0x0000_0000 - 0x0000_7FFF)
//  - Strict 32-bit word alignment: addr[1:0] == 2'b00
//  - Weight burst reads 16 bytes: cfg_wgt_addr + 28 must be < SRAM_SIZE_BYTES
//  - Activation burst reads 16 bytes: cfg_act_addr + 12 must be < SRAM_SIZE_BYTES
//  - Drain burst writes 16 bytes: cfg_dst_addr + 12 must be < SRAM_SIZE_BYTES
//  - Immediate error prevents sending invalid requests (e.g. FPGA 0x4001_xxxx
//    or RFID 0x4002_xxxx) over the Native SRAM Data Plane bus.
// ────────────────────────────────────────────────────────────────────────
wire wgt_addr_ok     = (cfg_wgt_addr[1:0] == 2'b00) && (cfg_wgt_addr < SRAM_SIZE_BYTES) && ((cfg_wgt_addr + 32'd28) < SRAM_SIZE_BYTES);
wire act_addr_ok     = (cfg_act_addr[1:0] == 2'b00) && (cfg_act_addr < SRAM_SIZE_BYTES) && ((cfg_act_addr + 32'd12) < SRAM_SIZE_BYTES);
wire dst_addr_ok     = (cfg_dst_addr[1:0] == 2'b00) && (cfg_dst_addr < SRAM_SIZE_BYTES) && ((cfg_dst_addr + 32'd12) < SRAM_SIZE_BYTES);
wire sram_addr_valid = wgt_addr_ok && act_addr_ok && dst_addr_ok;

// ????????????????????????????????????????????????????????????????????????
//  Main FSM
// ????????????????????????????????????????????????????????????????????????
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state_r     <= S_IDLE;
        word_cnt_r  <= 2'd0;
        wait_cnt_r  <= 8'd0;
        wgt_addr_r  <= 32'd0;
        act_addr_r  <= 32'd0;
        dst_addr_r  <= 32'd0;
        sts_busy    <= 1'b0;
        sts_done    <= 1'b0;
        sts_error   <= 1'b0;
        dma_addr    <= 32'd0;
        dma_wstrb   <= 4'd0;
        dma_valid_r <= 1'b0;
        wgt_data    <= 32'd0;
        wgt_row_sel <= 2'd0;
        wgt_valid   <= 1'b0;
        act_data    <= 32'd0;
        act_valid   <= 1'b0;
        acc_clear   <= 1'b0;
        drain_start <= 1'b0;
    end else begin

        // ?? pulse defaults ??????????????????????????????????????????????
        wgt_valid   <= 1'b0;
        act_valid   <= 1'b0;
        acc_clear   <= 1'b0;
        drain_start <= 1'b0;
        wait_cnt_r  <= wait_cnt_r + 8'd1;      // FIX(M5): watchdog tick

        // ?? FIX(M9a): soft reset = SYNCHRONOUS abort from any state ?????
        if (cfg_soft_rst) begin   // FIX(M5b): also clears sticky flags while IDLE
            state_r     <= S_IDLE;
            word_cnt_r  <= 2'd0;
            wait_cnt_r  <= 8'd0;
            sts_busy    <= 1'b0;
            sts_done    <= 1'b0;
            sts_error   <= 1'b0;
            dma_valid_r <= 1'b0;
            dma_wstrb   <= 4'd0;
        end else begin
        case (state_r)

        // ????????????????????????????????????????????????????????????????
        S_IDLE: begin
            if (cfg_start) begin
                if (!sram_addr_valid) begin
                    // Invalid SRAM address for Native SRAM bus:
                    // e.g. pointing to FPGA (0x4001_xxxx), RFID (0x4002_xxxx), or out-of-bounds > 32KB
                    sts_error   <= 1'b1;
                    sts_busy    <= 1'b0;
                    sts_done    <= 1'b0;
                    dma_valid_r <= 1'b0;
                    state_r     <= S_IDLE;
                end else begin
                    wgt_addr_r  <= cfg_wgt_addr;
                    act_addr_r  <= cfg_act_addr;
                    dst_addr_r  <= cfg_dst_addr;
                    word_cnt_r  <= 2'd0;
                    wait_cnt_r  <= 8'd0;
                    sts_busy    <= 1'b1;
                    sts_done    <= 1'b0;
                    sts_error   <= 1'b0;          // error clears on new START
                    acc_clear   <= 1'b1;
                    dma_addr    <= cfg_wgt_addr;  // FIX(bug1): set once, here
                    dma_valid_r <= 1'b1;          // burst starts next cycle
                    dma_wstrb   <= 4'h0;
                    state_r     <= S_LD_WGT;
                end
            end
        end

        // ????????????????????????????????????????????????????????????????
        // Weight burst: dma_addr is STABLE until each handshake completes,
        // then advances by 4 - dma_rdata at the handshake always matches.
        // ????????????????????????????????????????????????????????????????
        S_LD_WGT: begin
            if (watchdog_hit) begin                       // FIX(M5)
                sts_error   <= 1'b1;
                sts_busy    <= 1'b0;
                dma_valid_r <= 1'b0;
                state_r     <= S_IDLE;
            end else if (rd_accept) begin
                wait_cnt_r <= 8'd0;                       // FIX(M5b): progress
                wgt_data    <= dma_rdata;                 // correct word now
                wgt_row_sel <= word_cnt_r;
                wgt_valid   <= 1'b1;
                if (word_cnt_r == 2'd3) begin
                    word_cnt_r  <= 2'd0;
                    dma_valid_r <= 1'b0;                  // end burst
                    state_r     <= S_GAP;                 // FIX(bug2): bubble
                end else begin
                    word_cnt_r <= word_cnt_r + 2'd1;
                    dma_addr   <= dma_addr + 32'd4;       // FIX(bug1)
                end
            end
        end

        // ????????????????????????????????????????????????????????????????
        // FIX(bug2): one idle bus cycle so no weight beat can leak into
        // the activation phase. Then re-arm the bus with the act base.
        // ????????????????????????????????????????????????????????????????
        S_GAP: begin
            wait_cnt_r <= 8'd0;                           // FIX(M5b): new phase
            dma_addr    <= act_addr_r;
            dma_valid_r <= 1'b1;
            word_cnt_r  <= 2'd0;
            state_r     <= S_LD_ACT;
        end

        // ????????????????????????????????????????????????????????????????
        S_LD_ACT: begin
            if (watchdog_hit) begin                       // FIX(M5)
                sts_error   <= 1'b1;
                sts_busy    <= 1'b0;
                dma_valid_r <= 1'b0;
                state_r     <= S_IDLE;
            end else if (rd_accept) begin
                wait_cnt_r <= 8'd0;                       // FIX(M5b): progress
                act_data   <= dma_rdata;
                act_valid  <= 1'b1;
                if (word_cnt_r == 2'd3) begin
                    word_cnt_r  <= 2'd0;
                    dma_valid_r <= 1'b0;                  // end burst
                    state_r     <= S_FLUSH;
                end else begin
                    word_cnt_r <= word_cnt_r + 2'd1;
                    dma_addr   <= dma_addr + 32'd4;       // FIX(bug1)
                end
            end
        end

        // ????????????????????????????????????????????????????????????????
        // FIX(bug3): wait for the accumulator bank to report that ALL 16
        // results are physically captured (valid-driven), instead of a
        // fixed 7-cycle timer. Immune to SRAM wait states.
        // ????????????????????????????????????????????????????????????????
        S_FLUSH: begin
            if (watchdog_hit) begin                       // FIX(M5)
                sts_error   <= 1'b1;
                sts_busy    <= 1'b0;
                state_r     <= S_IDLE;
            end else if (cap_done) begin
                wait_cnt_r <= 8'd0;                       // FIX(M5b): new phase
                drain_start <= 1'b1;
                dma_addr    <= dst_addr_r;                // first result addr
                dma_wstrb   <= 4'hF;
                state_r     <= S_DRAIN;
            end
        end

        // ????????????????????????????????????????????????????????????????
        // FIX(bug4): pure pass-through. dma_valid==result_valid and
        // result_ready==dma_ready, so bus beat == acc_bank beat. Address
        // advances only on the shared handshake (same rule as reads).
        // ????????????????????????????????????????????????????????????????
        S_DRAIN: begin
            if (watchdog_hit) begin                       // FIX(M5)
                sts_error   <= 1'b1;
                sts_busy    <= 1'b0;
                dma_wstrb   <= 4'd0;
                state_r     <= S_IDLE;
            end else if (drain_accept) begin
                wait_cnt_r <= 8'd0;                       // FIX(M5b): progress
                dst_addr_r <= dst_addr_r + 32'd4;
                dma_addr   <= dma_addr + 32'd4;           // FIX(bug1) on writes
                if (word_cnt_r == 2'd3) begin
                    word_cnt_r <= 2'd0;
                    dma_wstrb  <= 4'd0;
                    state_r    <= S_DONE;
                end else begin
                    word_cnt_r <= word_cnt_r + 2'd1;
                end
            end
        end

        // ????????????????????????????????????????????????????????????????
        S_DONE: begin
            sts_busy  <= 1'b0;
            sts_done  <= 1'b1;                            // firmware poll exits
            state_r   <= S_IDLE;
        end

        default: state_r <= S_IDLE;

        endcase
        end
    end
end

endmodule
