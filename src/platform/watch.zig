const std = @import("std");
const Allocator = std.mem.Allocator;
const linux = std.os.linux;

/// Non-blocking Linux inotify watcher for hot-reloading the active .dfs workspace file.
pub const FileWatcher = struct {
    gpa: Allocator,
    fd: i32 = -1,
    wd: i32 = -1,
    watched_basename: ?[]u8 = null,
    pending_reload: bool = false,
    last_event_sec: f64 = 0.0,

    pub fn init(gpa: Allocator) FileWatcher {
        const res = linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC);
        const fd: i32 = if (@as(isize, @bitCast(res)) < 0) -1 else @intCast(res);
        return .{ .gpa = gpa, .fd = fd };
    }

    pub fn deinit(self: *FileWatcher) void {
        self.clearWatch();
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
    }

    pub fn clearWatch(self: *FileWatcher) void {
        if (self.fd >= 0 and self.wd >= 0) {
            _ = linux.inotify_rm_watch(self.fd, self.wd);
            self.wd = -1;
        }
        if (self.watched_basename) |b| {
            self.gpa.free(b);
            self.watched_basename = null;
        }
        self.pending_reload = false;
    }

    pub fn watchFile(self: *FileWatcher, path: []const u8) void {
        self.clearWatch();
        if (self.fd < 0) return;

        const dir_slice = std.fs.path.dirname(path) orelse ".";
        const base = std.fs.path.basename(path);
        const dir_z = self.gpa.allocSentinel(u8, dir_slice.len, 0) catch return;
        defer self.gpa.free(dir_z);
        @memcpy(dir_z, dir_slice);

        const mask: u32 = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.CREATE;
        const res = linux.inotify_add_watch(self.fd, dir_z.ptr, mask);
        if (@as(isize, @bitCast(res)) < 0) return;

        self.wd = @intCast(res);
        self.watched_basename = self.gpa.dupe(u8, base) catch null;
    }

    pub fn poll(self: *FileWatcher, now_sec: f64) bool {
        if (self.fd < 0 or self.wd < 0) return false;
        const target_name = self.watched_basename orelse return false;

        var buf: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while (true) {
            const r = linux.read(self.fd, &buf, buf.len);
            const sr: isize = @bitCast(r);
            if (sr <= 0) break;
            const n: usize = @intCast(sr);
            var off: usize = 0;
            while (off + @sizeOf(linux.inotify_event) <= n) {
                const ev: *const linux.inotify_event = @ptrCast(@alignCast(&buf[off]));
                const name_start = off + @sizeOf(linux.inotify_event);
                const name_end = @min(name_start + ev.len, n);
                if (ev.len > 0 and name_end > name_start) {
                    const raw_name = buf[name_start..name_end];
                    const name = std.mem.sliceTo(raw_name, 0);
                    if (std.mem.eql(u8, name, target_name)) {
                        self.pending_reload = true;
                        self.last_event_sec = now_sec;
                    }
                }
                off += @sizeOf(linux.inotify_event) + ev.len;
            }
        }

        if (self.pending_reload and (now_sec - self.last_event_sec) >= 0.09) {
            self.pending_reload = false;
            return true;
        }
        return false;
    }
};
