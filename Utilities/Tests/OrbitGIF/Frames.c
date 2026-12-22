// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
#include "include/RecorderGIFCodec.h"
#include <assert.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

static uint8_t palette[768];
static unsigned number;

static unsigned little16(const uint8_t *p) {
    return p[0] + p[1] * 256u;
}

static void check(const uint8_t *now, const uint8_t *last, size_t count,
                  uint32_t w, uint32_t h, size_t bytes, int valid) {
    size_t length = 77;
    uint8_t *data = RecorderGIFCodecEncode(now, last, count, w, h, palette, bytes, &length);
    ++number;
    assert(valid ? data && length : !data && !length);
    if (!valid) return;
    assert(length > 35 && !memcmp(data, "GIF89a", 6) && data[length - 1] == ';');
    assert(little16(data + 6) == w && little16(data + 8) == h);
    unsigned table = 2u << (data[10] & 7);
    assert(table >= 4 && (table > bytes / 3 || table == 256));
    const uint8_t *control = data + 13 + table * 3;
    assert(control + 18 < data + length);
    assert(control[0] == 0x21 && control[1] == 0xf9 && (control[3] & 1));
    assert(control[6] == table - 1 && control[8] == ',');
    const uint8_t *box = control + 9;
    unsigned x = little16(box), y = little16(box+2);
    unsigned width = little16(box+4), height = little16(box+6);
    assert(width && height && x+width <= w && y+height <= h);
    if (!last) assert(!x && !y && width == w && height == h);
    if (last && !memcmp(now, last, count)) assert(!x && !y && width == 1 && height == 1);
    if (last && memcmp(now, last, count)) {
        unsigned edges = 0;
        for (size_t i = 0; i < count; ++i) {
            if (now[i] == last[i]) continue;
            unsigned u = i % w - x, v = i / w - y;
            assert(u < width && v < height);
            edges |= (u == 0) | ((u+1 == width) << 1) | ((v == 0) << 2) | ((v+1 == height) << 3);
        }
        assert(edges == 15);
    }
    if (getenv("ORBIT_GIF_DUMP")) {
        assert(fwrite(&length, sizeof(length), 1, stdout) == 1);
        assert(fwrite(data, 1, length, stdout) == length);
    }
    free(data);
}

int main(void) {
    uint8_t a[65535] = {0}, b[65535] = {0};
    for (unsigned i = 0; i < sizeof(palette); ++i) palette[i] = (uint8_t)(i * 37);
    size_t length = 12;
    assert(!RecorderGIFCodecEncode(a, NULL, 1, 1, 1, NULL, 6, &length) && !length);
    assert(!RecorderGIFCodecEncode(a, NULL, 1, 1, 1, palette, 6, NULL));
    check(NULL, NULL, 1, 1, 1, 6, 0);
    check(a, NULL, 0, 0, 1, 6, 0);
    check(a, NULL, 0, 1, 0, 6, 0);
    check(a, NULL, 1, 1, 2, 6, 0);
    check(a, NULL, 65536, 1, 65536, 6, 0);
    check(a, NULL, 65536, 65536, 1, 6, 0);
    check(a, NULL, 8192u*8193, 8192, 8193, 6, 0);
    check(a, NULL, 1, 1, 1, 5, 0);
    check(a, NULL, 1, 1, 1, 7, 0);
    check(a, NULL, 1, 1, 1, 771, 0);
    check(a, NULL, 65535, 65535, 1, 6, 1);
    check(a, b, 65535, 1, 65535, 6, 1);
    unsigned seed = 31337;
    for (unsigned n = 2; n <= 256; ++n) {
        unsigned w = 1 + (n * 23) % 171, h = 1 + (n * 71) % 127, count = w * h;
        for (unsigned i = 0; i < count; ++i) {
            seed = seed * 1664525u + 1013904223u;
            a[i] = b[i] = (seed >> 8) % (n == 256 ? 255 : n);
        }
        check(a, NULL, count, w, h, n*3, 1);
        check(a, b, count, w, h, n*3, 1);
        for (unsigned i = 0; i < 5; ++i) {
            a[((i+1)*127) % count] ^= 1;
            a[((i+1)*127) % count] %= (n == 256 ? 255 : n);
            check(a, b, count, w, h, n*3, 1);
        }
        a[count-1] = b[count-1] = n == 256 ? 255 : n;
        check(a, b, count, w, h, n*3, 0);
    }
    fprintf(stderr, "%u GIF checks passed\n", number);
}
