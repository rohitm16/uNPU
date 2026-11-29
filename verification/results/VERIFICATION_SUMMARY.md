# RTL Verification Summary

## 1. Fresh Simulator Environment & Execution Date

- **Fresh Verification Date:** `2026-11-29`
- **Simulator:** **Icarus Verilog `12.0 (devel) (s20150603-1539-g2693dd32b)`** (`iverilog.exe` + `vvp.exe`) installed from the official Windows Inno Setup distribution (`iverilog-v12-20220611-x64_setup.exe`, SHA-256 `A614057374DFAED5DA0FE454CDEB410E54981FD85DBD28BD472F4CCB765DEB84`).
- **GTKWave:** Bundled inside the Icarus Verilog Windows distribution (`gtkwave.exe` present; interactive GUI not required for regression pass/fail verification).
- **HDL Mode Used:** `-g2005-sv -Wall` (compiles Verilog-2001/2005 canonical RTL + SystemVerilog testbench keywords such as `bit`, `logic`, `byte` in five testbenches).
- **Canonical Sources Tested:** All 7 unchanged files under [`rtl/`](../../rtl/) compiled in dependency order against all 9 unchanged testbenches under [`verification/tb/`](../tb/).

---

## 2. Fresh Verification Matrix (All 9 Testbenches — Icarus Verilog 12.0)

Every testbench was executed via both [`run_sim.ps1`](../scripts/run_sim.ps1) (PowerShell) and [`run_sim.sh`](../scripts/run_sim.sh) (Git Bash), with raw build objects, `.vvp` binaries, `.vcd` dumps, and logs isolated inside gitignored `verification/build/`.

| Testbench | DUT | Compilation (`iverilog -g2005-sv -Wall`) | Simulation (`vvp`) | Checks passed | Checks failed | Overall result | Compiler warnings / Limitations |
|---|---|---|---|---:|---:|---|---|
| `tb_unpu_top.v` | `unpu_top` | **PASS** (exit `0`) | **DONE** (`$finish` at `4300.0 ns`) | **11** *(16 `[PASS]` lines)* | **0** | **PASS** | `0` warnings. Directed scenarios + fixed 2-cycle wait states only; no randomized top-level matrices |
| `tb_top_reset_propagation.v` | `npu_top` | **PASS** (exit `0`) | **DONE** (`$finish` at `1940.0 ns`) | **8** | **0** | **PASS** | `0` warnings. **Preserved TB issue at L456:** prints contradictory hardcoded summary string after `VERDICT: CONFIRMED!` |
| `tb_unpu_pe_array.v` | `unpu_pe_array` | **PASS** (exit `0`) | **DONE** (`$finish` at `490.0 ns`) | **3** | **0** | **PASS** | `0` warnings. Directed `4×4`, `SKEW_EN=1` only |
| `tb_unpu_dma_engine.v` | `unpu_dma_engine` | **PASS** (exit `0`) | **DONE** (`$finish` at `781.0 ns`) | **5** | **0** | **PASS** | `0` warnings. Test 1 holds `dma_ready = 1'b1` despite header claiming wait states; `TIMEOUT_CYCLES` overridden to `32` (default `256` untested) |
| `tb_unpu_apb_slave.v` | `unpu_apb_slave` | **PASS** (exit `0`) | **DONE** (`$finish` at `530.0 ns`) | **9** | **0** | **PASS** | `0` warnings. `pready === 1'b1`, writes to read-only `0x04`, and `psel=0` idle `prdata=0` omitted in test body |
| `tb_unpu_csr_bank.v` | `unpu_csr_bank` | **PASS** (exit `0`) | **DONE** (`$finish` at `195.0 ns`) | **5** | **0** | **PASS** | `0` warnings. Default `DST = SRC + 32` fallback and `dst_set_r` clear on `SRC_ADDR` write untested standalone |
| `tb_unpu_acc_bank.v` | `unpu_acc_bank` | **PASS** (exit `0`) | **DONE** (`$finish` at `330.0 ns`) | **4** | **0** | **PASS** | `0` warnings. Header mentions signed `INT8` while tests correctly check unsigned `UINT8` saturation (`>255 -> 0xFF`); mid-drain `acc_clear` teardown untested standalone |
| `tb_systolic_array.v` | `unpu_pe_array` | **PASS** (exit `0`) | **DONE** (`$finish` at `5280.0 ns`) | **26** | **0** | **PASS** | `0` warnings. Defaults to `N=4, SKEW_EN=1` (6 directed + 20 random tests + mid-run reset); generates `tb_systolic_array.vcd` inside ignored build dir |
| `tb_pe_array_edge_cases.v` | `unpu_pe_array` | **PASS** (exit `0`) | **DONE** (`$finish` at `2320.0 ns`) | **14** *(15 `[PASS]` lines)* | **0** | **PASS** | `0` warnings. Tests standalone PE streaming (`M=16`) and hot weight reload not exposed at `npu_top` |
| **TOTAL** | — | **9/9 PASS** | **9/9 DONE** (`0` timeouts) | **85** | **0** | **9/9 PASS (100%)** | Zero RTL/TB edits needed; zero compilation warnings under `-Wall` |

---

## 3. Historical vs. Fresh Verification Results

| Testbench | Historical Evidence (`Vivado xsim v2017.4`) | Fresh Execution (`Icarus Verilog 12.0`, `2026-11-29`) |
|---|---|---|
| `tb_unpu_top` | **PASS (11/11)** — `rtl_f1/xsim.log` (`4300 ns`) | **PASS (11/11)** (`4300.0 ns`) |
| `tb_top_reset_propagation` | **PASS (8/8)** — `rtl_f1/xsim_24308.backup.log` (`1940 ns`) | **PASS (8/8)** (`1940.0 ns`) |
| `tb_unpu_pe_array` | **PASS (3/3)** — `rtl_f1/.../simulate.log` (`490 ns`) | **PASS (3/3)** (`490.0 ns`) |
| `tb_unpu_dma_engine` | *No saved console log* (`.wdb`/snapshot only) | **PASS (5/5)** (`781.0 ns`) — **Newly confirmed** |
| `tb_unpu_apb_slave` | *No saved console log* (`.wdb`/snapshot only) | **PASS (9/9)** (`530.0 ns`) — **Newly confirmed** |
| `tb_unpu_csr_bank` | *No saved console log* (`.wdb`/snapshot only) | **PASS (5/5)** (`195.0 ns`) — **Newly confirmed** |
| `tb_unpu_acc_bank` | *No saved console log* (`.wdb`/snapshot only) | **PASS (4/4)** (`330.0 ns`) — **Newly confirmed** |
| `tb_systolic_array` | *No saved console log* (`.vcd`/`.wdb`/snapshot only) | **PASS (26/26)** (`5280.0 ns`) — **Newly confirmed** |
| `tb_pe_array_edge_cases` | *No saved console log* (`.wdb`/snapshot only) | **PASS (14/14)** (`2320.0 ns`) — **Newly confirmed** |

---

## 4. Waveform Evidence & Curated GTKWave Configurations

Three raw VCD dumps reside inside gitignored `verification/build/` directories (not committed to Git):

1. `verification/build/tb_systolic_array/tb_systolic_array.vcd` (`552,875` B) — generated natively by `tb_systolic_array.v` covering 26 systolic array tests (`0..5280 ns`).
2. `verification/build/waveforms/npu_system_wave.vcd` (`170,739` B) — captured non-invasively via [`wave_dump_system.v`](../waveforms/wave_dump_system.v); curated view saved in [`npu_system_wave.gtkw`](../waveforms/npu_system_wave.gtkw). Verified Test 1 cycle timings (`100 MHz` / `10 ns` TB clock):
   - `195 ns`: APB `START` triggers `cfg_start = 1`
   - `205 ns`: `S_IDLE (0) -> S_LD_WGT (1)`, `sts_busy = 1`, `dma_valid = 1`
   - `225, 245, 265, 285 ns`: Four weight-row beats pulsed (`wgt_valid = 1`); enters `S_GAP (2)` at `285 ns` (`dma_valid = 0` bubble)
   - `295 ns`: `S_GAP (2) -> S_LD_ACT (3)`, `dma_valid = 1`
   - `315, 335, 355, 375 ns`: Four activation beats pulsed (`act_valid = 1`); enters `S_FLUSH (4)` at `375 ns` (`dma_valid = 0`)
   - `455 ns`: Accumulator bank asserts `cap_done = 1`
   - `465 ns`: `S_FLUSH (4) -> S_DRAIN (5)`, `drain_start = 1`, `dma_wstrb = 4'hF`
   - `475–545 ns`: `result_valid = 1`; four packed write handshakes accepted (`result_ready = 1` at `485, 505, 525, 545 ns`)
   - `555 ns`: `S_DRAIN (5) -> S_DONE (6)`, `dma_wstrb = 4'h0`
   - `565 ns`: `S_DONE (6) -> S_IDLE (0)`, `sts_busy = 0`, `sts_done = 1`
3. `verification/build/waveforms/npu_reset_wave.vcd` (`70,090` B) — captured non-invasively via [`wave_dump_reset.v`](../waveforms/wave_dump_reset.v); curated view saved in [`npu_reset_wave.gtkw`](../waveforms/npu_reset_wave.gtkw).

---

## 5. Preserved Known Issues & Proposed Patches (Unapplied)

No canonical RTL or original testbench file was modified. Three non-blocking testbench issues are documented for post-import cleanup:

1. **`verification/tb/tb_top_reset_propagation.v` (L456):** Prints stale summary string `"3. Software reset via APB (NPU_CTRL[1]) resets DMA but NOT the systolic array."` despite Phase 2 verifying `0/16` PE weights remain.  
   *Proposed patch:* Change line 456 text to `"3. Software reset via APB (NPU_CTRL[1]) resets both DMA and the systolic array via reset_int."`
2. **`verification/tb/tb_unpu_dma_engine.v` (L125–240):** Header cites multi-cycle wait-state testing, whereas Test 1 holds `dma_ready = 1'b1`. *(2-cycle wait-state resilience is covered at system level in `tb_unpu_top.v` Test 4.)*
3. **`verification/tb/tb_unpu_acc_bank.v` (L11):** Header refers to signed `INT8` clamping while correctly testing unsigned `UINT8` saturation (`>255 -> 0xFF`).

---

## 6. Reproducible Commands

**Run full verification suite:**
```powershell
# Windows PowerShell
.\verification\scripts\run_sim.ps1 -Test all -TimeoutSec 120
```
```bash
# Linux / macOS / Git Bash
./verification/scripts/run_sim.sh --test all --timeout 120
```

**Manual Icarus Verilog compilation example (`tb_unpu_top`):**
```powershell
New-Item -ItemType Directory -Force verification\build\manual | Out-Null
iverilog -g2005-sv -Wall -s tb_unpu_top -o verification\build\manual\tb_unpu_top.vvp `
  rtl\unpu_pe_array.v rtl\unpu_acc_bank.v rtl\unpu_csr_bank.v rtl\unpu_dma_engine.v `
  rtl\unpu_apb_slave.v rtl\unpu_top.v rtl\npu_top.v verification\tb\tb_unpu_top.v
vvp verification\build\manual\tb_unpu_top.vvp
```
