# APB3 & CSR Register Map (`unpu_apb_slave` & `unpu_csr_bank`)

**Canonical Sources:**
- [`rtl/unpu_apb_slave.v`](../rtl/unpu_apb_slave.v) (93 lines)
- [`rtl/unpu_csr_bank.v`](../rtl/unpu_csr_bank.v) (153 lines)

---

## 1. APB3 Bus Protocol & Address Decoding (`unpu_apb_slave`)

- **Protocol:** AMBA APB3 slave (`pclk`, `preset_n`, `psel`, `penable`, `pwrite`, `paddr`, `pwdata`, `prdata`, `pready`, `pslverr`).
- **Wait States:** **Zero** (`assign pready = 1'b1;` unconditionally).
- **Read Timing:** Combinational read mux (`prdata = (psel && addr_valid) ? csr_rd_data : 32'd0`).
- **Write Strobe:** Registered on `posedge pclk` when `psel && penable && pwrite && addr_valid`.
- **Aperture & Alignment Decode (`unpu_apb_slave.v` lines 48–56):**
  - `addr_base_ok = (paddr[31:12] == 20'h00000) || (paddr[31:12] == 20'h40000)`  
    Accepts either local testbench offsets (`0x0000_0xxx`) or the *Frankenstein* SoC `uNPU` 4 KB aperture (`0x4000_0xxx`). Rejects neighbor peripherals such as FPGA (`0x4001_xxxx`) and RFID (`0x4002_xxxx`).
  - `addr_offset_ok = (paddr[11:5] == 7'd0) && (paddr[4:2] <= 3'd4) && (paddr[1:0] == 2'b00)`  
    Enforces strict 4-byte word alignment and valid register index `0..4` (offsets `0x00`..`0x10`), preventing address aliasing above `0x10`.
  - `pslverr = psel & penable & !addr_valid`  
    Asserts `pslverr` during the APB ACCESS phase for invalid base apertures, unaligned offsets, or out-of-range offsets (`>= 0x14`).
  - **Note on Read-Only Write (`0x04`):** Writing to read-only `NPU_STATUS` (`0x04`) is within `0x00..0x10` so it does **not** assert `pslverr`; the write is silently ignored in `unpu_csr_bank`.

---

## 2. Register Summary

| Offset | SoC Base Address | Register Name | Access | Reset Value | Hardware Effect |
|---|---|---|---|---|---|
| `0x00` | `0x4000_0000` | [`NPU_CTRL`](#0x00--npu_ctrl) | R/W | `0x0000_0000` | Launches inference (`START`) or aborts/resets (`RESET`) |
| `0x04` | `0x4000_0004` | [`NPU_STATUS`](#0x04--npu_status) | R/O | `0x0000_0000` | Reflects DMA `DONE`, `BUSY`, and `ERROR` flags |
| `0x08` | `0x4000_0008` | [`DMA_SRC_ADDR`](#0x08--dma_src_addr) | R/W *(busy-gated)* | `0x0000_0000` | Weight/activation SRAM base pointer (16 B + 16 B) |
| `0x0C` | `0x4000_000C` | [`DMA_DST_ADDR`](#0x0c--dma_dst_addr) | R/W *(busy-gated)* | `0x0000_0000` *(eff. `SRC+32`)* | Optional packed result SRAM destination pointer (16 B) |
| `0x10` | `0x4000_0010` | [`MATRIX_CFG`](#0x10--matrix_cfg) | R/W *(busy-gated)* | `0x0004_0004` | **Stored & readable only; ignored by hardware datapath** |

---

## 3. Detailed Bit-Level Register Definitions

### `0x00` — `NPU_CTRL`
* **Reset Value:** `0x0000_0000` | **Access:** R/W

| Bits | Field | Access | Reset | Behavior (`unpu_csr_bank.v` L53–89) |
|---|---|---|---|---|
| `[0]` | `START` | R/W | `0` | Writing `1` when `!sts_busy` generates a 1-cycle `cfg_start` pulse and sets `ctrl_r[0] = 1`. Ignored if `sts_busy == 1`. Automatically clears to `0` when `sts_done == 1` (or when software writes `0` or triggers `RESET`). |
| `[1]` | `RESET` | W1P / Self-clear | `0` | Writing `1` generates a 1-cycle `cfg_soft_rst` pulse **even when `sts_busy == 1`**, synchronously resets `ctrl_r <= 32'd0`, resets `dst_set_r <= 0`, clears `unpu_dma_engine`, `unpu_acc_bank`, `act_valid_pipe`, and `unpu_pe_array`, and self-clears to `0` on the next clock cycle. If both bit `[0]` and bit `[1]` are written `1` simultaneously, bit `[1]` clears `ctrl_r <= 0` in the same cycle. |
| `[31:2]` | `RESERVED` | R/O (`0`) | `0` | Unimplemented; readback is always `0`. |

---

### `0x04` — `NPU_STATUS`
* **Reset Value:** `0x0000_0000` | **Access:** Read-Only

| Bits | Field | Access | Reset | Behavior (`unpu_csr_bank.v` L138, `unpu_dma_engine.v` L46–51) |
|---|---|---|---|---|
| `[0]` | `DONE` | R/O | `0` | Sticky completion flag (`sts_done`). Asserts on the rising clock edge exiting `S_DONE` (`sts_busy` clears concurrently) and remains `1` until the next valid `cfg_start` or `cfg_soft_rst`. Host firmware polls this bit for completion. |
| `[1]` | `BUSY` | R/O | `0` | Level status (`sts_busy`). High throughout `S_LD_WGT`, `S_GAP`, `S_LD_ACT`, `S_FLUSH`, `S_DRAIN`, and `S_DONE`; clears on the rising clock edge exiting `S_DONE` to `S_IDLE`, on watchdog abort, or on `cfg_soft_rst`. Locks `0x08`–`0x10` writes and `NPU_CTRL[0]` starts. |
| `[2]` | `ERROR` | R/O | `0` | Sticky error flag (`sts_error`). Asserts on invalid SRAM address at `cfg_start` (`S_IDLE`) or on 256-cycle watchdog expiration. Cleared only on a subsequent valid `cfg_start` or `cfg_soft_rst`. |
| `[31:3]` | `RESERVED` | R/O (`0`) | `0` | Always reads `0`. |

---

### `0x08` — `DMA_SRC_ADDR`
* **Reset Value:** `0x0000_0000` | **Access:** R/W *(ignored while `NPU_STATUS.BUSY == 1`)*

| Bits | Field | Access | Reset | Behavior (`unpu_csr_bank.v` L106–109, L123–133) |
|---|---|---|---|---|
| `[31:0]` | `SRC_ADDR` | R/W | `0x0000_0000` | Stores raw 32-bit `src_addr_r` for APB readback. On hardware datapath outputs (`cfg_src_addr`, `cfg_wgt_addr`, `cfg_act_addr`), bits `[1:0]` are hardware-forced to `2'b00`:<br>• `cfg_wgt_addr = {src_addr_r[31:2], 2'b00}` (weights `B`, 16 bytes)<br>• `cfg_act_addr = cfg_wgt_addr + 32'd16` (activations `A`, 16 bytes)<br>Writing `DMA_SRC_ADDR` clears internal `dst_set_r <= 0`, reverting `cfg_dst_addr` to its default `SRC + 32` until `DMA_DST_ADDR` is explicitly written again. |

> **Subtle Word-Alignment Note:** Because `{src_addr_r[31:2], 2'b00}` masks off `[1:0]` before driving `unpu_dma_engine`, writing an unaligned byte address such as `0x0000_1001` via APB3 silently accesses `0x0000_1000` in DMA rather than raising `NPU_STATUS.ERROR` (`unpu_dma_engine`'s `[1:0] == 2'b00` check is unreachable through `unpu_csr_bank`).

---

### `0x0C` — `DMA_DST_ADDR`
* **Reset Value:** `0x0000_0000` *(register storage; effective default output is `aligned_src_addr + 32`)* | **Access:** R/W *(ignored while `NPU_STATUS.BUSY == 1`)*

| Bits | Field | Access | Reset | Behavior (`unpu_csr_bank.v` L110–113, L124–128) |
|---|---|---|---|---|
| `[31:0]` | `DST_ADDR` | R/W | `0x0000_0000` | Writing `0x0C` writes `dst_addr_r` and sets `dst_set_r <= 1`. When `dst_set_r == 1`, `cfg_dst_addr = {dst_addr_r[31:2], 2'b00}`. When `dst_set_r == 0` (after reset, `cfg_soft_rst`, or writing `0x08`), `cfg_dst_addr` defaults to `aligned_src_addr + 32'd32` while reading `0x0C` still returns raw `dst_addr_r`. |

---

### `0x10` — `MATRIX_CFG`
* **Reset Value:** `0x0004_0004` | **Access:** R/W *(ignored while `NPU_STATUS.BUSY == 1`)*

| Bits | Field | Access | Reset | Behavior (`unpu_csr_bank.v` L114, `unpu_top.v` L177) |
|---|---|---|---|---|
| `[15:0]` | `ROWS` | R/W | `0x0004` | Software configuration field (default `4`). |
| `[31:16]` | `COLS` | R/W | `0x0004` | Software configuration field (default `4`). |

> **CRITICAL IMPLEMENTATION FACT:** Although `MATRIX_CFG` (`0x10`) can be written and read back through APB3, **`cfg_matrix_cfg` is left completely unconnected inside `unpu_top` ([`rtl/unpu_top.v`](../rtl/unpu_top.v) line 177)**. Changing `MATRIX_CFG` has **zero effect** on hardware execution: matrix multiplication dimensions are fixed in hardware at **`4 × 4`**.
