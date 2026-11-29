# Known Limitations and Technical Errata

This catalog consolidates all verified hardware bugs, documentation mismatches, testbench gaps, synthesis tool quirks, and physical signoff limitations discovered during the comprehensive repository audit and reconstruction. During Phase 2, **no RTL or testbench behavior was altered** so that all downstream verification reflects the original canonical sources.

---

## 1. Confirmed Issues

### 1.1 RTL Comment & Documentation Discrepancies
- **`rtl/unpu_top.v` L16 vs. L108–111:** Module header comment states `"20-bit psum outputs from PE array are sign-extended to 32-bit"`, whereas lines 108–111 implement unsigned **zero-extension** (`{{12{1'b0}}, psum_bottom_out[...]}`).
- **`rtl/unpu_pe_array.v` L31 & L58:**
  - Line 31 states `2N - 1` (`7` cycles) total latency, which applies only to column `0`; column `3` finishes at `3 + 3 + 3 = 9` cycles (`t + N - 1 + c`).
  - Line 58 describes `act_col_in[r]` as carrying `A[r][t]`, whereas the hardware byte layout and testbenches feed **`A[t][r]`** (dot product $\sum_{k=0}^{3} A[t][k] \cdot B[k][c]$).

### 1.2 Testbench Inconsistencies
- **`verification/tb/tb_top_reset_propagation.v` L456:** Hardcoded summary print states `"Software reset via APB (NPU_CTRL[1]) resets DMA but NOT the systolic array"`, contradicting Phase 2 (lines 256–281), which checks and confirms `0/16` non-zero PE weights remain after soft reset.
- **`verification/tb/tb_unpu_dma_engine.v` L10 vs. L125–240:** File header claims multi-cycle `dma_ready` wait-state resilience testing, but Test 1 holds `dma_ready = 1'b1` throughout all beats.
- **`verification/tb/tb_unpu_acc_bank.v` L9 vs. L259–290:** File header refers to signed `INT8` saturation (`+clamp, -clamp`), whereas tests apply unsigned values (`260100`, `500`, `200`, `50`) clamped at `0xFF`.

### 1.3 Synthesis Script Error
- **Archived Synthesis Flow Script (leakage directive):** In Synopsys Design Compiler `T-2022.03-SP5`, `set_max_leakage_power -ignore` fails (`CMD-010`) and leaves `0.000` as the leakage power constraint, creating a false violation entry in `constraint_violators.rpt`. (Preserved in the locally archived synthesis script rather than modifying the flow.)
- **Archived Synthesis Flow Script (`TOP_MODULE=unpu_top` branch):** References an `unpu_top` SDC filename variant when `TOP_MODULE=unpu_top` is selected, whereas only the `npu_top` constraint file was created in the canonical workspace.

---

## 2. Potential Issues Inferred from Static Inspection

The following observations come from static code inspection of [`rtl/`](../rtl/) (not yet proven by failure in simulation):

1. **`TIMEOUT_CYCLES` Width Truncation (`rtl/unpu_dma_engine.v` L114):**  
   `localparam [7:0] WD_LIMIT = TIMEOUT_CYCLES[7:0] - 8'd1;` slices `[7:0]` before subtracting `1`. For the default `256` (`0x100`), `8'd0 - 8'd1` wraps modulo-256 to `8'd255` (works as intended), but overriding `TIMEOUT_CYCLES` to `257` or `512` would wrap `WD_LIMIT` to `0` or `255`, triggering immediate false watchdog aborts.
2. **Continuous Idle Increment of `wait_cnt_r` (`rtl/unpu_dma_engine.v` L163):**  
   `wait_cnt_r <= wait_cnt_r + 8'd1;` executes outside `case (state_r)`, toggling 8 registers every clock cycle in `S_IDLE` and `S_DONE` (minor unnecessary dynamic power; functionally safe because `cfg_start` resets `wait_cnt_r`).
3. **Dead `dst_addr_r` Increment in `S_DRAIN` (`rtl/unpu_dma_engine.v` L299):**  
   `dst_addr_r <= dst_addr_r + 32'd4` executes alongside `dma_addr <= dma_addr + 32'd4`, yet `dst_addr_r` is never read again after `S_FLUSH -> S_DRAIN`.
4. **Over-Coupled `wgt_addr_ok` Bounds Check (`rtl/unpu_dma_engine.v` L127):**  
   `(cfg_wgt_addr + 32'd28) < SRAM_SIZE_BYTES` assumes activations occupy the next 16 bytes immediately after weights. In standalone DMA usage with decoupled `cfg_wgt_addr = 0x7FF0` and `cfg_act_addr = 0x1000`, this check would falsely reject a valid weight pointer.
5. **Silent Masking of Unaligned APB Addresses (`rtl/unpu_csr_bank.v` L123–124):**  
   `{src_addr_r[31:2], 2'b00}` silently masks `[1:0]` before `unpu_dma_engine` receives `cfg_wgt_addr`/`cfg_dst_addr`, making `unpu_dma_engine`'s unaligned-address error check unreachable through APB3 host writes.
6. **Held `act_data` Switching Power (`rtl/unpu_dma_engine.v` L254):**  
   `act_data` holds `A[3]` after `S_LD_ACT` finishes and throughout `S_FLUSH`/`S_DRAIN`/`S_IDLE`, keeping downstream PE multipliers active even while `unpu_acc_bank` ignores outputs.
7. **Unreset 32-bit Storage Width in `unpu_acc_bank` (`rtl/unpu_acc_bank.v` L53):**  
   `reg [31:0] acc [0:3][0:3]` has no reset clause and stores 20-bit zero-extended sums (upper 12 bits always `0`, pruned by Design Compiler).

---

## 3. Unimplemented Features (vs. Historical Concepts/Diagrams)

- **Signed `INT8` / ReLU / Quantization Shift:** Datapath is strictly unsigned `UINT8` with `> 255 -> 0xFF` saturation only.
- **Dynamic Matrix Dimensions / Tiling:** Fixed `4×4×4`; `MATRIX_CFG` (`0x10`) is unconnected in `unpu_top.v`.
- **DMA Read/Write FIFOs & Output De-Skew FIFOs:** Absent; uses single-word registers, pass-through `S_DRAIN`, `48` input skew FFs, and 4×2-bit arrival counters.
- **Interrupt (`IRQ`) Output:** Absent; host firmware must poll `NPU_STATUS[0]`.

---

## 4. Untested or Unverified Behavior

- **No Fresh Simulator Execution on Current Host:** All 9 testbenches remain **unexecuted freshly** in this reconstructed repository because no compatible Verilog simulator was installed on the reconstruction workstation.
- **Six Module/Edge-Case Testbenches Lack Saved Console Logs:** `tb_unpu_dma_engine`, `tb_unpu_apb_slave`, `tb_unpu_csr_bank`, `tb_unpu_acc_bank`, `tb_systolic_array`, and `tb_pe_array_edge_cases` do not have saved historical text pass logs proving pass/fail status.
- **Missing Presentation-Referenced Tests:** Five unit test names listed in project slides (`tb_apb2`, `tb_apb3`, `tb_csr2`, `tb_csr_align`, `tb_acc_unsigned`) are not present in the workspace.
- **Specific Untested Corners:** Default `TIMEOUT_CYCLES = 256` (overridden to `32` in `tb_unpu_dma_engine.v`); standalone DMA wait-state insertion and mid-burst `cfg_soft_rst`; `unpu_csr_bank` default `DST = SRC + 32` fallback; `unpu_pe_array` `SKEW_EN = 0`; and **post-synthesis / post-route SDF gate-level simulation** (no gate-level testbench or simulation log exists).

---

## 5. Physical Signoff Limitations

The archived SCL 180 nm `4M1L` physical implementation prototype (`physical_design/results/IMPLEMENTATION_SUMMARY.md`) is **not tapeout-ready or signoff-clean**:

1. **564 routing DRC violations** (including **350 shorts**).
2. **217 pre-route port blockage errors** (`CR-035`).
3. **Zero filler cells inserted** (physical-only filler/feedthrough cells were omitted from the Nov 1 NDM build; well/substrate continuity unverified).
4. **1 `max_transition` violation** at post-route signoff.
5. **No active antenna rules** during the recorded run (`ZRT-309`; rules were added later to the archived routing stage script).
6. **No independent Calibre DRC/LVS signoff.**
7. **No independent PrimeTime signoff STA.**
8. **No EM or static/dynamic IR-drop analysis.**
9. **Stale synthesis baseline:** PD used the November 1 netlist (`5,831` cells) rather than the November 26 netlist (`5,850` cells).
10. **Out-of-sync scripts:** The archived data-preparation, CTS, routing, and signoff Tcl scripts were edited after the recorded November 26 ICC2 execution.
