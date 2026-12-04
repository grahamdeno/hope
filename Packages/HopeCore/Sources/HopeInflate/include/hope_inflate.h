#ifndef HOPE_INFLATE_H
#define HOPE_INFLATE_H

#include <stdint.h>

/// Raw DEFLATE (ZIP method 8) into a buffer of exactly `dst_len` bytes.
/// Returns `dst_len` on success, or -1 if the stream is damaged or the size does not match.
int hope_inflate_raw(const uint8_t *src, int src_len, uint8_t *dst, int dst_len);

#endif
