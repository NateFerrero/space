#include "font_bridge.h"

#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_MODULE_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool resolve_font_path(const char* family_hint, char* out_path, size_t path_cap, char* out_family, size_t fam_cap) {
    if (!FcInit()) return false;
    FcConfig* cfg = FcInitLoadConfigAndFonts();
    if (!cfg) return false;

    FcPattern* pat = FcNameParse((const FcChar8*)(family_hint ? family_hint : "monospace"));
    FcConfigSubstitute(cfg, pat, FcMatchPattern);
    FcDefaultSubstitute(pat);

    FcResult res = FcResultNoMatch;
    FcPattern* match = FcFontMatch(cfg, pat, &res);
    bool ok = false;
    if (match) {
        FcChar8* file = NULL;
        FcChar8* fam = NULL;
        if (FcPatternGetString(match, FC_FILE, 0, &file) == FcResultMatch && file) {
            snprintf(out_path, path_cap, "%s", (const char*)file);
            ok = true;
        }
        if (FcPatternGetString(match, FC_FAMILY, 0, &fam) == FcResultMatch && fam) {
            snprintf(out_family, fam_cap, "%s", (const char*)fam);
        } else {
            snprintf(out_family, fam_cap, "%s", family_hint ? family_hint : "monospace");
        }
        FcPatternDestroy(match);
    }
    FcPatternDestroy(pat);
    FcConfigDestroy(cfg);
    return ok;
}

bool df_font_build_sdf_atlas(const char* family_hint, int pixel_height, int atlas_size, DfFontAtlas* out) {
    memset(out, 0, sizeof(*out));
    if (pixel_height < 16) pixel_height = 40;
    if (atlas_size < 256) atlas_size = 1024;

    char font_path[1024] = {0};
    if (!resolve_font_path(family_hint, font_path, sizeof(font_path), out->family_name, sizeof(out->family_name))) {
        fprintf(stderr, "space: fontconfig could not resolve font '%s'\n", family_hint ? family_hint : "monospace");
        return false;
    }

    FT_Library ft = NULL;
    if (FT_Init_FreeType(&ft) != 0) {
        fprintf(stderr, "space: FT_Init_FreeType failed\n");
        return false;
    }

    FT_UInt spread = 8;
    FT_Property_Set(ft, "sdf", "spread", &spread);

    FT_Face face = NULL;
    if (FT_New_Face(ft, font_path, 0, &face) != 0) {
        fprintf(stderr, "space: FT_New_Face failed for %s\n", font_path);
        FT_Done_FreeType(ft);
        return false;
    }

    FT_Set_Pixel_Sizes(face, 0, (FT_UInt)pixel_height);

    static const uint32_t extra_cps[] = {
        0x00B0, // °
        0x00D7, // ×
        0x2014, // —
        0x2022, // •
        0x2026, // …
        0x2190, // ←
        0x2191, // ↑
        0x2192, // →
        0x2193, // ↓
        0x2588, // █
        0x25B8, // ▸
        0x2713, // ✓
        0x2715, // ✕
    };
    const int num_ascii = 127 - 32;
    const int num_extra = (int)(sizeof(extra_cps) / sizeof(extra_cps[0]));
    const int total_cps = num_ascii + num_extra;

    uint8_t* pixels = calloc((size_t)atlas_size * (size_t)atlas_size, 1);
    DfGlyph* glyphs = calloc((size_t)total_cps, sizeof(DfGlyph));
    if (!pixels || !glyphs) {
        free(pixels);
        free(glyphs);
        FT_Done_Face(face);
        FT_Done_FreeType(ft);
        return false;
    }

    int pen_x = 2;
    int pen_y = 2;
    int row_h = 0;
    int count = 0;
    const float inv_w = 1.0f / (float)atlas_size;
    const float inv_h = 1.0f / (float)atlas_size;

    for (int i = 0; i < total_cps; i++) {
        uint32_t cp = (i < num_ascii) ? (uint32_t)(32 + i) : extra_cps[i - num_ascii];
        FT_UInt gidx = FT_Get_Char_Index(face, cp);
        if (gidx == 0 && cp != 32) {
            continue;
        }
        if (FT_Load_Glyph(face, gidx, FT_LOAD_DEFAULT) != 0) {
            continue;
        }
        if (cp != 32) {
            if (FT_Render_Glyph(face->glyph, FT_RENDER_MODE_SDF) != 0) {
                continue;
            }
        }

        FT_GlyphSlot slot = face->glyph;
        FT_Bitmap* bmp = &slot->bitmap;
        int bw = (cp == 32) ? 0 : (int)bmp->width;
        int bh = (cp == 32) ? 0 : (int)bmp->rows;

        if (pen_x + bw + 2 > atlas_size) {
            pen_x = 2;
            pen_y += row_h + 2;
            row_h = 0;
        }
        if (pen_y + bh + 2 > atlas_size) {
            break;
        }

        if (bw > 0 && bh > 0 && bmp->buffer) {
            int pitch = bmp->pitch;
            for (int y = 0; y < bh; y++) {
                const uint8_t* src_row = (pitch >= 0)
                    ? (bmp->buffer + y * pitch)
                    : (bmp->buffer + (bh - 1 - y) * (-pitch));
                memcpy(pixels + (size_t)(pen_y + y) * (size_t)atlas_size + (size_t)pen_x, src_row, (size_t)bw);
            }
        }

        DfGlyph* g = &glyphs[count++];
        g->codepoint = cp;
        g->u0 = (float)pen_x * inv_w;
        g->v0 = (float)pen_y * inv_h;
        g->u1 = (float)(pen_x + bw) * inv_w;
        g->v1 = (float)(pen_y + bh) * inv_h;
        g->width = (float)bw;
        g->height = (float)bh;
        g->bearing_x = (float)slot->bitmap_left;
        g->bearing_y = (float)slot->bitmap_top;
        g->advance = (float)(slot->advance.x >> 6);

        pen_x += bw + 2;
        if (bh > row_h) row_h = bh;
    }

    out->width = atlas_size;
    out->height = atlas_size;
    out->pixel_height = (float)pixel_height;
    out->sdf_spread = (float)spread;
    out->ascender = (float)(face->size->metrics.ascender >> 6);
    out->descender = (float)(face->size->metrics.descender >> 6);
    out->line_height = (float)(face->size->metrics.height >> 6);
    if (out->line_height < (float)pixel_height) {
        out->line_height = (float)pixel_height * 1.25f;
    }
    out->pixels = pixels;
    out->glyphs = glyphs;
    out->num_glyphs = count;

    FT_Done_Face(face);
    FT_Done_FreeType(ft);
    return true;
}

void df_font_free_atlas(DfFontAtlas* atlas) {
    if (!atlas) return;
    free(atlas->pixels);
    free(atlas->glyphs);
    memset(atlas, 0, sizeof(*atlas));
}
