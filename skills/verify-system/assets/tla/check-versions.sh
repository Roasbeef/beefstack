#!/usr/bin/env bash
# Run every TLA+ model run listed in each model's expected.txt and fail unless
# every outcome matches exactly.
#
# Usage: tla-models/scripts/check.sh [model ...]
#
# Each expected.txt line is "version scenario kind property expected": the
# run uses <model>/<scenario>.cfg, sets the Version constant, and checks the
# one INVARIANT or PROPERTY named. The expected outcome is "holds" or
# "violated". A run that errors, holds when a violation is expected, or
# reports a different violation fails the script.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODEL_ROOT="$(dirname "$SCRIPT_DIR")"

TLA_VERSION="1.7.4"
TLA_SHA256="936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"
TLA_URL="https://github.com/tlaplus/tlaplus/releases/download/v${TLA_VERSION}/tla2tools.jar"
CACHE_ROOT="${XDG_CACHE_HOME:-${HOME}/.cache}/model-tla"
JAR="${TLA2TOOLS_JAR:-${CACHE_ROOT}/tla2tools-${TLA_VERSION}.jar}"
JAVA="${JAVA:-java}"
TLC_JOBS="${TLC_JOBS:-1}"

# run_one runs a single TLC check. It is invoked through xargs, so it reads
# its configuration from the environment and prints one result line.
run_one() {
    local model="$1" version="$2" scenario="$3" kind="$4" property="$5"
    local expected="$6"
    local dir="${MODEL_ROOT}/${model}"
    local module
    module="$(cd "$dir" && ls ./*.tla | head -n 1)"
    module="${module#./}"

    local name="${model}-${version}-${scenario}-${property}"
    local work="${TLC_STATE_ROOT}/${name}"
    local config="${work}/run.cfg"
    local output="${work}/tlc.out"
    local status=0

    mkdir -p "${work}/tmp"
    {
        cat "${dir}/${scenario}.cfg"
        echo "CONSTANT Version = \"${version}\""
        echo "SPECIFICATION Spec"
        echo "${kind} ${property}"
    } >"$config"

    # TLC resolves a configuration outside the module's directory only when
    # it runs from that directory with a relative module name. A private
    # java.io.tmpdir keeps parallel runs from racing on the standard modules
    # TLC extracts.
    (
        cd "$dir"
        "$JAVA" -Djava.io.tmpdir="${work}/tmp" -XX:+UseParallelGC \
            -cp "$JAR" tlc2.TLC -cleanup -deadlock \
            -metadir "${work}/meta" -workers 1 \
            -config "$config" "$module"
    ) </dev/null >"$output" 2>&1 || status=$?

    local pattern="Temporal properties were violated"
    if [ "$kind" = "INVARIANT" ]; then
        pattern="Invariant ${property} is violated"
    fi

    local actual="error"
    if [ "$status" -eq 0 ]; then
        actual="holds"
    elif grep -Fq "$pattern" "$output"; then
        actual="violated"
    fi

    if [ "$actual" = "$expected" ]; then
        echo "OK: ${model} ${version} ${scenario} ${property} ${actual}"
        return 0
    fi

    echo "FAIL: ${model} ${version} ${scenario} ${property}:" \
        "expected ${expected}, got ${actual} (output: ${output})"
}

if [ "${1:-}" = "--run-one" ]; then
    shift
    run_one "$@"
    exit 0
fi

if ! command -v "$JAVA" >/dev/null 2>&1; then
    echo "Error: Java 17 or newer is required (set JAVA to its path)."
    exit 1
fi

java_major="$("$JAVA" -version 2>&1 | awk -F '[\".]' 'NR == 1 {print $2}')"
if [ "${java_major:-0}" -lt 17 ]; then
    echo "Error: Java 17 or newer is required; found Java" \
        "${java_major:-unknown}. Set JAVA to a Java 17 binary."
    exit 1
fi

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
        return
    fi

    shasum -a 256 "$1" | awk '{print $1}'
}

if [ -z "${TLA2TOOLS_JAR:-}" ]; then
    mkdir -p "$CACHE_ROOT"
    if [ ! -f "$JAR" ]; then
        curl --fail --location --retry 3 \
            --connect-timeout 15 --max-time 120 \
            --max-filesize 67108864 \
            --output "${JAR}.tmp" "$TLA_URL"
        mv "${JAR}.tmp" "$JAR"
    fi

    actual_sha="$(sha256 "$JAR")"
    if [ "$actual_sha" != "$TLA_SHA256" ]; then
        echo "Error: unexpected SHA-256 for $JAR"
        echo "Expected: $TLA_SHA256"
        echo "Actual:   $actual_sha"
        exit 1
    fi
fi

TLC_STATE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/model-tla.XXXXXX")"
KEEP_STATE="${KEEP_STATE:-0}"
cleanup() {
    if [ "$KEEP_STATE" != "1" ]; then
        rm -rf "$TLC_STATE_ROOT"
    fi
}
trap cleanup EXIT

export JAR JAVA MODEL_ROOT TLC_STATE_ROOT

# property_is_temporal reports whether the definition of a top-level
# operator uses a temporal operator. The definition runs from its "Name =="
# line to the next blank line.
property_is_temporal() {
    local module_file="$1" name="$2"

    awk -v name="$name" '
        $0 ~ "^" name "[[:space:]]*==" {inside = 1}
        inside && /^[[:space:]]*$/ {exit}
        inside {print}
    ' "$module_file" | grep -Eq '<>|\[\]|~>|[WS]F_'
}

models=("$@")
if [ "${#models[@]}" -eq 0 ]; then
    for expected in "${MODEL_ROOT}"/*/expected.txt; do
        models+=("$(basename "$(dirname "$expected")")")
    done
fi

results="${TLC_STATE_ROOT}/results.txt"
: >"$results"
want=0

for model in "${models[@]}"; do
    expected_file="${MODEL_ROOT}/${model}/expected.txt"
    if [ ! -f "$expected_file" ]; then
        echo "Error: ${expected_file} does not exist."
        exit 1
    fi

    echo "=== ${model} ==="
    runs="$(($(grep -Ev '^[[:space:]]*(#|$)' "$expected_file" | wc -l)))"
    if [ "$runs" -eq 0 ]; then
        echo "Error: ${expected_file} lists no runs."
        exit 1
    fi
    want=$((want + runs))

    # Reject a malformed line instead of silently skipping it.
    if grep -Ev '^[[:space:]]*(#|$)' "$expected_file" |
        awk 'NF != 5 || ($3 != "INVARIANT" && $3 != "PROPERTY") ||
             ($5 != "holds" && $5 != "violated") {bad = 1}
             END {exit bad}'; then
        :
    else
        echo "Error: ${expected_file} has a malformed line."
        exit 1
    fi

    # TLC checks a state predicate given as a PROPERTY only on the initial
    # state, so such a run would pass without checking anything. Require
    # every PROPERTY to be defined with a temporal operator.
    module_file="$(ls "${MODEL_ROOT}/${model}"/*.tla | head -n 1)"
    for property in $(grep -Ev '^[[:space:]]*(#|$)' "$expected_file" |
        awk '$3 == "PROPERTY" {print $4}' | sort -u); do

        if ! property_is_temporal "$module_file" "$property"; then
            echo "Error: ${model} PROPERTY ${property} is not a" \
                "temporal formula; list it as an INVARIANT."
            exit 1
        fi
    done

    # A run that dies is caught by the result count below, so the xargs
    # status alone must not end the script before the summary.
    grep -Ev '^[[:space:]]*(#|$)' "$expected_file" |
        awk -v m="$model" '{print m, $0}' |
        xargs -P "$TLC_JOBS" -L 1 "${SCRIPT_DIR}/check.sh" --run-one |
        tee -a "$results" || true
done

total="$(($(wc -l <"$results")))"
failed="$(grep -c '^FAIL' "$results" || true)"
echo "=== ${total} runs, ${failed} unexpected ==="

# A run that dies before printing its result (a missing configuration, for
# example) must not pass silently.
if [ "$total" -ne "$want" ]; then
    KEEP_STATE=1
    echo "Error: expected ${want} results, got ${total}."
    exit 1
fi

if [ "$failed" -ne 0 ]; then
    KEEP_STATE=1
    grep '^FAIL' "$results"
    echo "TLC output kept under ${TLC_STATE_ROOT}."
    exit 1
fi
