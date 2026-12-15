#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

BIN="$SRC/build/mayhem/bin"
for b in io test_iterative_eval; do
  [ -x "$BIN/$b" ] || { echo "missing $BIN/$b — mayhem/build.sh did not build the test suite" >&2; emit_ctrf "io-unittest" 0 1; exit 1; }
done
passed=0; failed=0

# 1) Upstream's Io correctness suite (libs/iovm/tests/correctness/run.io, UnitTest.io): prints
#    "Ran <N> tests in …" and then "OK" or "FAILED (failures <F>)", and exits with the failure count.
out=$(cd "$SRC/libs/iovm/tests/correctness" && "$BIN/io" run.io 2>&1); rc=$?
echo "$out" | tail -4
ran=$(echo "$out" | sed -n 's/^Ran \([0-9][0-9]*\) tests\{0,1\} in.*/\1/p' | tail -1)
nf=$(echo "$out" | sed -n 's/.*FAILED (failures \([0-9][0-9]*\)).*/\1/p' | tail -1)
if [ -n "$ran" ] && [ "$ran" -gt 0 ]; then
  nf=${nf:-0}
  passed=$(( passed + ran - nf )); failed=$(( failed + nf ))
  if [ "$nf" -eq 0 ] && { [ "$rc" -ne 0 ] || ! echo "$out" | grep -q '^OK'; }; then failed=$(( failed + 1 )); fi
else
  echo "correctness suite produced no result line (rc=$rc)"; failed=$(( failed + 1 ))
fi

# 2) Upstream's C unit test of the iterative evaluator (libs/iovm/tests/test_iterative_eval.c):
#    prints "Passed: <P>/<T>".
out=$("$BIN/test_iterative_eval" 2>&1); rc=$?
res=$(echo "$out" | sed -n 's/^Passed: \([0-9][0-9]*\)\/\([0-9][0-9]*\)$/\1 \2/p' | tail -1)
echo "test_iterative_eval: ${res:-no result} (rc=$rc)"
if [ -n "$res" ]; then
  set -- $res
  passed=$(( passed + $1 )); failed=$(( failed + $2 - $1 ))
  [ "$rc" -eq 0 ] || [ "$2" -ne "$1" ] || failed=$(( failed + 1 ))
else
  failed=$(( failed + 1 ))
fi

# 3) Known-answer checks of the CLI (the paths the fuzz targets drive).
check() {  # check <name> <expected stdout, or ~substring> <expected rc> <io -e code>
  local got rc
  got=$(cd "$SRC" && "$BIN/io" -e "$4" 2>/dev/null); rc=$?
  if { [ "$got" = "$2" ] || { [ "${2#\~}" != "$2" ] && [[ "$got" == *"${2#\~}"* ]]; }; } && [ "$rc" -eq "$3" ]; then passed=$(( passed + 1 ))
  else failed=$(( failed + 1 )); echo "FAIL $1: got '$got' rc=$rc, want '$2' rc=$3"; fi
}
check arith        "14"                     0 '(2 + 3 * 4) println'
check callcc       "5"                      0 'callcc(block(k, k invoke(5))) println'
check exit-slot    "before"                 4 'x := method("before" println; System exit(4)); x; "after" println'
check parse        '1 +(foo(2) setSlot("bar", 3))' 0 '"1 + foo(2) bar := 3" asMessage code println'
check json         '{"k":[1,"a",null]}'     0 '"{\"k\": [1, \"a\", null]}" parseJson asJson println'
check date         "2020-01-02"             0 'Date clone fromString("2020-01-02", "%Y-%m-%d") asString("%Y-%m-%d") println'
check base64       "Hello"                  0 '"SGVsbG8=" fromBase64 println'
check unpack       'list(100, 97, "hello")' 0 'Sequence pack("IC5s", 100, "a", "hello") unpack("IC5s") println'
check uncaught     "~Exception: expected"   1 'Exception raise("expected")'

emit_ctrf "io-unittest" "$passed" "$failed"
