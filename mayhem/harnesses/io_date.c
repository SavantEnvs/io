/* io_date: the fuzz input is "<date text>\n<format>" for Date fromString(text, format)
 * (basekit PortableStrptime), then formatted back with asString(format); the whole input is also
 * tried as a Date serialisation (Date fromSerialization). No newline: the format is %Y-%m-%d. */
#define IO_FUZZ_DRIVER \
    "i := fuzzInput findSeq(\"\\n\")\n" \
    "if(i, a := fuzzInput exSlice(0, i); b := fuzzInput exSlice(i + 1), a := fuzzInput; b := \"%Y-%m-%d\")\n" \
    "try(Date clone fromString(a, b) asString(b))\n" \
    "try(Date clone fromSerialization(fuzzInput) asString)\n"
#include "io_fuzz.h"
