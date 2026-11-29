# Flow Reproducibility Guide

This guide documents what can be reproduced directly from the public files in this repository versus which flows require external licensed EDA tools and foundry collateral.

---

## 1. Reproducibility Matrix

| Flow Stage | Status | Requirements & Notes |
|---|---|---|
| **RTL Simulation** | **Publicly Reproducible** *(pending simulator install)* | All 7 files in `rtl/` and all 9 testbenches in `verification/tb/` are self-contained with zero vendor primitives or external hex files. Requires only Icarus Verilog (`iverilog`/`vvp`) or Xilinx Vivado XSim (`xvlog`/`xelab`/`xsim`). |
| **ASIC Logic Synthesis** | **Requires Commercial EDA + Foundry PDK** | Requires **Synopsys Design Compiler (`dc_shell` / `compile_ultra`)**, DesignWare (`dw_foundation.sldb`), licensed **180 nm 4M1L `.db`** slow/fast standard-cell timing libraries, and the locally archived SDC/Tcl flow collateral (excluded from this public repository). |
| **Physical Design & GDSII** | **Requires Commercial EDA + Foundry PDK + External Signoff Decks** | Requires **Synopsys ICC2 (`icc2_shell`) & ICC2-LM (`icc2_lm_shell`)**, proprietary technology `.tf`/`.lef`, StarRC `.tlup`/`.map`, standard-cell `.db`/`.lef`/`.gds` views, external Calibre DRC/LVS rule decks, and the locally archived ICC2 flow scripts (excluded from this public repository). |

---

## 2. Reproducing Functional RTL Verification

### Required Tools
- **Preferred Open-Source Simulator:** Icarus Verilog (`iverilog` + `vvp`, compiled in `-g2005-sv` mode for Verilog-2001/2005 RTL + minor SystemVerilog testbench keywords `logic`/`bit`/`byte`).
- **Alternate Commercial Simulator:** Xilinx Vivado XSim (`xvlog`, `xelab`, `xsim`).

### Verification Script Usage

Canonical compilation order embedded in both runner scripts:
`unpu_pe_array.v` → `unpu_acc_bank.v` → `unpu_csr_bank.v` → `unpu_dma_engine.v` → `unpu_apb_slave.v` → `unpu_top.v` → `npu_top.v`

**Windows (PowerShell):**
```powershell
.\verification\scripts\run_sim.ps1 -List
.\verification\scripts\run_sim.ps1 -Test all
.\verification\scripts\run_sim.ps1 -Test tb_unpu_top -Simulator iverilog -TimeoutSec 60
```

**Linux / macOS / Git Bash (Bash):**
```bash
./verification/scripts/run_sim.sh --list
./verification/scripts/run_sim.sh --test all
./verification/scripts/run_sim.sh --test tb_unpu_top --sim iverilog --timeout 60
```

All generated compilation binaries, XSim snapshots, `.vcd` waveforms (`tb_systolic_array.vcd`), and `compile.log`/`sim.log` files are placed under `verification/build/<testbench>/` (gitignored).

---

## 3. External ASIC Synthesis Requirements

Foundry-referenced synthesis constraints and Design Compiler Tcl flow scripts are omitted from this public repository. Reproducing ASIC synthesis from the locally archived flow requires:

- **EDA Tool:** Synopsys Design Compiler `T-2022.03-SP5` (or compatible `dc_shell` with DC-Ultra & DesignWare).
- **Foundry Collateral:** Authorized 180 nm 4M1L standard-cell PDK providing slow-corner (`1.62 V / 125 °C`) and fast-corner (`1.98 V / -40 °C`) compiled `.db` timing libraries and optional `.sdb` symbol libraries (pointed to by environment overrides in the archived private script).
- Outputs in a full internal workspace are directed into gitignored `synthesis/build/syn_output_npu_top_4M1L/`.

---

## 4. External Physical Design Requirements

Foundry-referenced IC Compiler II flow scripts (`common_setup` and stages 1–7) are omitted from this public repository. Reproducing the physical design flow from the locally archived collateral requires:

- **EDA Tools:** Synopsys IC Compiler II Library Manager (`icc2_lm_shell`, tested with `V-2023.12-SP4`) and IC Compiler II (`icc2_shell`, tested with `U-2022.12-SP3`).
- **Required Proprietary Collateral (Excluded from Public Repo):**
  - Technology collateral: 4M1L technology file (`.tf`), 4-metal technology `.lef`, StarRC `.tlup` parasitic model and layer `.map`, and GDSII layer streamout map.
  - Standard-cell views: standard-cell `.lef`, slow/fast `.db` timing libraries, and standard-cell `.gds` layout views.
  - Synthesized handoff: `npu_top_gate.v` and `npu_top_out.sdc` from the synthesis netlist output directory.
- **Stage Execution Order (Archived Private Flow):**
  1. Library preparation (`icc2_lm_shell`) to build the target 180 nm 4M1L reference NDM library, followed by design library setup (`icc2_shell`).
  2. Floorplan → Power Plan → Placement → Clock Tree Synthesis (CTS) → Routing → GDSII Streamout & Signoff Reporting.

---

## 5. Archived Synthesis & Physical Design Script Provenance Note

In the complete local engineering archive (`micro-npu-github`), the synthesis and physical-design Tcl scripts had machine-specific paths and institutional server fallbacks removed during repository reconstruction and were **not** re-executed against commercial EDA tools or PDKs. Those scripts, SDC constraints, and standard-cell layout imagery are withheld from this public repository pending institutional/foundry review.
