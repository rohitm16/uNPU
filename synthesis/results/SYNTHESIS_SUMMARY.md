# ASIC Logic Synthesis Summary (`npu_top` — 180 nm CMOS `4M1L`)

This document summarizes the canonical ASIC logic synthesis runs performed with **Synopsys Design Compiler `T-2022.03-SP5`** targeting a **180 nm CMOS standard-cell library (`4M1L`)** at **60 MHz (`16.67 ns`)**. The corresponding SDC constraint file and Design Compiler Tcl flow script reference foundry library names and are omitted from this public repository.

Two distinct 4M1L synthesis runs exist in the canonical source history (`reports/` from **November 1** and `reports_2/` from **November 26**). Their metrics are reported strictly separately below.

> **Publication & Reproduction Note:** Reported metrics are compiled from archived EDA synthesis reports and remain subject to institutional/foundry publication policy. Raw `.db`/`.lib` technology files, gate-level netlists (`*_gate.v`), `.ddc`, `.sdf`, license-bearing logs, SDC constraints, and Tcl flow scripts are excluded from this public repository. Re-running synthesis requires licensed Synopsys DC-Ultra and an authorized 180 nm 4M1L PDK installation.

---

## 1. November 1 Synthesis Run (Baseline Consumed by Physical Design)

This earlier 4M1L synthesis run produced the synthesized gate-level netlist (`npu_top_gate.v`, 5,831 leaf cells) that was subsequently imported into Synopsys ICC2 for the recorded physical design run.

| Metric | Value | Unit / Detail |
|---|---|---|
| **Tool & Library** | Synopsys DC `T-2022.03-SP5` / Slow corner (`SS`, `1.62 V`, `125 °C`) + Fast corner (`FF`, `-40 °C`) | 180 nm CMOS `4M1L` |
| **Target Clock Period / Freq** | `16.67` / `60` | ns / MHz |
| **Leaf Cell Count** | `5,831` | cells (`4,600` comb / `1,231` seq / `663` buf+inv) |
| **Combinational Area** | `111,283.581598` | µm² |
| **Non-Combinational (Seq) Area** | `74,813.261833` | µm² |
| **Buf / Inv Area** | `7,651.319972` | µm² |
| **Total Cell Area** | `186,096.843431` | µm² |
| **Estimated Net Area** | `5,406.574389` | µm² |
| **Total Design Area** | `191,503.417821` | µm² |
| **Setup WNS / TNS / Violating Paths** | `0.00` / `0.00` / `0` | ns / ns / paths *(via ICG latch time borrowing; critical path `12.72 ns`, `37` levels)* |
| **Worst Hold Slack** | `+0.128` (`WNS = 0.00`) | ns (MET) |
| **Clock Gating (`ICG`)** | `42` ICG cells / `725` of `1,189` registers gated (`60.98%`) | `clock_gating.rpt` |
| **Estimated Total Power (`1.62 V` SS)** | `1.928` | mW (`0.207` mW switch, `1.719` mW internal, `2.26e+06` pW leakage) |
| **Net DRC Violations** | `0` (`max_transition = 0`, `max_capacitance = 0`, `max_fanout = 0`) | `qor.rpt` |
| **Constraint Violators Entry** | `max_leakage_power`: actual `2,982,142.750` vs req `0.000` | Script error artifact (Section 4) |

### November 1 Hierarchical Area Breakdown (`area_hierarchical.rpt`)

| Instance / Module | Cell Area (µm²) | Share of Total |
|---|---:|---:|
| `npu_top` (Top Total) | `186,096.8434` | `100.0%` |
| `u_unpu_top/u_pe_array` (`unpu_pe_array`) | `126,888.1126` | `68.2%` |
| `u_unpu_top/u_acc_bank` (`unpu_acc_bank`) | `27,815.5506` | `14.9%` |
| `u_unpu_top/u_dma_engine` (`unpu_dma_engine`) | `18,685.4401` | `10.0%` |
| `u_unpu_top/u_apb_slave` (`unpu_apb_slave`, incl. `u_csr_bank`) | `12,064.8401` | `6.5%` |
| — `u_unpu_top/u_apb_slave/u_csr_bank` (`unpu_csr_bank`) | `11,277.6701` | `6.1%` |

---

## 2. November 26 Synthesis Run (Latest Canonical Synthesis Baseline)

This later 4M1L synthesis run (`reports_2/`) reflects identical RTL sources compiled with `verilogout_no_tri true` and `set_fix_multiple_port_nets -all -buffer_constants` cleanly removing Verilog `assign` / tri-state feedthrough constructs prior to handoff (`+19` buffer/inverter cells vs November 1).

| Metric | Value | Unit / Detail |
|---|---|---|
| **Tool & Library** | Synopsys Design Compiler `T-2022.03-SP5` / Slow corner (`SS`, `1.62 V`, `125 °C`) + Fast corner (`FF`, `-40 °C`) | 180 nm CMOS `4M1L` |
| **Target Clock Period / Freq** | `16.67` / `60` | ns / MHz |
| **Leaf Cell Count** | `5,850` | cells |
| **Combinational Cells** | `4,619` | cells |
| **Sequential Cells** | `1,231` | cells *(including flip-flops and 42 ICG latches)* |
| **Buffer / Inverter Cells** | `706` (`60` buffers, `653` inverters in QoR) | cells |
| **Combinational Area** | `111,521.851592` | µm² |
| **Non-Combinational (Seq) Area** | `74,803.861832` | µm² |
| **Buf / Inv Area** | `8,049.429969` | µm² |
| **Total Cell Area** | `186,325.713423` | µm² |
| **Estimated Net Area** | `5,408.931488` | µm² |
| **Total Design Area** | `191,734.644911` | µm² |
| **Worst Setup Slack (`clk`) / WNS / TNS** | `0.00` / `0.00` / `0.00` (`0` violating paths) | ns / ns / paths *(critical path `12.72 ns`, `37` levels)* |
| **Worst Setup Path (ICG Latch Borrow)** | `14.123` arrival, `0.000` slack *(borrows `5.540` ns from low-level-sensitive ICG latch)* | `src_addr_r_reg[4] -> clk_gate_dma_addr_reg/latch` |
| **Worst FF-to-FF Setup Slack** | `+2.616` (`14.131` arrival vs `16.747` required) | ns (`src_addr_r_reg[4] -> wait_cnt_r_reg[0]`, MET) |
| **Hold WNS / TNS / Worst Hold Slack** | `0.00` / `0.00` / `+0.128` | ns (MET) |
| **Clock Gating (`ICG`)** | `42` integrated clock-gating cells | `725` of `1,189` registers gated (`60.98%`) |
| **Estimated Total Power (`1.62 V` SS)** | `1.925` | mW (`0.206` mW switch, `1.716` mW internal, `2.27e+06` pW leakage) |
| **Net DRC Violations** | `0` (`max_transition = 0`, `max_capacitance = 0`, `max_fanout = 0`) | `qor.rpt` |
| **Constraint Violators Entry** | `max_leakage_power`: actual `2,990,852.500` vs req `0.000` | Script error artifact (Section 4) |

### November 26 Hierarchical Area Breakdown (`reports_2/area_hierarchical.rpt`)

| Instance / Module | Cell Area (µm²) | Share of Total |
|---|---:|---:|
| `npu_top` (Top Total) | `186,325.7134` | `100.0%` |
| `u_unpu_top/u_pe_array` (`unpu_pe_array`) | `126,662.3826` | `68.0%` |
| `u_unpu_top/u_acc_bank` (`unpu_acc_bank`) | `27,809.2806` | `14.9%` |
| `u_unpu_top/u_dma_engine` (`unpu_dma_engine`) | `19,114.9601` | `10.3%` |
| `u_unpu_top/u_apb_slave` (`unpu_apb_slave`, incl. `u_csr_bank`) | `12,089.9201` | `6.5%` |
| — `u_unpu_top/u_apb_slave/u_csr_bank` (`unpu_csr_bank`) | `11,302.7501` | `6.1%` |

*(Note: `reports_2/area_hierarchical.rpt` also reports `5,939` hierarchical leaf instances across all sub-cells including unfolded ICG internals vs `5,850` leaf cells in `reports_2/qor.rpt`.)*

---

## 3. Setup Time Borrowing Explained

In both 4M1L runs, `report_qor` lists **Setup WNS = `0.00 ns`** alongside a **`12.72 ns` critical path length**. Inspection of `timing_setup_max.rpt` reveals why:

1. Because synthesis enables `-gate_clock` with `-sequential_cell latch`, Design Compiler inserts 42 **low-level-sensitive** Integrated Clock Gating (ICG) latches (transparent while `clk = 0`, latching on the falling clock edge at `8.333 ns`). Enable paths closing into these latches can borrow time across the transparent low half-cycle.
2. The worst 27 setup paths all originate at `u_csr_bank/src_addr_r_reg[*]`, pass through the `+16` adder generating `cfg_act_addr` and the `32 KB` SRAM bounds comparators in `u_dma_engine`, and terminate at `clk_gate_dma_addr_reg/latch` (arrival `14.123 ns`, borrowing **`5.540 ns`** from the low-level-sensitive latch to meet `0.000 ns` slack).
3. By contrast, the slowest true **flip-flop-to-flip-flop** path (`src_addr_r_reg[4] -> wait_cnt_r_reg[0]`, arrival `14.131 ns`) closes with **`+2.616 ns` positive setup slack** at `60 MHz`.

---

## 4. Known Leakage-Constraint Script Issue

In the archived synthesis Tcl flow script (excluded from the public repository), the post-compile reporting section attempts to clear any default zero leakage target before running `report_constraint -all_violators`:

```tcl
catch {remove_attribute [current_design] max_leakage_power}
catch {set_max_leakage_power -ignore}
catch {set_max_leakage_power 100000000.0}
```

In Synopsys DC `T-2022.03-SP5`, `set_max_leakage_power -ignore` fails with **`CMD-010`** (`unknown option '-ignore'`), and the following `set_max_leakage_power 100000000.0` fails with **`CMD-007`**. As a result, a `0.000` maximum leakage target remained in effect during reporting, producing the sole violation listed in `constraint_violators.rpt` (`2,982,142.750` on Nov 1; `2,990,852.500` on Nov 26 vs `0.000`). Both runs have **0** timing violations and **0** net DRC (`max_transition`, `max_capacitance`, `max_fanout`) violations.

---

## 5. Additional Audit Notes (`check_design` & `check_timing`)

- **`check_design` (327 warnings, 0 errors):** Expected RTL structural warnings (`LINT-32` unused upper `[31:20]` bits on `psum_in_0..3`, `LINT-31` `psum_bottom_out` sharing wires with unused `psum_array_out`, `LINT-2` right-edge `act_h[*][4]` unloaded outputs, `LINT-29` `result_data -> dma_wdata` combinational feedthrough, `LINT-52` constant `pready = 1'b1`).
- **`check_timing`:** Flags expected ideal high-fanout nets (`clk`, `rst_n`, `cfg_soft_rst`) and unclocked async `rst_n` input delay (false-pathed in the archived `npu_top` SDC constraints).
- **SDC Note:** The archived 60 MHz (`16.67 ns`) `npu_top` SDC constraint file applies `set_multicycle_path 2` on APB readback `{paddr[*] psel} -> {prdata[*]}`; no separate `unpu_top` SDC exists in the canonical tree (`TOP_MODULE=npu_top` is the target).
