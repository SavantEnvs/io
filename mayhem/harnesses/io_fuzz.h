/*
 * Shared plumbing for the Io fuzz harnesses (mayhem/harnesses/io_*.c).
 *
 * Each harness hands the fuzz input to the Io VM through its public embedding API
 * (IoState_new / IoState_init / IoState_doSandboxCString_, as tools/source/main.c and
 * embed/io_embed.c do). The raw bytes become a Sequence in the Lobby slot `fuzzInput`, and a
 * FIXED driver string of Io code (IO_FUZZ_DRIVER, set by each harness) calls the primitive under
 * test on it — so input bytes are never spliced into source text.
 *
 * The driver runs through IoState_doSandboxCString_, the VM's own entry point for untrusted code,
 * with a deterministic message-count limit (Sandbox messageCount) and NO time limit, so a script
 * that loops forever is ended by the VM itself after a fixed amount of work, independent of host
 * speed. Output and uncaught-exception reports are discarded via the VM's print/exception
 * callbacks; exceptions are ordinary Io behaviour, not crashes.
 *
 * State: IO_FUZZ_FRESH_STATE=1 builds a fresh IoState per input (the script target, whose inputs
 * may rewrite any proto). Otherwise one IoState is created once and reused: the driver is fixed
 * code that only reads `fuzzInput` and builds new objects from it, so what persists between inputs
 * is the symbol table / GC heap (caches the VM manages itself) and the one `fuzzInput` slot,
 * which is overwritten every input.
 */
#ifndef IO_FUZZ_H
#define IO_FUZZ_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "IoState.h"
#include "IoObject.h"
#include "IoSeq.h"

#ifndef IO_FUZZ_FRESH_STATE
#define IO_FUZZ_FRESH_STATE 0
#endif
#ifndef IO_FUZZ_MESSAGE_LIMIT
#define IO_FUZZ_MESSAGE_LIMIT 200000
#endif

static void io_fuzz_print(void *ctx, const UArray *ba) { (void)ctx; (void)ba; }
static void io_fuzz_exception(void *ctx, IoObject *coro) { (void)ctx; (void)coro; }

/* Host isolation. Scripts must not change anything outside the VM that would outlive the input
 * (files, cwd, environment, child processes) or block on the host, so after IoState_init the
 * primitives that do so are removed from the protos themselves (every File / Directory / System
 * object inherits from these, so no alias reaches them). This is fixed C, not an input filter:
 *   File      open* / reopen / popen / temporaryFile (create or write files), remove, moveTo,
 *             standardInput (reads the fuzzer's stdin)
 *   Directory create, createSubdirectory, setCurrentWorkingDirectory (chdir)
 *   System    system, daemon (fork), setEnvironmentVariable (setenv), sleep
 * Reading existing files (File contents/exists, Directory items, doFile) stays, as it changes
 * nothing. `System exit` stays too: in an embedded VM it only sets shouldExit and unwinds the
 * coroutine back to IoState_doSandboxCString_ (IoState_exit, IoState_callbacks.c); it never
 * calls exit(). */
static void io_fuzz_strip(IoState *s, IoObject *o, const char *const *names) {
    if (!o) abort(); /* a proto we expect is missing: fail loudly, never fuzz unsandboxed */
    for (; *names; names++) IoObject_removeSlot_(o, IoState_symbolWithCString_(s, *names));
}

static void io_fuzz_isolate_host(IoState *s) {
    static const char *const file[] = {"open", "openForReading", "openForUpdating",
        "openForAppending", "reopen", "popen", "temporaryFile", "remove", "moveTo",
        "standardInput", NULL};
    static const char *const dir[] = {"create", "createSubdirectory",
        "setCurrentWorkingDirectory", NULL};
    static const char *const sys[] = {"system", "daemon", "setEnvironmentVariable", "sleep", NULL};
    io_fuzz_strip(s, IoState_protoWithName_(s, "File"), file);
    io_fuzz_strip(s, IoState_protoWithName_(s, "Directory"), dir);
    io_fuzz_strip(s, IoObject_rawGetSlot_(s->core, IoState_symbolWithCString_(s, "System")), sys);
}

static IoState *io_fuzz_new_state(void) {
    IoState *s = IoState_new();
    IoState_printCallback_(s, io_fuzz_print);
    IoState_exceptionCallback_(s, io_fuzz_exception);
    IoState_init(s);
    io_fuzz_isolate_host(s);
#ifdef IO_FUZZ_SETUP
    IO_FUZZ_SETUP(s);
#endif
    return s;
}

static IoState *io_fuzz_shared;

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    IoState *s = IO_FUZZ_FRESH_STATE ? io_fuzz_new_state()
                                     : (io_fuzz_shared ? io_fuzz_shared
                                                       : (io_fuzz_shared = io_fuzz_new_state()));
    uintptr_t pool = IoState_pushRetainPool(s);
    IoSeq *in = IoSeq_newWithData_length_(s, data, size);
    IoObject_setSlot_to_(IoState_lobby(s), IoState_symbolWithCString_(s, "fuzzInput"), in);
    s->messageCountLimit = IO_FUZZ_MESSAGE_LIMIT;
    s->timeLimit = 0;
    IoState_doSandboxCString_(s, IO_FUZZ_DRIVER);
    s->messageCountLimit = 0;
    IoState_popRetainPool_(s, pool);
    if (IO_FUZZ_FRESH_STATE) IoState_free(s);
    return 0;
}

#endif
