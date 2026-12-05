#ifndef SPACE_GPU_BRIDGE_H
#define SPACE_GPU_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct DfBuffer {
    uint32_t buf_id;
    uint32_t view_id;
} DfBuffer;

typedef struct DfSceneTarget {
    uint32_t color_img_id;
    uint32_t resolve_img_id;
    uint32_t depth_img_id;
    uint32_t color_att_id;
    uint32_t resolve_att_id;
    uint32_t depth_att_id;
    uint32_t tex_view_id;
    int width;
    int height;
    int sample_count;
} DfSceneTarget;

typedef struct DfTexture {
    uint32_t img_id;
    uint32_t tex_view_id;
    int width;
    int height;
} DfTexture;

typedef struct DfPipeline {
    uint32_t shd_id;
    uint32_t pip_id;
} DfPipeline;

enum DfPixelFormat {
    DF_FMT_RGBA8 = 0,
    DF_FMT_RGBA16F = 1,
    DF_FMT_R32F = 2,
    DF_FMT_RG16F = 3,
};

bool df_gpu_setup(void);
void df_gpu_shutdown(void);
void df_gpu_reset_state_cache(void);
void df_gpu_commit(void);
const char* df_gpu_renderer_string(void);
int df_gpu_preferred_msaa_samples(void);

DfBuffer df_gpu_create_ssbo(size_t size, bool transient, const char* label);
void df_gpu_destroy_ssbo(DfBuffer b);
void df_gpu_write_buffer_transient(uint32_t buf_id, const void* data, size_t size);

uint32_t df_gpu_create_vertex_buffer(const void* data, size_t size, const char* label);
uint32_t df_gpu_create_index_buffer(const void* data, size_t size, const char* label);
void df_gpu_destroy_raw_buffer(uint32_t buf_id);

DfSceneTarget df_gpu_create_scene_target(int width, int height, int requested_samples, const char* label);
void df_gpu_destroy_scene_target(DfSceneTarget rt);

DfTexture df_gpu_create_r8_texture(int width, int height, const uint8_t* pixels, const char* label);
DfTexture df_gpu_create_rgba8_texture(int width, int height, const uint8_t* pixels, bool transient, const char* label);
void df_gpu_write_rgba8_texture_transient(uint32_t img_id, int width, int height, const uint8_t* pixels);
void df_gpu_destroy_texture(DfTexture tex);

uint32_t df_gpu_create_sampler(bool linear, bool clamp_edge, const char* label);
void df_gpu_destroy_sampler(uint32_t smp_id);

// Indexed 3D mesh pipeline. transparent=0: opaque depth write.
// transparent=1: premultiplied alpha, depth test, no depth write (plasma skin).
DfPipeline df_gpu_create_mesh_pipeline(
    const char* vs_src,
    const char* fs_src,
    int vs_ub_vec4_count,
    int fs_ub_vec4_count,
    int sample_count,
    int transparent,
    char* err_buf,
    size_t err_cap
);

// Early-Z fullscreen sky/viewport backdrop pipeline (depth <= 1.0, depth write disabled)
DfPipeline df_gpu_create_sky_pipeline(
    const char* vs_src,
    const char* fs_src,
    int fs_ub_vec4_count,
    int sample_count,
    char* err_buf,
    size_t err_cap
);

// Instanced 3D world-space quads (screens, SDF world text, contact shadows, lamp glows)
DfPipeline df_gpu_create_world_quad_pipeline(
    const char* vs_src,
    const char* fs_src,
    int vs_ub_vec4_count,
    int fs_ub_vec4_count,
    int sample_count,
    char* err_buf,
    size_t err_cap
);

DfPipeline df_gpu_create_post_pipeline(
    const char* vs_src,
    const char* fs_src,
    int fs_ub_vec4_count,
    int num_textures,
    int color_format,
    char* err_buf,
    size_t err_cap
);

DfPipeline df_gpu_create_ui_pipeline(
    const char* vs_src,
    const char* fs_src,
    int vs_ub_vec4_count,
    int fs_ub_vec4_count,
    int color_format,
    char* err_buf,
    size_t err_cap
);

void df_gpu_destroy_pipeline(DfPipeline p);

void df_gpu_begin_scene_pass(DfSceneTarget rt, float r, float g, float b, float a);
void df_gpu_begin_swapchain_pass(uint32_t gl_fbo, int width, int height, bool load, float r, float g, float b, float a);
void df_gpu_apply_viewport(int x, int y, int width, int height, bool origin_top_left);
void df_gpu_apply_scissor(int x, int y, int width, int height, bool origin_top_left);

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
);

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
);

void df_gpu_end_pass(void);

void df_gpu_timer_init(void);
void df_gpu_timer_shutdown(void);
void df_gpu_timer_begin(void);
void df_gpu_timer_end(void);
double df_gpu_timer_last_ms(void);

void df_time_setup(void);
double df_time_sec(void);

#endif
