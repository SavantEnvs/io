/* io_parse: the fuzz input is Io source that is only lexed, parsed and operator-shuffled
 * (Compiler tokensForString / messageForString, Sequence asMessage), then printed back — never
 * evaluated. The token list is only counted: turning every token object back into text with
 * `foreach(t, t asString)` cost ~90 ms per 300-byte input (Object asString per token) and added
 * no lexer coverage. */
#define IO_FUZZ_DRIVER \
    "try(Compiler tokensForString(fuzzInput) size)\n" \
    "try(Compiler messageForString(fuzzInput) asString)\n" \
    "try(fuzzInput asMessage code)\n"
#include "io_fuzz.h"
