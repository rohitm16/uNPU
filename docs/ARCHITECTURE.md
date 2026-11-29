# Micro-NPU (`uNPU` / `npu_top`) Architecture

This document describes the **canonical RTL implementation** preserved under [`rtl/`](../rtl/). Every interface, data width, state machine, and arithmetic operation below is verified directly against those seven Verilog source files.

---

## 1. Architectural Overview

`npu_top` is a standalone, memory-mapped **4×4 fixed-dimension, unsigned 8-bit (`UINT8`) weight-stationary systolic array matrix-multiplication macro** (`C = A × B`) designed for the 180 nm *Frankenstein* IP-Validation SoC alongside a PicoRV32 RISC-V CPU and a 32 KB shared SRAM.

Key architectural characteristics verified in RTL:

- **Control Plane (`APB3` Slave):** Zero-wait-state (`pready = 1'b1`) 32-bit APB3 interface decoded across a 4 KB aperture at `0x0000_0xxx` or `0x4000_0xxx`, exposing five registers (`0x00`–`0x10`) with strict alignment and peripheral-isolation `pslverr` checking.
- **Data Plane (`PicoRV32` Native Memory Master):** Word-aligned 32-bit SRAM master (`mem_addr`, `mem_wdata`, `mem_wstrb`, `mem_valid`, `mem_rdata`, `mem_ready`) controlled by a 7-state DMA FSM with a per-phase 256-cycle watchdog and 32 KB SRAM bounds checking.
- **Compute Array (`unpu_pe_array`):** Parameterized `4×4` weight-stationary systolic grid of 16 `PE` cells performing unsigned `8×8` multiply-accumulate into `20`-bit unsigned vertical partial sums, preceded by **flip-flop-based input skewing delay chains** (`48` flip-flops total).
- **Capture & Post-Processing (`unpu_acc_bank`):** Closed-loop capture using staggered `act_valid_pipe` strobes and per-column 2-bit arrival counters (no output FIFOs), unsigned clamping/saturation at `255` (`8'hFF`), and 4-byte packed row writeback to SRAM.
- **Host Completion:** Polling on `NPU_STATUS[0]` (`DONE`) or `NPU_STATUS[2]` (`ERROR`) (no interrupt output port).

```text
+---------------------------------------------------------------------------------------------------+
| npu_top (rtl/npu_top.v : Top-Level SoC Wrapper renaming mem_* <-> dma_*)                          |
|  +---------------------------------------------------------------------------------------------+  |
|  | unpu_top (rtl/unpu_top.v : Core Integration)                                                |  |
|  |                                                                                             |  |
|  |  APB3 Bus <---> [u_apb_slave: unpu_apb_slave] <---> [u_csr_bank: unpu_csr_bank]             |  |
|  |  (pready=1,      (0x0000_0xxx / 0x4000_0xxx)         (5 CSRs: 0x00 CTRL, 0x04 STATUS,       |  |
|  |   pslverr)                                            0x08 SRC, 0x0C DST, 0x10 MATRIX_CFG*) |  |
|  |                                                            | cfg_start, cfg_soft_rst,       |  |
|  |                                                            | cfg_wgt_addr, cfg_act_addr,    |  |
|  |                                                            | cfg_dst_addr                   |  |
|  |                                                            v                                |  |
|  |  SRAM Bus <---> [u_dma_engine: unpu_dma_engine] <----------+                                |  |
|  |  (mem_valid/     (7-state FSM: S_IDLE->S_LD_WGT->S_GAP->S_LD_ACT->S_FLUSH->S_DRAIN->S_DONE) |  |
|  |   mem_ready)       | wgt_data[31:0], wgt_row_sel[1:0], wgt_valid                            |  |
|  |                    | act_data[31:0] -------------------------------+                        |  |
|  |                    | act_valid --> [act_valid_pipe[6:0]]           |                        |  |
|  |                    v               (delays 4, 5, 6, 7 cycles)      v                        |  |
|  |                 [u_pe_array: unpu_pe_array (N=4, DATA_W=8, PSUM_W=20, SKEW_EN=1)]           |  |
|  |                  - Built-in FF skew chains: row0=0, row1=1, row2=2, row3=3 (48 FFs)         |  |
|  |                  - 16 PE instances: unsigned 8x8 MAC, 20-bit vertical psum                  |  |
|  |                    | psum_bottom_out[79:0] -> 4x zero-extended to 32-bit                    |  |
|  |                    v                                                                        |  |
|  |                 [u_acc_bank: unpu_acc_bank] <-- psum_valid_0..3, acc_clear_comb, drain_start|  |
|  |                  - 16x capture regs acc[0:3][0:3] via 2-bit col_cnt arrival counters        |  |
|  |                  - saturate_u8 (>255 -> 0xFF) + pack_row {c3,c2,c1,c0} -> S_DRAIN           |  |
|  +---------------------------------------------------------------------------------------------+  |
+---------------------------------------------------------------------------------------------------+
* Note: cfg_matrix_cfg (0x10) is stored/readable in unpu_csr_bank but left unconnected in unpu_top.
```

---

## 2. Module Hierarchy & Source Mapping

The canonical RTL consists of **8 Verilog modules** across **7 files**:

```text
npu_top                                 (rtl/npu_top.v)
└── u_unpu_top : unpu_top               (rtl/unpu_top.v)
    ├── u_apb_slave : unpu_apb_slave    (rtl/unpu_apb_slave.v)
    │   └── u_csr_bank : unpu_csr_bank  (rtl/unpu_csr_bank.v)
    ├── u_dma_engine : unpu_dma_engine  (rtl/unpu_dma_engine.v)
    ├── u_pe_array : unpu_pe_array      (rtl/unpu_pe_array.v)
    │   └── g_row[0..3].g_col[0..3].pe_inst : PE   (16 instances, rtl/unpu_pe_array.v)
    └── u_acc_bank : unpu_acc_bank      (rtl/unpu_acc_bank.v)
```

| Module | File | Role | Key Parameters |
|---|---|---|---|
| `npu_top` | [`rtl/npu_top.v`](../rtl/npu_top.v) | Top-level SoC pin wrapper exposing PicoRV32 `mem_*` signals | None |
| `unpu_top` | [`rtl/unpu_top.v`](../rtl/unpu_top.v) | Core subsystem wiring, HW/SW reset merge, 20→32-bit zero-extension, `act_valid_pipe[6:0]` | `ARR_N=4`, `ARR_DATA_W=8`, `ARR_PSUM_W=20` |
| `unpu_apb_slave` | [`rtl/unpu_apb_slave.v`](../rtl/unpu_apb_slave.v) | APB3 protocol decoder, `0x0000_0xxx` / `0x4000_0xxx` decode, `pslverr` generation | None |
| `unpu_csr_bank` | [`rtl/unpu_csr_bank.v`](../rtl/unpu_csr_bank.v) | 5 CSRs (`0x00`–`0x10`), 1-cycle `cfg_start`/`cfg_soft_rst` pulses, busy-gating | None |
| `unpu_dma_engine` | [`rtl/unpu_dma_engine.v`](../rtl/unpu_dma_engine.v) | 7-state DMA FSM, SRAM address bounds check, 256-cycle watchdog, pass-through drain | `TIMEOUT_CYCLES=256`, `SRAM_SIZE_BYTES=32768` |
| `unpu_pe_array` | [`rtl/unpu_pe_array.v`](../rtl/unpu_pe_array.v) | `N×N` weight-stationary systolic array + optional internal flip-flop skewing | `N=4`, `DATA_W=8`, `PSUM_W=20`, `SKEW_EN=1` |
| `PE` | [`rtl/unpu_pe_array.v`](../rtl/unpu_pe_array.v) | Single weight-stationary unsigned MAC cell (`8×8` + `20`-bit sum) | `DATA_W=8`, `PSUM_W=20` |
| `unpu_acc_bank` | [`rtl/unpu_acc_bank.v`](../rtl/unpu_acc_bank.v) | Arrival-counted column capture (`acc[col][row]`), `>255` clamp, byte packing | None |

---

## 3. Top-Level Interfaces (`npu_top`)

| Port | Direction | Width | Interface | Description |
|---|---|---|---|---|
| `clk` | Input | 1 | System | Single synchronous system clock (`posedge clk`) |
| `rst_n` | Input | 1 | System | Active-low hardware reset |
| `psel` | Input | 1 | APB3 Slave | Peripheral select |
| `penable` | Input | 1 | APB3 Slave | Second-phase APB access strobe |
| `pwrite` | Input | 1 | APB3 Slave | `1` = Write, `0` = Read |
| `paddr` | Input | 32 | APB3 Slave | Word-aligned byte address (`0x0000_0xxx` or `0x4000_0xxx`) |
| `pwdata` | Input | 32 | APB3 Slave | Write data |
| `prdata` | Output | 32 | APB3 Slave | Combinational read data |
| `pready` | Output | 1 | APB3 Slave | Tied `1'b1` (zero wait states) |
| `pslverr` | Output | 1 | APB3 Slave | Error on unaligned or out-of-aperture access |
| `mem_addr` | Output | 32 | PicoRV32 Master | Word-aligned SRAM byte address |
| `mem_wdata` | Output | 32 | PicoRV32 Master | Write data during `S_DRAIN` |
| `mem_wstrb` | Output | 4 | PicoRV32 Master | Byte write strobes (`4'h0` reads, `4'hF` writes) |
| `mem_valid` | Output | 1 | PicoRV32 Master | Bus request valid |
| `mem_rdata` | Input | 32 | PicoRV32 Master | Read data from SRAM |
| `mem_ready` | Input | 1 | PicoRV32 Master | Slave ready / handshake accept |

---

## 4. Systolic Array, Skewing, and Accumulator Datapath

### 4.1 Unsigned Arithmetic (`UINT8`)

All operands and accumulators are **unsigned integers** (no `signed` arithmetic appears in any canonical RTL module):

- **Weights `B[r][c]`:** Loaded into `PE[r][c].weight` (`[7:0]`) row by row (`weight_row_sel = 0..3`, `weight_data = {B[r][3], B[r][2], B[r][1], B[r][0]}`).
- **Activations `A[t][r]`:** Streamed as one 32-bit word per row (`act_data = {A[t][3], A[t][2], A[t][1], A[t][0]}`) over 4 accepted SRAM reads.
- **PE Multiply-Accumulate (`PE`):** On every `posedge clk` (when `!reset`):
  - `act_out <= act_in;`
  - `psum_out <= psum_in + (act_in * weight);` (zero-padded multiplication of unsigned 8-bit inputs summed into `20`-bit unsigned `psum_out`).
  - With `4×4` `UINT8` inputs, the maximum mathematically possible dot product is `4 × 255 × 255 = 260,100` (`0x3F804`), leaving 4 bits of headroom in the 20-bit (`[19:0]`) partial-sum path.
- **Zero-Extension (`unpu_top.v` L108–111):** Each 20-bit column output from `psum_bottom_out` is zero-extended to 32 bits (`{{12{1'b0}}, psum_bottom_out[...]}`) before entering `unpu_acc_bank`. *(Note: `unpu_top.v` line 16 comment erroneously states "sign-extended"; the RTL uses zero-extension.)*

### 4.2 Flip-Flop Input Skewing & Counter-Based Output Capture

- **Input Skew (`unpu_pe_array.v` L97–120):** With `SKEW_EN = 1`, row `r` passes through `r` cascaded 8-bit flip-flop stages (`0` stages on row 0, `1` on row 1, `2` on row 2, `3` on row 3 — `48` flip-flops total). No FIFOs are used.
- **Staggered Valid Generation (`unpu_top.v` L140–153):** `act_valid` shifts down a 7-bit register chain `act_valid_pipe[6:0]`. Because `PE[3][c]` outputs `C[t][c]` after `4 + c` cycles relative to `act_valid_pipe` shift alignment (`act_data` and `act_valid` launch together), `unpu_top` taps:
  - `psum_valid_0 = act_valid_pipe[3]` (4-cycle delay)
  - `psum_valid_1 = act_valid_pipe[4]` (5-cycle delay)
  - `psum_valid_2 = act_valid_pipe[5]` (6-cycle delay)
  - `psum_valid_3 = act_valid_pipe[6]` (7-cycle delay)
- **De-Skew Capture (`unpu_acc_bank.v` L53–101):** Rather than output FIFOs, `unpu_acc_bank` maintains four 2-bit per-column counters (`col_cnt[0..3]`). Whenever `psum_valid_ci` is high and `!col_done[ci]`, the incoming 32-bit partial sum is captured into `acc[ci][col_cnt[ci]]`. Once all four columns receive 4 arrivals (`col_done == 4'b1111`), `capture_done` asserts high.
- **Saturation & Packing (`unpu_acc_bank.v` L154–162):**
  - `saturate_u8(val) = (val > 32'd255) ? 8'hFF : val[7:0]`
  - `pack_row(row) = {saturate_u8(acc[3][row]), saturate_u8(acc[2][row]), saturate_u8(acc[1][row]), saturate_u8(acc[0][row])}` (column 0 in bits `[7:0]`).
  - Wait-state-safe `result_valid` / `result_ready` drains rows `0..3` to the DMA engine.

---

## 5. Clock and Reset Architecture

- **Single Clock Domain:** All registers in all 8 modules trigger on `posedge clk` (during ASIC synthesis, Design Compiler inserts negative-level-sensitive ICG latches triggered on the falling edge of `clk`).
- **Async / Sync Mixed Reset (`unpu_top.v` L97–102):**
  - `unpu_csr_bank`, `unpu_dma_engine`, `unpu_acc_bank`, and `act_valid_pipe` use **asynchronous active-low reset** (`negedge rst_n`).
  - `unpu_pe_array` (skew FFs + 16 `PE` cells) uses **synchronous active-high reset** driven by `reset_int = ~rst_n | cfg_soft_rst`. Consequently, clearing PE weights and accumulators via `rst_n = 0` requires at least **one rising `clk` edge** while `rst_n = 0`.
  - Writing `NPU_CTRL[1] = 1` asserts `cfg_soft_rst` for 1 clock cycle, synchronously resetting `unpu_pe_array`, clearing `act_valid_pipe` and `unpu_acc_bank` via `acc_clear_comb = acc_clear_dma | cfg_soft_rst`, and aborting any active `unpu_dma_engine` transfer back to `S_IDLE`.

---

## 6. Explicitly Not Implemented in Canonical RTL

Older planning slides and deprecated documents reference several planned features that do **not** exist in the canonical RTL:

- No signed `INT8` arithmetic or negative saturation clamping.
- No dynamic matrix sizing or tiling (`MATRIX_CFG` `0x10` is unconnected at `unpu_top.v` L177; dimensions are fixed `4×4`).
- No DMA read/write FIFOs.
- No output de-skew FIFOs or separate `unpu_weight_fifo` / `unpu_act_fifo` modules.
- No ReLU activation or programmable right-shift quantization/scaling.
- No interrupt (`IRQ`) completion line (host polls `NPU_STATUS[0]`).
