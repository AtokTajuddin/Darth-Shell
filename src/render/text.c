#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <hb-ft.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { GLYPHS = 256, EDGE = 32, MAX_TEXT = 512 };

struct glyph {
    unsigned id;
    int left, top, width, height;
    uint8_t alpha[EDGE * EDGE];
};

struct font {
    FT_Library library;
    FT_Face face;
    hb_font_t *shape;
    hb_buffer_t *buffer;
    struct glyph cache[GLYPHS];
};

void darth_font_destroy(struct font *font) {
    if (!font) return;
    hb_buffer_destroy(font->buffer);
    hb_font_destroy(font->shape);
    if (font->face) FT_Done_Face(font->face);
    if (font->library) FT_Done_FreeType(font->library);
    free(font);
}

struct font *darth_font_create(void) {
    struct font *font = calloc(1, sizeof(*font));
    if (!font) return NULL;
    FcPattern *pattern = FcNameParse((const FcChar8 *)"Inter,sans-serif:weight=medium");
    if (!pattern) goto fail;
    FcConfigSubstitute(NULL, pattern, FcMatchPattern);
    FcDefaultSubstitute(pattern);
    FcResult result;
    FcPattern *match = FcFontMatch(NULL, pattern, &result);
    FcPatternDestroy(pattern);
    if (!match) goto fail;
    FcChar8 *path;
    int index = 0;
    FcPatternGetInteger(match, FC_INDEX, 0, &index);
    int failed = FcPatternGetString(match, FC_FILE, 0, &path) != FcResultMatch ||
        FT_Init_FreeType(&font->library) ||
        FT_New_Face(font->library, (const char *)path, index, &font->face) ||
        FT_Set_Pixel_Sizes(font->face, 0, 13);
    FcPatternDestroy(match);
    if (failed) goto fail;
    font->shape = hb_ft_font_create_referenced(font->face);
    font->buffer = hb_buffer_create();
    hb_buffer_pre_allocate(font->buffer, MAX_TEXT * 2);
    for (int i = 0; i < GLYPHS; ++i) font->cache[i].id = UINT32_MAX;
    return font;
fail:
    darth_font_destroy(font);
    return NULL;
}

static struct glyph *raster(struct font *font, unsigned id) {
    struct glyph *glyph = &font->cache[id % GLYPHS];
    if (glyph->id == id) return glyph;
    if (FT_Load_Glyph(font->face, id, FT_LOAD_RENDER)) return NULL;
    FT_GlyphSlot slot = font->face->glyph;
    FT_Bitmap *bitmap = &slot->bitmap;
    if (bitmap->width > EDGE || bitmap->rows > EDGE ||
        bitmap->pixel_mode != FT_PIXEL_MODE_GRAY) return NULL;
    glyph->id = id;
    glyph->width = bitmap->width;
    glyph->height = bitmap->rows;
    glyph->left = slot->bitmap_left;
    glyph->top = slot->bitmap_top;
    for (int row = 0; row < glyph->height; ++row)
        memcpy(glyph->alpha + row * EDGE, bitmap->buffer + row * bitmap->pitch, glyph->width);
    return glyph;
}

// Alpha coverage over a premultiplied destination. All foreground colors are opaque.
void darth_blend(uint32_t *dst, uint32_t color, unsigned alpha) {
    unsigned inverse = 255 - alpha;
    uint32_t pixel = 0;
    for (unsigned shift = 0; shift < 32; shift += 8) {
        unsigned src = (color >> shift) & 255;
        unsigned old = (*dst >> shift) & 255;
        pixel |= ((src * alpha + old * inverse + 127) / 255) << shift;
    }
    *dst = pixel;
}

int darth_text(struct font *font, uint32_t *pixels, int stride, int height,
               int left, int width, const char *text, int len, uint32_t color) {
    if (!font || len <= 0 || width <= 0 || left < 0 || left + width > stride) return 0;
    hb_buffer_t *buffer = font->buffer;
    hb_buffer_clear_contents(buffer);
    hb_buffer_add_utf8(buffer, text, len, 0, len);
    hb_buffer_guess_segment_properties(buffer);
    hb_shape(font->shape, buffer, NULL, 0);
    unsigned count;
    hb_glyph_info_t *info = hb_buffer_get_glyph_infos(buffer, &count);
    hb_glyph_position_t *pos = hb_buffer_get_glyph_positions(buffer, NULL);
    int total = 0;
    for (unsigned i = 0; i < count; ++i) total += pos[i].x_advance;
    int measured = (total + 32) / 64;
    if (!pixels) return measured;

    int baseline = height / 2 + 5;
    int cursor = 0;
    int limit = measured > width ? width - 10 : width;
    for (unsigned i = 0; i < count; ++i) {
        if ((cursor + pos[i].x_advance + 32) / 64 > limit) break;
        struct glyph *glyph = raster(font, info[i].codepoint);
        if (glyph) {
            int x = (cursor + pos[i].x_offset + 32) / 64 + glyph->left;
            int y = baseline - glyph->top - pos[i].y_offset / 64;
            for (int row = 0; row < glyph->height; ++row) {
                if (y + row < 0 || y + row >= height) continue;
                for (int col = 0; col < glyph->width; ++col) {
                    if (x + col < 0 || x + col >= limit) continue;
                    uint8_t alpha = glyph->alpha[row * EDGE + col];
                    if (alpha) darth_blend(&pixels[(y + row) * stride + left + x + col], color, alpha);
                }
            }
        }
        cursor += pos[i].x_advance;
    }
    if (measured > width && width >= 10 && baseline < height) {
        for (int i = 0; i < 3; ++i)
            pixels[baseline * stride + left + width - 9 + i * 3] = color;
    }
    return measured < width ? measured : width;
}
