# DMA Engine Specification (`unpu_dma_engine`)

**Canonical Source:** [`rtl/unpu_dma_engine.v`](../rtl/unpu_dma_engine.v) (325 lines)

`unpu_dma_engine` autonomously orchestrates weight loading, activation streaming, closed-loop compute synchronization, and packed result writeback over a 32-bit PicoRV32-compatible native SRAM interface.

---

## 1. Parameters & Internal Registers

### Parameters
| Parameter | Default | Description |
|---|---:|---|
| `TIMEOUT_CYCLES` | `256` | Per-phase watchdog cycle threshold (`WD_LIMIT = TIMEOUT_CYCLES[7:0] - 8'd1`) |
| `SRAM_SIZE_BYTES` | `32768` | Target shared SRAM aperture (`32 KB`, byte addresses `0x0000_0000`–`0x0000_7FFF`) |

### Internal Registers
| Register | Width | Role |
|---|---:|---|
| `state_r` | 3 | 7-state FSM current state (`S_IDLE`..`S_DONE`) |
| `word_cnt_r` | 2 | 4-beat word index (`0..3`) reused in `S_LD_WGT`, `S_LD_ACT`, and `S_DRAIN` |
| `wait_cnt_r` | 8 | Watchdog cycle counter (increments every clock edge; cleared on state entry/accepted beat) |
| `wgt_addr_r` | 32 | Latched weight base pointer (`cfg_wgt_addr`) |
| `act_addr_r` | 32 | Latched activation base pointer (`cfg_act_addr`) |
| `dst_addr_r` | 32 | Latched destination pointer (`cfg_dst_addr`) |
| `dma_valid_r` | 1 | Registered bus valid asserted during read phases (`S_LD_WGT`, `S_LD_ACT`) |

---

## 2. Combinational Datapath & Bus Handshakes

From `rtl/unpu_dma_engine.v` lines 104–130:

```verilog
assign dma_valid    = (state_r == S_DRAIN) ? result_valid : dma_valid_r;
assign dma_wdata    = result_data;
assign result_ready = (state_r == S_DRAIN) ? dma_ready    : 1'b0;

wire rd_phase     = (state_r == S_LD_WGT) || (state_r == S_LD_ACT);
wire rd_accept    = rd_phase && dma_valid_r && dma_ready;
wire drain_accept = (state_r == S_DRAIN) && result_valid && dma_ready;
```

During `S_DRAIN`, `unpu_dma_engine` forms a direct combinational valid/ready pass-through between `unpu_acc_bank` (`result_valid`, `result_data`, `result_ready`) and the SRAM bus (`dma_valid`, `dma_wdata`, `dma_ready`). Because both `unpu_acc_bank` and `unpu_dma_engine` advance on the identical `result_valid && dma_ready` clock edge, beat duplication and beat drops under wait states are avoided without intermediate write FIFOs.

---

## 3. Pre-Flight Address Validation

Before launching any SRAM transaction out of `S_IDLE`, `cfg_start` validates word alignment and 32 KB bounds (`rtl/unpu_dma_engine.v` lines 127–130):

```verilog
wire wgt_addr_ok     = (cfg_wgt_addr[1:0] == 2'b00) && (cfg_wgt_addr < SRAM_SIZE_BYTES) && ((cfg_wgt_addr + 32'd28) < SRAM_SIZE_BYTES);
wire act_addr_ok     = (cfg_act_addr[1:0] == 2'b00) && (cfg_act_addr < SRAM_SIZE_BYTES) && ((cfg_act_addr + 32'd12) < SRAM_SIZE_BYTES);
wire dst_addr_ok     = (cfg_dst_addr[1:0] == 2'b00) && (cfg_dst_addr < SRAM_SIZE_BYTES) && ((cfg_dst_addr + 32'd12) < SRAM_SIZE_BYTES);
wire sram_addr_valid = wgt_addr_ok && act_addr_ok && dst_addr_ok;
```

- If `cfg_start && !sram_addr_valid`, the DMA **never asserts `dma_valid`**, sets sticky `sts_error <= 1'b1`, keeps `sts_busy <= 1'b0`, and remains in `S_IDLE`.
- Note that `unpu_csr_bank` aligns `cfg_wgt_addr` and `cfg_dst_addr` to 4 bytes before reaching the DMA; thus unaligned address rejection triggers only when `unpu_dma_engine` is driven standalone (as verified in `tb_unpu_dma_engine.v`), whereas out-of-range addresses trigger at both levels.

---

## 4. Seven-State FSM Transition Specification

### State Encodings
| State | Encoding | Meaning |
|---|---|---|
| `S_IDLE` | `3'd0` | Idle, awaiting `cfg_start` |
| `S_LD_WGT` | `3'd1` | Read 4×32-bit weight rows (`B[0..3]`) from SRAM to PE array |
| `S_GAP` | `3'd2` | Mandatory 1-cycle bus bubble isolating weight and activation bursts |
| `S_LD_ACT` | `3'd3` | Read 4×32-bit activation rows (`A[0..3]`) from SRAM to PE array |
| `S_FLUSH` | `3'd4` | Closed-loop wait with `dma_valid = 0` until `cap_done == 1` |
| `S_DRAIN` | `3'd5` | Write 4×32-bit packed `UINT8` output rows (`C[0..3]`) to SRAM |
| `S_DONE` | `3'd6` | 1-cycle completion strobe (`sts_done <= 1`, `sts_busy <= 0`) |

### State Transition Diagram

```text
               cfg_start && !sram_addr_valid
                 (sts_error <= 1)
                 +-------+
                 v       |
  rst_n=0 ---> [ S_IDLE (3'd0) ] <-------------------------------------+
                 |                                                     |
                 | cfg_start && sram_addr_valid                        |
                 | (acc_clear<=1, sts_busy<=1, dma_valid_r<=1)         |
                 v                                                     |
             [ S_LD_WGT (3'd1) ] -- rd_accept && cnt==3 --> [ S_GAP (3'd2) ]
                 |  ^  |                                               |
       watchdog  |  +--+- rd_accept && cnt<3                           | 1 cycle
                 |                                                     v
                 |                                         [ S_LD_ACT (3'd3) ]
                 |                                             ^    |      |
                 |                        rd_accept && cnt<3 --+    |      | watchdog
                 |                                     rd_accept    |      v
                 |                                      && cnt==3   |   (to S_IDLE,
                 |                                                  v    sts_error<=1)
                 |                                         [ S_FLUSH (3'd4) ]
                 |                                             |      |
                 |                                    cap_done |      | watchdog
                 |                                             v      v
                 |                                         [ S_DRAIN (3'd5) ]
                 |                                             ^    |      |
                 |                     drain_accept && cnt<3 --+    |      | watchdog
                 |                                    drain_accept  |      v
                 |                                      && cnt==3   |   (to S_IDLE)
                 |                                                  v
                 +----------------------------------------- [ S_DONE (3'd6) ]
                     (unconditional 1 cycle: sts_done<=1, sts_busy<=0)

  * Priority Override (checked first in ANY state): cfg_soft_rst == 1
    -> S_IDLE (clears word_cnt_r, wait_cnt_r, sts_busy, sts_done, sts_error, dma_valid_r, dma_wstrb)
```

### Detailed State Actions (`rtl/unpu_dma_engine.v` lines 155–322)

1. **Software Reset Override (`cfg_soft_rst == 1`):** Checked before `case (state_r)` on every `posedge clk`. Forces `state_r <= S_IDLE`, deasserts `dma_valid_r <= 0` and `dma_wstrb <= 4'h0`, clears `sts_busy`/`sts_done`/`sts_error`, and resets `word_cnt_r` and `wait_cnt_r`.
2. **`S_IDLE`:** On valid `cfg_start && sram_addr_valid`, latches `wgt_addr_r`, `act_addr_r`, `dst_addr_r`; pulses `acc_clear <= 1'b1`; asserts `sts_busy <= 1'b1`; clears `sts_done`/`sts_error`; arms `dma_addr <= cfg_wgt_addr`, `dma_wstrb <= 4'h0`, `dma_valid_r <= 1'b1`; transitions to `S_LD_WGT`.
3. **`S_LD_WGT`:** Holds `dma_addr` and `dma_valid_r = 1` during active pending transactions (`!dma_ready`, excluding reset and watchdog aborts). On each `rd_accept`, forwards `wgt_data <= dma_rdata`, `wgt_row_sel <= word_cnt_r`, `wgt_valid <= 1'b1`, resets `wait_cnt_r <= 0`, and increments `dma_addr += 4` and `word_cnt_r += 1`. On beat `word_cnt_r == 2'd3`, drops `dma_valid_r <= 0` and enters `S_GAP`.
4. **`S_GAP`:** Unconditional 1-cycle bus bubble with `dma_valid = 0` to isolate the final weight read handshake from activation reads. Resets `wait_cnt_r <= 0`, loads `dma_addr <= act_addr_r`, sets `dma_valid_r <= 1'b1`, and enters `S_LD_ACT`.
5. **`S_LD_ACT`:** Over 4 `rd_accept` single-word native transfers, captures `act_data <= dma_rdata` and pulses `act_valid <= 1'b1` for 1 cycle per accepted word, incrementing `dma_addr += 4`. On beat `word_cnt_r == 2'd3`, drops `dma_valid_r <= 0` and enters `S_FLUSH`.
6. **`S_FLUSH`:** Keeps `dma_valid = 0` and monitors `cap_done` from `unpu_acc_bank`. Watchdog-bounded wait states during `S_LD_ACT` space out `act_valid` pulses cleanly; `S_FLUSH` exits when all 16 column captures finish (`cap_done == 1`), pulsing `drain_start <= 1'b1`, setting `dma_addr <= dst_addr_r` and `dma_wstrb <= 4'hF`, and entering `S_DRAIN`.
7. **`S_DRAIN`:** Note that `unpu_acc_bank` registers `drain_start` on the clock edge *after* `S_FLUSH -> S_DRAIN`, causing a 1-cycle `dma_valid = 0` startup cycle before 4 `drain_accept` single-word write beats (`dma_addr += 4`). On beat `word_cnt_r == 2'd3`, clears `dma_wstrb <= 4'h0` and transitions to `S_DONE`.
8. **`S_DONE`:** Schedules `sts_done <= 1'b1`, `sts_busy <= 1'b0`, and `state_r <= S_IDLE`; `BUSY` clears and `DONE` asserts on the rising clock edge exiting `S_DONE` back to `S_IDLE`.

---

## 5. Watchdog & Contiguous Memory Layout

- **Watchdog (`S_LD_WGT`, `S_LD_ACT`, `S_FLUSH`, `S_DRAIN`):** Whenever `wait_cnt_r >= WD_LIMIT` (`255` for default `TIMEOUT_CYCLES = 256`) on an active phase without progress (`!rd_accept`, `!cap_done`, or `!drain_accept`), the FSM aborts directly to `S_IDLE`, drops `dma_valid_r`/`dma_wstrb`, clears `sts_busy <= 0`, and asserts sticky `sts_error <= 1'b1`.
- **Contiguous 48-Byte Job Map (Default `DST = SRC + 32`):**

| Offset from `SRC` | Beats | Contents (`[7:0]` = Column 0, `[31:24]` = Column 3) |
|---|---|---|
| `SRC + 0x00 .. 0x0F` | 4 reads | Weight rows `B[0]..B[3]`: `{B[r][3], B[r][2], B[r][1], B[r][0]}` |
| `SRC + 0x10 .. 0x1F` | 4 reads | Activation rows `A[0]..A[3]`: `{A[r][3], A[r][2], A[r][1], A[r][0]}` |
| `DST + 0x00 .. 0x0F` (`SRC + 0x20`) | 4 writes | Saturated `UINT8` result rows `C[0]..C[3]`: `{C[r][3], C[r][2], C[r][1], C[r][0]}` |
