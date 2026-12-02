/* A .szpaint project written off the caller's thread (spdf_paint.h, "Project snapshots"). Taking a snapshot copies the
 * manifest and every layer's pixels (memory copies: a few milliseconds for a 50 MP layer), so the canvas can go on
 * changing at once; encoding the PNGs and zipping them, which takes seconds on a large picture, happens later on any
 * thread with a MuPDF context of its own. A PNG cache keeps each layer's encoded pixels between snapshots: a layer
 * whose pixels did not change (the Background of a picture, almost always) is not encoded again. */
#include "spdf_paint_model.h"

#include <stdlib.h>
#include <string.h>

typedef struct snapshot_layer {
    spdf_paint_id id;
    int w, h;                /* RGBA with alpha, rows of w * 4 bytes */
    unsigned char* rgba;     /* the copy, or NULL when png holds the encoded layer already */
    unsigned char* png;      /* encoded at once (a pixmap the copy can't describe) */
    size_t png_len;
} snapshot_layer;

struct spdf_paint_project_snapshot {
    char* manifest;
    snapshot_layer* layers;
    int count;
};

typedef struct png_entry {
    spdf_paint_id id;
    int w, h;
    uint64_t hash[2];
    unsigned char* png;
    size_t png_len;
    int used;                /* in the last snapshot encoded */
} png_entry;

struct spdf_paint_png_cache {
    png_entry* entries;
    int count, cap;
};

static fz_pixmap* layer_pixmap(spdf_paint_layer* layer) {
    if (layer->pixels) return layer->pixels;
    if (layer->object && layer->object->kind == SPDF_PAINT_OBJ_PICTURE) return layer->object->u.picture.pixels;
    return NULL;
}

static int encode_png(fz_context* ctx, fz_pixmap* pix, unsigned char** out, size_t* out_len) {
    fz_buffer* png = NULL;
    int ok = 0;
    fz_var(png);
    fz_try(ctx) {
        png = fz_new_buffer_from_pixmap_as_png(ctx, pix, fz_default_color_params);
        unsigned char* data = NULL;
        size_t len = fz_buffer_storage(ctx, png, &data);
        *out = malloc(len ? len : 1);
        if (*out) {
            memcpy(*out, data, len);
            *out_len = len;
            ok = 1;
        }
    }
    fz_always(ctx) fz_drop_buffer(ctx, png);
    fz_catch(ctx) fz_ignore_error(ctx);
    return ok;
}

spdf_paint_project_snapshot* spdf_paint_project_snapshot_take(spdf_paint_doc* doc, char* err, size_t err_len) {
    if (!doc || !doc->ctx || doc->kind == SPDF_PAINT_DOC_PDF) {
        spdf_paint_set_error(err, err_len, "A PDF page keeps its annotations in the PDF itself.");
        return NULL;
    }
    spdf_paint_project_snapshot* snap = calloc(1, sizeof(*snap));
    if (snap) snap->layers = calloc((size_t)(doc->layer_count ? doc->layer_count : 1), sizeof(snapshot_layer));
    if (snap) snap->manifest = spdf_paint_project_manifest_text(doc);
    if (!snap || !snap->layers || !snap->manifest) goto fail;
    for (int i = 0; i < doc->layer_count; i++) {
        spdf_paint_layer* layer = doc->layers[i];
        fz_pixmap* pix = layer_pixmap(layer);
        if (!pix) continue;
        snapshot_layer* s = &snap->layers[snap->count++];
        s->id = layer->id;
        s->w = pix->w;
        s->h = pix->h;
        if (pix->n == 4 && pix->alpha && !pix->s && pix->colorspace == fz_device_rgb(doc->ctx)) {
            size_t row = (size_t)pix->w * 4;
            s->rgba = malloc(row * (size_t)(pix->h ? pix->h : 1));
            if (!s->rgba) goto fail;
            if ((size_t)pix->stride == row) memcpy(s->rgba, pix->samples, row * (size_t)pix->h);
            else
                for (int y = 0; y < pix->h; y++) memcpy(s->rgba + row * (size_t)y, pix->samples + (size_t)pix->stride * y, row);
        } else if (!encode_png(doc->ctx, pix, &s->png, &s->png_len)) {
            goto fail;
        }
    }
    return snap;
fail:
    spdf_paint_project_snapshot_free(snap);
    spdf_paint_set_error(err, err_len, "There is not enough memory to save the layers.");
    return NULL;
}

void spdf_paint_project_snapshot_free(spdf_paint_project_snapshot* snap) {
    if (!snap) return;
    for (int i = 0; i < snap->count; i++) {
        free(snap->layers[i].rgba);
        free(snap->layers[i].png);
    }
    free(snap->layers);
    free(snap->manifest);
    free(snap);
}

spdf_paint_png_cache* spdf_paint_png_cache_new(void) { return calloc(1, sizeof(spdf_paint_png_cache)); }

void spdf_paint_png_cache_free(spdf_paint_png_cache* cache) {
    if (!cache) return;
    for (int i = 0; i < cache->count; i++) free(cache->entries[i].png);
    free(cache->entries);
    free(cache);
}

/* Two 64-bit hashes over the pixels, four lanes each so the loop is not one long chain of multiplications. */
static void pixels_hash(const unsigned char* p, size_t len, uint64_t out[2]) {
    uint64_t a[4] = {0x9E3779B97F4A7C15ull, 0xC2B2AE3D27D4EB4Full, 0x165667B19E3779F9ull, 0x27D4EB2F165667C5ull};
    uint64_t b[4] = {0x85EBCA77C2B2AE63ull, 0x94D049BB133111EBull, 0xBF58476D1CE4E5B9ull, 0xFF51AFD7ED558CCDull};
    size_t i = 0;
    for (; i + 32 <= len; i += 32)
        for (int k = 0; k < 4; k++) {
            uint64_t w;
            memcpy(&w, p + i + 8 * k, 8);
            a[k] = (a[k] ^ w) * 0x100000001B3ull;
            a[k] ^= a[k] >> 29;
            b[k] = (b[k] + w) * 0xFF51AFD7ED558CCDull;
            b[k] ^= b[k] >> 32;
        }
    for (; i < len; i++) a[0] = (a[0] ^ p[i]) * 0x100000001B3ull, b[0] = (b[0] + p[i]) * 0xC4CEB9FE1A85EC53ull;
    out[0] = a[0] ^ (a[1] * 3) ^ (a[2] * 5) ^ (a[3] * 7) ^ (uint64_t)len;
    out[1] = b[0] ^ (b[1] * 11) ^ (b[2] * 13) ^ (b[3] * 17);
}

static png_entry* cache_find(spdf_paint_png_cache* cache, spdf_paint_id id, int w, int h, const uint64_t hash[2]) {
    for (int i = 0; cache && i < cache->count; i++) {
        png_entry* e = &cache->entries[i];
        if (e->id == id && e->w == w && e->h == h && e->hash[0] == hash[0] && e->hash[1] == hash[1]) return e;
    }
    return NULL;
}

/* Keeps the PNG of layer `id` (a layer has one entry: the newest pixels). */
static void cache_keep(spdf_paint_png_cache* cache, spdf_paint_id id, int w, int h, const uint64_t hash[2],
                       const unsigned char* png, size_t len) {
    if (!cache) return;
    png_entry* e = NULL;
    for (int i = 0; i < cache->count; i++)
        if (cache->entries[i].id == id) e = &cache->entries[i];
    if (!e) {
        if (cache->count == cache->cap) {
            int cap = cache->cap ? cache->cap * 2 : 8;
            png_entry* grown = realloc(cache->entries, sizeof(png_entry) * (size_t)cap);
            if (!grown) return;
            cache->entries = grown;
            cache->cap = cap;
        }
        e = &cache->entries[cache->count++];
        memset(e, 0, sizeof(*e));
    }
    unsigned char* copy = malloc(len ? len : 1);
    if (!copy) return;
    memcpy(copy, png, len);
    free(e->png);
    e->id = id, e->w = w, e->h = h, e->hash[0] = hash[0], e->hash[1] = hash[1];
    e->png = copy;
    e->png_len = len;
    e->used = 1;
}

/* Layers gone from the project leave the cache. */
static void cache_prune(spdf_paint_png_cache* cache) {
    if (!cache) return;
    int kept = 0;
    for (int i = 0; i < cache->count; i++) {
        if (cache->entries[i].used) {
            cache->entries[i].used = 0;
            cache->entries[kept++] = cache->entries[i];
        } else free(cache->entries[i].png);
    }
    cache->count = kept;
}

spdf_paint_status spdf_paint_project_snapshot_bytes(spdf_paint_project_snapshot* snap, spdf_paint_png_cache* cache,
                                                    unsigned char** out, size_t* out_len, char* err, size_t err_len) {
    *out = NULL;
    *out_len = 0;
    if (!snap) {
        spdf_paint_set_error(err, err_len, "Nothing to save.");
        return SPDF_PAINT_ERR_INVALID_ARGUMENT;
    }
    fz_context* ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx) {
        spdf_paint_set_error(err, err_len, "There is not enough memory to save the layers.");
        return SPDF_PAINT_ERR_NO_MEMORY;
    }
    spdf_paint_status status = SPDF_PAINT_ERR_IO;
    fz_buffer* buf = NULL;
    fz_buffer* entry = NULL;
    fz_zip_writer* zip = NULL;
    fz_pixmap* pix = NULL;
    unsigned char* fresh = NULL;
    fz_var(buf);
    fz_var(entry);
    fz_var(zip);
    fz_var(pix);
    fz_var(fresh);
    fz_try(ctx) {
        buf = fz_new_buffer(ctx, 1 << 16);
        zip = fz_new_zip_writer_with_output(ctx, fz_new_output_with_buffer(ctx, buf));
        entry = fz_new_buffer_from_copied_data(ctx, (const unsigned char*)snap->manifest, strlen(snap->manifest));
        fz_write_zip_entry(ctx, zip, "manifest.json", entry, 1);
        fz_drop_buffer(ctx, entry);
        entry = NULL;
        for (int i = 0; i < snap->count; i++) {
            snapshot_layer* s = &snap->layers[i];
            const unsigned char* png = s->png;
            size_t len = s->png_len;
            if (s->rgba) {
                uint64_t hash[2];
                pixels_hash(s->rgba, (size_t)s->w * 4 * (size_t)s->h, hash);
                png_entry* hit = cache_find(cache, s->id, s->w, s->h, hash);
                if (hit) {
                    hit->used = 1;
                    png = hit->png, len = hit->png_len;
                } else {
                    pix = fz_new_pixmap_with_data(ctx, fz_device_rgb(ctx), s->w, s->h, NULL, 1, s->w * 4, s->rgba);
                    size_t fresh_len = 0;
                    if (!encode_png(ctx, pix, &fresh, &fresh_len)) fz_throw(ctx, FZ_ERROR_SYSTEM, "png");
                    fz_drop_pixmap(ctx, pix);
                    pix = NULL;
                    cache_keep(cache, s->id, s->w, s->h, hash, fresh, fresh_len);
                    png = fresh, len = fresh_len;
                }
            }
            char name[64];
            snprintf(name, sizeof(name), "layers/%u.png", (unsigned)s->id);
            entry = fz_new_buffer_from_shared_data(ctx, png, len);
            fz_write_zip_entry(ctx, zip, name, entry, 0);
            fz_drop_buffer(ctx, entry);
            entry = NULL;
            free(fresh);
            fresh = NULL;
        }
        fz_close_zip_writer(ctx, zip);
        unsigned char* data = NULL;
        size_t len = fz_buffer_storage(ctx, buf, &data);
        *out = malloc(len ? len : 1);
        if (!*out) fz_throw(ctx, FZ_ERROR_SYSTEM, "memory");
        memcpy(*out, data, len);
        *out_len = len;
        status = SPDF_PAINT_OK;
    }
    fz_always(ctx) {
        fz_drop_pixmap(ctx, pix);
        fz_drop_buffer(ctx, entry);
        fz_drop_zip_writer(ctx, zip);
        fz_drop_buffer(ctx, buf);
        free(fresh);
    }
    fz_catch(ctx) {
        fz_ignore_error(ctx);
        spdf_paint_set_error(err, err_len, "The project could not be written.");
    }
    if (status == SPDF_PAINT_OK) cache_prune(cache);
    fz_drop_context(ctx);
    return status;
}
