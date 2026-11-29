# Physical Design Implementation Summary (`npu_top` — 180 nm CMOS `4M1L`)

This document summarizes the RTL-to-GDSII physical design prototype executed in **Synopsys IC Compiler II (`U-2022.12-SP3`)** and **ICC2 Library Manager (`V-2023.12-SP4`)** targeting a **180 nm CMOS `4M1L`** (`M1`, `M2`, `M3`, `TOP_M`) standard-cell process.

> **IMPORTANT SIGNOFF DISCLAIMER:**  
> This physical implementation is an **academic RTL-to-GDSII prototype only**. It is **NOT tapeout-ready, NOT fabricated, NOT silicon-tested, and NOT signoff-clean**. Although GDSII streamout succeeded, the recorded database contains unclosed routing DRC violations (including shorts), zero filler cells, a post-route `max_transition` violation, and no external Calibre DRC/LVS or PrimeTime STA signoff. Furthermore, foundry-dependent IC Compiler II Tcl scripts, layout captures, proprietary PDK files, binary `.dlib`/`.ndm` databases, `.def`, `.spef`, and `npu_top.gds` are excluded from this public repository. Reported metrics remain subject to institutional and foundry publication policies.

---

## 1. Input Baseline & Execution Provenance

- **EDA Tools:** Synopsys IC Compiler II `U-2022.12-SP3` (`linux64`), ICC2 Library Manager `V-2023.12-SP4`
- **Target Process / Metal Stack:** 180 nm CMOS SVt library, `4M1L` (`M1` horiz, `M2` vert, `M3` horiz, `TOP_M` vert)
- **Netlist Consumed by PD:** **November 1 DC synthesis baseline** containing **`5,831` leaf cells** (`186,096.843431 µm²` cell area, `5,406.574389 µm²` net area) — *not* the November 26 re-synthesized netlist (`5,850` cells)
- **Script Synchronization Note:** Several archived ICC2 stage Tcl scripts (data preparation, CTS, routing, and signoff) were updated *after* the recorded November 26 ICC2 run; therefore the recorded reports reflect pre-edit execution behavior

---

## 2. Stage-by-Stage Implementation Flow & Verified Metrics

### Stage Summary

1. **Stage 1 — Data Preparation & NDM Build:**  
   The 180 nm 4M1L reference NDM library and design library `npu_top_design.dlib` were created on **November 1** with `0` `check_design` errors (omitting physical-only feedthrough/filler cells in that NDM build). Dual-corner MCMM scenarios (`func_ss` for setup at `1.62 V / 125 °C` and `func_ff` for hold at `1.98 V / -40 °C`) were configured using the 4M1L typical StarRC TLU+ parasitic model.
2. **Stage 2 — Floorplanning:**  
   Executed November 7 on the 5,831-cell netlist: rectangular die **`576.64 × 574.40 µm`** (`331,222.016 µm²`), core area **`308,601.216 µm²`**, initial utilization `60.31%`, all **`207` signal ports** placed on Side 3 (top edge) across `M2`, `M3`, and `TOP_M`.
3. **Stage 3 — Power Planning:**  
   `VDD`/`VSS` core rings (`TOP_M` horizontal + `M3` vertical), `M1` standard-cell follow-pin rails (`0.74 µm`), and PG straps (`M3`/`TOP_M`) created with `0` PG DRC errors (`check_pg_drc_powerplan.rpt`).
4. **Stage 4 — Placement:**  
   `place_opt` completed (`5,696` post-opt cells, utilization `60.03%`, total wirelength `278,629.01 µm`, `0` legality violations, setup WNS `+0.61 ns`, hold WNS `0.00 ns`).
5. **Stage 5 — Clock Tree Synthesis:**  
   `clock_opt` completed (`5,733` cells, **`24` clock repeaters**, **`5` tree levels**, **`1,231` sinks**):
   - **SS Corner (`func_ss`) Skew / Max Latency:** **`0.70 ns`** skew / **`1.23 ns`** max latency
   - **FF Corner (`func_ff`) Skew / Max Latency:** **`0.34 ns`** skew / **`0.57 ns`** max latency
   - Post-CTS timing: Setup WNS `+0.71 ns`, Hold WNS `0.00 ns`, `0` legality violations.
6. **Stage 6 — Routing:**  
   Zroute `route_auto` + `route_opt` completed (`5,735` cells: `4,504` combinational, `1,231` sequential; final cell area `188,119.232 µm²`; final utilization **`60.96%`**; total routed wirelength `299,752 µm`; `0` open nets; `0` legality violations). Filler insertion failed (`0` fillers inserted because the Nov 1 NDM lacked physical-only filler cells).
7. **Stage 7 — Parasitic Extraction & Post-Route STA:**  
   Built-in ICC2 TLU+ extraction produced SS (`125 °C`) and FF (`-40 °C`) `.spef` files (`10,073,051 B` each). Internal ICC2 timer results:
   - **Post-route Setup Critical Path Slack (`func_ss`):** **`+0.68 ns`** (`WNS = 0.00 ns`, `TNS = 0.00 ns`, `0` violations; critical path `14.68 ns`, `59` logic levels, `dma_addr_reg[2] -> dma_addr_reg[31]`)
   - **Post-route Worst Hold Slack (`func_ff`):** **`0.00 ns`** (MET; `0` violations; `psum_out_reg[4] -> acc_reg[3][0][4]`, `0.71 ns`)
   - **Post-route Vectorless Power (`func_ff`, `1.98 V`, `-40 °C`):** `4.05 mW` dynamic (`3.21 mW` internal + `0.843 mW` switching) and `0.272 µW` leakage (not directly comparable to DC's `1.925 mW` at `1.62 V` SS).
8. **Stage 8 — GDSII Streamout:**  
   `write_gds -hierarchy all` merged foundry standard-cell GDSII to produce `npu_top.gds` (**`9,297,920` bytes**).

### Verified Physical Design Metrics Summary

| Metric | Verified Value | Stage / Report Source |
|---|---|---|
| **Die Dimensions (W × H / Area)** | `576.64 × 574.40 µm` (`331,222.016 µm²`) | `npu_top_signoff.def`, `design_signoff.rpt` |
| **Core Area** | `308,601.216 µm²` | `design_signoff.rpt` |
| **Final Cell Count / Area** | `5,735` cells / `188,119.232 µm²` | `design_signoff.rpt` |
| **Final Utilization** | `60.96%` | `utilization_route.rpt`, `design_signoff.rpt` |
| **SS Clock Skew (`func_ss`)** | `0.70 ns` (max latency `1.23 ns`) | `clock_qor_cts.rpt` |
| **FF Clock Skew (`func_ff`)** | `0.34 ns` (max latency `0.57 ns`) | `clock_qor_cts.rpt` |
| **Post-Route Setup WNS (`func_ss`)** | `+0.68 ns` | `qor_signoff.rpt`, `timing_signoff_setup.rpt` |
| **Post-Route Hold WNS (`func_ff`)** | `0.00 ns` | `qor_signoff.rpt`, `timing_signoff_hold.rpt` |
| **Cell Legality / PG DRC / Open Nets** | `0` violations / `0` PG DRC errors / `0` open nets | `check_legality_signoff.rpt`, `check_pg_drc_signoff.rpt`, `check_routes_signoff.rpt` |
| **Generated GDSII File Size** | `9,297,920` bytes | `final_signoff_summary.rpt` |

---

## 3. Explicit Signoff Limitations (All Must Be Resolved Before Any Tapeout)

The recorded physical implementation exhibits **ten critical signoff gaps and limitations**:

1. **564 Routing DRC Violations (Including 350 Shorts):** `check_routes_signoff.rpt` reports `564` total violations (`350` net-to-net shorts, `116` different-net spacing, `81` connection-not-within-pin, `9` same-net spacing, `6` minimum-width, `2` via-cut spacing).
2. **217 Pre-Route Port Blockage Errors:** `check_design_pre_route.rpt` flags `217` `CR-035` port-access blockage errors prior to routing.
3. **Zero Inserted Filler Cells:** Filler insertion failed (`WARNING: No filler cells found in library`) because the November 1 NDM omitted physical-only feedthrough/filler cells; N-well and substrate continuity across empty core sites are unverified.
4. **One `max_transition` Violation:** `qor_signoff.rpt` reports `1` unresolved maximum-transition DRV violation (masked in `constraints_signoff.rpt` by `UIC-057` inactive-scenario error).
5. **No Active Antenna Rules in Recorded Run:** During the recorded Nov 26 execution, Zroute logged `ZRT-309: Turn off antenna since no rule is specified`. Foundry antenna rules were only added *later* into the archived routing stage script.
6. **No Independent Calibre DRC / LVS Signoff:** Neither Siemens Calibre (nor Synopsys ICV) physical DRC or Layout-vs-Schematic (LVS) verification was executed; LVS collateral does not exist in the project.
7. **No Independent PrimeTime Signoff STA:** Post-route timing relies solely on ICC2's built-in internal timer and built-in TLU+ parasitic extractor rather than standalone StarRC + PrimeTime signoff across full PVT/OCV corners.
8. **No EM / IR-Drop Analysis:** Static/dynamic IR drop and signal/power electromigration analysis (e.g., RedHawk / PrimeRail) were not performed.
9. **Stale Netlist Baseline (Nov 1 vs. Nov 26):** ICC2 implemented the **November 1** DC netlist (`5,831` cells) rather than the final **November 26** DC netlist (`5,850` cells with `verilogout_no_tri` + constant/multi-port net buffering).
10. **Post-Run Script Edits (Scripts Out of Sync with Reports):** The archived data-preparation (NDM rebuild guard), CTS, routing (antenna rules & incremental repair passes), and signoff scripts were modified *after* the November 26 run completed; re-running the archived flow scripts is expected to behave differently from the recorded reports.

---

## 4. Public Exclusion Note for Physical Design Scripts

The eight IC Compiler II Tcl scripts (`common_setup` and stages 1–7) are excluded from this public repository because the routing and setup scripts reference foundry standard-cell families (filler/feedthrough cells, antenna diodes, clock buffers/inverters, and library corners) as well as 4-metal technology LEF antenna ratios. Full scripts remain archived locally pending foundry NDA review.
