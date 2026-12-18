#!/usr/bin/env bash
# Run the swapd P models, their exported tables, and the Go conformance test.
#
# Every model has a generated version x scenario x mutation matrix
# (test/matrix.tsv). A "green" cell must find no bug under both the random
# and the PCT scheduler. A "bug" cell must find a bug whose log contains the
# expected text; a clean run there fails the script, because a model that no
# longer finds its own counterexample has stopped checking anything.
#
# Environment:
#   SCHEDULES  schedules per scheduler and cell (default 200)
#   SEED       checker seed, fixed so a run is reproducible (default 1)
#   MAX_STEPS  scheduling steps per schedule (default 5000)
#   PCT        PCT priority switch points (default 3)
#   MODELS     space-separated subset of models to run
#   SKIP_GO=1  skip the Go conformance test
#   TRACE_DIR  if set, copy every counterexample log there
#   UPDATE_TABLES=1  rewrite the checked-in exported tables
#   SKIP_MATRIX=1    run only the table exports

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
P_ROOT="$(dirname "$SCRIPT_DIR")"
REPO_ROOT="$(cd "$P_ROOT/../.." && pwd)"

SCHEDULES="${SCHEDULES:-200}"
MAX_STEPS="${MAX_STEPS:-5000}"
PCT="${PCT:-3}"
MODELS="${MODELS:-dispatchlane controljournal paymentbridge}"
EXPECTED_P_VERSION="3.0.4"

export PATH="$HOME/.dotnet/tools:$HOME/.dotnet:$PATH"
export DOTNET_ROOT="${DOTNET_ROOT:-$HOME/.dotnet}"

if ! command -v p >/dev/null 2>&1; then
    echo "Error: P compiler not found"
    echo "Install with: dotnet tool install --global P --version 3.0.4"
    exit 1
fi

P_VERSION="$(p --version 2>/dev/null | awk '/^P version / {print $NF; exit}')"
case "$P_VERSION" in
    "${EXPECTED_P_VERSION}" | "${EXPECTED_P_VERSION}.0") ;;
    *)
        echo "Error: expected P ${EXPECTED_P_VERSION}, got ${P_VERSION:-unknown}"
        exit 1
        ;;
esac

WORK="$(mktemp -d "${TMPDIR:-/tmp}/swapd-p.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# model_dll maps a model directory to its compiled assembly name.
model_dll() {
    case "$1" in
        dispatchlane) echo "DispatchLaneModels" ;;
        controljournal) echo "ControlJournalModels" ;;
        paymentbridge) echo "PaymentBridgeModels" ;;
    esac
}

# model_proj maps a model directory to its project file.
model_proj() {
    case "$1" in
        dispatchlane) echo "$P_ROOT/dispatchlane/DispatchLane.pproj" ;;
        controljournal) echo "$P_ROOT/controljournal/ControlJournal.pproj" ;;
        paymentbridge) echo "$P_ROOT/paymentbridge/PaymentBridge.pproj" ;;
    esac
}

# run_check runs one checker pass and records its exit status and log.
run_check() {
    local dll="$1" testcase="$2" outdir="$3"
    shift 3

    local status=0
    p check "$dll" --testcase "$testcase" --schedules "$SCHEDULES" \
        --max-steps "$MAX_STEPS" --fail-on-maxsteps --outdir "$outdir" \
        --seed "${SEED:-1}" "$@" >"$outdir.log" 2>&1 || status="$?"

    echo "$status"
}

FAILED=0

# check_cell enforces one manifest row.
check_cell() {
    local model="$1" dll="$2" testcase="$3" expect="$4" text="$5"
    local sched status outdir found_any=0 label

    for sched in random pct; do
        outdir="$WORK/$model/$testcase-$sched"
        mkdir -p "$(dirname "$outdir")"
        if [ "$sched" = "pct" ]; then
            status="$(run_check "$dll" "$testcase" "$outdir" \
                --sch-pct "$PCT")"
        else
            status="$(run_check "$dll" "$testcase" "$outdir")"
        fi
        label="${testcase} [${sched}]"

        if [ "$expect" = "green" ]; then
            if [ "$status" -ne 0 ]; then
                echo "FAIL: ${label} expected no bug"
                grep -h "ErrorLog\|Assert" "$outdir"/BugFinding/*.txt \
                    2>/dev/null | head -3 || tail -5 "$outdir.log"
                FAILED=1
            else
                echo "ok:   ${label} green"
            fi
            continue
        fi

        if [ "$status" -eq 1 ] && grep -Fq "Checker found a bug." \
            "$outdir.log"; then

            if [ -n "$text" ] && ! grep -Fq "$text" \
                "$outdir"/BugFinding/*_0_0.txt; then

                echo "FAIL: ${label} found the wrong bug:"
                grep -h "ErrorLog" "$outdir"/BugFinding/*_0_0.txt | head -2
                FAILED=1
                continue
            fi
            found_any=1
            echo "ok:   ${label} found expected bug"
            if [ -n "${TRACE_DIR:-}" ]; then
                mkdir -p "$TRACE_DIR"
                cp "$outdir"/BugFinding/*_0_0.txt \
                    "$TRACE_DIR/${testcase}-${sched}.txt"
            fi
        else
            echo "miss: ${label} found no bug"
        fi
    done

    # A counterexample cell passes when either scheduler finds it; the two
    # schedulers sample different interleavings.
    if [ "$expect" = "bug" ] && [ "$found_any" -eq 0 ]; then
        echo "FAIL: ${testcase} expected a bug from at least one scheduler"
        FAILED=1
    fi
}

# export_table runs a sentinel export test and byte-compares the normalized
# table with the checked-in JSON.
export_table() {
    local model="$1" dll="$2" testcase="$3" sentinel="$4" event="$5"
    local src="$6" output="$7"
    local outdir="$WORK/$model/$testcase"
    local status=0

    mkdir -p "$outdir"
    p check "$dll" --testcase "$testcase" --schedules 1 \
        --max-steps "$MAX_STEPS" --outdir "$outdir" \
        >"$outdir.log" 2>&1 || status="$?"
    if [ "$status" -ne 1 ] || ! grep -Fq "$sentinel" \
        "$outdir"/BugFinding/*_0_0.txt; then

        echo "FAIL: ${testcase} did not reach ${sentinel}"
        FAILED=1
        return
    fi

    python3 "$SCRIPT_DIR/export_table.py" \
        --trace "$(ls "$outdir"/BugFinding/*_0_0.trace.json)" \
        --event "$event" --model-src "$src" \
        --producer "$testcase" --tool-version "$EXPECTED_P_VERSION" \
        --output "$outdir/table.json"
    if [ "${UPDATE_TABLES:-0}" = "1" ]; then
        cp "$outdir/table.json" "$output"
    fi
    if ! cmp -s "$output" "$outdir/table.json"; then
        diff -u "$output" "$outdir/table.json" | head -40 || true
        echo "FAIL: ${output} is stale"
        FAILED=1
        return
    fi
    echo "ok:   ${testcase} matches $(basename "$output")"
}

for model in $MODELS; do
    echo ""
    echo "=== ${model} ==="
    python3 "$SCRIPT_DIR/gen_matrix.py" "$model" --check

    build="$WORK/$model-build"
    mkdir -p "$build"
    (cd "$build" && p compile -pp "$(model_proj "$model")" \
        >"$build/compile.log" 2>&1) || {
        cat "$build/compile.log"
        exit 1
    }
    dll="$build/PGenerated/PChecker/net8.0/$(model_dll "$model").dll"

    if [ "${SKIP_MATRIX:-0}" != "1" ]; then
        while IFS=$'\t' read -r testcase expect text; do
            [ -z "$testcase" ] && continue
            check_cell "$model" "$dll" "$testcase" "$expect" "$text"
        done <"$P_ROOT/$model/test/matrix.tsv"
    fi

    case "$model" in
        dispatchlane)
            export_table "$model" "$dll" tcReceiptTableExport \
                RECEIPT_TABLE_EXPORT_COMPLETE eReceiptTableRow \
                "$P_ROOT/dispatchlane/src/receipt_table.p" \
                "$P_ROOT/dispatchlane/traces/receipt_table.json"
            ;;
        controljournal)
            export_table "$model" "$dll" tcControlTableExport \
                CONTROL_TABLE_EXPORT_COMPLETE eControlTableRow \
                "$P_ROOT/controljournal/src/control_table.p" \
                "$P_ROOT/controljournal/traces/control_table.json"
            ;;
        paymentbridge)
            export_table "$model" "$dll" tcBridgeTableExport \
                BRIDGE_TABLE_EXPORT_COMPLETE eBridgeTableRow \
                "$P_ROOT/paymentbridge/src/bridge_table.p" \
                "$P_ROOT/paymentbridge/traces/bridge_table.json"
            ;;
    esac
done

if [ "${SKIP_GO:-0}" != "1" ]; then
    echo ""
    echo "=== Go conformance ==="
    (cd "$REPO_ROOT" && go test ./<pkg> -run 'TestPModel' -count=1)
fi

if [ "$FAILED" -ne 0 ]; then
    echo ""
    echo "P model check FAILED"
    exit 1
fi

echo ""
echo "P model check passed"
