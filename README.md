<div align="center">

# Micro-NPU

<p><strong>4×4 UINT8 Weight-Stationary Systolic Array Accelerator | 180 nm RTL-to-GDSII</strong></p>

![HDL](https://img.shields.io/badge/HDL-Verilog--2001-1D4ED8)
![Verification](https://img.shields.io/badge/RTL%20Verification-85%2F85%20Checks%20Passed-15803D)
![ASIC Synth](https://img.shields.io/badge/ASIC%20Synthesis-SCL%20180%20nm%2060%20MHz-2563EB)
![PD Status](https://img.shields.io/badge/Physical%20Design-GDSII%20Prototype-B45309)

A standalone, memory-mapped matrix-multiplication hardware accelerator (`npu_top`) designed for a RISC-V 180 nm IP-validation SoC.

</div>

> **Individual Contribution:** Designed and implemented the autonomous DMA controller, including its seven-state FSM, SRAM address generation, valid-ready handshaking, operand loading, computation synchronization and result writeback, as part of a collaborative academic ASIC project.

## Overview

**Micro-NPU (`uNPU` / `npu_top`)** accelerates fixed **4×4 unsigned 8-bit (`UINT8`)** matrix multiplication ($C = A \times B$) across seven RTL files containing eight Verilog modules. A host processor configures transactions through an APB3 register interface, while an autonomous DMA engine moves weights, activations, and saturated outputs over a PicoRV32-compatible native SRAM interface. All nine self-checking testbenches (`85/85` checks) pass under Icarus Verilog 12.0, and the RTL synthesizes cleanly at 60 MHz in Synopsys Design Compiler (`T-2022.03-SP5`).

## Project Highlights

| Parameter | Verified Result |
|---|---|
| Architecture | Weight-stationary systolic array (`4×4`, `16` PEs) |
| Operand / Partial-Sum / Output | `UINT8` (`[7:0]`) / 20-bit unsigned / Saturated `UINT8` (`>255 -> 0xFF`) |
| DMA / Host / Memory Interfaces | 7-state FSM / Zero-wait APB3 / PicoRV32-compatible native SRAM bus |
| Functional Verification | `85/85` checks passed across `9` testbenches (Icarus Verilog 12.0) |
| ASIC Target Technology & Clock | SCL 180 nm CMOS (`60 MHz` / `16.67 ns`) |
| Synthesis Area & Power *(Nov 26)* | `5,850` cells, `186,325.7 µm²` cell area, `1.925 mW` *(DC SS estimate, not silicon)* |
| Physical Implementation *(Nov 1 baseline)* | `576.64 × 574.40 µm` die, `60.96%` util, GDSII generated; signoff incomplete |

## Table of Contents

- [Quick Start — Reproducing Verification](#quick-start--reproducing-verification)
- [Hardware Architecture](#hardware-architecture)
- [Systolic Array Operation](#systolic-array-operation)
- [DMA Engine and Control Architecture](#dma-engine-and-control-architecture)
- [Host Programming Model](#host-programming-model)
- [Functional Verification & Waveform Evidence](#functional-verification--waveform-evidence)
- [ASIC Synthesis Results](#asic-synthesis-results)
- [Physical Design and RTL-to-GDSII Implementation](#physical-design-and-rtl-to-gdsii-implementation)
- [Repository Structure](#repository-structure)
- [Contributions & Limitations](#contributions--limitations)
- [Documentation Navigation](#documentation-navigation)

---

## Quick Start — Reproducing Verification

**Prerequisites:** Icarus Verilog (`iverilog` + `vvp`, verified with `12.0`) and PowerShell (Windows) or Bash (verified under Windows Git Bash). GTKWave is optional for viewing waveforms with [`verification/waveforms/`](verification/waveforms/).

```powershell
# Windows (PowerShell) — run all 9 testbenches or only the DMA engine
.\verification\scripts\run_sim.ps1 -Test all
.\verification\scripts\run_sim.ps1 -Test tb_unpu_dma_engine
```

```bash
# Bash (verified under Windows Git Bash; Linux workflow provided via GitHub Actions)
bash verification/scripts/run_sim.sh --test all
bash verification/scripts/run_sim.sh --test tb_unpu_dma_engine
```

Supported flags: `-Test`/`--test <name|all>`, `-Simulator`/`--sim <auto|iverilog|xsim>`, `-TimeoutSec`/`--timeout <sec>`, `-List`/`--list`, `-Clean`/`--clean`. Compiled binaries, logs, and VCDs are written to gitignored `verification/build/<testbench>/`; runners validate compile exit codes, absence of error tags, and explicit testbench pass banners. See [`docs/REPRODUCIBILITY.md`](docs/REPRODUCIBILITY.md) for commercial synthesis/PD dependencies.

---

## Hardware Architecture

<p align="center">
  <img src="assets/architecture.svg" alt="Micro-NPU System Architecture" width="920"/>
</p>
<p align="center"><em>System-level architecture distinguishing external SoC components (PicoRV32 host and 32 KB shared SRAM) from the <code>npu_top</code> RTL boundary.</em></p>

Operating in a single synchronous `clk` domain with external active-low reset (`rst_n`), `npu_top` separates control configuration from SRAM execution:
- **Control Plane:** [`unpu_apb_slave`](rtl/unpu_apb_slave.v) decodes zero-wait-state (`pready = 1'b1`) 32-bit APB3 accesses within `0x0000_0xxx` / `0x4000_0xxx` (`pslverr` on unaligned or alien accesses) into [`unpu_csr_bank`](rtl/unpu_csr_bank.v), which pulses `cfg_start` / `cfg_soft_rst` and busy-gates configuration writes.
- **Data Plane & Execution Glue:** [`unpu_dma_engine`](rtl/unpu_dma_engine.v) fetches four 32-bit weights and four 32-bit activations over repeated single-word native SRAM transfers, [`unpu_top`](rtl/unpu_top.v) shifts `act_valid` through `act_valid_pipe[6:0]` to drive `psum_valid_0..3` and **zero-extends 20-bit PE outputs to 32 bits before accumulator capture**, and [`unpu_acc_bank`](rtl/unpu_acc_bank.v) de-skews columns, saturates at `255`, and packs results back to SRAM.

```text
npu_top (rtl/npu_top.v)
└── unpu_top (rtl/unpu_top.v)
    ├── unpu_apb_slave (rtl/unpu_apb_slave.v)
    │   └── unpu_csr_bank (rtl/unpu_csr_bank.v)
    ├── unpu_dma_engine (rtl/unpu_dma_engine.v)
    ├── unpu_pe_array (rtl/unpu_pe_array.v)
    │   └── PE × 16
    └── unpu_acc_bank (rtl/unpu_acc_bank.v)
```

Full port tables and mixed async/sync reset details reside in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

---

## Systolic Array Operation

<p align="center">
  <img src="assets/systolic_array.svg" alt="4x4 Systolic Array and PE Inset" width="920"/>
</p>

The 16-PE array computes $C[i][j] = \sum_{k=0}^{3} A[i][k] \times B[k][j]$ (`i, j ∈ {0..3}`). Weights $B[k][j]$ preload once and remain stationary inside local 8-bit PE registers, while activations propagate horizontally left-to-right and partial sums accumulate vertically top-to-bottom from `20'd0`:

```verilog
act_out  <= act_in;
psum_out <= psum_in + (act_in * weight);
```

- **Arithmetic & Headroom:** Operands are unsigned `UINT8` (`8×8 = 16`-bit product). The maximum four-term dot product is $4 \times 255 \times 255 = 260{,}100$. The 20-bit partial sum (`PSUM_W = 20`) provides **four bits above the 16-bit multiplier product** and **two bits above the 18-bit minimum** ($2^{18} = 262{,}144$) required for a fixed 4-term sum.
- **Flip-Flop Skew & Counter Capture (No FIFOs):** With `SKEW_EN = 1`, `unpu_pe_array` delays rows `0..3` by `0, 1, 2, 3` cycles using **48 flip-flops**. Column `c` exits `PE[3][c]` at `3 + c` rising clock edges after row 0 enters `PE[0][0]`; `act_valid_pipe[3..6]` in `unpu_top` aligns `psum_valid_0..3` (`4, 5, 6, 7` cycles after launch register) to `unpu_acc_bank`, which stores arrivals into `acc[column][row]` via 2-bit per-column counters, clamps `>255` to `8'hFF`, and packs `{col3, col2, col1, col0}` across four 32-bit words. *(Signed arithmetic, ReLU, right-shift quantization, and tiling are not implemented.)*

---

## DMA Engine and Control Architecture

<p align="center">
  <img src="assets/dma_fsm.svg" alt="DMA Engine 7-State FSM" width="900"/>
</p>

`unpu_dma_engine` ([`rtl/unpu_dma_engine.v`](rtl/unpu_dma_engine.v)) is a specialized fixed-size (48-byte) accelerator DMA master that eliminates per-word CPU intervention over the PicoRV32 native bus (`mem_addr`, `mem_wdata`, `mem_wstrb`, `mem_valid`, `mem_rdata`, `mem_ready`). Rather than a formal multi-beat burst protocol, each read/write phase issues four independent single-word valid-ready transfers:

| State | Code | Action & Transition |
|---|---|---|
| `S_IDLE` | `3'd0` | Wait for `cfg_start`; validate alignment + 32 KB bounds (`sram_addr_valid`), else set `sts_error` |
| `S_LD_WGT` | `3'd1` | Execute 4 single-word reads (`dma_wstrb=4'h0`, `dma_addr+=4`); pulse `wgt_valid` + `wgt_row_sel` |
| `S_GAP` | `3'd2` | 1-cycle bus bubble (`dma_valid=0`) isolating weight reads from activation phase; arm `act_addr_r` |
| `S_LD_ACT` | `3'd3` | Execute 4 single-word reads (`dma_addr+=4`); pulse 1-cycle `act_valid` per accepted word |
| `S_FLUSH` | `3'd4` | Hold `dma_valid=0` until closed-loop `cap_done == 1`, then pulse `drain_start` |
| `S_DRAIN` | `3'd5` | Combinational pass-through (`dma_valid=result_valid`, `result_ready=dma_ready`, `dma_wstrb=4'hF`) |
| `S_DONE` | `3'd6` | Schedule `sts_done<=1`, `sts_busy<=0`, `state_r<=S_IDLE` (`BUSY` clears on `S_DONE` exit) |

- **Handshake & Wait-State Tolerance:** Read beats advance on `dma_valid_r && dma_ready` (`rd_accept`), and write beats advance on `result_valid && dma_ready` (`drain_accept`). During active pending transfers where `!dma_ready` (excluding reset or watchdog aborts), `dma_addr`, `dma_valid`, and `word_cnt_r` hold constant, providing **watchdog-bounded wait-state tolerance** up to `TIMEOUT_CYCLES = 256` cycles (`wait_cnt_r == 255`) per phase.
- **Why `S_GAP` & `S_FLUSH` Matter:** `S_GAP` prevents trailing weight-phase bus responses from bleeding into activation loading; `S_FLUSH` synchronizes closed-loop on `cap_done` rather than a fixed cycle timer. Pre-flight `sram_addr_valid`, watchdog aborts, and highest-priority synchronous `cfg_soft_rst` cleanly return the FSM to `S_IDLE`. See [`docs/DMA_ENGINE.md`](docs/DMA_ENGINE.md).

---

## Host Programming Model

Zero-wait APB3 (`0x0000_0xxx` / `0x4000_0xxx`) exposes five 32-bit registers (see [`docs/REGISTER_MAP.md`](docs/REGISTER_MAP.md)):

| Offset | Register | Access | Fields & Notes |
|---|---|---|---|
| `0x00` | `NPU_CTRL` | R/W | `[0] START` (1-cyc pulse when `!BUSY`; auto-clears on `DONE`); `[1] RESET` (1-cyc `cfg_soft_rst` anytime) |
| `0x04` | `NPU_STATUS` | R/O | `[0] DONE` (sticky), `[1] BUSY` (high `S_LD_WGT`..`S_DONE`, clears exiting `S_DONE`), `[2] ERROR` (sticky) |
| `0x08` | `DMA_SRC_ADDR` | R/W *(busy-gated)* | SRAM base pointer (`[1:0]` aligned on outputs); clears custom `DMA_DST_ADDR` selection |
| `0x0C` | `DMA_DST_ADDR` | R/W *(busy-gated)* | Optional result pointer; defaults to `aligned_src + 32` if omitted after `DMA_SRC_ADDR` |
| `0x10` | `MATRIX_CFG` | R/W *(busy-gated)* | Default `0x0004_0004`; **stored/readable only, unconnected in `unpu_top` (fixed `4×4`)** |

**32 KB Shared SRAM Organization (little-endian `{col3, col2, col1, col0}` per 32-bit word):**
```text
SRC + 0x00 ── 16 bytes of weights     (B[0..3])
SRC + 0x10 ── 16 bytes of activations (A[0..3])
SRC + 0x20 ── 16 bytes of results     (packed UINT8 C[0..3], default destination)
```

<details>
<summary>Illustrative Host MMIO Sequence (Untested Pseudocode with Bounded Timeout & Error Handling)</summary>

```c
/* Illustrative host polling flow — not compiled/tested PicoRV32 firmware */
int run_npu_matmul(uint32_t src_addr, uint32_t dst_addr, uint32_t max_polls) {
    if (NPU_STATUS & 0x2u) return -1;          /* Device BUSY */
    DMA_SRC_ADDR = src_addr;                   /* 16B weights + 16B activations */
    if (dst_addr != src_addr + 32u)
        DMA_DST_ADDR = dst_addr;               /* Optional destination override */
    NPU_CTRL = 0x1u;                           /* Assert START */

    for (uint32_t i = 0; i < max_polls; ++i) {
        uint32_t st = NPU_STATUS;
        if (st & 0x4u) return -2;              /* ERROR: bounds check or watchdog timeout */
        if (st & 0x1u) return 0;               /* DONE: read 4 packed UINT8 words from DST */
    }
    NPU_CTRL = 0x2u;                           /* Bounded poll expired: issue soft RESET */
    return -3;
}
```

</details>

---

## Functional Verification & Waveform Evidence

All **9 testbenches (`85/85` checks)** passed on **November 29, 2026** in **Icarus Verilog `12.0 (devel)`** (`-g2005-sv -Wall`) with `0` warnings, `0` failures, and `0` timeouts across PowerShell and Windows Git Bash runners ([`VERIFICATION_SUMMARY.md`](verification/results/VERIFICATION_SUMMARY.md)):

| Testbench | DUT | Checks | End Time | Verified Scope |
|---|---|---:|---:|---|
| [`tb_unpu_top.v`](verification/tb/tb_unpu_top.v) | `unpu_top` | **11/11** | `4300 ns` | `A×I`, standard MatMul, `0xFF` saturation, 2-cyc wait states, `0x4000_xxxx` & `pslverr`, reset |
| [`tb_top_reset_propagation.v`](verification/tb/tb_top_reset_propagation.v) | `npu_top` | **8/8** | `1940 ns` | HW `rst_n` & APB SW `NPU_CTRL[1]` PE clear, mid-flight abort, post-reset recovery |
| [`tb_unpu_pe_array.v`](verification/tb/tb_unpu_pe_array.v) | `unpu_pe_array` | **3/3** | `490 ns` | Identity, constant, and incremental directed array patterns |
| [`tb_unpu_dma_engine.v`](verification/tb/tb_unpu_dma_engine.v) | `unpu_dma_engine` | **5/5** | `781 ns` | Full 7-state sequence, 32-cyc watchdog + soft-reset clear, alien/unaligned/OOB bounds |
| [`tb_unpu_apb_slave.v`](verification/tb/tb_unpu_apb_slave.v) | `unpu_apb_slave` | **9/9** | `530 ns` | R/W CSRs, `START` pulse, `0x4000_xxxx` decode, FPGA/RFID/unmapped/unaligned `pslverr` |
| [`tb_unpu_csr_bank.v`](verification/tb/tb_unpu_csr_bank.v) | `unpu_csr_bank` | **5/5** | `195 ns` | Reset defaults, pointer mapping, `START`/`RESET` pulses, `BUSY` write/start gating |
| [`tb_unpu_acc_bank.v`](verification/tb/tb_unpu_acc_bank.v) | `unpu_acc_bank` | **4/4** | `330 ns` | Skewed arrival capture, `capture_done`, unsigned saturation, `result_ready` stall |
| [`tb_systolic_array.v`](verification/tb/tb_systolic_array.v) | `unpu_pe_array` | **26/26** | `5280 ns` | 6 directed + 20 randomized tests (`psum_bottom_out` + `psum_array_out`), mid-run reset |
| [`tb_pe_array_edge_cases.v`](verification/tb/tb_pe_array_edge_cases.v) | `unpu_pe_array` | **14/14** | `2320 ns` | Zeros, `260,100` max stress, single impulse, checkerboards, back-to-back, hot reload, `M=16` |

*Scope note: Coverage reflects these 85 directed/randomized functional checks; formal verification, code-coverage metrics, and SDF gate-level simulation have not been performed.*

<p align="center">
  <img src="assets/dma_execution_waveform.svg" alt="Verified VCD DMA Execution Waveform (tb_unpu_top Test 1)" width="940"/>
</p>
<p align="center"><em>Cycle-accurate waveform plotted directly from <code>npu_system_wave.vcd</code> (<code>tb_unpu_top</code> Test 1, 10 ns / 100 MHz TB clock — distinct from the 60 MHz ASIC target and not silicon timing).</em></p>

- **Test 1 VCD Endpoints (0 SRAM Wait States):** `195 ns` `cfg_start=1` → `205 ns` `S_LD_WGT` (`sts_busy=1`) → `285 ns` `S_GAP` → `295 ns` `S_LD_ACT` → `375 ns` `S_FLUSH` → `455 ns` `cap_done=1` → `465 ns` `S_DRAIN` (`drain_start=1`) → `555 ns` `S_DONE` → `565 ns` `S_IDLE` (`sts_done=1`, `sts_busy=0`). Total latency equals **370 ns** (`37` TB cycles) from `START` (`195 -> 565 ns`) or **360 ns** (`36` TB cycles) from `S_LD_WGT` entry (`205 -> 565 ns`).

---

## ASIC Synthesis Results

Synthesized in **Synopsys Design Compiler `T-2022.03-SP5`** targeting **SCL 180 nm CMOS (`4M1L`)** at **60 MHz (`16.67 ns`)**. The latest **November 26, 2026** run (`5,850` cells) is strictly separated from the earlier **November 1, 2026** baseline (`5,831` cells, `186,096.84 µm²` cell area, `1.928 mW`) consumed by physical design ([`SYNTHESIS_SUMMARY.md`](synthesis/results/SYNTHESIS_SUMMARY.md)):

| Metric *(Latest Nov 26 Synthesis)* | Value | Notes |
|---|---:|---|
| Target Clock | `60 MHz` (`16.67 ns`) | Closed synthesis constraint (not characterized $F_{\max}$) |
| Leaf / Comb / Seq Cells | `5,850` / `4,619` / `1,231` | Sequential count includes `42` ICG latches (`60.98%` reg gating) |
| Standard-Cell / Design Area | `186,325.71 µm²` / `191,734.64 µm²` | Hierarchy: `pe_array` `68.0%`, `acc_bank` `14.9%`, `dma` `10.3%`, `apb_slave` `6.5%` *(incl. `csr_bank` `6.1%`)* |
| Estimated Total Power (`1.62 V` SS) | `1.925 mW` | Pre-layout DC statistical estimate, not measured silicon |
| Worst Setup Slack / WNS / FF Slack | `0.00 ns` / `0.00 ns` / `+2.616 ns` | `5.540 ns` borrowed across low-level-sensitive ICG latches; `0` violations |
| Worst Hold Slack | `+0.128 ns` | `0` hold violations; `0` net DRC violations |

---

## Physical Design and RTL-to-GDSII Implementation

<p align="center">
  <img src="assets/asic_flow.svg" alt="Micro-NPU RTL-to-GDSII Flow and Signoff Status" width="920"/>
</p>

An academic RTL-to-GDSII prototype ran in **Synopsys IC Compiler II (`U-2022.12-SP3`)** on the **November 1 (`5,831`-cell)** netlist ([`IMPLEMENTATION_SUMMARY.md`](physical_design/results/IMPLEMENTATION_SUMMARY.md)):

| Metric *(Nov 1 Baseline in ICC2)* | Result |
|---|---:|
| Die Dimensions / Final Utilization | `576.64 × 574.40 µm` / `60.96%` (`5,735` post-route cells) |
| Clock Skew (`func_ss` / `func_ff`) | `0.70 ns` (max lat `1.23 ns`) / `0.34 ns` (max lat `0.57 ns`) |
| Post-Route Worst Setup / Hold Slack | `+0.68 ns` (`WNS = 0.00 ns`) / `0.00 ns (MET)` *(ICC2 internal timer)* |
| GDSII Streamout | Generated (`9,297,920` bytes) |

The academic ASIC prototype was implemented through GDSII streamout. Final routing DRC closure and independent physical signoff remain outstanding: **564 routing DRC violations** (including **350 shorts**), **217 pre-route `CR-035` port blockage errors**, **0 inserted filler cells**, **1 `max_transition` violation**, no active antenna rules in the recorded run, no Calibre DRC/LVS or PrimeTime STA, no EM/IR analysis, and post-run Tcl script edits relative to the Nov 1 netlist baseline.

> **Publication Note:** Reported 180 nm synthesis and physical implementation metrics are summarized from archived EDA tool reports; foundry-dependent synthesis/ICC2 Tcl scripts, SDC constraints, and standard-cell layout captures are omitted from this public repository to respect foundry IP boundaries.

---

## Repository Structure

```text
.
├── .github/workflows/       # GitHub Actions Icarus Verilog CI workflow (rtl-verification.yml)
├── assets/                  # Self-contained SVGs (architecture, systolic array, DMA FSM, waveform, ASIC flow)
├── rtl/                     # Seven canonical Verilog-2001 files containing eight modules
├── verification/
│   ├── tb/                  # Nine self-checking Verilog testbenches
│   ├── scripts/             # Cross-platform PowerShell and Bash verification runners
│   ├── waveforms/           # Non-invasive VCD dump wrappers and GTKWave .gtkw views
│   └── results/             # Fresh verification summary (build/ runtime artifacts gitignored)
├── synthesis/
│   └── results/             # Logic synthesis QoR summary (SYNTHESIS_SUMMARY.md)
├── physical_design/
│   └── results/             # Physical implementation and signoff gap summary (IMPLEMENTATION_SUMMARY.md)
├── docs/                    # Architecture, DMA FSM, register map, limitations, and reproducibility guides
├── .gitignore               # Excludes PDK collateral, GDSII, gate netlists, builds, and VCD/WDB dumps
└── README.md
```

---

## Contributions & Limitations

- **Primary Individual Contributions (Group 9, Academic Project 2):** Architecture and RTL design of [`rtl/unpu_dma_engine.v`](rtl/unpu_dma_engine.v), 7-state FSM (`S_IDLE`..`S_DONE`), SRAM address generation and bounds checking, valid-ready handshaking, operand loading, computation synchronization (`S_FLUSH`), result writeback (`S_DRAIN`), and front-end integration coordination. Team verification, systolic array, synthesis, and physical design work was shared across Group 9 (teammate names pending owner review).
- **Future Work (Not Currently Implemented):** Configurable dimensions/`MATRIX_CFG` tiling, signed `INT8` arithmetic, programmable output scaling/ReLU, parameterized `TIMEOUT_CYCLES > 256` width fix, code-coverage/gate-level SDF verification, and full PD routing/DRC/signoff closure. See [`docs/KNOWN_LIMITATIONS.md`](docs/KNOWN_LIMITATIONS.md).

## Documentation Navigation

| Guide | Topic |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Canonical RTL architecture, module hierarchy, interfaces, and reset domains |
| [`docs/DMA_ENGINE.md`](docs/DMA_ENGINE.md) | Seven-state DMA FSM, transition conditions, bounds checks, and watchdog rules |
| [`docs/REGISTER_MAP.md`](docs/REGISTER_MAP.md) | APB3 decode rules and bit-level CSR definitions (`0x00`–`0x10`) |
| [`docs/KNOWN_LIMITATIONS.md`](docs/KNOWN_LIMITATIONS.md) | Confirmed errata, static inspection findings, unimplemented features, and PD gaps |
| [`docs/REPRODUCIBILITY.md`](docs/REPRODUCIBILITY.md) | Public simulation steps vs. licensed EDA/PDK flow dependencies |
| [`verification/results/VERIFICATION_SUMMARY.md`](verification/results/VERIFICATION_SUMMARY.md) | Fresh Icarus Verilog (`85/85`) vs. historical Vivado results and VCD timing |
| [`synthesis/results/SYNTHESIS_SUMMARY.md`](synthesis/results/SYNTHESIS_SUMMARY.md) | Separate Nov 1 & Nov 26 DC reports, latch time-borrowing, and script notes |
| [`physical_design/results/IMPLEMENTATION_SUMMARY.md`](physical_design/results/IMPLEMENTATION_SUMMARY.md) | Historical ICC2 prototype metrics and ten explicit signoff gaps |
