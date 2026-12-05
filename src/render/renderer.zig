const std = @import("std");
const m = @import("../math.zig");
const gpu = @import("gpu.zig");
const CameraBasis = @import("../camera.zig").CameraBasis;
const FontAtlas = @import("../ui/font.zig").FontAtlas;
const UiPrim = @import("../ui/draw.zig").UiPrim;
const model = @import("../scene/model.zig");
const mesh_gen = @import("../scene/mesh_gen.zig");
const eval = @import("../scene/evaluator.zig");

const fullscreen_vs = @embedFile("shaders/fullscreen.vert.glsl");
const mesh_vs = @embedFile("shaders/mesh.vert.glsl");
const mesh_fs = @embedFile("shaders/mesh.frag.glsl");
const sky_fs = @embedFile("shaders/sky.frag.glsl");
const world_quad_vs = @embedFile("shaders/world_quad.vert.glsl");
const world_quad_fs = @embedFile("shaders/world_quad.frag.glsl");
const post_fs = @embedFile("shaders/post.frag.glsl");
const ui_vs = @embedFile("shaders/ui.vert.glsl");
const ui_fs = @embedFile("shaders/ui.frag.glsl");
const facade_atlas_rgba = @embedFile("assets/quincy_facades.rgba");

const MAX_NODES: usize = 8192;
const MAX_MATS: usize = 1024;
const MAX_PIT_NODES: usize = 2048;
const MAX_PIT_MATS: usize = 128;
const MAX_WORLD_QUADS: usize = 16384;
const MAX_UI_PRIMS: usize = 16384;

pub const AvatarDraw = struct {
    world: m.Mat4,
    mats: [3]eval.MatGpu,
};

pub const RenderConfig = struct {
    brightness: f32 = 1.0,
    scene_brightness: f32 = 1.0,
    exposure: f32 = 1.08,
    sharpen: f32 = 0.22,
    msaa_samples: c_int = 4,
    /// When set, draws the third-person crew avatar after the scene mesh.
    avatar: ?AvatarDraw = null,
    /// First-person cockpit frame, parented to the eye. Open down the center.
    cockpit: ?AvatarDraw = null,
    /// Skiff cabin mesh (workspaces/skiff_cockpit.dfs) with nodes already in world space.
    pit_nodes: []const eval.NodeGpu = &.{},
    pit_mats: []const eval.MatGpu = &.{},
};

pub const Renderer = struct {
    initialized: bool = false,

    scene_rt: gpu.SceneTarget = .{},
    linear_smp: u32 = 0,
    nearest_smp: u32 = 0,

    // Static scene mesh buffers (uploaded once on load/hot-reload!)
    vbuf_id: u32 = 0,
    ibuf_id: u32 = 0,
    num_indices: c_int = 0,

    // Low-poly crew avatar (third-person only)
    avatar_vbuf_id: u32 = 0,
    avatar_ibuf_id: u32 = 0,
    avatar_num_indices: c_int = 0,
    cockpit_vbuf_id: u32 = 0,
    cockpit_ibuf_id: u32 = 0,
    cockpit_num_indices: c_int = 0,
    pit_vbuf_id: u32 = 0,
    pit_ibuf_id: u32 = 0,
    pit_num_indices: c_int = 0,
    pit_node_ssbo: gpu.Buffer = .{},
    pit_mat_ssbo: gpu.Buffer = .{},
    avatar_node_ssbo: gpu.Buffer = .{},
    avatar_mat_ssbo: gpu.Buffer = .{},

    // Transient per-frame SSBOs & UI textures
    node_ssbo: gpu.Buffer = .{},
    mat_ssbo: gpu.Buffer = .{},
    world_quad_ssbo: gpu.Buffer = .{},
    ui_ssbo: gpu.Buffer = .{},
    font_tex: gpu.Texture = .{},
    facade_tex: gpu.Texture = .{},
    dummy_rgba_tex: gpu.Texture = .{},
    ui_img_tex: gpu.Texture = .{},
    pending_ui_img_w: c_int = 0,
    pending_ui_img_h: c_int = 0,
    pending_ui_img_px: ?[*]const u8 = null,

    // Pipelines
    mesh_pip: gpu.Pipeline = .{},
    plasma_pip: gpu.Pipeline = .{},
    sky_pip: gpu.Pipeline = .{},
    world_quad_pip: gpu.Pipeline = .{},
    post_pip: gpu.Pipeline = .{},
    ui_pip: gpu.Pipeline = .{},
    pip_samples: c_int = 0,

    renderer_name: []const u8 = "Unknown",
    active_samples: c_int = 1,

    pub fn init(self: *Renderer, font_atlas: *const FontAtlas) bool {
        if (!gpu.df_gpu_setup()) return false;
        gpu.df_gpu_timer_init();

        self.renderer_name = std.mem.span(gpu.df_gpu_renderer_string());
        self.linear_smp = gpu.df_gpu_create_sampler(true, true, "linear-clamp");
        self.nearest_smp = gpu.df_gpu_create_sampler(false, true, "nearest-clamp");

        const white_px = [4]u8{ 255, 255, 255, 255 };
        self.dummy_rgba_tex = gpu.df_gpu_create_rgba8_texture(1, 1, &white_px, false, "dummy-ui-rgba");
        self.facade_tex = gpu.df_gpu_create_rgba8_texture(512, 512, facade_atlas_rgba.ptr, false, "quincy-facade-atlas");

        self.node_ssbo = gpu.df_gpu_create_ssbo(MAX_NODES * @sizeOf(eval.NodeGpu), true, "nodes-ssbo");
        self.mat_ssbo = gpu.df_gpu_create_ssbo(MAX_MATS * @sizeOf(eval.MatGpu), true, "mats-ssbo");
        self.avatar_node_ssbo = gpu.df_gpu_create_ssbo(@sizeOf(eval.NodeGpu), true, "avatar-node-ssbo");
        self.avatar_mat_ssbo = gpu.df_gpu_create_ssbo(3 * @sizeOf(eval.MatGpu), true, "avatar-mat-ssbo");
        self.pit_node_ssbo = gpu.df_gpu_create_ssbo(MAX_PIT_NODES * @sizeOf(eval.NodeGpu), true, "pit-nodes-ssbo");
        self.pit_mat_ssbo = gpu.df_gpu_create_ssbo(MAX_PIT_MATS * @sizeOf(eval.MatGpu), true, "pit-mats-ssbo");
        self.world_quad_ssbo = gpu.df_gpu_create_ssbo(MAX_WORLD_QUADS * @sizeOf(eval.WorldQuad), true, "world-quads-ssbo");
        self.ui_ssbo = gpu.df_gpu_create_ssbo(MAX_UI_PRIMS * @sizeOf(UiPrim), true, "ui-prims-ssbo");

        if (font_atlas.raw.pixels) |px| {
            self.font_tex = gpu.df_gpu_create_r8_texture(
                font_atlas.raw.width,
                font_atlas.raw.height,
                px,
                "sdf-font-atlas",
            );
        }

        const pref_samples = gpu.df_gpu_preferred_msaa_samples();
        self.active_samples = pref_samples;
        if (!self.rebuildScenePipelines(pref_samples)) return false;

        var err_buf: [2048]u8 = @splat(0);
        self.post_pip = gpu.df_gpu_create_post_pipeline(fullscreen_vs, post_fs, 2, 1, @backingInt(gpu.PixelFormat.rgba8), &err_buf, err_buf.len);
        if (!self.post_pip.isValid()) {
            std.debug.print("space: post shader error:\n{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
            return false;
        }

        self.ui_pip = gpu.df_gpu_create_ui_pipeline(ui_vs, ui_fs, 2, 2, @backingInt(gpu.PixelFormat.rgba8), &err_buf, err_buf.len);
        if (!self.ui_pip.isValid()) {
            std.debug.print("space: ui shader error:\n{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
            return false;
        }

        self.initialized = true;
        return true;
    }

    fn rebuildScenePipelines(self: *Renderer, samples: c_int) bool {
        if (self.pip_samples == samples and self.mesh_pip.isValid() and self.plasma_pip.isValid() and self.sky_pip.isValid() and self.world_quad_pip.isValid()) {
            return true;
        }
        var err_buf: [2048]u8 = @splat(0);

        const next_mesh = gpu.df_gpu_create_mesh_pipeline(mesh_vs, mesh_fs, 6, 30, samples, 0, &err_buf, err_buf.len);
        if (!next_mesh.isValid()) {
            std.debug.print("space: mesh shader error:\n{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
            return false;
        }
        const next_plasma = gpu.df_gpu_create_mesh_pipeline(mesh_vs, mesh_fs, 6, 30, samples, 1, &err_buf, err_buf.len);
        if (!next_plasma.isValid()) {
            std.debug.print("space: plasma shader error:\n{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
            gpu.df_gpu_destroy_pipeline(next_mesh);
            return false;
        }

        const next_sky = gpu.df_gpu_create_sky_pipeline(fullscreen_vs, sky_fs, 10, samples, &err_buf, err_buf.len);
        if (!next_sky.isValid()) {
            std.debug.print("space: sky shader error:\n{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
            gpu.df_gpu_destroy_pipeline(next_mesh);
            gpu.df_gpu_destroy_pipeline(next_plasma);
            return false;
        }

        const next_wq = gpu.df_gpu_create_world_quad_pipeline(world_quad_vs, world_quad_fs, 6, 2, samples, &err_buf, err_buf.len);
        if (!next_wq.isValid()) {
            std.debug.print("space: world_quad shader error:\n{s}\n", .{std.mem.sliceTo(&err_buf, 0)});
            gpu.df_gpu_destroy_pipeline(next_mesh);
            gpu.df_gpu_destroy_pipeline(next_plasma);
            gpu.df_gpu_destroy_pipeline(next_sky);
            return false;
        }

        if (self.mesh_pip.isValid()) gpu.df_gpu_destroy_pipeline(self.mesh_pip);
        if (self.plasma_pip.isValid()) gpu.df_gpu_destroy_pipeline(self.plasma_pip);
        if (self.sky_pip.isValid()) gpu.df_gpu_destroy_pipeline(self.sky_pip);
        if (self.world_quad_pip.isValid()) gpu.df_gpu_destroy_pipeline(self.world_quad_pip);

        self.mesh_pip = next_mesh;
        self.plasma_pip = next_plasma;
        self.sky_pip = next_sky;
        self.world_quad_pip = next_wq;
        self.pip_samples = samples;
        return true;
    }

    pub fn deinit(self: *Renderer) void {
        if (!self.initialized) return;
        gpu.df_gpu_timer_shutdown();

        if (self.vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.vbuf_id);
        if (self.ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.ibuf_id);
        self.vbuf_id = 0;
        self.ibuf_id = 0;
        if (self.avatar_vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.avatar_vbuf_id);
        if (self.avatar_ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.avatar_ibuf_id);
        self.avatar_vbuf_id = 0;
        self.avatar_ibuf_id = 0;
        self.avatar_num_indices = 0;
        if (self.cockpit_vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.cockpit_vbuf_id);
        if (self.cockpit_ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.cockpit_ibuf_id);
        self.cockpit_vbuf_id = 0;
        self.cockpit_ibuf_id = 0;
        self.cockpit_num_indices = 0;
        if (self.pit_vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.pit_vbuf_id);
        if (self.pit_ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.pit_ibuf_id);
        self.pit_vbuf_id = 0;
        self.pit_ibuf_id = 0;
        self.pit_num_indices = 0;

        gpu.df_gpu_destroy_pipeline(self.mesh_pip);
        gpu.df_gpu_destroy_pipeline(self.plasma_pip);
        gpu.df_gpu_destroy_pipeline(self.sky_pip);
        gpu.df_gpu_destroy_pipeline(self.world_quad_pip);
        gpu.df_gpu_destroy_pipeline(self.post_pip);
        gpu.df_gpu_destroy_pipeline(self.ui_pip);

        gpu.df_gpu_destroy_scene_target(self.scene_rt);
        gpu.df_gpu_destroy_ssbo(self.node_ssbo);
        gpu.df_gpu_destroy_ssbo(self.mat_ssbo);
        gpu.df_gpu_destroy_ssbo(self.avatar_node_ssbo);
        gpu.df_gpu_destroy_ssbo(self.avatar_mat_ssbo);
        gpu.df_gpu_destroy_ssbo(self.pit_node_ssbo);
        gpu.df_gpu_destroy_ssbo(self.pit_mat_ssbo);
        gpu.df_gpu_destroy_ssbo(self.world_quad_ssbo);
        gpu.df_gpu_destroy_ssbo(self.ui_ssbo);
        gpu.df_gpu_destroy_texture(self.ui_img_tex);
        gpu.df_gpu_destroy_texture(self.facade_tex);
        gpu.df_gpu_destroy_texture(self.dummy_rgba_tex);
        gpu.df_gpu_destroy_texture(self.font_tex);
        gpu.df_gpu_destroy_sampler(self.nearest_smp);
        gpu.df_gpu_destroy_sampler(self.linear_smp);
        gpu.df_gpu_shutdown();
        self.initialized = false;
    }

    pub fn setUiImage(self: *Renderer, w: c_int, h: c_int, rgba_pixels: ?[]const u8) void {
        if (rgba_pixels) |px| {
            if (w > 0 and h > 0) {
                const needed: usize = @intCast(w * h * 4);
                if (px.len >= needed) {
                    self.pending_ui_img_w = w;
                    self.pending_ui_img_h = h;
                    self.pending_ui_img_px = px.ptr;
                    return;
                }
            }
        }
        self.pending_ui_img_px = null;
    }

    pub fn uploadWorkspaceMesh(self: *Renderer, vertices: []const mesh_gen.Vertex, indices: []const u32) bool {
        if (!self.initialized or vertices.len == 0 or indices.len == 0) return false;

        const next_vb = gpu.df_gpu_create_vertex_buffer(vertices.ptr, vertices.len * @sizeOf(mesh_gen.Vertex), "workspace-vbuf");
        const next_ib = gpu.df_gpu_create_index_buffer(indices.ptr, indices.len * @sizeOf(u32), "workspace-ibuf");
        if (next_vb == 0 or next_ib == 0) {
            if (next_vb != 0) gpu.df_gpu_destroy_raw_buffer(next_vb);
            if (next_ib != 0) gpu.df_gpu_destroy_raw_buffer(next_ib);
            return false;
        }

        if (self.vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.vbuf_id);
        if (self.ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.ibuf_id);
        self.vbuf_id = next_vb;
        self.ibuf_id = next_ib;
        self.num_indices = @intCast(indices.len);
        return true;
    }

    pub fn uploadPitMesh(self: *Renderer, vertices: []const mesh_gen.Vertex, indices: []const u32) bool {
        if (!self.initialized or vertices.len == 0 or indices.len == 0) return false;

        const next_vb = gpu.df_gpu_create_vertex_buffer(vertices.ptr, vertices.len * @sizeOf(mesh_gen.Vertex), "pit-vbuf");
        const next_ib = gpu.df_gpu_create_index_buffer(indices.ptr, indices.len * @sizeOf(u32), "pit-ibuf");
        if (next_vb == 0 or next_ib == 0) {
            if (next_vb != 0) gpu.df_gpu_destroy_raw_buffer(next_vb);
            if (next_ib != 0) gpu.df_gpu_destroy_raw_buffer(next_ib);
            return false;
        }

        if (self.pit_vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.pit_vbuf_id);
        if (self.pit_ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.pit_ibuf_id);
        self.pit_vbuf_id = next_vb;
        self.pit_ibuf_id = next_ib;
        self.pit_num_indices = @intCast(indices.len);
        return true;
    }

    pub fn uploadAvatarMesh(self: *Renderer, vertices: []const mesh_gen.Vertex, indices: []const u32) bool {
        if (!self.initialized or vertices.len == 0 or indices.len == 0) return false;

        const next_vb = gpu.df_gpu_create_vertex_buffer(vertices.ptr, vertices.len * @sizeOf(mesh_gen.Vertex), "avatar-vbuf");
        const next_ib = gpu.df_gpu_create_index_buffer(indices.ptr, indices.len * @sizeOf(u32), "avatar-ibuf");
        if (next_vb == 0 or next_ib == 0) {
            if (next_vb != 0) gpu.df_gpu_destroy_raw_buffer(next_vb);
            if (next_ib != 0) gpu.df_gpu_destroy_raw_buffer(next_ib);
            return false;
        }

        if (self.avatar_vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.avatar_vbuf_id);
        if (self.avatar_ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.avatar_ibuf_id);
        self.avatar_vbuf_id = next_vb;
        self.avatar_ibuf_id = next_ib;
        self.avatar_num_indices = @intCast(indices.len);
        return true;
    }

    pub fn uploadCockpitMesh(self: *Renderer, vertices: []const mesh_gen.Vertex, indices: []const u32) bool {
        if (!self.initialized or vertices.len == 0 or indices.len == 0) return false;

        const next_vb = gpu.df_gpu_create_vertex_buffer(vertices.ptr, vertices.len * @sizeOf(mesh_gen.Vertex), "cockpit-vbuf");
        const next_ib = gpu.df_gpu_create_index_buffer(indices.ptr, indices.len * @sizeOf(u32), "cockpit-ibuf");
        if (next_vb == 0 or next_ib == 0) {
            if (next_vb != 0) gpu.df_gpu_destroy_raw_buffer(next_vb);
            if (next_ib != 0) gpu.df_gpu_destroy_raw_buffer(next_ib);
            return false;
        }

        if (self.cockpit_vbuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.cockpit_vbuf_id);
        if (self.cockpit_ibuf_id != 0) gpu.df_gpu_destroy_raw_buffer(self.cockpit_ibuf_id);
        self.cockpit_vbuf_id = next_vb;
        self.cockpit_ibuf_id = next_ib;
        self.cockpit_num_indices = @intCast(indices.len);
        return true;
    }

    fn ensureTarget(self: *Renderer, w: c_int, h: c_int, req_samples: c_int) void {
        const fw = @max(w, 32);
        const fh = @max(h, 32);
        if (!self.scene_rt.isValid() or self.scene_rt.width != fw or self.scene_rt.height != fh) {
            if (self.scene_rt.isValid()) gpu.df_gpu_destroy_scene_target(self.scene_rt);
            self.scene_rt = gpu.df_gpu_create_scene_target(fw, fh, req_samples, "scene-rt");
            if (!self.scene_rt.isValid() and req_samples > 1) {
                self.scene_rt = gpu.df_gpu_create_scene_target(fw, fh, 1, "scene-rt-1x");
            }
            if (self.scene_rt.isValid()) {
                self.active_samples = self.scene_rt.sample_count;
                _ = self.rebuildScenePipelines(self.active_samples);
            }
        }
    }

    pub fn render(
        self: *Renderer,
        gl_fbo: u32,
        fb_w: c_int,
        fb_h: c_int,
        logical_w: f32,
        logical_h: f32,
        cam: CameraBasis,
        env: *const model.Environment,
        frame: *const eval.FrameState,
        cfg: RenderConfig,
        scene_time: f32,
        ui_prims: []const UiPrim,
    ) void {
        if (!self.initialized) return;

        gpu.df_gpu_reset_state_cache();
        gpu.df_gpu_timer_begin();

        self.ensureTarget(fb_w, fb_h, cfg.msaa_samples);
        if (!self.scene_rt.isValid()) {
            gpu.df_gpu_timer_end();
            return;
        }

        // Upload tiny per-frame SSBOs before render passes begin
        const dummy_node = eval.NodeGpu{};
        const n_count: usize = @min(frame.node_gpus.items.len, MAX_NODES);
        if (n_count > 0) {
            gpu.df_gpu_write_buffer_transient(self.node_ssbo.buf_id, frame.node_gpus.items.ptr, n_count * @sizeOf(eval.NodeGpu));
        } else {
            gpu.df_gpu_write_buffer_transient(self.node_ssbo.buf_id, &dummy_node, @sizeOf(eval.NodeGpu));
        }

        const dummy_mat = eval.MatGpu{};
        const m_count: usize = @min(frame.mat_gpus.items.len, MAX_MATS);
        if (m_count > 0) {
            gpu.df_gpu_write_buffer_transient(self.mat_ssbo.buf_id, frame.mat_gpus.items.ptr, m_count * @sizeOf(eval.MatGpu));
        } else {
            gpu.df_gpu_write_buffer_transient(self.mat_ssbo.buf_id, &dummy_mat, @sizeOf(eval.MatGpu));
        }

        const q_count: usize = @min(frame.world_quads.items.len, MAX_WORLD_QUADS);
        if (q_count > 0) {
            gpu.df_gpu_write_buffer_transient(self.world_quad_ssbo.buf_id, frame.world_quads.items.ptr, q_count * @sizeOf(eval.WorldQuad));
        }

        const ui_count: usize = @min(ui_prims.len, MAX_UI_PRIMS);
        if (ui_count > 0) {
            gpu.df_gpu_write_buffer_transient(self.ui_ssbo.buf_id, ui_prims.ptr, ui_count * @sizeOf(UiPrim));
        }

        var active_ui_view: u32 = self.dummy_rgba_tex.tex_view_id;
        if (self.pending_ui_img_px) |px_ptr| {
            const iw = self.pending_ui_img_w;
            const ih = self.pending_ui_img_h;
            if (!self.ui_img_tex.isValid() or self.ui_img_tex.width != iw or self.ui_img_tex.height != ih) {
                if (self.ui_img_tex.isValid()) gpu.df_gpu_destroy_texture(self.ui_img_tex);
                self.ui_img_tex = gpu.df_gpu_create_rgba8_texture(iw, ih, null, true, "tablet-eink-rgba");
            }
            if (self.ui_img_tex.isValid()) {
                gpu.df_gpu_write_rgba8_texture_transient(self.ui_img_tex.img_id, iw, ih, px_ptr);
                active_ui_view = self.ui_img_tex.tex_view_id;
            }
            self.pending_ui_img_px = null;
        }

        const aspect = @as(f32, @floatFromInt(fb_w)) / @as(f32, @floatFromInt(@max(fb_h, 1)));
        const vp = cam.viewProj(aspect);

        const vs_ub = [6]m.Vec4{
            vp.cols[0],
            vp.cols[1],
            vp.cols[2],
            vp.cols[3],
            m.Vec4.fromVec3(cam.pos, scene_time),
            m.Vec4.fromVec3(cam.fwd, aspect),
        };

        var fs_ub: [30]m.Vec4 = @splat(m.Vec4{});
        fs_ub[0] = m.Vec4.fromVec3(cam.pos, scene_time);
        fs_ub[1] = m.Vec4.fromVec3(frame.sun_dir, frame.sun_intensity);
        fs_ub[2] = m.Vec4.fromVec3(env.sun_color, frame.ambient);
        fs_ub[3] = m.Vec4.fromVec3(env.hemi_sky, env.fog_density);
        fs_ub[4] = m.Vec4.fromVec3(env.hemi_ground, 0);
        fs_ub[5] = m.Vec4.fromVec3(env.fog_color, 0);
        for (0..eval.MAX_POINT_LIGHTS) |li| {
            fs_ub[6 + li * 2] = frame.lights[li].pos_inv_r;
            fs_ub[7 + li * 2] = frame.lights[li].color;
        }

        // Pass 1: Hardware Z-buffered 3D Raster Pass (MSAA 4x)
        gpu.df_gpu_begin_scene_pass(self.scene_rt, env.sky_bottom.x, env.sky_bottom.y, env.sky_bottom.z, 1.0);
        gpu.df_gpu_apply_viewport(0, 0, fb_w, fb_h, false);

        const facade_view: u32 = if (self.facade_tex.isValid()) self.facade_tex.tex_view_id else self.dummy_rgba_tex.tex_view_id;
        const msmps = [1]u32{self.linear_smp};

        // Draw 1: All opaque 3D workstation meshes in ONE indexed draw call
        if (self.mesh_pip.isValid() and self.vbuf_id != 0 and self.ibuf_id != 0 and self.num_indices > 0) {
            const mviews = [3]u32{ self.node_ssbo.view_id, self.mat_ssbo.view_id, facade_view };
            gpu.df_gpu_draw_indexed(
                self.mesh_pip.pip_id,
                self.vbuf_id,
                self.ibuf_id,
                &mviews,
                3,
                &msmps,
                1,
                &vs_ub,
                @sizeOf(@TypeOf(vs_ub)),
                &fs_ub,
                @sizeOf(@TypeOf(fs_ub)),
                self.num_indices,
                1,
            );
        }

        // Draw 1b: Third-person crew avatar (identity node 0 + 3 suit materials)
        if (cfg.avatar) |av| {
            if (self.mesh_pip.isValid() and self.avatar_vbuf_id != 0 and self.avatar_ibuf_id != 0 and self.avatar_num_indices > 0) {
                const node = eval.NodeGpu.fromMat4(av.world);
                gpu.df_gpu_write_buffer_transient(self.avatar_node_ssbo.buf_id, &node, @sizeOf(eval.NodeGpu));
                gpu.df_gpu_write_buffer_transient(self.avatar_mat_ssbo.buf_id, &av.mats, @sizeOf(@TypeOf(av.mats)));
                const aviews = [3]u32{ self.avatar_node_ssbo.view_id, self.avatar_mat_ssbo.view_id, facade_view };
                gpu.df_gpu_draw_indexed(
                    self.mesh_pip.pip_id,
                    self.avatar_vbuf_id,
                    self.avatar_ibuf_id,
                    &aviews,
                    3,
                    &msmps,
                    1,
                    &vs_ub,
                    @sizeOf(@TypeOf(vs_ub)),
                    &fs_ub,
                    @sizeOf(@TypeOf(fs_ub)),
                    self.avatar_num_indices,
                    1,
                );
            }
        }

        // Draw 1c: Skiff cabin, nodes already parented to the hull. Depth-writes before the sky.
        if (self.mesh_pip.isValid() and cfg.pit_nodes.len > 0 and cfg.pit_mats.len > 0 and self.pit_vbuf_id != 0 and self.pit_num_indices > 0) {
            const pit_n = @min(cfg.pit_nodes.len, MAX_PIT_NODES);
            const pit_m = @min(cfg.pit_mats.len, MAX_PIT_MATS);
            gpu.df_gpu_write_buffer_transient(self.pit_node_ssbo.buf_id, cfg.pit_nodes.ptr, pit_n * @sizeOf(eval.NodeGpu));
            gpu.df_gpu_write_buffer_transient(self.pit_mat_ssbo.buf_id, cfg.pit_mats.ptr, pit_m * @sizeOf(eval.MatGpu));
            const pit_views = [3]u32{ self.pit_node_ssbo.view_id, self.pit_mat_ssbo.view_id, facade_view };
            gpu.df_gpu_draw_indexed(
                self.mesh_pip.pip_id,
                self.pit_vbuf_id,
                self.pit_ibuf_id,
                &pit_views,
                3,
                &msmps,
                1,
                &vs_ub,
                @sizeOf(@TypeOf(vs_ub)),
                &fs_ub,
                @sizeOf(@TypeOf(fs_ub)),
                self.pit_num_indices,
                1,
            );
        }

        // Draw 1d: Fallback cockpit frame. Center is empty so windows stay clear.
        if (cfg.cockpit) |pit| {
            if (self.mesh_pip.isValid() and self.cockpit_vbuf_id != 0 and self.cockpit_ibuf_id != 0 and self.cockpit_num_indices > 0) {
                const node = eval.NodeGpu.fromMat4(pit.world);
                gpu.df_gpu_write_buffer_transient(self.avatar_node_ssbo.buf_id, &node, @sizeOf(eval.NodeGpu));
                gpu.df_gpu_write_buffer_transient(self.avatar_mat_ssbo.buf_id, &pit.mats, @sizeOf(@TypeOf(pit.mats)));
                const pviews = [3]u32{ self.avatar_node_ssbo.view_id, self.avatar_mat_ssbo.view_id, facade_view };
                gpu.df_gpu_draw_indexed(
                    self.mesh_pip.pip_id,
                    self.cockpit_vbuf_id,
                    self.cockpit_ibuf_id,
                    &pviews,
                    3,
                    &msmps,
                    1,
                    &vs_ub,
                    @sizeOf(@TypeOf(vs_ub)),
                    &fs_ub,
                    @sizeOf(@TypeOf(fs_ub)),
                    self.cockpit_num_indices,
                    1,
                );
            }
        }

        // Draw 2: Space viewport backdrop (Early-Z rejected everywhere behind cabin walls!)
        if (self.sky_pip.isValid()) {
            const sky_ub = [10]m.Vec4{
                m.Vec4.fromVec3(cam.right, aspect),
                m.Vec4.fromVec3(cam.up, cam.fov_tan),
                m.Vec4.fromVec3(cam.fwd, scene_time),
                m.Vec4.fromVec3(env.sky_top, env.star_density),
                m.Vec4.fromVec3(env.sky_horizon, env.planet_radius),
                m.Vec4.fromVec3(env.nebula_color, 0),
                m.Vec4.fromVec3(env.nebula_accent, 0),
                m.Vec4.fromVec3(env.planet_dir, 0),
                m.Vec4.fromVec3(env.planet_color, 0),
                m.Vec4.fromVec3(frame.sun_dir, 0),
            };
            gpu.df_gpu_draw(self.sky_pip.pip_id, null, 0, null, 0, &sky_ub, @sizeOf(@TypeOf(sky_ub)), null, 0, 3, 1);
        }

        // Draw 2b: Plasma atmosphere skin — blends over the city and sky, does not occlude.
        if (self.plasma_pip.isValid() and self.vbuf_id != 0 and self.ibuf_id != 0 and self.num_indices > 0) {
            var plasma_fs = fs_ub;
            plasma_fs[4].w = 1.0;
            const mviews = [3]u32{ self.node_ssbo.view_id, self.mat_ssbo.view_id, facade_view };
            gpu.df_gpu_draw_indexed(
                self.plasma_pip.pip_id,
                self.vbuf_id,
                self.ibuf_id,
                &mviews,
                3,
                &msmps,
                1,
                &vs_ub,
                @sizeOf(@TypeOf(vs_ub)),
                &plasma_fs,
                @sizeOf(@TypeOf(plasma_fs)),
                self.num_indices,
                1,
            );
        }

        // Draw 2c: Canopy glass. See-through, culled neither side, depth-tested against the cabin shell.
        if (self.plasma_pip.isValid()) {
            var glass_fs = fs_ub;
            glass_fs[4].w = 2.0;
            if (self.vbuf_id != 0 and self.ibuf_id != 0 and self.num_indices > 0) {
                const gviews = [3]u32{ self.node_ssbo.view_id, self.mat_ssbo.view_id, facade_view };
                gpu.df_gpu_draw_indexed(
                    self.plasma_pip.pip_id,
                    self.vbuf_id,
                    self.ibuf_id,
                    &gviews,
                    3,
                    &msmps,
                    1,
                    &vs_ub,
                    @sizeOf(@TypeOf(vs_ub)),
                    &glass_fs,
                    @sizeOf(@TypeOf(glass_fs)),
                    self.num_indices,
                    1,
                );
            }
            if (cfg.pit_nodes.len > 0 and self.pit_vbuf_id != 0 and self.pit_num_indices > 0) {
                const pviews = [3]u32{ self.pit_node_ssbo.view_id, self.pit_mat_ssbo.view_id, facade_view };
                gpu.df_gpu_draw_indexed(
                    self.plasma_pip.pip_id,
                    self.pit_vbuf_id,
                    self.pit_ibuf_id,
                    &pviews,
                    3,
                    &msmps,
                    1,
                    &vs_ub,
                    @sizeOf(@TypeOf(vs_ub)),
                    &glass_fs,
                    @sizeOf(@TypeOf(glass_fs)),
                    self.pit_num_indices,
                    1,
                );
            }
        }

        // Draw 3: Instanced 3D world quads (contact shadows, screens, 3D SDF text, lamp halos)
        if (self.world_quad_pip.isValid() and q_count > 0 and self.font_tex.isValid()) {
            const wq_fs_ub = [2]m.Vec4{
                m.Vec4.init(scene_time, 0, 0, 0),
                m.Vec4{},
            };
            const qviews = [2]u32{ self.world_quad_ssbo.view_id, self.font_tex.tex_view_id };
            const qsmps = [1]u32{self.linear_smp};
            gpu.df_gpu_draw(
                self.world_quad_pip.pip_id,
                &qviews,
                2,
                &qsmps,
                1,
                &vs_ub,
                @sizeOf(@TypeOf(vs_ub)),
                &wq_fs_ub,
                @sizeOf(@TypeOf(wq_fs_ub)),
                6,
                @intCast(q_count),
            );
        }

        gpu.df_gpu_end_pass();

        // Pass 2: Swapchain Pass — AgX Tonemap + 2D HUD
        gpu.df_gpu_begin_swapchain_pass(gl_fbo, fb_w, fb_h, false, 0.05, 0.06, 0.08, 1.0);
        gpu.df_gpu_apply_viewport(0, 0, fb_w, fb_h, false);

        if (self.post_pip.isValid()) {
            const post_ub = [2]m.Vec4{
                m.Vec4.init(cfg.brightness * cfg.scene_brightness, cfg.exposure, cfg.sharpen, 0),
                m.Vec4.init(1.0 / @as(f32, @floatFromInt(@max(fb_w, 1))), 1.0 / @as(f32, @floatFromInt(@max(fb_h, 1))), 0, 0),
            };
            const pviews = [1]u32{self.scene_rt.tex_view_id};
            const psmps = [1]u32{self.linear_smp};
            gpu.df_gpu_draw(self.post_pip.pip_id, &pviews, 1, &psmps, 1, &post_ub, @sizeOf(@TypeOf(post_ub)), null, 0, 3, 1);
        }

        if (self.ui_pip.isValid() and ui_count > 0 and self.font_tex.isValid()) {
            const ui_vs_ub = [2]m.Vec4{
                m.Vec4.init(logical_w, logical_h, 0, 0),
                m.Vec4{},
            };
            const ui_fs_ub = [2]m.Vec4{
                m.Vec4.init(cfg.brightness, 0, 0, 0),
                m.Vec4{},
            };
            const uviews = [3]u32{ self.ui_ssbo.view_id, self.font_tex.tex_view_id, active_ui_view };
            const usmps = [2]u32{ self.linear_smp, self.nearest_smp };
            gpu.df_gpu_draw(
                self.ui_pip.pip_id,
                &uviews,
                3,
                &usmps,
                2,
                &ui_vs_ub,
                @sizeOf(@TypeOf(ui_vs_ub)),
                &ui_fs_ub,
                @sizeOf(@TypeOf(ui_fs_ub)),
                6,
                @intCast(ui_count),
            );
        }

        gpu.df_gpu_end_pass();
        gpu.df_gpu_commit();
        gpu.df_gpu_timer_end();
    }

    pub fn lastGpuMs(self: *const Renderer) f64 {
        if (!self.initialized) return 0;
        return gpu.df_gpu_timer_last_ms();
    }
};
