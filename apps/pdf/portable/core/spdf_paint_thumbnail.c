/* A layer's thumbnail for the Layers panel (spdf_paint.h, spdf_paint_layer_thumbnail). The panel draws the active
 * layer's again while a stroke is drawn (up to ten times a second) and every layer's at its release, so a thumbnail
 * must cost little on a 50 MP picture: a layer's own pixels are sampled straight into the small picture (a few samples
 * per thumbnail pixel) instead of scaling the whole layer, and only its objects are drawn by the composite. */
#include "spdf_paint_model.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* Painted pixels (alpha not 0) of a premultiplied RGBA pixmap, two pixels at a time; 0 when there are none. */
static int painted_box(const fz_pixmap* p, int* bx0, int* by0, int* bx1, int* by1) {
    const uint64_t alpha = 0xFF000000FF000000ull;
    int x0 = p->w, y0 = -1, x1 = -1, y1 = -1, pairs = p->w / 2;
    for (int y = 0; y < p->h; y++) {
        const unsigned char* row = p->samples + (size_t)y * p->stride;
        uint64_t any = 0;
        for (int i = 0; i < pairs; i++) {
            uint64_t w;
            memcpy(&w, row + i * 8, 8);
            any |= w & alpha;
        }
        if (p->w & 1) any |= row[(p->w - 1) * 4 + 3];
        if (!any) continue;
        if (y0 < 0) y0 = y;
        y1 = y;
        for (int x = 0; x < p->w && x < x0; x++)
            if (row[x * 4 + 3]) { x0 = x; break; }
        for (int x = p->w - 1; x >= 0 && x > x1; x--)
            if (row[x * 4 + 3]) { x1 = x; break; }
    }
    if (y0 < 0) return 0;
    *bx0 = x0, *by0 = y0, *bx1 = x1, *by1 = y1;
    return 1;
}

/* What a layer's thumbnail shows: an object's own box, a raster layer's painted pixels (the canvas while it is
 * empty), the whole canvas for the Background, so small things stay visible in the Layers panel. */
static spdf_rect thumbnail_region(spdf_paint_doc* doc, spdf_paint_layer* layer) {
    spdf_rect all = spdf_paint_canvas_rect(doc);
    if (layer->object) {
        spdf_paint_object_update_bounds(layer->object);
        spdf_rect b = layer->object->bounds;
        float pad = fmaxf(2.0f, 0.05f * fmaxf(b.x1 - b.x0, b.y1 - b.y0));
        return b.x1 > b.x0 && b.y1 > b.y0 ? (spdf_rect){b.x0 - pad, b.y0 - pad, b.x1 + pad, b.y1 + pad} : all;
    }
    if (layer->kind == SPDF_PAINT_LAYER_BACKGROUND || !layer->pixels) return all;
    int x0, y0, x1, y1;
    if (!painted_box(layer->pixels, &x0, &y0, &x1, &y1)) return all;
    float rs = (float)doc->raster_scale, pad = 2.0f;
    return (spdf_rect){x0 / rs - pad, y0 / rs - pad, (x1 + 1) / rs + pad, (y1 + 1) / rs + pad};
}

static inline unsigned mul255(unsigned a, unsigned b) {
    unsigned t = a * b + 128;
    return (t + (t >> 8)) >> 8;
}

/* The layer's pixels into `dest` (its box at `scale` canvas units), each pixel the mean of up to 4 x 4 samples of the
 * raster pixels under it, the layer's opacity applied. */
static void sample_pixels(spdf_paint_doc* doc, const fz_pixmap* src, fz_pixmap* dest, float scale, float opacity) {
    float k = (float)doc->raster_scale / scale; /* raster pixels per thumbnail pixel */
    int n = (int)fminf(4.0f, fmaxf(1.0f, ceilf(k)));
    unsigned op = (unsigned)(fminf(fmaxf(opacity, 0.0f), 1.0f) * 255 + 0.5f);
    for (int y = 0; y < dest->h; y++) {
        unsigned char* d = dest->samples + (size_t)y * dest->stride;
        for (int x = 0; x < dest->w; x++, d += 4) {
            unsigned sum[4] = {0, 0, 0, 0}, count = 0;
            for (int j = 0; j < n; j++) {
                int sy = (int)floorf((dest->y + y + (j + 0.5f) / n) * k) - src->y;
                if (sy < 0 || sy >= src->h) continue;
                const unsigned char* row = src->samples + (size_t)sy * src->stride;
                for (int i = 0; i < n; i++) {
                    int sx = (int)floorf((dest->x + x + (i + 0.5f) / n) * k) - src->x;
                    if (sx < 0 || sx >= src->w) continue;
                    for (int c = 0; c < 4; c++) sum[c] += row[sx * 4 + c];
                    count++;
                }
            }
            /* Samples off the layer count as transparent, as the composite would draw them. */
            unsigned all = (unsigned)(n * n);
            (void)count;
            for (int c = 0; c < 4; c++) d[c] = (unsigned char)mul255((sum[c] + all / 2) / all, op);
        }
    }
}

/* src over dest, both premultiplied RGBA with the same box. */
static void blend_over(fz_pixmap* dest, const fz_pixmap* src) {
    for (int y = 0; y < dest->h; y++) {
        unsigned char* d = dest->samples + (size_t)y * dest->stride;
        const unsigned char* s = src->samples + (size_t)y * src->stride;
        for (int x = 0; x < dest->w; x++, d += 4, s += 4) {
            if (!s[3]) continue;
            unsigned keep = 255 - s[3];
            for (int c = 0; c < 4; c++) d[c] = (unsigned char)(s[c] + mul255(d[c], keep));
        }
    }
}

static spdf_paint_status fast_thumbnail(spdf_paint_doc* doc, spdf_paint_layer* layer, spdf_rect region, float scale,
                                        spdf_bitmap* out, char* err, size_t err_len) {
    fz_context* ctx = doc->ctx;
    fz_irect box;
    box.x0 = (int)floorf(region.x0 * scale);
    box.y0 = (int)floorf(region.y0 * scale);
    box.x1 = box.x0 + (int)fmaxf(1.0f, ceilf((region.x1 - region.x0) * scale));
    box.y1 = box.y0 + (int)fmaxf(1.0f, ceilf((region.y1 - region.y0) * scale));
    /* The objects on this layer (they follow it in the stack), drawn by the composite over its pixels. */
    int index = spdf_paint_layer_index(doc, layer->id), count = 0;
    spdf_paint_id* objects = malloc(sizeof(spdf_paint_id) * (size_t)(doc->layer_count + 1));
    if (!objects) goto memory;
    for (int i = index + 1; layer->kind == SPDF_PAINT_LAYER_RASTER && i < doc->layer_count && doc->layers[i]->object; i++)
        objects[count++] = doc->layers[i]->id;
    fz_pixmap* dest = NULL;
    fz_pixmap* drawn = NULL;
    fz_var(dest);
    fz_var(drawn);
    fz_try(ctx) {
        dest = fz_new_pixmap_with_bbox(ctx, fz_device_rgb(ctx), box, NULL, 1);
        sample_pixels(doc, layer->pixels, dest, scale, layer->opacity);
        if (count) {
            drawn = fz_new_pixmap_with_bbox(ctx, fz_device_rgb(ctx), box, NULL, 1);
            spdf_paint_composite_into(doc, drawn, box, scale, 0, objects, count);
            blend_over(dest, drawn);
        }
    }
    fz_catch(ctx) {
        fz_ignore_error(ctx);
        fz_drop_pixmap(ctx, dest);
        fz_drop_pixmap(ctx, drawn);
        free(objects);
        goto memory;
    }
    free(objects);
    fz_drop_pixmap(ctx, drawn);
    out->width = dest->w;
    out->height = dest->h;
    out->stride = dest->w * 4;
    out->rgba = malloc((size_t)out->stride * (size_t)out->height);
    if (out->rgba)
        for (int y = 0; y < dest->h; y++)
            memcpy(out->rgba + (size_t)y * out->stride, dest->samples + (size_t)y * dest->stride, (size_t)out->stride);
    fz_drop_pixmap(ctx, dest);
    if (out->rgba) return SPDF_PAINT_OK;
    memset(out, 0, sizeof(*out));
memory:
    spdf_paint_set_error(err, err_len, "There is not enough memory to draw this.");
    return SPDF_PAINT_ERR_NO_MEMORY;
}

spdf_paint_status spdf_paint_layer_thumbnail(spdf_paint_doc* doc, spdf_paint_id layer, int max_side, spdf_bitmap* out,
                                             char* err, size_t err_len) {
    spdf_paint_layer* found = doc && doc->ctx ? spdf_paint_layer_find(doc, layer) : NULL;
    if (!found) {
        spdf_paint_set_error(err, err_len, "There is no such layer.");
        return SPDF_PAINT_ERR_NOT_FOUND;
    }
    spdf_paint_render_options options;
    memset(&options, 0, sizeof(options));
    options.region = thumbnail_region(doc, found);
    float side = fmaxf(options.region.x1 - options.region.x0, options.region.y1 - options.region.y0);
    options.scale = side > 0 && max_side > 0 ? fminf((float)max_side / side, 4.0f) : 1.0f;
    memset(out, 0, sizeof(*out));
    /* Shrunk at least twice: sampled (scaling the whole layer would cost tens of milliseconds on a large picture). */
    if (found->pixels && found->pixels->n == 4 && options.scale * 2 <= (float)doc->raster_scale)
        return fast_thumbnail(doc, found, options.region, options.scale, out, err, err_len);
    options.layers = &layer;
    options.layer_count = 1;
    return spdf_paint_render(doc, &options, out, err, err_len);
}
