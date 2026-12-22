// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Rebuilt by YQ Software Solutions on 2026-12-22. Separate row spans, delta packing and cgif output.
#include "include/RecorderGIFCodec.h"
#include "vendor/cgif/cgif_raw.h"
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint8_t *storage;
    size_t used, allocated, maximum;
} Output;

// cgif emits a few small headers followed by one large raster and a trailer.
// Round up to leave space for the trailer without doubling the raster allocation.
static int append(void *opaque, const uint8_t *chunk, size_t size) {
    Output *out = opaque;
    if (!size) return 0;
    if (size > out->maximum - out->used) return 1;
    size_t end = out->used + size;
    if (end > out->allocated) {
        size_t reserve = (end + 4096) & ~(size_t)4095;
        if (reserve > out->maximum) reserve = out->maximum;
        uint8_t *buffer = realloc(out->storage, reserve);
        if (!buffer) return 1;
        out->allocated = reserve;
        out->storage = buffer;
    }
    memcpy(&out->storage[out->used], chunk, size);
    out->used = end;
    return 0;
}

// Combine the changed spans across rows. The right and bottom bounds are exclusive.
static void crop(CGIFRaw_FrameConfig *region, const uint8_t *image, const uint8_t *base) {
    size_t stride = region->width;
    size_t start = stride, end = 0, first = region->height, stop = 0;
    for (size_t row = 0; row < region->height; ++row, image += stride, base += stride) {
        if (memcmp(image, base, stride) == 0) continue;
        if (!stop) first = row;
        stop = row + 1;
        size_t x = 0;
        while (x < start && image[x] == base[x]) ++x;
        start = x;
        x = stride;
        while (x > end && image[x-1] == base[x-1]) --x;
        end = x;
    }
    // A no-op still needs a time slot in the output animation.
    region->left = stop ? (uint16_t)start : 0;
    region->top = stop ? (uint16_t)first : 0;
    region->width = stop ? (uint16_t)(end - start) : 1;
    region->height = stop ? (uint16_t)(stop - first) : 1;
}

static void pack(CGIFRaw_FrameConfig *region, size_t stride, const uint8_t *image,
                 const uint8_t *base) {
    uint8_t *dest = region->pImageData;
    size_t offset = region->top * stride + region->left;
    for (size_t row = 0; row < region->height; ++row, offset += stride) {
        for (size_t i = offset; i < offset + region->width; ++i) {
            *dest++ = image[i] == base[i] ? region->transIndex : image[i];
        }
    }
}

static bool emit(CGIFRaw_Config *screen, CGIFRaw_FrameConfig *region) {
    CGIFRaw *stream = cgif_raw_newgif(screen);
    if (!stream) return false;
    cgif_result result = cgif_raw_addframe(stream, region);
    // Close releases the stream even when compression or an output write failed.
    return cgif_raw_close(stream) == CGIF_OK && result == CGIF_OK;
}

uint8_t *RecorderGIFCodecEncode(const uint8_t *image, const uint8_t *base,
                              size_t count, uint32_t columns, uint32_t rows,
                              const uint8_t *rgb, size_t bytes, size_t *length) {
    if (!length) return NULL;
    *length = 0;
    if (!rgb || !image || !count || count > 64u * 1024 * 1024) return NULL;
    if (columns > UINT16_MAX || rows > UINT16_MAX || columns * rows != count) return NULL;
    uint8_t table[256 * 3] = {0};
    if (bytes % 3 || bytes < 6 || bytes > sizeof table) return NULL;
    size_t opaque = bytes / 3;
    if (opaque == 256) opaque = 255;
    for (size_t i = 0; i < count; ++i) {
        if (image[i] >= opaque) return NULL;
    }
    memcpy(table, rgb, bytes);
    uint16_t slots = 4;
    while (slots < opaque + 1) slots <<= 1;

    Output output = { .maximum = 4096 + 3 * count };
    CGIFRaw_Config screen = {
        .width = (uint16_t)columns, .height = (uint16_t)rows,
        .pGCT = table, .sizeGCT = slots,
        .pContext = &output, .pWriteFn = append,
        .attrFlags = CGIF_RAW_ATTR_NO_LOOP | CGIF_RAW_ATTR_IS_ANIMATED
    };
    CGIFRaw_FrameConfig region = {
        .width = screen.width, .height = screen.height,
        .attrFlags = CGIF_RAW_FRAME_ATTR_HAS_TRANS,
        .transIndex = (uint8_t)(slots - 1), .disposalMethod = DISPOSAL_METHOD_LEAVE
    };
    if (base) crop(&region, image, base);
    region.pImageData = malloc((size_t)region.width * region.height);
    if (!region.pImageData) return NULL;
    if (base) pack(&region, columns, image, base);
    else memcpy(region.pImageData, image, count);
    bool success = emit(&screen, &region);
    free(region.pImageData);
    if (success) {
        *length = output.used;
        return output.storage;
    }
    free(output.storage);
    return NULL;
}
