#include "gpu_bridge.h"

#include <epoxy/gl.h>
#include <stdio.h>
#include <string.h>

#define SOKOL_GLCORE
#define SOKOL_EXTERNAL_GL_LOADER
#include "sokol/sokol_gfx.h"
#include "sokol/sokol_log.h"
#include "sokol/sokol_time.h"

static char* g_capture_buf = NULL;
static size_t g_capture_cap = 0;
static size_t g_capture_len = 0;

static void df_sg_logger(
    const char* tag,
    uint32_t log_level,
    uint32_t log_item_id,
    const char* message_or_null,
    uint32_t line_nr,
    const char* filename_or_null,
    void* user_data
) {
    if (g_capture_buf && g_capture_cap > 1 && message_or_null && message_or_null[0] != '\0' && log_level <= 3) {
        size_t rem = g_capture_cap - 1 - g_capture_len;
        if (rem > 0) {
            int n = snprintf(g_capture_buf + g_capture_len, rem + 1, "%s\n", message_or_null);
            if (n > 0) {
                size_t wrote = (size_t)n;
                if (wrote > rem) wrote = rem;
                g_capture_len += wrote;
                g_capture_buf[g_capture_len] = '\0';
            }
        }
    }
    if (log_level <= 2) {
        slog_func(tag, log_level, log_item_id, message_or_null, line_nr, filename_or_null, user_data);
    }
}

static sg_pixel_format map_format(int fmt) {
    switch (fmt) {
        case DF_FMT_RGBA16F: return SG_PIXELFORMAT_RGBA16F;
        case DF_FMT_R32F:    return SG_PIXELFORMAT_R32F;
        case DF_FMT_RG16F:   return SG_PIXELFORMAT_RG16F;
        case DF_FMT_RGBA8:
        default:             return SG_PIXELFORMAT_RGBA8;
    }
}

bool df_gpu_setup(void) {
    sg_desc desc = {
        .buffer_pool_size = 256,
        .image_pool_size = 256,
        .sampler_pool_size = 64,
        .shader_pool_size = 128,
        .pipeline_pool_size = 128,
        .view_pool_size = 512,
        .logger = { .func = df_sg_logger },
        .environment = {
            .defaults = {
                .color_format = SG_PIXELFORMAT_RGBA8,
                .depth_format = SG_PIXELFORMAT_NONE,
                .sample_count = 1,
            },
        },
    };
    sg_setup(&desc);
    return sg_isvalid();
}

void df_gpu_shutdown(void) {
    if (sg_isvalid()) {
        sg_shutdown();
    }
}

void df_gpu_reset_state_cache(void) {
    sg_reset_state_cache();
}

void df_gpu_commit(void) {
    sg_commit();
}

const char* df_gpu_renderer_string(void) {
    const GLubyte* s = glGetString(GL_RENDERER);
    return s ? (const char*)s : "Unknown GL Renderer";
}

int df_gpu_preferred_msaa_samples(void) {
    sg_pixelformat_info cinfo = sg_query_pixelformat(SG_PIXELFORMAT_RGBA16F);
    sg_pixelformat_info dinfo = sg_query_pixelformat(SG_PIXELFORMAT_DEPTH);
    if (cinfo.msaa && dinfo.msaa) {
        GLint max_samples = 1;
        glGetIntegerv(GL_MAX_SAMPLES, &max_samples);
        if (max_samples >= 4) return 4;
    }
    return 1;
}

DfBuffer df_gpu_create_ssbo(size_t size, bool transient, const char* label) {
    DfBuffer out = {0, 0};
    if (size < 16) size = 16;
    sg_buffer buf = sg_make_buffer(&(sg_buffer_desc){
        .size = size,
        .usage = {
            .storage_buffer = true,
            .write_transient = transient,
        },
        .label = label,
    });
    if (sg_query_buffer_state(buf) != SG_RESOURCESTATE_VALID) {
        sg_destroy_buffer(buf);
        return out;
    }
    sg_view view = sg_make_view(&(sg_view_desc){
        .storage_buffer = { .buffer = buf },
        .label = label,
    });
    if (sg_query_view_state(view) != SG_RESOURCESTATE_VALID) {
        sg_destroy_view(view);
        sg_destroy_buffer(buf);
        return out;
    }
    out.buf_id = buf.id;
    out.view_id = view.id;
    return out;
}

void df_gpu_destroy_ssbo(DfBuffer b) {
    if (b.view_id) sg_destroy_view((sg_view){ .id = b.view_id });
    if (b.buf_id) sg_destroy_buffer((sg_buffer){ .id = b.buf_id });
}

void df_gpu_write_buffer_transient(uint32_t buf_id, const void* data, size_t size) {
    if (!buf_id || !data || size == 0) return;
    sg_write_buffer_transient(&(sg_write_buffer_desc){
        .src = { .data = { .ptr = data, .size = size } },
        .dst = { .buffer = { .id = buf_id } },
        .size = size,
    });
}

uint32_t df_gpu_create_vertex_buffer(const void* data, size_t size, const char* label) {
    if (!data || size == 0) return 0;
    sg_buffer buf = sg_make_buffer(&(sg_buffer_desc){
        .usage = {
            .vertex_buffer = true,
        },
        .data = { .ptr = data, .size = size },
        .label = label,
    });
    if (sg_query_buffer_state(buf) != SG_RESOURCESTATE_VALID) {
        sg_destroy_buffer(buf);
        return 0;
    }
    return buf.id;
}

uint32_t df_gpu_create_index_buffer(const void* data, size_t size, const char* label) {
    if (!data || size == 0) return 0;
    sg_buffer buf = sg_make_buffer(&(sg_buffer_desc){
        .usage = {
            .index_buffer = true,
        },
        .data = { .ptr = data, .size = size },
        .label = label,
    });
    if (sg_query_buffer_state(buf) != SG_RESOURCESTATE_VALID) {
        sg_destroy_buffer(buf);
        return 0;
    }
    return buf.id;
}

void df_gpu_destroy_raw_buffer(uint32_t buf_id) {
    if (buf_id) sg_destroy_buffer((sg_buffer){ .id = buf_id });
}

DfSceneTarget df_gpu_create_scene_target(int width, int height, int requested_samples, const char* label) {
    DfSceneTarget rt = {0};
    if (width < 1) width = 1;
    if (height < 1) height = 1;

    int samples = (requested_samples > 1) ? df_gpu_preferred_msaa_samples() : 1;
    if (samples > requested_samples && requested_samples >= 1) {
        samples = requested_samples;
    }
    if (samples != 4 && samples != 2) samples = 1;

    sg_image color_img = sg_make_image(&(sg_image_desc){
        .usage = { .color_attachment = true },
        .width = width,
        .height = height,
        .pixel_format = SG_PIXELFORMAT_RGBA16F,
        .sample_count = samples,
        .label = label,
    });
    if (sg_query_image_state(color_img) != SG_RESOURCESTATE_VALID) {
        sg_destroy_image(color_img);
        return rt;
    }

    sg_image depth_img = sg_make_image(&(sg_image_desc){
        .usage = { .depth_stencil_attachment = true },
        .width = width,
        .height = height,
        .pixel_format = SG_PIXELFORMAT_DEPTH,
        .sample_count = samples,
        .label = "scene-depth",
    });
    if (sg_query_image_state(depth_img) != SG_RESOURCESTATE_VALID) {
        sg_destroy_image(depth_img);
        sg_destroy_image(color_img);
        return rt;
    }

    sg_view color_att = sg_make_view(&(sg_view_desc){
        .color_attachment = { .image = color_img },
        .label = "scene-color-att",
    });
    sg_view depth_att = sg_make_view(&(sg_view_desc){
        .depth_stencil_attachment = { .image = depth_img },
        .label = "scene-depth-att",
    });

    sg_image resolve_img = {0};
    sg_view resolve_att = {0};
    sg_view tex_view = {0};

    if (samples > 1) {
        resolve_img = sg_make_image(&(sg_image_desc){
            .usage = { .resolve_attachment = true },
            .width = width,
            .height = height,
            .pixel_format = SG_PIXELFORMAT_RGBA16F,
            .sample_count = 1,
            .label = "scene-resolve",
        });
        if (sg_query_image_state(resolve_img) != SG_RESOURCESTATE_VALID) {
            sg_destroy_image(resolve_img);
            sg_destroy_view(color_att);
            sg_destroy_view(depth_att);
            sg_destroy_image(depth_img);
            sg_destroy_image(color_img);
            return rt;
        }
        resolve_att = sg_make_view(&(sg_view_desc){
            .resolve_attachment = { .image = resolve_img },
            .label = "scene-resolve-att",
        });
        tex_view = sg_make_view(&(sg_view_desc){
            .texture = { .image = resolve_img },
            .label = "scene-resolve-tex",
        });
    } else {
        tex_view = sg_make_view(&(sg_view_desc){
            .texture = { .image = color_img },
            .label = "scene-color-tex",
        });
    }

    rt.color_img_id = color_img.id;
    rt.resolve_img_id = resolve_img.id;
    rt.depth_img_id = depth_img.id;
    rt.color_att_id = color_att.id;
    rt.resolve_att_id = resolve_att.id;
    rt.depth_att_id = depth_att.id;
    rt.tex_view_id = tex_view.id;
    rt.width = width;
    rt.height = height;
    rt.sample_count = samples;
    return rt;
}

void df_gpu_destroy_scene_target(DfSceneTarget rt) {
    if (rt.color_att_id) sg_destroy_view((sg_view){ .id = rt.color_att_id });
    if (rt.resolve_att_id) sg_destroy_view((sg_view){ .id = rt.resolve_att_id });
    if (rt.depth_att_id) sg_destroy_view((sg_view){ .id = rt.depth_att_id });
    if (rt.tex_view_id) sg_destroy_view((sg_view){ .id = rt.tex_view_id });
    if (rt.color_img_id) sg_destroy_image((sg_image){ .id = rt.color_img_id });
    if (rt.resolve_img_id) sg_destroy_image((sg_image){ .id = rt.resolve_img_id });
    if (rt.depth_img_id) sg_destroy_image((sg_image){ .id = rt.depth_img_id });
}

DfTexture df_gpu_create_r8_texture(int width, int height, const uint8_t* pixels, const char* label) {
    DfTexture tex = {0};
    if (width < 1 || height < 1 || !pixels) return tex;
    sg_image img = sg_make_image(&(sg_image_desc){
        .width = width,
        .height = height,
        .pixel_format = SG_PIXELFORMAT_R8,
        .sample_count = 1,
        .data = { .ptr = pixels, .size = (size_t)width * (size_t)height },
        .label = label,
    });
    if (sg_query_image_state(img) != SG_RESOURCESTATE_VALID) {
        sg_destroy_image(img);
        return tex;
    }
    sg_view view = sg_make_view(&(sg_view_desc){
        .texture = { .image = img },
        .label = label,
    });
    tex.img_id = img.id;
    tex.tex_view_id = view.id;
    tex.width = width;
    tex.height = height;
    return tex;
}

DfTexture df_gpu_create_rgba8_texture(int width, int height, const uint8_t* pixels, bool transient, const char* label) {
    DfTexture tex = {0};
    if (width < 1 || height < 1) return tex;
    if (!transient && !pixels) return tex;

    sg_image_desc idesc = {
        .width = width,
        .height = height,
        .pixel_format = SG_PIXELFORMAT_RGBA8,
        .sample_count = 1,
        .label = label,
    };
    if (transient) {
        idesc.usage.write_transient = true;
    } else {
        idesc.data = (sg_range){ .ptr = pixels, .size = (size_t)width * (size_t)height * 4 };
    }

    sg_image img = sg_make_image(&idesc);
    if (sg_query_image_state(img) != SG_RESOURCESTATE_VALID) {
        sg_destroy_image(img);
        return tex;
    }
    sg_view view = sg_make_view(&(sg_view_desc){
        .texture = { .image = img },
        .label = label,
    });
    if (sg_query_view_state(view) != SG_RESOURCESTATE_VALID) {
        sg_destroy_view(view);
        sg_destroy_image(img);
        return tex;
    }
    tex.img_id = img.id;
    tex.tex_view_id = view.id;
    tex.width = width;
    tex.height = height;
    return tex;
}

void df_gpu_write_rgba8_texture_transient(uint32_t img_id, int width, int height, const uint8_t* pixels) {
    if (!img_id || width < 1 || height < 1 || !pixels) return;
    sg_write_image_transient(&(sg_write_image_desc){
        .src = {
            .data = { .ptr = pixels, .size = (size_t)width * (size_t)height * 4 },
        },
        .dst = {
            .image = { .id = img_id },
        },
        .size = {
            .width = width,
            .height = height,
        },
    });
}

void df_gpu_destroy_texture(DfTexture tex) {
    if (tex.tex_view_id) sg_destroy_view((sg_view){ .id = tex.tex_view_id });
    if (tex.img_id) sg_destroy_image((sg_image){ .id = tex.img_id });
}

uint32_t df_gpu_create_sampler(bool linear, bool clamp_edge, const char* label) {
    sg_filter flt = linear ? SG_FILTER_LINEAR : SG_FILTER_NEAREST;
    sg_wrap wrp = clamp_edge ? SG_WRAP_CLAMP_TO_EDGE : SG_WRAP_REPEAT;
    sg_sampler smp = sg_make_sampler(&(sg_sampler_desc){
        .min_filter = flt,
        .mag_filter = flt,
        .wrap_u = wrp,
        .wrap_v = wrp,
        .label = label,
    });
    return smp.id;
}

void df_gpu_destroy_sampler(uint32_t smp_id) {
    if (smp_id) sg_destroy_sampler((sg_sampler){ .id = smp_id });
}

static void begin_err_capture(char* buf, size_t cap) {
    g_capture_buf = buf;
    g_capture_cap = cap;
    g_capture_len = 0;
    if (buf && cap > 0) buf[0] = '\0';
}

static void end_err_capture(void) {
    g_capture_buf = NULL;
    g_capture_cap = 0;
}

DfPipeline df_gpu_create_mesh_pipeline(
    const char* vs_src,
    const char* fs_src,
    int vs_ub_vec4_count,
    int fs_ub_vec4_count,
    int sample_count,
    int transparent,
    char* err_buf,
    size_t err_cap
) {
    DfPipeline out = {0, 0};
    sg_shader_desc sdesc = {0};
    sdesc.vertex_func.source = vs_src;
    sdesc.fragment_func.source = fs_src;
    sdesc.label = "mesh-shader";

    sdesc.attrs[0] = (sg_shader_vertex_attr){ .base_type = SG_SHADERATTRBASETYPE_FLOAT, .glsl_name = "a_pos" };
    sdesc.attrs[1] = (sg_shader_vertex_attr){ .base_type = SG_SHADERATTRBASETYPE_FLOAT, .glsl_name = "a_normal" };
    sdesc.attrs[2] = (sg_shader_vertex_attr){ .base_type = SG_SHADERATTRBASETYPE_FLOAT, .glsl_name = "a_uv_ao" };
    sdesc.attrs[3] = (sg_shader_vertex_attr){ .base_type = SG_SHADERATTRBASETYPE_FLOAT, .glsl_name = "a_ids" };

    if (vs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[0] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_VERTEX,
            .size = (uint32_t)(vs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)vs_ub_vec4_count,
                    .glsl_name = "u_vs_params",
                },
            },
        };
    }

    if (fs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[1] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_FRAGMENT,
            .size = (uint32_t)(fs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)fs_ub_vec4_count,
                    .glsl_name = "u_fs_params",
                },
            },
        };
    }

    // view[0] = NodeGpu[] SSBO (vertex shader, binding = 0)
    sdesc.views[0].storage_buffer = (sg_shader_storage_buffer_view){
        .stage = SG_SHADERSTAGE_VERTEX,
        .readonly = true,
        .glsl_binding_n = 0,
    };
    // view[1] = MatGpu[] SSBO (fragment shader, binding = 1)
    sdesc.views[1].storage_buffer = (sg_shader_storage_buffer_view){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .readonly = true,
        .glsl_binding_n = 1,
    };
    // view[2] = Programmatically generated architectural facade RGBA8 atlas (fragment shader)
    sdesc.views[2].texture = (sg_shader_texture_view){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .image_type = SG_IMAGETYPE_2D,
        .sample_type = SG_IMAGESAMPLETYPE_FLOAT,
    };
    sdesc.views[3].texture = (sg_shader_texture_view){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .image_type = SG_IMAGETYPE_2D,
        .sample_type = SG_IMAGESAMPLETYPE_FLOAT,
    };
    sdesc.samplers[0] = (sg_shader_sampler){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .sampler_type = SG_SAMPLERTYPE_FILTERING,
    };
    sdesc.samplers[1] = (sg_shader_sampler){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .sampler_type = SG_SAMPLERTYPE_FILTERING,
    };
    sdesc.texture_sampler_pairs[0] = (sg_shader_texture_sampler_pair){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .view_slot = 2,
        .sampler_slot = 0,
        .glsl_name = "u_facade_atlas",
    };
    sdesc.texture_sampler_pairs[1] = (sg_shader_texture_sampler_pair){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .view_slot = 3,
        .sampler_slot = 1,
        .glsl_name = "u_mirror",
    };

    begin_err_capture(err_buf, err_cap);
    sg_shader shd = sg_make_shader(&sdesc);
    end_err_capture();
    if (sg_query_shader_state(shd) != SG_RESOURCESTATE_VALID) {
        sg_destroy_shader(shd);
        return out;
    }

    sg_pipeline_desc pdesc = {
        .shader = shd,
        .layout = {
            .attrs = {
                [0] = { .format = SG_VERTEXFORMAT_FLOAT3 },
                [1] = { .format = SG_VERTEXFORMAT_FLOAT3 },
                [2] = { .format = SG_VERTEXFORMAT_FLOAT4 },
                [3] = { .format = SG_VERTEXFORMAT_FLOAT4 },
            },
        },
        .primitive_type = SG_PRIMITIVETYPE_TRIANGLES,
        .index_type = SG_INDEXTYPE_UINT32,
        .cull_mode = transparent ? SG_CULLMODE_NONE : SG_CULLMODE_BACK,
        .face_winding = SG_FACEWINDING_CCW,
        .color_count = 1,
        .colors = {
            [0] = {
                .pixel_format = SG_PIXELFORMAT_RGBA16F,
                .blend = {
                    .enabled = transparent ? true : false,
                    .src_factor_rgb = SG_BLENDFACTOR_ONE,
                    .dst_factor_rgb = SG_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
                    .op_rgb = SG_BLENDOP_ADD,
                    .src_factor_alpha = SG_BLENDFACTOR_ONE,
                    .dst_factor_alpha = SG_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
                    .op_alpha = SG_BLENDOP_ADD,
                },
            },
        },
        .depth = {
            .pixel_format = SG_PIXELFORMAT_DEPTH,
            .compare = SG_COMPAREFUNC_LESS_EQUAL,
            .write_enabled = transparent ? false : true,
        },
        .sample_count = (sample_count > 1) ? sample_count : 1,
        .label = transparent ? "mesh-plasma-pipeline" : "mesh-pipeline",
    };

    begin_err_capture(err_buf, err_cap);
    sg_pipeline pip = sg_make_pipeline(&pdesc);
    end_err_capture();
    if (sg_query_pipeline_state(pip) != SG_RESOURCESTATE_VALID) {
        sg_destroy_pipeline(pip);
        sg_destroy_shader(shd);
        return out;
    }

    out.shd_id = shd.id;
    out.pip_id = pip.id;
    return out;
}

DfPipeline df_gpu_create_sky_pipeline(
    const char* vs_src,
    const char* fs_src,
    int fs_ub_vec4_count,
    int sample_count,
    char* err_buf,
    size_t err_cap
) {
    DfPipeline out = {0, 0};
    sg_shader_desc sdesc = {0};
    sdesc.vertex_func.source = vs_src;
    sdesc.fragment_func.source = fs_src;
    sdesc.label = "sky-shader";

    if (fs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[0] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_FRAGMENT,
            .size = (uint32_t)(fs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)fs_ub_vec4_count,
                    .glsl_name = "u_params",
                },
            },
        };
    }

    begin_err_capture(err_buf, err_cap);
    sg_shader shd = sg_make_shader(&sdesc);
    end_err_capture();
    if (sg_query_shader_state(shd) != SG_RESOURCESTATE_VALID) {
        sg_destroy_shader(shd);
        return out;
    }

    sg_pipeline_desc pdesc = {
        .shader = shd,
        .primitive_type = SG_PRIMITIVETYPE_TRIANGLES,
        .cull_mode = SG_CULLMODE_NONE,
        .color_count = 1,
        .colors = {
            [0] = { .pixel_format = SG_PIXELFORMAT_RGBA16F },
        },
        .depth = {
            .pixel_format = SG_PIXELFORMAT_DEPTH,
            .compare = SG_COMPAREFUNC_LESS_EQUAL,
            .write_enabled = false,
        },
        .sample_count = (sample_count > 1) ? sample_count : 1,
        .label = "sky-pipeline",
    };

    begin_err_capture(err_buf, err_cap);
    sg_pipeline pip = sg_make_pipeline(&pdesc);
    end_err_capture();
    if (sg_query_pipeline_state(pip) != SG_RESOURCESTATE_VALID) {
        sg_destroy_pipeline(pip);
        sg_destroy_shader(shd);
        return out;
    }

    out.shd_id = shd.id;
    out.pip_id = pip.id;
    return out;
}

DfPipeline df_gpu_create_world_quad_pipeline(
    const char* vs_src,
    const char* fs_src,
    int vs_ub_vec4_count,
    int fs_ub_vec4_count,
    int sample_count,
    char* err_buf,
    size_t err_cap
) {
    DfPipeline out = {0, 0};
    sg_shader_desc sdesc = {0};
    sdesc.vertex_func.source = vs_src;
    sdesc.fragment_func.source = fs_src;
    sdesc.label = "world-quad-shader";

    if (vs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[0] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_VERTEX,
            .size = (uint32_t)(vs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)vs_ub_vec4_count,
                    .glsl_name = "u_vs_params",
                },
            },
        };
    }

    if (fs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[1] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_FRAGMENT,
            .size = (uint32_t)(fs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)fs_ub_vec4_count,
                    .glsl_name = "u_fs_params",
                },
            },
        };
    }

    // view[0] = WorldQuad[] SSBO (vertex shader, binding = 0)
    sdesc.views[0].storage_buffer = (sg_shader_storage_buffer_view){
        .stage = SG_SHADERSTAGE_VERTEX,
        .readonly = true,
        .glsl_binding_n = 0,
    };
    // view[1] = SDF font atlas R8 texture
    sdesc.views[1].texture = (sg_shader_texture_view){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .image_type = SG_IMAGETYPE_2D,
        .sample_type = SG_IMAGESAMPLETYPE_FLOAT,
    };
    sdesc.samplers[0] = (sg_shader_sampler){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .sampler_type = SG_SAMPLERTYPE_FILTERING,
    };
    sdesc.texture_sampler_pairs[0] = (sg_shader_texture_sampler_pair){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .view_slot = 1,
        .sampler_slot = 0,
        .glsl_name = "u_atlas",
    };

    begin_err_capture(err_buf, err_cap);
    sg_shader shd = sg_make_shader(&sdesc);
    end_err_capture();
    if (sg_query_shader_state(shd) != SG_RESOURCESTATE_VALID) {
        sg_destroy_shader(shd);
        return out;
    }

    // Premultiplied alpha blending: supports both normal alpha (rgb*a, a) and additive glow (rgb, 0) in 1 draw call!
    sg_pipeline_desc pdesc = {
        .shader = shd,
        .primitive_type = SG_PRIMITIVETYPE_TRIANGLES,
        .cull_mode = SG_CULLMODE_NONE,
        .color_count = 1,
        .colors = {
            [0] = {
                .pixel_format = SG_PIXELFORMAT_RGBA16F,
                .blend = {
                    .enabled = true,
                    .src_factor_rgb = SG_BLENDFACTOR_ONE,
                    .dst_factor_rgb = SG_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
                    .op_rgb = SG_BLENDOP_ADD,
                    .src_factor_alpha = SG_BLENDFACTOR_ONE,
                    .dst_factor_alpha = SG_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
                    .op_alpha = SG_BLENDOP_ADD,
                },
            },
        },
        .depth = {
            .pixel_format = SG_PIXELFORMAT_DEPTH,
            .compare = SG_COMPAREFUNC_LESS_EQUAL,
            .write_enabled = false,
            .bias = -0.00004f,
            .bias_slope_scale = -0.6f,
        },
        .sample_count = (sample_count > 1) ? sample_count : 1,
        .label = "world-quad-pipeline",
    };

    begin_err_capture(err_buf, err_cap);
    sg_pipeline pip = sg_make_pipeline(&pdesc);
    end_err_capture();
    if (sg_query_pipeline_state(pip) != SG_RESOURCESTATE_VALID) {
        sg_destroy_pipeline(pip);
        sg_destroy_shader(shd);
        return out;
    }

    out.shd_id = shd.id;
    out.pip_id = pip.id;
    return out;
}

DfPipeline df_gpu_create_post_pipeline(
    const char* vs_src,
    const char* fs_src,
    int fs_ub_vec4_count,
    int num_textures,
    int color_format,
    char* err_buf,
    size_t err_cap
) {
    static const char* k_tex_names[4] = { "u_tex0", "u_tex1", "u_tex2", "u_tex3" };
    DfPipeline out = {0, 0};
    sg_shader_desc sdesc = {0};
    sdesc.vertex_func.source = vs_src;
    sdesc.fragment_func.source = fs_src;
    sdesc.label = "post-shader";

    if (fs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[0] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_FRAGMENT,
            .size = (uint32_t)(fs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)fs_ub_vec4_count,
                    .glsl_name = "u_params",
                },
            },
        };
    }

    if (num_textures > 4) num_textures = 4;
    if (num_textures > 0) {
        sdesc.samplers[0] = (sg_shader_sampler){
            .stage = SG_SHADERSTAGE_FRAGMENT,
            .sampler_type = SG_SAMPLERTYPE_FILTERING,
        };
        for (int i = 0; i < num_textures; i++) {
            sdesc.views[i].texture = (sg_shader_texture_view){
                .stage = SG_SHADERSTAGE_FRAGMENT,
                .image_type = SG_IMAGETYPE_2D,
                .sample_type = SG_IMAGESAMPLETYPE_FLOAT,
            };
            sdesc.texture_sampler_pairs[i] = (sg_shader_texture_sampler_pair){
                .stage = SG_SHADERSTAGE_FRAGMENT,
                .view_slot = (uint8_t)i,
                .sampler_slot = 0,
                .glsl_name = k_tex_names[i],
            };
        }
    }

    begin_err_capture(err_buf, err_cap);
    sg_shader shd = sg_make_shader(&sdesc);
    end_err_capture();
    if (sg_query_shader_state(shd) != SG_RESOURCESTATE_VALID) {
        sg_destroy_shader(shd);
        return out;
    }

    sg_pipeline pip = sg_make_pipeline(&(sg_pipeline_desc){
        .shader = shd,
        .primitive_type = SG_PRIMITIVETYPE_TRIANGLES,
        .color_count = 1,
        .colors = {
            [0] = { .pixel_format = map_format(color_format) },
        },
        .depth = { .pixel_format = SG_PIXELFORMAT_NONE },
        .sample_count = 1,
        .label = "post-pipeline",
    });
    if (sg_query_pipeline_state(pip) != SG_RESOURCESTATE_VALID) {
        sg_destroy_pipeline(pip);
        sg_destroy_shader(shd);
        return out;
    }
    out.shd_id = shd.id;
    out.pip_id = pip.id;
    return out;
}

DfPipeline df_gpu_create_ui_pipeline(
    const char* vs_src,
    const char* fs_src,
    int vs_ub_vec4_count,
    int fs_ub_vec4_count,
    int color_format,
    char* err_buf,
    size_t err_cap
) {
    DfPipeline out = {0, 0};
    sg_shader_desc sdesc = {0};
    sdesc.vertex_func.source = vs_src;
    sdesc.fragment_func.source = fs_src;
    sdesc.label = "ui-sdf-shader";

    if (vs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[0] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_VERTEX,
            .size = (uint32_t)(vs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)vs_ub_vec4_count,
                    .glsl_name = "u_vs_params",
                },
            },
        };
    }

    if (fs_ub_vec4_count > 0) {
        sdesc.uniform_blocks[1] = (sg_shader_uniform_block){
            .stage = SG_SHADERSTAGE_FRAGMENT,
            .size = (uint32_t)(fs_ub_vec4_count * 16),
            .layout = SG_UNIFORMLAYOUT_STD140,
            .glsl_uniforms = {
                [0] = {
                    .type = SG_UNIFORMTYPE_FLOAT4,
                    .array_count = (uint16_t)fs_ub_vec4_count,
                    .glsl_name = "u_fs_params",
                },
            },
        };
    }

    // view[0] = UiPrims SSBO (vertex shader)
    sdesc.views[0].storage_buffer = (sg_shader_storage_buffer_view){
        .stage = SG_SHADERSTAGE_VERTEX,
        .readonly = true,
        .glsl_binding_n = 0,
    };
    // view[1] = SDF font atlas R8 texture
    sdesc.views[1].texture = (sg_shader_texture_view){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .image_type = SG_IMAGETYPE_2D,
        .sample_type = SG_IMAGESAMPLETYPE_FLOAT,
    };
    sdesc.samplers[0] = (sg_shader_sampler){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .sampler_type = SG_SAMPLERTYPE_FILTERING,
    };
    sdesc.texture_sampler_pairs[0] = (sg_shader_texture_sampler_pair){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .view_slot = 1,
        .sampler_slot = 0,
        .glsl_name = "u_atlas",
    };

    // view[2] = Dynamic RGBA8 image texture (e.g. E-Ink VM framebuffer, nearest-neighbor)
    sdesc.views[2].texture = (sg_shader_texture_view){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .image_type = SG_IMAGETYPE_2D,
        .sample_type = SG_IMAGESAMPLETYPE_FLOAT,
    };
    sdesc.samplers[1] = (sg_shader_sampler){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .sampler_type = SG_SAMPLERTYPE_NONFILTERING,
    };
    sdesc.texture_sampler_pairs[1] = (sg_shader_texture_sampler_pair){
        .stage = SG_SHADERSTAGE_FRAGMENT,
        .view_slot = 2,
        .sampler_slot = 1,
        .glsl_name = "u_image",
    };

    begin_err_capture(err_buf, err_cap);
    sg_shader shd = sg_make_shader(&sdesc);
    end_err_capture();
    if (sg_query_shader_state(shd) != SG_RESOURCESTATE_VALID) {
        sg_destroy_shader(shd);
        return out;
    }

    sg_pipeline pip = sg_make_pipeline(&(sg_pipeline_desc){
        .shader = shd,
        .primitive_type = SG_PRIMITIVETYPE_TRIANGLES,
        .color_count = 1,
        .colors = {
            [0] = {
                .pixel_format = map_format(color_format),
                .blend = {
                    .enabled = true,
                    .src_factor_rgb = SG_BLENDFACTOR_SRC_ALPHA,
                    .dst_factor_rgb = SG_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
                    .op_rgb = SG_BLENDOP_ADD,
                    .src_factor_alpha = SG_BLENDFACTOR_ONE,
                    .dst_factor_alpha = SG_BLENDFACTOR_ONE_MINUS_SRC_ALPHA,
                    .op_alpha = SG_BLENDOP_ADD,
                },
            },
        },
        .depth = { .pixel_format = SG_PIXELFORMAT_NONE },
        .sample_count = 1,
        .label = "ui-sdf-pipeline",
    });
    if (sg_query_pipeline_state(pip) != SG_RESOURCESTATE_VALID) {
        sg_destroy_pipeline(pip);
        sg_destroy_shader(shd);
        return out;
    }

    out.shd_id = shd.id;
    out.pip_id = pip.id;
    return out;
}

void df_gpu_destroy_pipeline(DfPipeline p) {
    if (p.pip_id) sg_destroy_pipeline((sg_pipeline){ .id = p.pip_id });
    if (p.shd_id) sg_destroy_shader((sg_shader){ .id = p.shd_id });
}

void df_gpu_begin_scene_pass(DfSceneTarget rt, float r, float g, float b, float a) {
    sg_store_action color_store = (rt.sample_count > 1) ? SG_STOREACTION_DONTCARE : SG_STOREACTION_STORE;
    sg_pass pass = {
        .action = {
            .colors = {
                [0] = {
                    .load_action = SG_LOADACTION_CLEAR,
                    .store_action = color_store,
                    .clear_value = { r, g, b, a },
                },
            },
            .depth = {
                .load_action = SG_LOADACTION_CLEAR,
                .store_action = SG_STOREACTION_DONTCARE,
                .clear_value = 1.0f,
            },
        },
        .attachments = {
            .colors = { [0] = { .id = rt.color_att_id } },
            .resolves = { [0] = { .id = rt.resolve_att_id } },
            .depth_stencil = { .id = rt.depth_att_id },
        },
        .label = "scene-3d-pass",
    };
    sg_begin_pass(&pass);
}

void df_gpu_begin_swapchain_pass(uint32_t gl_fbo, int width, int height, bool load, float r, float g, float b, float a) {
    sg_pass pass = {
        .action = {
            .colors = {
                [0] = {
                    .load_action = load ? SG_LOADACTION_LOAD : SG_LOADACTION_CLEAR,
                    .store_action = SG_STOREACTION_STORE,
                    .clear_value = { r, g, b, a },
                },
            },
        },
        .swapchain = {
            .width = width,
            .height = height,
            .sample_count = 1,
            .color_format = SG_PIXELFORMAT_RGBA8,
            .depth_format = SG_PIXELFORMAT_NONE,
            .gl = { .framebuffer = gl_fbo },
        },
    };
    sg_begin_pass(&pass);
}

void df_gpu_apply_viewport(int x, int y, int width, int height, bool origin_top_left) {
    sg_apply_viewport(x, y, width, height, origin_top_left);
}

void df_gpu_apply_scissor(int x, int y, int width, int height, bool origin_top_left) {
    sg_apply_scissor_rect(x, y, width, height, origin_top_left);
}

void df_gpu_draw_indexed(
    uint32_t pip_id,
    uint32_t vbuf_id,
    uint32_t ibuf_id,
    const uint32_t* view_ids,
    int num_views,
    const uint32_t* sampler_ids,
    int num_samplers,
    const void* ub0_data,
    size_t ub0_size,
    const void* ub1_data,
    size_t ub1_size,
    int num_indices,
    int num_instances
) {
    if (!vbuf_id || !ibuf_id || num_indices <= 0) return;
    sg_apply_pipeline((sg_pipeline){ .id = pip_id });
    sg_bindings bind = {0};
    bind.vertex_buffers[0].id = vbuf_id;
    bind.index_buffer.id = ibuf_id;
    for (int i = 0; i < num_views && i < SG_MAX_VIEW_BINDSLOTS; i++) {
        bind.views[i].id = view_ids[i];
    }
    for (int i = 0; i < num_samplers && i < SG_MAX_SAMPLER_BINDSLOTS; i++) {
        bind.samplers[i].id = sampler_ids[i];
    }
    sg_apply_bindings(&bind);
    if (ub0_data && ub0_size > 0) {
        sg_apply_uniforms(0, &(sg_range){ .ptr = ub0_data, .size = ub0_size });
    }
    if (ub1_data && ub1_size > 0) {
        sg_apply_uniforms(1, &(sg_range){ .ptr = ub1_data, .size = ub1_size });
    }
    sg_draw(0, num_indices, num_instances);
}

void df_gpu_draw(
    uint32_t pip_id,
    const uint32_t* view_ids,
    int num_views,
    const uint32_t* sampler_ids,
    int num_samplers,
    const void* ub0_data,
    size_t ub0_size,
    const void* ub1_data,
    size_t ub1_size,
    int num_verts,
    int num_instances
) {
    sg_apply_pipeline((sg_pipeline){ .id = pip_id });
    if (num_views > 0 || num_samplers > 0) {
        sg_bindings bind = {0};
        for (int i = 0; i < num_views && i < SG_MAX_VIEW_BINDSLOTS; i++) {
            bind.views[i].id = view_ids[i];
        }
        for (int i = 0; i < num_samplers && i < SG_MAX_SAMPLER_BINDSLOTS; i++) {
            bind.samplers[i].id = sampler_ids[i];
        }
        sg_apply_bindings(&bind);
    }
    if (ub0_data && ub0_size > 0) {
        sg_apply_uniforms(0, &(sg_range){ .ptr = ub0_data, .size = ub0_size });
    }
    if (ub1_data && ub1_size > 0) {
        sg_apply_uniforms(1, &(sg_range){ .ptr = ub1_data, .size = ub1_size });
    }
    sg_draw(0, num_verts, num_instances);
}

void df_gpu_end_pass(void) {
    sg_end_pass();
}

static GLuint g_timer_queries[2] = {0, 0};
static int g_timer_idx = 0;
static bool g_timer_primed = false;
static double g_timer_last_ms = 0.0;

void df_gpu_timer_init(void) {
    glGenQueries(2, g_timer_queries);
    g_timer_idx = 0;
    g_timer_primed = false;
    g_timer_last_ms = 0.0;
}

void df_gpu_timer_shutdown(void) {
    if (g_timer_queries[0] || g_timer_queries[1]) {
        glDeleteQueries(2, g_timer_queries);
        g_timer_queries[0] = 0;
        g_timer_queries[1] = 0;
    }
}

void df_gpu_timer_begin(void) {
    if (!g_timer_queries[0]) return;
    if (g_timer_primed) {
        int prev = 1 - g_timer_idx;
        GLuint available = 0;
        glGetQueryObjectuiv(g_timer_queries[prev], GL_QUERY_RESULT_AVAILABLE, &available);
        if (available) {
            GLuint64 ns = 0;
            glGetQueryObjectui64v(g_timer_queries[prev], GL_QUERY_RESULT, &ns);
            g_timer_last_ms = (double)ns / 1000000.0;
        }
    }
    glBeginQuery(GL_TIME_ELAPSED, g_timer_queries[g_timer_idx]);
}

void df_gpu_timer_end(void) {
    if (!g_timer_queries[0]) return;
    glEndQuery(GL_TIME_ELAPSED);
    g_timer_idx = 1 - g_timer_idx;
    g_timer_primed = true;
}

double df_gpu_timer_last_ms(void) {
    return g_timer_last_ms;
}

void df_time_setup(void) {
    stm_setup();
}

double df_time_sec(void) {
    return stm_sec(stm_now());
}
