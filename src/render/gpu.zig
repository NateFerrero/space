pub const Buffer = extern struct {
    buf_id: u32 = 0,
    view_id: u32 = 0,

    pub fn isValid(self: Buffer) bool {
        return self.buf_id != 0 and self.view_id != 0;
    }
};

pub const SceneTarget = extern struct {
    color_img_id: u32 = 0,
    resolve_img_id: u32 = 0,
    depth_img_id: u32 = 0,
    color_att_id: u32 = 0,
    resolve_att_id: u32 = 0,
    depth_att_id: u32 = 0,
    tex_view_id: u32 = 0,
    width: c_int = 0,
    height: c_int = 0,
    sample_count: c_int = 1,

    pub fn isValid(self: SceneTarget) bool {
        return self.color_img_id != 0 and self.color_att_id != 0 and self.depth_att_id != 0 and self.tex_view_id != 0;
    }
};

pub const Texture = extern struct {
    img_id: u32 = 0,
    tex_view_id: u32 = 0,
    width: c_int = 0,
    height: c_int = 0,

    pub fn isValid(self: Texture) bool {
        return self.img_id != 0 and self.tex_view_id != 0;
    }
};

pub const Pipeline = extern struct {
    shd_id: u32 = 0,
    pip_id: u32 = 0,

    pub fn isValid(self: Pipeline) bool {
        return self.shd_id != 0 and self.pip_id != 0;
    }
};

pub const PixelFormat = enum(c_int) {
    rgba8 = 0,
    rgba16f = 1,
    r32f = 2,
    rg16f = 3,
};

pub extern fn df_gpu_setup() bool;
pub extern fn df_gpu_shutdown() void;
pub extern fn df_gpu_reset_state_cache() void;
pub extern fn df_gpu_commit() void;
pub extern fn df_gpu_renderer_string() [*:0]const u8;
pub extern fn df_gpu_preferred_msaa_samples() c_int;

pub extern fn df_gpu_create_ssbo(size: usize, transient: bool, label: [*:0]const u8) Buffer;
pub extern fn df_gpu_destroy_ssbo(b: Buffer) void;
pub extern fn df_gpu_write_buffer_transient(buf_id: u32, data: ?*const anyopaque, size: usize) void;

pub extern fn df_gpu_create_vertex_buffer(data: ?*const anyopaque, size: usize, label: [*:0]const u8) u32;
pub extern fn df_gpu_create_index_buffer(data: ?*const anyopaque, size: usize, label: [*:0]const u8) u32;
pub extern fn df_gpu_destroy_raw_buffer(buf_id: u32) void;

pub extern fn df_gpu_create_scene_target(width: c_int, height: c_int, requested_samples: c_int, label: [*:0]const u8) SceneTarget;
pub extern fn df_gpu_destroy_scene_target(rt: SceneTarget) void;

pub extern fn df_gpu_create_r8_texture(width: c_int, height: c_int, pixels: [*]const u8, label: [*:0]const u8) Texture;
pub extern fn df_gpu_create_rgba8_texture(width: c_int, height: c_int, pixels: ?[*]const u8, transient: bool, label: [*:0]const u8) Texture;
pub extern fn df_gpu_write_rgba8_texture_transient(img_id: u32, width: c_int, height: c_int, pixels: [*]const u8) void;
pub extern fn df_gpu_destroy_texture(tex: Texture) void;

pub extern fn df_gpu_create_sampler(linear: bool, clamp_edge: bool, label: [*:0]const u8) u32;
pub extern fn df_gpu_destroy_sampler(smp_id: u32) void;

pub extern fn df_gpu_create_mesh_pipeline(
    vs_src: [*:0]const u8,
    fs_src: [*:0]const u8,
    vs_ub_vec4_count: c_int,
    fs_ub_vec4_count: c_int,
    sample_count: c_int,
    transparent: c_int,
    err_buf: ?[*]u8,
    err_cap: usize,
) Pipeline;

pub extern fn df_gpu_create_sky_pipeline(
    vs_src: [*:0]const u8,
    fs_src: [*:0]const u8,
    fs_ub_vec4_count: c_int,
    sample_count: c_int,
    err_buf: ?[*]u8,
    err_cap: usize,
) Pipeline;

pub extern fn df_gpu_create_world_quad_pipeline(
    vs_src: [*:0]const u8,
    fs_src: [*:0]const u8,
    vs_ub_vec4_count: c_int,
    fs_ub_vec4_count: c_int,
    sample_count: c_int,
    err_buf: ?[*]u8,
    err_cap: usize,
) Pipeline;

pub extern fn df_gpu_create_post_pipeline(
    vs_src: [*:0]const u8,
    fs_src: [*:0]const u8,
    fs_ub_vec4_count: c_int,
    num_textures: c_int,
    color_format: c_int,
    err_buf: ?[*]u8,
    err_cap: usize,
) Pipeline;

pub extern fn df_gpu_create_ui_pipeline(
    vs_src: [*:0]const u8,
    fs_src: [*:0]const u8,
    vs_ub_vec4_count: c_int,
    fs_ub_vec4_count: c_int,
    color_format: c_int,
    err_buf: ?[*]u8,
    err_cap: usize,
) Pipeline;

pub extern fn df_gpu_destroy_pipeline(p: Pipeline) void;

pub extern fn df_gpu_begin_scene_pass(rt: SceneTarget, r: f32, g: f32, b: f32, a: f32) void;
pub extern fn df_gpu_begin_swapchain_pass(gl_fbo: u32, width: c_int, height: c_int, load: bool, r: f32, g: f32, b: f32, a: f32) void;
pub extern fn df_gpu_apply_viewport(x: c_int, y: c_int, width: c_int, height: c_int, origin_top_left: bool) void;
pub extern fn df_gpu_apply_scissor(x: c_int, y: c_int, width: c_int, height: c_int, origin_top_left: bool) void;

pub extern fn df_gpu_draw_indexed(
    pip_id: u32,
    vbuf_id: u32,
    ibuf_id: u32,
    view_ids: ?[*]const u32,
    num_views: c_int,
    sampler_ids: ?[*]const u32,
    num_samplers: c_int,
    ub0_data: ?*const anyopaque,
    ub0_size: usize,
    ub1_data: ?*const anyopaque,
    ub1_size: usize,
    num_indices: c_int,
    num_instances: c_int,
) void;

pub extern fn df_gpu_draw(
    pip_id: u32,
    view_ids: ?[*]const u32,
    num_views: c_int,
    sampler_ids: ?[*]const u32,
    num_samplers: c_int,
    ub0_data: ?*const anyopaque,
    ub0_size: usize,
    ub1_data: ?*const anyopaque,
    ub1_size: usize,
    num_verts: c_int,
    num_instances: c_int,
) void;

pub extern fn df_gpu_end_pass() void;

pub extern fn df_gpu_timer_init() void;
pub extern fn df_gpu_timer_shutdown() void;
pub extern fn df_gpu_timer_begin() void;
pub extern fn df_gpu_timer_end() void;
pub extern fn df_gpu_timer_last_ms() f64;

pub extern fn df_time_setup() void;
pub extern fn df_time_sec() f64;
