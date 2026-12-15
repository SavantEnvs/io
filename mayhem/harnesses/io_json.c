/* io_json: the fuzz input is JSON text for Sequence parseJson (vendored parson -> Io Map/List),
 * and the result is serialised back with asJson. */
#define IO_FUZZ_DRIVER "try(fuzzInput parseJson asJson)\n"
#include "io_fuzz.h"
