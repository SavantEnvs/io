/* io_bigint: the fuzz input is decimal text for BigInt (libs/iovm/source/IoBigInt.c over the vendored
 * libtommath). BigInt is not in the stock CLI's Lobby; embedders add it, and this registers it exactly
 * as embed/io_embed.c:97 does (Core slot "BigInt" = IoBigInt_proto). The input is split at the first
 * ',' into two operands, each parsed with `BigInt from` (mp_read_radix), then run through every
 * arithmetic and comparison primitive and printed back (mp_to_radix). The exponent is fixed, so the
 * work is bounded by the input length. */
#define IO_FUZZ_SETUP(s) \
    IoObject_setSlot_to_((s)->core, IoState_symbolWithCString_((s), "BigInt"), IoBigInt_proto(s))
#define IO_FUZZ_DRIVER \
    "try(a := BigInt from(fuzzInput beforeSeq(\",\")); a asString; a asNumber; a negate abs asString; (a ** 3) asString)\n" \
    "try(a := BigInt from(fuzzInput beforeSeq(\",\")); b := BigInt from(fuzzInput afterSeq(\",\"));\n" \
    "    (a + b) asString; (a - b) asString; (a * b) asString; a compare(b); a < b; a <= b; a > b; a >= b;\n" \
    "    a == b; a != b; try((a / b) asString); try((a % b) asString))\n"
#include "IoBigInt.h"
#include "io_fuzz.h"
