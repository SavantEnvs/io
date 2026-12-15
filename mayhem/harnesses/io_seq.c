/* io_seq: Sequence decoders on the fuzz input — base64, number parsing, base conversion, UTF-8 /
 * UCS-2 / UCS-4 transcoding, and format-driven binary unpack (input "<format>\n<data>"). */
#define IO_FUZZ_DRIVER \
    "try(fuzzInput fromBase64)\n" \
    "try(fuzzInput asNumber)\n" \
    "try(fuzzInput fromBase(16))\n" \
    "try(fuzzInput asUTF8 asUCS2 asUCS4 asUTF8)\n" \
    "try(fuzzInput asUCS2 asUTF8)\n" \
    "i := fuzzInput findSeq(\"\\n\")\n" \
    "if(i, try(fuzzInput exSlice(i + 1) unpack(fuzzInput exSlice(0, i))))\n"
#include "io_fuzz.h"
