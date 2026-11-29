#!/usr/bin/env bash
# ==============================================================================
# Reproducible RTL Verification Runner for Micro-NPU (uNPU / npu_top)
# ==============================================================================
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
RTL_DIR="${REPO_ROOT}/rtl"
TB_DIR="${REPO_ROOT}/verification/tb"
BUILD_ROOT="${REPO_ROOT}/verification/build"

TEST_TARGET="all"
SIM_REQUEST="auto"
TIMEOUT_SEC=60
LIST_ONLY=0
DO_CLEAN=0

usage() {
    cat <<'EOF'
Usage: run_sim.sh [OPTIONS]
  --test <name|all>          Testbench to run (default: all)
  --sim <auto|iverilog|xsim> Simulator preference (default: auto)
  --timeout <sec>            Per-step timeout in seconds (default: 60)
  --list                     List available testbenches and exit
  --clean                    Remove verification/build/ directory
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --test)    TEST_TARGET="${2:-}"; shift 2 ;;
        --sim)     SIM_REQUEST="${2:-}"; shift 2 ;;
        --timeout) TIMEOUT_SEC="${2:-60}"; shift 2 ;;
        --list)    LIST_ONLY=1; shift ;;
        --clean)   DO_CLEAN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: Unknown option '$1'" >&2; usage >&2; exit 1 ;;
    esac
done

case "${SIM_REQUEST}" in
    auto|iverilog|xsim) ;;
    *) echo "ERROR: Invalid --sim value '${SIM_REQUEST}'" >&2; exit 1 ;;
esac

RTL_FILES=(
    "${RTL_DIR}/unpu_pe_array.v"
    "${RTL_DIR}/unpu_acc_bank.v"
    "${RTL_DIR}/unpu_csr_bank.v"
    "${RTL_DIR}/unpu_dma_engine.v"
    "${RTL_DIR}/unpu_apb_slave.v"
    "${RTL_DIR}/unpu_top.v"
    "${RTL_DIR}/npu_top.v"
)

ALL_TESTS=(
    "tb_unpu_top"
    "tb_top_reset_propagation"
    "tb_unpu_dma_engine"
    "tb_unpu_apb_slave"
    "tb_unpu_csr_bank"
    "tb_unpu_acc_bank"
    "tb_unpu_pe_array"
    "tb_systolic_array"
    "tb_pe_array_edge_cases"
)

get_dut() {
    case "$1" in
        tb_unpu_top)              echo "unpu_top" ;;
        tb_top_reset_propagation) echo "npu_top" ;;
        tb_unpu_dma_engine)       echo "unpu_dma_engine" ;;
        tb_unpu_apb_slave)        echo "unpu_apb_slave" ;;
        tb_unpu_csr_bank)         echo "unpu_csr_bank" ;;
        tb_unpu_acc_bank)         echo "unpu_acc_bank" ;;
        *)                        echo "unpu_pe_array" ;;
    esac
}

get_pass_regex() {
    case "$1" in
        tb_unpu_top)              echo 'RESULT:[[:space:]]*ALL[[:space:]]+11[[:space:]]+TOP-LEVEL SYSTEM TESTS PASSED' ;;
        tb_top_reset_propagation) echo 'VERDICT:[[:space:]]*CONFIRMED!' ;;
        tb_unpu_dma_engine)       echo 'RESULT:[[:space:]]*ALL[[:space:]]+5[[:space:]]+TESTS PASSED' ;;
        tb_unpu_apb_slave)        echo 'RESULT:[[:space:]]*ALL[[:space:]]+9[[:space:]]+TESTS PASSED' ;;
        tb_unpu_csr_bank)         echo 'RESULT:[[:space:]]*ALL[[:space:]]+5[[:space:]]+TESTS PASSED' ;;
        tb_unpu_acc_bank)         echo 'RESULT:[[:space:]]*ALL[[:space:]]+4[[:space:]]+TESTS PASSED' ;;
        tb_unpu_pe_array)         echo 'RESULT:[[:space:]]*ALL[[:space:]]+3[[:space:]]+TESTS PASSED' ;;
        tb_systolic_array)        echo 'RESULT:[[:space:]]*ALL[[:space:]]+26[[:space:]]+TESTS PASSED' ;;
        tb_pe_array_edge_cases)   echo 'RESULT:[[:space:]]*ALL[[:space:]]+14[[:space:]]+EXHAUSTIVE EDGE-CASE TESTS PASSED' ;;
    esac
}

if [[ "${LIST_ONLY}" -eq 1 ]]; then
    printf "%-28s %-18s %s\n" "Testbench" "DUT" "Path"
    printf "%-28s %-18s %s\n" "---------" "---" "----"
    for t in "${ALL_TESTS[@]}"; do
        printf "%-28s %-18s %s\n" "${t}" "$(get_dut "${t}")" "verification/tb/${t}.v"
    done
    exit 0
fi

if [[ "${DO_CLEAN}" -eq 1 ]]; then
    rm -rf "${BUILD_ROOT}"
    echo "Cleaned build directory: ${BUILD_ROOT}"
    if [[ "${TEST_TARGET}" == "clean" ]]; then
        exit 0
    fi
fi

for rf in "${RTL_FILES[@]}"; do
    if [[ ! -f "${rf}" ]]; then
        echo "ERROR: Missing canonical RTL file: ${rf}" >&2
        exit 1
    fi
done

SELECTED_TESTS=()
if [[ "${TEST_TARGET}" == "all" ]]; then
    SELECTED_TESTS=("${ALL_TESTS[@]}")
else
    norm="${TEST_TARGET%.v}"
    found=0
    for t in "${ALL_TESTS[@]}"; do
        if [[ "${t}" == "${norm}" ]]; then
            SELECTED_TESTS+=("${t}")
            found=1
        fi
    done
    if [[ "${found}" -eq 0 ]]; then
        echo "ERROR: Unknown testbench '${TEST_TARGET}'. Use --list for valid names." >&2
        exit 1
    fi
fi

for t in "${SELECTED_TESTS[@]}"; do
    if [[ ! -f "${TB_DIR}/${t}.v" ]]; then
        echo "ERROR: Missing testbench file: ${TB_DIR}/${t}.v" >&2
        exit 1
    fi
done

# Auto-append standard Windows user/system Icarus Verilog install paths if present
_local_iv=""
if [[ -n "${LOCALAPPDATA:-}" ]]; then
    if command -v cygpath >/dev/null 2>&1; then
        _local_iv="$(cygpath -u "${LOCALAPPDATA}")/Programs/iverilog/bin"
    else
        _local_iv="${LOCALAPPDATA}/Programs/iverilog/bin"
    fi
fi
for extra_dir in "${_local_iv}" "/c/iverilog/bin"; do
    if [[ -n "${extra_dir}" ]] && [[ -d "${extra_dir}" ]] && [[ ":${PATH}:" != *":${extra_dir}:"* ]]; then
        export PATH="${PATH}:${extra_dir}"
    fi
done

SIM_KIND=""
has_iverilog() { command -v iverilog >/dev/null 2>&1 && command -v vvp >/dev/null 2>&1; }
has_xsim()     { command -v xvlog >/dev/null 2>&1 && command -v xelab >/dev/null 2>&1 && command -v xsim >/dev/null 2>&1; }

if [[ "${SIM_REQUEST}" == "iverilog" ]]; then
    has_iverilog && SIM_KIND="iverilog"
elif [[ "${SIM_REQUEST}" == "xsim" ]]; then
    has_xsim && SIM_KIND="xsim"
else
    if has_iverilog; then
        SIM_KIND="iverilog"
    elif has_xsim; then
        SIM_KIND="xsim"
    fi
fi

if [[ -z "${SIM_KIND}" ]]; then
    echo "WARNING: No compatible Verilog simulator found (checked iverilog/vvp and Vivado xvlog/xelab/xsim)." >&2
    echo "Install Icarus Verilog or add Vivado XSim binaries to PATH, then re-run." >&2
    exit 2
fi

run_with_timeout() {
    local log_file="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "${TIMEOUT_SEC}" "$@" >"${log_file}" 2>&1
    else
        "$@" >"${log_file}" 2>&1
    fi
}

FAIL_REGEX='(\[FAIL\]|\[MISMATCH\]|\[ERROR\]|\[TIMEOUT\]|ERRORS detected|TESTS FAILED|VERDICT:[[:space:]]*FAILED|Errors[[:space:]]*:[[:space:]]*[1-9][0-9]*|\$fatal|\bFatal:)'

mkdir -p "${BUILD_ROOT}"
echo "Using simulator: ${SIM_KIND}"
printf "\n%-26s %-16s %-8s %-10s %-8s %s\n" "Testbench" "DUT" "Compile" "Sim" "Result" "Notes"
printf "%-26s %-16s %-8s %-10s %-8s %s\n" "---------" "---" "-------" "---" "------" "-----"

ANY_FAIL=0
for t in "${SELECTED_TESTS[@]}"; do
    tb_file="${TB_DIR}/${t}.v"
    tb_build="${BUILD_ROOT}/${t}"
    rm -rf "${tb_build}"
    mkdir -p "${tb_build}"

    compile_status="FAIL"
    sim_status="SKIP"
    overall="FAIL"
    notes=""
    rc=0

    (
        cd "${tb_build}" || exit 1
        if [[ "${SIM_KIND}" == "iverilog" ]]; then
            run_with_timeout "compile.log" iverilog -g2005-sv -Wall -s "${t}" -o "${t}.vvp" "${RTL_FILES[@]}" "${tb_file}"
            rc=$?
            if [[ $rc -ne 0 ]]; then
                exit 10
            fi
            run_with_timeout "sim.log" vvp "${t}.vvp"
            rc=$?
            if [[ $rc -eq 124 ]]; then
                exit 124
            elif [[ $rc -ne 0 ]]; then
                exit 20
            fi
        else
            run_with_timeout "compile.log" xvlog -work work -relax "${RTL_FILES[@]}" "${tb_file}" || exit 10
            run_with_timeout "elab.log" xelab -debug off "work.${t}" -s "${t}_sim" || exit 11
            run_with_timeout "sim.log" xsim "${t}_sim" --runall --nolog
            rc=$?
            if [[ $rc -eq 124 ]]; then
                exit 124
            elif [[ $rc -ne 0 ]]; then
                exit 20
            fi
        fi
    )
    sub_rc=$?

    if [[ $sub_rc -eq 10 ]]; then
        notes="Compilation failed (see compile.log)"
    elif [[ $sub_rc -eq 11 ]]; then
        notes="Elaboration failed (see elab.log)"
    elif [[ $sub_rc -eq 124 ]]; then
        compile_status="PASS"
        sim_status="TIMEOUT"
        notes="Simulation exceeded ${TIMEOUT_SEC}s timeout"
    elif [[ $sub_rc -eq 20 ]]; then
        compile_status="PASS"
        sim_status="RUNTIME_ERR"
        notes="Simulator exited non-zero"
    elif [[ $sub_rc -eq 0 ]]; then
        compile_status="PASS"
        sim_status="DONE"
        pass_re="$(get_pass_regex "${t}")"
        if grep -Eq "${FAIL_REGEX}" "${tb_build}/sim.log"; then
            notes="Failure pattern found in sim.log"
        elif grep -Eq "${pass_re}" "${tb_build}/sim.log"; then
            if [[ "${t}" == "tb_top_reset_propagation" ]] && ! grep -Eq 'Errors[[:space:]]*:[[:space:]]*0([^0-9]|$)' "${tb_build}/sim.log"; then
                notes="Missing 'Errors : 0' confirmation in sim.log"
            else
                overall="PASS"
                notes="Verified explicit pass banner with 0 errors"
            fi
        else
            notes="Expected pass banner missing from sim.log"
        fi
    fi

    [[ "${overall}" != "PASS" ]] && ANY_FAIL=1
    printf "%-26s %-16s %-8s %-10s %-8s %s\n" "${t}" "$(get_dut "${t}")" "${compile_status}" "${sim_status}" "${overall}" "${notes}"
done

echo ""
echo "Build artifacts and logs stored under: ${BUILD_ROOT}"
exit "${ANY_FAIL}"
