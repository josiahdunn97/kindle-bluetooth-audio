#include <stdint.h>

/* ABI smoke-test only: no Bluetooth, audio, or device access. */
#if defined(__GNUC__)
__attribute__((visibility("default")))
#endif
const char *bta_probe_version(void) {
    return "kindle-bta-probe/0.1 armv7-glibc";
}

#if defined(__GNUC__)
__attribute__((visibility("default")))
#endif
uint32_t bta_probe_add(uint32_t a, uint32_t b) {
    return a + b;
}
