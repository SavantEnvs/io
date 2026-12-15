/* io_eval: the fuzz input is an Io program. It is compiled and run as a script (lexer, parser,
 * operator shuffle, iterative evaluator, coroutines, continuations — built with -DIO_CALLCC —
 * every primitive, GC), like `io script.io`, in a fresh VM per input. Primitives that touch the host
 * (writing files, chdir, setenv, system) are removed first; see io_fuzz_isolate_host in io_fuzz.h. */
#define IO_FUZZ_FRESH_STATE 1
/* A script that never ends is stopped after 20000 messages (the shared default is 200000). */
#define IO_FUZZ_MESSAGE_LIMIT 20000
#define IO_FUZZ_DRIVER "Lobby doString(fuzzInput, \"fuzz.io\")"
#include "io_fuzz.h"
