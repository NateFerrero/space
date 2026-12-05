#ifndef SPACE_FONT_BRIDGE_H
#define SPACE_FONT_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct DfGlyph {
    uint32_t codepoint;
    float u0, v0, u1, v1;
    float width;
    float height;
    float bearing_x;
    float bearing_y;
    float advance;
} DfGlyph;

typedef struct DfFontAtlas {
    int width;
    int height;
    float pixel_height;
    float sdf_spread;
    float ascender;
    float descender;
    float line_height;
    uint8_t* pixels;
    DfGlyph* glyphs;
    int num_glyphs;
    char family_name[128];
} DfFontAtlas;

bool df_font_build_sdf_atlas(const char* family_hint, int pixel_height, int atlas_size, DfFontAtlas* out);
void df_font_free_atlas(DfFontAtlas* atlas);

#endif
