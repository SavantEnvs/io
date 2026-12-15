#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# Upstream's Makefile only targets WASM (wasi-sdk + wasmtime). This builds the same source set
# natively, exactly as the Makefile lists it: basekit, garbagecollector, iovm (minus
# IoState_iterative_fast.c, which upstream excludes too), parson (deps/parson submodule),
# libtommath, plus the generated IoVMInit.c (io2c over libs/iovm/io/_imports.json — the
# Makefile's `regenerate` rule). Everything generated lands under build/ (gitignored).
B="$SRC/build/mayhem"
BIN="$B/bin"
mkdir -p "$BIN" "$B/gen"
[ -f "$SRC/deps/parson/parson.c" ] || { echo "deps/parson submodule missing (git submodule update --init deps/parson)" >&2; exit 1; }

printf '#define IO_VERSION_STRING "mayhem"\n' > "$B/gen/IoVersionBuild.h"
# IoFile.c defines static popen/pclose stubs (for WASI) that clash with glibc's prototypes:
# include stdio.h first, then rename the stubs, without touching upstream source.
printf '#include <stdio.h>\n#define popen io_stub_popen\n#define pclose io_stub_pclose\n' > "$B/gen/nopopen.h"
# io2c is a build-time host tool over trusted in-tree files: normal flags.
$CC -O1 -w -I"$SRC/deps/parson" -o "$BIN/io2c" libs/iovm/tools/io2c.c deps/parson/parson.c
"$BIN/io2c" VMCode IoState_doString_ libs/iovm/io/_imports.json > "$B/gen/IoVMInit.c.new"
cmp -s "$B/gen/IoVMInit.c.new" "$B/gen/IoVMInit.c" 2>/dev/null || mv "$B/gen/IoVMInit.c.new" "$B/gen/IoVMInit.c"
rm -f "$B/gen/IoVMInit.c.new"

SRCS=$(ls libs/basekit/source/*.c libs/garbagecollector/source/*.c deps/parson/parson.c deps/libtommath/*.c;
       ls libs/iovm/source/*.c | grep -v '/IoState_iterative_fast\.c$'; echo "$B/gen/IoVMInit.c")
# -DIO_CALLCC exposes callcc/Continuation; it changes IoEvalFrame's layout, so every TU gets it.
DEFS="-DIO_CALLCC -DUSE_BUILTIN_NAN"
INCS="-Ilibs/basekit/source -Ilibs/basekit/source/simd_cph/include -Ilibs/garbagecollector/source -Ilibs/iovm/source -Ideps/parson -Ideps/libtommath -I$B/gen -include $B/gen/nopopen.h"
# Old C the WASM toolchain accepts; keep these warnings from being clang errors.
WFLAGS="-w -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=incompatible-function-pointer-types"

# build_objs <objdir> <iovm-extra-flags> <cflags...>: compile every source into <objdir>, in
# parallel; the libs/iovm/source TUs (and the generated IoVMInit.c) also get <iovm-extra-flags>.
build_objs() {
  local od="$1"; IOVM_EXTRA="$2"; shift 2
  rm -rf "$od"; mkdir -p "$od"
  export OD="$od" OFLAGS="$* $DEFS $WFLAGS $INCS" IOVM_EXTRA
  printf '%s\n' $SRCS | xargs -P "$MAYHEM_JOBS" -I{} sh -c \
    'o="$OD/$(echo "{}" | tr / _ | sed "s/\.c$/.o/")"; x=; case "{}" in libs/iovm/*|*/IoVMInit.c) x="$IOVM_EXTRA";; esac; $CC $OFLAGS $x -c "{}" -o "$o"'
}

# UBSan's `function` check is relaxed (only it; ASan and the rest of UBSan stay on and halting):
# the VM calls every proto's clone/free/mark function through the generic IoTag function-pointer
# typedefs (e.g. IoObject_rawClone via IoTagCloneFunc, IoObject.c:1333), which trips it during
# IoState_init before any input is read — so with it on, every input "crashes" identically.
# `shift-base` likewise: IoState_addSymbol_ (IoState_symbols.c:188) makes every symbol's hash2 by
# left-shifting a random int that is negative half the time, on every symbol VM init creates.
# `float-cast-overflow` too: IoState_numberWithDouble_ (IoState_symbols.c:66), the allocator behind
# every Number, casts the double to long before checking it is integral, so NaN/inf/huge values
# (VM init makes NaN) trip it. And `nonnull-attribute`: UArray_copyData_ (basekit UArray.c:498)
# memmove()s from an empty UArray's NULL data with length 0, which any empty Sequence slice hits.
SANITIZER_FLAGS="$SANITIZER_FLAGS${SANITIZER_FLAGS:+ -fno-sanitize=function,shift-base,float-cast-overflow,nonnull-attribute}"

# The VM finds its protos by the ADDRESS of a string literal: e.g. IoNumber.c registers Number under
# its own "Number" literal and IoState_symbols.c:46 looks it up with another "Number" literal
# (likewise "Object", "Call", … through the IOSTATE proto macros), relying on the linker merging
# identical literals across TUs. ASan pads instrumented globals (string literals included) with
# redzones, which stops the merge, and VM init dies with "missing proto 'Number'". So ASan's GLOBAL
# instrumentation is off in the libs/iovm/source TUs only; heap/stack ASan and UBSan stay on there,
# and basekit/garbagecollector/parson/libtommath keep global instrumentation too.
IOVM_FUZZ_EXTRA=""
case "$SANITIZER_FLAGS" in *address*) IOVM_FUZZ_EXTRA="-mllvm -asan-globals=0";; esac

# SanitizerCoverage on the VM itself (not only the harness TU), so libFuzzer sees what the input
# reached: -fsanitize=fuzzer-no-link whenever the engine is libFuzzer.
COV_FLAGS=""
case "$LIB_FUZZING_ENGINE" in *fuzzer*) COV_FLAGS="-fsanitize=fuzzer-no-link";; esac

# 1) The VM with the fuzz flags (instrumented, DWARF 3).
build_objs "$B/obj-fuzz" "$IOVM_FUZZ_EXTRA" $SANITIZER_FLAGS $COV_FLAGS $DEBUG_FLAGS -O1
FUZZ_OBJS=$(ls "$B"/obj-fuzz/*.o)
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$B/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$B/standalone_main.o"

# 2) Each harness twice: libFuzzer binary and run-once standalone reproducer.
for h in io_eval io_parse io_json io_date io_seq io_bigint; do
  $CC $SANITIZER_FLAGS $COV_FLAGS $DEBUG_FLAGS -O1 $DEFS $WFLAGS $INCS -c "mayhem/harnesses/$h.c" -o "$B/$h.o"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$B/$h.o" $FUZZ_OBJS "$B/lsan_off.o" -lm -o "$BIN/$h"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$B/standalone_main.o" "$B/$h.o" $FUZZ_OBJS "$B/lsan_off.o" -lm -o "$BIN/$h-standalone"
done

# 3) The test build: the stock `io` CLI (tools/source/main.c) and upstream's C unit test
#    (libs/iovm/tests/test_iterative_eval.c), with normal flags, for mayhem/test.sh.
build_objs "$B/obj-test" "" -O1 -g $COVERAGE_FLAGS
TEST_OBJS=$(ls "$B"/obj-test/*.o)
$CC -O1 -g $COVERAGE_FLAGS $DEFS $WFLAGS $INCS tools/source/main.c $TEST_OBJS -lm -o "$BIN/io"
$CC -O1 -g $COVERAGE_FLAGS $DEFS $WFLAGS $INCS libs/iovm/tests/test_iterative_eval.c $TEST_OBJS -lm -o "$BIN/test_iterative_eval"
echo "built: $(ls "$BIN" | tr '\n' ' ')"
