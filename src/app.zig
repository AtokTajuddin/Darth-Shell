const std = @import("std");
const client = @import("wl/client.zig");
const wl = @import("wl/protocols.zig");
const shm = @import("wl/shm.zig");
const rect = @import("render/rect.zig");
const bar = @import("shell/bar.zig");
const content = @import("shell/content.zig");
const layout = @import("shell/layout.zig");
const mango = @import("adapters/mango.zig");
const live = @import("services/live.zig");
const cfg_mod = @import("config.zig");
const ctl = @import("ctl.zig");
const panel = @import("shell/panel.zig");
const dashboard = @import("shell/dashboard.zig");
const launcher = @import("shell/launcher.zig");
const launcher_overlay = @import("shell/launcher_overlay.zig");
const osd = @import("shell/osd.zig");
const osd_overlay = @import("shell/osd_overlay.zig");
const notify = @import("services/notify.zig");
const apps = @import("services/apps.zig");

extern "c" fn darth_epoll_create() c_int;
extern "c" fn darth_epoll_add(epfd: c_int, fd: c_int) c_int;
extern "c" fn darth_epoll_set_out(epfd: c_int, fd: c_int, on: c_int) c_int;
extern "c" fn darth_epoll_wait_events(epfd: c_int, out_fds: [*]c_int, out_events: [*]c_int, max: c_int) c_int;
extern "c" fn darth_errno_is_again() c_int;
extern "c" fn darth_signalfd_create() c_int;
extern "c" fn darth_signalfd_drain(fd: c_int) c_int;
extern "c" fn darth_local_date(year: *c_int, month: *c_int, day: *c_int) c_int;
extern "c" fn darth_timer_create() c_int;
extern "c" fn darth_timer_set(fd: c_int, ms: c_uint) c_int;
extern "c" fn darth_timer_drain(fd: c_int) void;
extern "c" fn close(fd: c_int) c_int;

const LayerSurfaceListener = extern struct {
    configure: ?*const fn (data: ?*anyopaque, ls: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void = null,
    closed: ?*const fn (data: ?*anyopaque, ls: ?*wl.wl_proxy) callconv(.c) void = null,
};

const CallbackListener = extern struct {
    done: ?*const fn (data: ?*anyopaque, cb: ?*wl.wl_callback, time: u32) callconv(.c) void = null,
};

const FrameBuffer = struct {
    buffer: shm.ShmBuffer = .{},
    canvas: rect.Canvas = .{},

    fn init(self: *FrameBuffer, pool: *wl.wl_shm, size: bar.BarSize) !void {
        try self.buffer.init(pool, size.w, size.h);
        errdefer self.buffer.destroy();
        try self.canvas.init(self.buffer.pixels(), size.w, size.h, bar.CANVAS_COLORS);
    }

    fn deinit(self: *FrameBuffer) void {
        self.canvas.deinit();
        self.buffer.destroy();
    }
};

const BarSurface = struct {
    output_name: u32 = 0,
    surface: *wl.wl_surface = undefined,
    layer: ?*wl.wl_proxy = null,
    frames: [2]FrameBuffer = @splat(FrameBuffer{}),
    pending: ?Configure = null,
    revision: usize = 0,
    frame_cb: ?*wl.wl_callback = null,

    const Configure = struct { serial: u32, width: u32, height: u32 };

    fn onConfigure(data: ?*anyopaque, _: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void {
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        self.pending = .{ .serial = serial, .width = width, .height = height };
    }

    fn onClosed(data: ?*anyopaque, _: ?*wl.wl_proxy) callconv(.c) void {
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn onFrameDone(data: ?*anyopaque, cb: ?*wl.wl_callback, _: u32) callconv(.c) void {
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        wl.wl_proxy_destroy(@ptrCast(cb.?));
        self.frame_cb = null;
    }

    fn init(self: *BarSurface, globals: *const client.Globals, output: *wl.wl_output, name: u32) !void {
        const surface = wl.darth_compositor_create_surface(globals.compositor.?) orelse return error.SurfaceFailed;
        errdefer wl.darth_surface_destroy(surface);
        const layer = wl.darth_layer_shell_get_surface(globals.layer_shell.?, surface, output, wl.ZWLR_LAYER_SHELL_V1_LAYER_TOP, "darth") orelse return error.LayerSurfaceFailed;
        errdefer wl.darth_layer_surface_destroy(layer);
        if (wl.wl_proxy_add_listener(@ptrCast(layer), @ptrCast(&layer_listener), self) != 0) return error.ListenerFailed;
        self.* = .{ .output_name = name, .surface = surface, .layer = layer };

        const margin: i32 = bar.BAR_MARGIN;
        wl.darth_layer_surface_set_size(layer, 0, bar.BAR_HEIGHT);
        wl.darth_layer_surface_set_anchor(layer, wl.ANCHOR_TOP | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT);
        wl.darth_layer_surface_set_exclusive_zone(layer, bar.BAR_HEIGHT + bar.BAR_MARGIN);
        wl.darth_layer_surface_set_margin(layer, margin, margin, 0, margin);
        wl.darth_layer_surface_set_keyboard_interactivity(layer, wl.KEYBOARD_INTERACTIVITY_NONE);
        wl.darth_surface_commit(surface);
    }

    fn deinit(self: *BarSurface) void {
        const layer = self.layer orelse return;
        if (self.frame_cb) |cb| wl.wl_proxy_destroy(@ptrCast(cb));
        wl.darth_layer_surface_destroy(layer);
        wl.darth_surface_destroy(self.surface);
        for (&self.frames) |*frame| frame.deinit();
        // Keep the name until the output changes, even if the compositor closed the layer.
        self.* = .{ .output_name = self.output_name };
    }

    fn ensureSize(self: *BarSurface, pool: *wl.wl_shm, size: bar.BarSize) !void {
        const current = &self.frames[0].buffer;
        if (current.w == size.w and current.h == size.h) return;

        // wl_surface.attach permits destroying committed buffers before release
        // if their storage is never reused. Each init creates a fresh memfd.
        // Destroy the old proxies before reusing their listener addresses.
        for (&self.frames) |*frame| frame.deinit();
        errdefer for (&self.frames) |*frame| frame.deinit();
        for (&self.frames) |*frame| try frame.init(pool, size);
    }

    fn renderPending(self: *BarSurface, globals: *const client.Globals, output: client.OutputState, data: *const live.Live) !void {
        if (self.pending == null and (self.frames[0].buffer.w == 0 or self.revision == data.revision)) return;
        if (self.frame_cb != null) return;
        if (self.pending) |config| {
            const size = bar.computeBarSize(config.width, config.height, output.width);
            try self.ensureSize(globals.shm.?, size);
            const tags = layout.barIslands(size.w, size.h)[1];
            if (globals.compositor) |compositor| {
                wl.darth_set_input_region(compositor, self.surface, @intCast(tags.x), @intCast(tags.w), @intCast(tags.h));
            }
        }

        for (&self.frames) |*frame| {
            if (!shm.canCommit(&frame.buffer)) continue;
            const size = bar.BarSize{ .w = frame.buffer.w, .h = frame.buffer.h };
            bar.draw(&frame.canvas, size.w, size.h);
            content.draw(&frame.canvas, &data.info, data.watch.state.lookup(output.name_buf[0..output.name_len]));
            const cb = wl.darth_surface_frame(self.surface) orelse return error.FrameFailed;
            errdefer wl.wl_proxy_destroy(@ptrCast(cb));
            if (wl.wl_proxy_add_listener(@ptrCast(cb), @ptrCast(&callback_listener), self) != 0) return error.ListenerFailed;
            self.frame_cb = cb;
            if (self.pending) |config| wl.darth_layer_surface_ack_configure(self.layer.?, config.serial);
            wl.darth_surface_attach(self.surface, frame.buffer.buffer, 0, 0);
            const width: i32 = @intCast(size.w);
            const height: i32 = @intCast(size.h);
            if (globals.compositor_version >= 4) {
                wl.darth_surface_damage_buffer(self.surface, 0, 0, width, height);
            } else {
                wl.darth_surface_damage(self.surface, 0, 0, width, height);
            }
            wl.darth_surface_commit(self.surface);
            frame.buffer.busy = true;
            self.pending = null;
            self.revision = data.revision;
            return;
        }
    }
};

const layer_listener = LayerSurfaceListener{ .configure = BarSurface.onConfigure, .closed = BarSurface.onClosed };
const callback_listener = CallbackListener{ .done = BarSurface.onFrameDone };

/// Readiness bit reported by darth_epoll_wait_events() for readable fds
/// (EPOLLIN, and EPOLLHUP/EPOLLERR which must also bounce the loop).
const EV_READ: c_int = 1;

/// Loop transition for a wl_display_flush() result. A negative result with
/// EAGAIN means the socket buffer is full: wait for EPOLLOUT instead of spinning.
const FlushOutcome = enum { ok, wait_writable, fatal };

fn flushOutcome(res: i32, eagain: bool) FlushOutcome {
    if (res >= 0) return .ok;
    return if (eagain) .wait_writable else .fatal;
}

/// Stats refresh interval while the dashboard is open.
const STATS_INTERVAL_MS: u32 = 1000;
/// How long the volume OSD stays visible after the last change.
const OSD_HIDE_MS: u32 = 1500;
/// Fixed notification storage for one dashboard model build.
const MAX_NOTIFICATIONS: usize = 8;
/// Fixed launcher query and result snapshot storage.
const LAUNCHER_QUERY_BUF: usize = 128;
const LAUNCHER_QUERY_MAX: usize = 127;
const MAX_LAUNCHER_RESULTS: usize = 32;

/// Appends one printable ASCII byte to the launcher query up to 127 bytes.
pub fn appendLauncherQuery(buf: *[LAUNCHER_QUERY_BUF]u8, len: *usize, c: u8) bool {
    if (c < 0x20 or c > 0x7e) return false;
    if (len.* >= LAUNCHER_QUERY_MAX) return false;
    buf[len.*] = c;
    len.* += 1;
    return true;
}

/// Drops the last query byte; returns false when the query is already empty.
pub fn backspaceLauncherQuery(len: *usize) bool {
    if (len.* == 0) return false;
    len.* -= 1;
    return true;
}

pub const MonthStep = struct { year: i32, month: u8 };

/// Pure month arithmetic keeping the month in 1..12 and rolling the year.
pub fn stepMonth(year: i32, month: u8, delta: i32) MonthStep {
    const start: i32 = if (month >= 1 and month <= 12) month else 1;
    const total = year * 12 + (start - 1) + delta;
    return .{
        .year = @divFloor(total, 12),
        .month = @intCast(@mod(total, 12) + 1),
    };
}

/// Clamps a volume percentage to 0..100.
pub fn clampVolume(value: i32) i32 {
    return @max(0, @min(100, value));
}

/// OSD model shown right after a relative volume step on the current audio value.
pub fn predictedStepModel(audio: c_int, delta: i32) osd.Model {
    if (audio == -2) return .{ .kind = .volume, .value = 0, .unavailable = true };
    const muted = audio == -1;
    const base: i32 = if (audio >= 0 and audio <= 100) audio else 0;
    return .{ .kind = .volume, .value = clampVolume(base + delta), .muted = muted };
}

/// OSD model shown right after toggling mute on the current audio value.
pub fn predictedMuteModel(audio: c_int) osd.Model {
    const value: i32 = if (audio >= 0 and audio <= 100) audio else 0;
    return .{
        .kind = .volume,
        .value = value,
        .muted = audio != -1,
        .unavailable = audio == -2,
    };
}

/// OSD model for an observed live audio value (-2 unavailable, -1 muted).
pub fn audioOsdModel(audio: c_int, last_level: i32) osd.Model {
    if (audio == -2) return .{ .kind = .volume, .value = 0, .unavailable = true };
    if (audio == -1) return .{ .kind = .volume, .value = clampVolume(last_level), .muted = true };
    return .{ .kind = .volume, .value = clampVolume(audio) };
}

const LocalDate = struct { year: i32, month: u8, day: u8 };

fn localDate() ?LocalDate {
    var year: c_int = 0;
    var month: c_int = 0;
    var day: c_int = 0;
    if (darth_local_date(&year, &month, &day) != 0) return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    return .{ .year = @intCast(year), .month = @intCast(month), .day = @intCast(day) };
}

/// Stack storage that keeps copied notification buffers alive for one draw.
const NotificationStore = struct {
    raw: [MAX_NOTIFICATIONS]notify.Notification = undefined,
    items: [MAX_NOTIFICATIONS]dashboard.Notification = undefined,

    fn load(self: *NotificationStore, data: *live.Live) []const dashboard.Notification {
        const total = data.notifyCount();
        const wanted = @min(total, MAX_NOTIFICATIONS);
        var out: usize = 0;
        while (out < wanted) {
            // Entries are stored newest last; copy newest first.
            const index = total - 1 - out;
            if (!data.notifyGet(index, &self.raw[out])) break;
            const raw = &self.raw[out];
            self.items[out] = .{
                .id = raw.id,
                .app = notify.text(&raw.app),
                .summary = notify.text(&raw.summary),
                .body = notify.text(&raw.body),
                .urgency = raw.urgency,
                .age = "",
            };
            out += 1;
        }
        return self.items[0..out];
    }
};

pub const App = struct {
    session: *client.Session,
    data: live.Live = .{},
    slots: [client.MAX_OUTPUTS]BarSurface = @splat(BarSurface{}),
    panel: panel.Panel = .{},
    launcher: launcher_overlay.LauncherOverlay = .{},
    osd_surface: osd_overlay.OsdOverlay = .{},
    osd_model: osd.Model = .{},
    osd_timer: c_int = -1,
    last_audio: c_int = -2,
    last_audio_level: i32 = 0,
    apps: ?apps.Service = null,
    launcher_query: [LAUNCHER_QUERY_BUF]u8 = undefined,
    launcher_query_len: usize = 0,
    launcher_results: [MAX_LAUNCHER_RESULTS]apps.App = undefined,
    launcher_result_count: usize = 0,
    launcher_selected: usize = 0,
    cfg: cfg_mod.Config = .{},
    dnd: bool = false,
    quit: bool = false,
    pointer_x: i32 = 0,
    pointer_y: i32 = 0,
    view_year: i32 = 2026,
    view_month: u8 = 12,
    stats_timer: c_int = -1,

    fn onClick(ctx: *anyopaque, surface: *wl.wl_surface, x: i32, y: i32) callconv(.c) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        self.pointer_x = x;
        self.pointer_y = y;
        if (self.launcher.isOpen() and self.launcher.layer != null and self.launcher.surface == surface) {
            self.handleLauncherClick(x, y);
            return;
        }
        if (self.panel.isOpen() and self.panel.layer != null and self.panel.surface == surface) {
            self.handlePanelClick(x, y);
            return;
        }
        if (x < 0 or y < 0) return;
        for (&self.slots, 0..) |*slot, index| {
            if (slot.layer == null or slot.surface != surface) continue;
            const output = &self.session.output_states[index];
            const monitor = self.data.watch.state.lookup(output.name_buf[0..output.name_len]) orelse return;
            // Mango dispatch view targets the focused monitor.
            if (!monitor.active) return;
            const tag = content.tagAt(slot.frames[0].buffer.w, @intCast(x), monitor) orelse return;
            if (tag > 0) mango.darth_mango_view(tag);
            return;
        }
    }

    fn handlePanelClick(self: *App, x: i32, y: i32) void {
        const w = if (self.panel.frames[0].buffer.w != 0) self.panel.frames[0].buffer.w else self.panel.width;
        const h = if (self.panel.frames[0].buffer.h != 0) self.panel.frames[0].buffer.h else self.panel.height;
        const action = dashboard.hit(w, h, x, y);
        switch (action) {
            .none => {},
            .close => self.closePanel(),
            .dnd_toggle => {
                self.data.setDnd(!self.data.dnd());
                self.dnd = self.data.dnd();
                self.data.revision +%= 1;
            },
            .dismiss => |slot| {
                _ = slot;
                var store: NotificationStore = .{};
                const model = self.buildModel(&store);
                if (dashboard.dismissId(&model, action)) |id| {
                    self.data.notifyDismiss(id);
                    self.data.revision +%= 1;
                }
            },
            .prev_month => self.shiftMonth(-1),
            .next_month => self.shiftMonth(1),
        }
    }

    fn handleLauncherClick(self: *App, x: i32, y: i32) void {
        const w = if (self.launcher.frames[0].buffer.w != 0) self.launcher.frames[0].buffer.w else self.launcher.width;
        const h = if (self.launcher.frames[0].buffer.h != 0) self.launcher.frames[0].buffer.h else self.launcher.height;
        if (launcher.hit(w, h, x, y)) |slot| {
            const start = launcher.windowStart(self.launcher_selected, self.launcher_result_count);
            const index = start + slot;
            if (index < self.launcher_result_count) {
                self.launcher_selected = index;
                self.launchSelected();
                return;
            }
        }
        if (!launcher_overlay.insideCards(w, h, self.launcher_result_count, x, y)) {
            self.closeLauncher();
            self.data.revision +%= 1;
        }
    }

    fn onMotion(ctx: *anyopaque, surface: *wl.wl_surface, x: i32, y: i32) callconv(.c) void {
        _ = surface;
        const self: *App = @ptrCast(@alignCast(ctx));
        self.pointer_x = x;
        self.pointer_y = y;
    }

    fn onKey(ctx: *anyopaque, raw: u32) callconv(.c) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        if (self.launcher.isOpen()) {
            self.handleLauncherKey(raw);
            return;
        }
        if (!self.panel.isOpen()) return;
        const key = panel.decodeKey(raw) orelse return;
        switch (key) {
            .escape => self.closePanel(),
            .left => self.shiftMonth(-1),
            .right => self.shiftMonth(1),
            else => {},
        }
    }

    fn handleLauncherKey(self: *App, raw: u32) void {
        const key = panel.decodeKey(raw) orelse return;
        switch (key) {
            .char => |c| {
                if (appendLauncherQuery(&self.launcher_query, &self.launcher_query_len, c)) {
                    self.refreshLauncherResults();
                    self.data.revision +%= 1;
                }
            },
            .backspace => {
                if (backspaceLauncherQuery(&self.launcher_query_len)) {
                    self.refreshLauncherResults();
                    self.data.revision +%= 1;
                }
            },
            .up => {
                const next = launcher.moveSelection(self.launcher_selected, self.launcher_result_count, -1);
                if (next != self.launcher_selected) {
                    self.launcher_selected = next;
                    self.data.revision +%= 1;
                }
            },
            .down => {
                const next = launcher.moveSelection(self.launcher_selected, self.launcher_result_count, 1);
                if (next != self.launcher_selected) {
                    self.launcher_selected = next;
                    self.data.revision +%= 1;
                }
            },
            .enter => self.launchSelected(),
            .escape => {
                self.closeLauncher();
                self.data.revision +%= 1;
            },
            .tab, .left, .right => {},
        }
    }

    fn openPanel(self: *App) void {
        if (self.panel.isOpen()) return;
        self.closeLauncher();
        self.panel.show(&self.session.g, &self.cfg) catch |err| {
            std.debug.print("darth: panel: {s}\n", .{@errorName(err)});
            self.panel.deinit();
            return;
        };
        if (localDate()) |date| {
            self.view_year = date.year;
            self.view_month = date.month;
        }
        self.data.sampleStats();
        self.data.revision +%= 1;
        if (self.stats_timer >= 0) _ = darth_timer_set(self.stats_timer, STATS_INTERVAL_MS);
    }

    fn closePanel(self: *App) void {
        if (!self.panel.isOpen()) return;
        if (self.stats_timer >= 0) _ = darth_timer_set(self.stats_timer, 0);
        self.panel.deinit();
    }

    fn launcherOutputSize(self: *const App) bar.BarSize {
        const session = self.session;
        for (0..client.MAX_OUTPUTS) |i| {
            if (session.g.outputs[i] == null) continue;
            const st = session.output_states[i];
            if (st.width > 0 and st.height > 0) {
                return .{ .w = @intCast(st.width), .h = @intCast(st.height) };
            }
        }
        return .{ .w = 1280, .h = 720 };
    }

    fn openLauncher(self: *App) void {
        if (self.launcher.isOpen()) return;
        self.closePanel();
        self.launcher_query_len = 0;
        self.launcher_selected = 0;
        self.refreshLauncherResults();
        const size = self.launcherOutputSize();
        self.launcher.show(&self.session.g, size.w, size.h) catch |err| {
            std.debug.print("darth: launcher: {s}\n", .{@errorName(err)});
            self.launcher.deinit();
            return;
        };
        self.data.revision +%= 1;
    }

    fn closeLauncher(self: *App) void {
        if (!self.launcher.isOpen()) return;
        self.launcher.deinit();
    }

    fn setOsd(self: *App, model: osd.Model) void {
        self.osd_model = model;
        self.showOsd();
    }

    /// Shows the OSD surface (creating it when closed) and restarts the hide timer.
    fn showOsd(self: *App) void {
        if (self.session.g.compositor == null or self.session.g.layer_shell == null) return;
        if (!self.osd_surface.isOpen()) {
            self.osd_surface.show(&self.session.g) catch |err| {
                std.debug.print("darth: osd: {s}\n", .{@errorName(err)});
                self.osd_surface.deinit();
                return;
            };
        }
        if (self.osd_timer >= 0) _ = darth_timer_set(self.osd_timer, OSD_HIDE_MS);
        self.data.revision +%= 1;
    }

    fn hideOsd(self: *App) void {
        if (self.osd_timer >= 0) _ = darth_timer_set(self.osd_timer, 0);
        if (!self.osd_surface.isOpen()) return;
        self.osd_surface.deinit();
    }

    fn adjustVolume(self: *App, delta: i32) void {
        self.data.volumeStep(delta);
        self.setOsd(predictedStepModel(self.data.info.audio, delta));
    }

    fn toggleVolumeMute(self: *App) void {
        self.data.volumeToggleMute();
        self.setOsd(predictedMuteModel(self.data.info.audio));
    }

    /// Shows the OSD whenever the live audio value changed since the last check.
    fn syncAudioOsd(self: *App) void {
        const audio = self.data.info.audio;
        if (audio == self.last_audio) return;
        self.last_audio = audio;
        if (audio >= 0 and audio <= 100) self.last_audio_level = audio;
        self.setOsd(audioOsdModel(audio, self.last_audio_level));
    }

    fn refreshLauncherResults(self: *App) void {
        const svc = if (self.apps) |*s| s else {
            self.launcher_result_count = 0;
            self.launcher_selected = launcher.clampSelected(self.launcher_selected, 0);
            return;
        };
        self.launcher_result_count = apps.filter(svc, self.launcher_query[0..self.launcher_query_len], self.launcher_results[0..], MAX_LAUNCHER_RESULTS);
        self.launcher_selected = launcher.clampSelected(self.launcher_selected, self.launcher_result_count);
    }

    fn launchSelected(self: *App) void {
        if (self.apps) |*svc| {
            const count = self.launcher_result_count;
            if (count > 0) {
                const index = launcher.clampSelected(self.launcher_selected, count);
                svc.launch(self.launcher_results[index].id) catch |err| {
                    std.debug.print("darth: launch: {s}\n", .{@errorName(err)});
                };
            }
        }
        self.closeLauncher();
        self.data.revision +%= 1;
    }

    fn shiftMonth(self: *App, delta: i32) void {
        const next = stepMonth(self.view_year, self.view_month, delta);
        self.view_year = next.year;
        self.view_month = next.month;
        self.data.revision +%= 1;
    }

    fn buildModel(self: *App, store: *NotificationStore) dashboard.Model {
        const info = &self.data.info;
        const notifications = store.load(&self.data);
        const today: u8 = if (localDate()) |date| date.day else 1;
        return .{
            .clock = std.mem.sliceTo(&info.clock, 0),
            .date = std.mem.sliceTo(&info.date, 0),
            .year = self.view_year,
            .month = self.view_month,
            .today = today,
            .dnd = self.data.dnd(),
            .wifi = info.status.wifi == 1,
            .bluetooth = info.status.bluetooth == 1,
            .volume = info.audio,
            .stats = .{
                .cpu_pct = self.data.stats.cpu_pct,
                .ram_used_kb = self.data.stats.ram_used_kb,
                .ram_total_kb = self.data.stats.ram_total_kb,
                .disk_pct = self.data.stats.disk_pct,
                .net_rx_bps = self.data.stats.net_rx_bps,
                .net_tx_bps = self.data.stats.net_tx_bps,
            },
            .notifications = notifications,
            .accent = self.cfg.accent,
        };
    }

    fn applyCommand(ctx: *anyopaque, cmd: ctl.Command) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        switch (cmd) {
            .toggle_dashboard => if (self.panel.isOpen()) self.closePanel() else self.openPanel(),
            .toggle_launcher => {
                if (self.launcher.isOpen()) {
                    self.closeLauncher();
                    self.data.revision +%= 1;
                } else {
                    self.openLauncher();
                }
            },
            .close => {
                self.closeLauncher();
                self.closePanel();
            },
            .reload => {
                self.closeLauncher();
                self.closePanel();
                self.cfg = cfg_mod.reload();
                if (self.apps) |*svc| _ = svc.reload();
                // Reload re-applies the config DND value, overriding a runtime toggle.
                self.data.setDnd(self.cfg.dnd);
                self.dnd = self.cfg.dnd;
                self.data.revision +%= 1;
            },
            .quit => {
                self.closeLauncher();
                self.closePanel();
                self.quit = true;
            },
            .dnd_toggle => {
                self.data.setDnd(!self.data.dnd());
                self.dnd = self.data.dnd();
                self.data.revision +%= 1;
            },
            .volume_up => self.adjustVolume(5),
            .volume_down => self.adjustVolume(-5),
            .volume_mute => self.toggleVolumeMute(),
            .osd_volume => |value| self.setOsd(.{
                .kind = .volume,
                .value = @intCast(value),
                .muted = false,
                .unavailable = false,
            }),
        }
    }

    // Reconcile after dispatch so a remove/add pair in one batch can reuse a slot.
    fn syncOutputs(self: *App) !void {
        const session = self.session;
        if (session.seat) |seat| {
            wl.darth_seat_input(seat, self, onClick, onMotion, onKey);
            wl.darth_seat_enable_keyboard(seat, @intFromBool(self.panel.isOpen() or self.launcher.isOpen()));
        }
        for (&self.slots, 0..) |*slot, i| {
            const name = session.output_names[i];
            if (slot.output_name != name) {
                slot.deinit();
                slot.output_name = 0;
                if (session.g.outputs[i]) |output| try slot.init(&session.g, output, name);
            }
            try slot.renderPending(&session.g, session.output_states[i], &self.data);
        }
        if (self.panel.isOpen()) {
            if (self.data.info.font) |font| {
                var store: NotificationStore = .{};
                const model = self.buildModel(&store);
                try self.panel.render(&session.g, font, &model, self.data.revision);
            }
        }
        if (self.launcher.isOpen()) {
            if (self.data.info.font) |font| {
                var items: [MAX_LAUNCHER_RESULTS]launcher.Item = undefined;
                const count = @min(self.launcher_result_count, MAX_LAUNCHER_RESULTS);
                for (self.launcher_results[0..count], 0..) |*app, i| {
                    items[i] = .{
                        .name = apps.text(&app.name),
                        .comment = apps.text(&app.comment),
                    };
                }
                const model = launcher.Model{
                    .query = self.launcher_query[0..self.launcher_query_len],
                    .items = items[0..count],
                    .selected = launcher.clampSelected(self.launcher_selected, count),
                    .accent = self.cfg.accent,
                };
                try self.launcher.render(&session.g, font, &model, self.data.revision);
            }
        }
        if (self.osd_surface.isOpen()) {
            if (self.data.info.font) |font| {
                var model = self.osd_model;
                model.kind = .volume;
                model.accent = self.cfg.accent;
                try self.osd_surface.render(&session.g, font, &model, self.data.revision);
            }
        }
    }

    pub fn cleanup(self: *App) void {
        self.osd_surface.deinit();
        self.launcher.deinit();
        self.panel.deinit();
        for (&self.slots) |*slot| slot.deinit();
    }

    /// Single-threaded epoll loop (level-triggered) over the Wayland display fd
    /// and a signalfd for SIGINT/SIGTERM/SIGCHLD. Idle sleeps in epoll_wait(-1).
    pub fn run(self: *App) !void {
        const display = self.session.display;
        const wl_fd = wl.wl_display_get_fd(display);
        const sig_fd = darth_signalfd_create();
        if (sig_fd < 0) return error.SignalFdFailed;
        defer _ = close(sig_fd);
        const ep_fd = darth_epoll_create();
        if (ep_fd < 0) return error.EpollCreateFailed;
        defer _ = close(ep_fd);
        if (darth_epoll_add(ep_fd, wl_fd) != 0) return error.EpollAddFailed;
        if (darth_epoll_add(ep_fd, sig_fd) != 0) return error.EpollAddFailed;
        // Dashboard stats timer stays disarmed until the panel opens so an
        // idle closed shell still sleeps in epoll_wait(-1).
        const stats_fd = darth_timer_create();
        if (stats_fd < 0) return error.TimerFailed;
        defer _ = close(stats_fd);
        if (darth_epoll_add(ep_fd, stats_fd) != 0) return error.EpollAddFailed;
        self.stats_timer = stats_fd;
        // OSD hide timer also stays disarmed until an OSD change is shown.
        const osd_fd = darth_timer_create();
        if (osd_fd < 0) return error.TimerFailed;
        defer _ = close(osd_fd);
        if (darth_epoll_add(ep_fd, osd_fd) != 0) return error.EpollAddFailed;
        self.osd_timer = osd_fd;

        self.cfg = cfg_mod.reload();
        self.dnd = self.cfg.dnd;
        // Application index is optional: without it the launcher shows empty results.
        self.apps = apps.Service.create();
        defer {
            if (self.apps) |*svc| svc.destroy();
            self.apps = null;
        }
        var server: ?ctl.Server = null;
        defer {
            if (server) |*s| s.deinit();
        }
        if (ctl.Server.init()) |s| {
            server = s;
            if (darth_epoll_add(ep_fd, server.?.fd) != 0) return error.EpollAddFailed;
        } else |err| {
            std.debug.print("darth: control socket unavailable: {s}\n", .{@errorName(err)});
        }

        defer self.data.deinit();
        try self.data.init(ep_fd);
        self.data.setDnd(self.cfg.dnd);
        var out_armed = false;
        while (!self.session.closed and !self.quit) {
            try self.syncOutputs();
            if (wl.wl_display_prepare_read(display) != 0) {
                // Events already queued: dispatch them before sleeping.
                if (wl.wl_display_dispatch_pending(display) < 0) break;
                continue;
            }
            // Flush outgoing requests. EAGAIN arms EPOLLOUT so the next wakeup
            // retries the flush here; a completed/fatal flush disarms it.
            const flush_res = wl.wl_display_flush(display);
            const outcome = flushOutcome(flush_res, darth_errno_is_again() != 0);
            if (outcome == .fatal) {
                wl.wl_display_cancel_read(display);
                break;
            }
            const want_out = outcome == .wait_writable;
            if (want_out != out_armed) {
                if (darth_epoll_set_out(ep_fd, wl_fd, @intFromBool(want_out)) != 0) {
                    wl.wl_display_cancel_read(display);
                    return error.EpollModifyFailed;
                }
                out_armed = want_out;
            }

            var fds: [8]c_int = undefined;
            var evs: [8]c_int = undefined;
            const n = darth_epoll_wait_events(ep_fd, @ptrCast(&fds), @ptrCast(&evs), @intCast(fds.len));
            if (n < 0) {
                wl.wl_display_cancel_read(display);
                return error.EpollWaitFailed;
            }
            var wl_ready = false;
            var sig_ready = false;
            var ctl_ready = false;
            var stats_ready = false;
            var osd_ready = false;
            const ready_count: usize = @intCast(n);
            for (fds[0..ready_count], evs[0..ready_count]) |fd, events| {
                if (fd == wl_fd and (events & EV_READ) != 0) wl_ready = true;
                if (fd == sig_fd) sig_ready = true;
                if (fd == stats_fd) stats_ready = true;
                if (fd == osd_fd) osd_ready = true;
                if (server != null and fd == server.?.fd) ctl_ready = true;
            }
            if (wl_ready) {
                if (wl.wl_display_read_events(display) < 0) break;
            } else {
                // No readable data (e.g. EPOLLOUT-only wakeup): cancel the
                // prepared read; the loop top retries the flush.
                wl.wl_display_cancel_read(display);
            }
            if (sig_ready) {
                const seen = darth_signalfd_drain(sig_fd);
                if (seen & 4 != 0) {
                    self.data.watch.reap();
                    if (self.apps) |*svc| _ = svc.reap();
                }
                if (seen < 0) return error.SignalReadFailed;
                if (seen & 3 != 0) break;
            }
            if (wl.wl_display_dispatch_pending(display) < 0) break;
            // Hide an expired OSD before handling a fresh ctl command so a
            // command arriving in the same wakeup keeps its new OSD visible.
            if (osd_ready) {
                darth_timer_drain(osd_fd);
                if (self.osd_surface.isOpen()) {
                    self.hideOsd();
                    self.data.revision +%= 1;
                }
            }
            if (ctl_ready) {
                if (server) |*s| s.acceptAll(applyCommand, self);
            }
            if (self.quit) break;
            if (stats_ready) {
                darth_timer_drain(stats_fd);
                if (self.panel.isOpen()) {
                    self.data.sampleStats();
                    self.data.revision +%= 1;
                    _ = darth_timer_set(stats_fd, STATS_INTERVAL_MS);
                }
            }
            for (fds[0..ready_count]) |fd| {
                if (fd == wl_fd or fd == sig_fd or fd == stats_fd or fd == osd_fd) continue;
                if (server != null and fd == server.?.fd) continue;
                try self.data.dispatch(fd);
            }
            self.syncAudioOsd();
        }
    }
};

test "stepMonth rolls across year boundaries and stays within 1..12" {
    const next = stepMonth(2026, 12, 1);
    try std.testing.expectEqual(@as(i32, 2027), next.year);
    try std.testing.expectEqual(@as(u8, 1), next.month);
    const prev = stepMonth(2026, 1, -1);
    try std.testing.expectEqual(@as(i32, 2025), prev.year);
    try std.testing.expectEqual(@as(u8, 12), prev.month);
    for (1..13) |m| {
        const forward = stepMonth(2026, @intCast(m), 1);
        const backward = stepMonth(2026, @intCast(m), -1);
        try std.testing.expect(forward.month >= 1 and forward.month <= 12);
        try std.testing.expect(backward.month >= 1 and backward.month <= 12);
    }
}

test "flushOutcome: success is ok, EAGAIN waits for writable, other errors are fatal" {
    try std.testing.expectEqual(FlushOutcome.ok, flushOutcome(0, false));
    try std.testing.expectEqual(FlushOutcome.ok, flushOutcome(0, true));
    try std.testing.expectEqual(FlushOutcome.ok, flushOutcome(1, false));
    try std.testing.expectEqual(FlushOutcome.wait_writable, flushOutcome(-1, true));
    try std.testing.expectEqual(FlushOutcome.fatal, flushOutcome(-1, false));
}

test "configure waits for the frame and keeps only the latest serial" {
    var slot: BarSurface = .{ .frame_cb = @ptrFromInt(0x1000) };
    BarSurface.onConfigure(&slot, null, 1, 1252, 36);
    BarSurface.onConfigure(&slot, null, 2, 996, 36);
    try slot.renderPending(&.{}, .{ .width = 1280 }, &.{});
    try std.testing.expectEqual(BarSurface.Configure{ .serial = 2, .width = 996, .height = 36 }, slot.pending.?);
}

test "busy buffers defer same-size work but cannot block a resize" {
    var slot: BarSurface = .{};
    for (&slot.frames) |*frame| frame.buffer = .{ .w = 1252, .h = 36, .busy = true };
    const globals: client.Globals = .{ .shm = @ptrFromInt(0x1000) };
    BarSurface.onConfigure(&slot, null, 1, 1252, 36);
    try slot.renderPending(&globals, .{ .width = 1280 }, &.{});
    try std.testing.expect(slot.pending != null);

    // An oversized configure reaches size validation before any Wayland call.
    BarSurface.onConfigure(&slot, null, 2, 0xffffffff, 36);
    try std.testing.expectError(error.BufferTooLarge, slot.renderPending(&globals, .{ .width = 1280 }, &.{}));
}

test "launcher query helpers append printable bytes, backspace and cap at 127" {
    var buf: [LAUNCHER_QUERY_BUF]u8 = undefined;
    var len: usize = 0;
    try std.testing.expect(appendLauncherQuery(&buf, &len, 't'));
    try std.testing.expect(appendLauncherQuery(&buf, &len, 'e'));
    try std.testing.expect(appendLauncherQuery(&buf, &len, 'r'));
    try std.testing.expect(appendLauncherQuery(&buf, &len, 'm'));
    try std.testing.expectEqualStrings("term", buf[0..len]);
    try std.testing.expect(!appendLauncherQuery(&buf, &len, 0x1b));
    try std.testing.expect(!appendLauncherQuery(&buf, &len, 0x7f));
    try std.testing.expectEqual(@as(usize, 4), len);
    try std.testing.expect(backspaceLauncherQuery(&len));
    try std.testing.expectEqualStrings("ter", buf[0..len]);
    while (backspaceLauncherQuery(&len)) {}
    try std.testing.expectEqual(@as(usize, 0), len);
    try std.testing.expect(!backspaceLauncherQuery(&len));

    var i: usize = 0;
    while (i < 200) : (i += 1) {
        const ok = appendLauncherQuery(&buf, &len, 'a');
        try std.testing.expectEqual(i < LAUNCHER_QUERY_MAX, ok);
    }
    try std.testing.expectEqual(@as(usize, LAUNCHER_QUERY_MAX), len);
    try std.testing.expect(len < buf.len);
}

test "predictedStepModel clamps 0..100 and keeps muted and unavailable" {
    const up = predictedStepModel(60, 5);
    try std.testing.expectEqual(@as(i32, 65), up.value);
    try std.testing.expect(!up.muted);
    try std.testing.expect(!up.unavailable);
    try std.testing.expectEqual(@as(i32, 100), predictedStepModel(98, 5).value);
    try std.testing.expectEqual(@as(i32, 0), predictedStepModel(2, -5).value);
    const muted = predictedStepModel(-1, 5);
    try std.testing.expect(muted.muted);
    try std.testing.expectEqual(@as(i32, 5), muted.value);
    const unavailable = predictedStepModel(-2, 5);
    try std.testing.expect(unavailable.unavailable);
    try std.testing.expectEqual(@as(i32, 0), unavailable.value);
}

test "predictedMuteModel toggles muted and handles unavailable" {
    const unmuted = predictedMuteModel(40);
    try std.testing.expect(unmuted.muted);
    try std.testing.expectEqual(@as(i32, 40), unmuted.value);
    try std.testing.expect(!unmuted.unavailable);
    const muted = predictedMuteModel(-1);
    try std.testing.expect(!muted.muted);
    try std.testing.expectEqual(@as(i32, 0), muted.value);
    const none = predictedMuteModel(-2);
    try std.testing.expect(none.unavailable);
    try std.testing.expectEqual(@as(i32, 0), none.value);
}

test "audioOsdModel maps unavailable, muted and level" {
    const none = audioOsdModel(-2, 40);
    try std.testing.expect(none.unavailable);
    try std.testing.expectEqual(@as(i32, 0), none.value);
    const muted = audioOsdModel(-1, 40);
    try std.testing.expect(muted.muted);
    try std.testing.expectEqual(@as(i32, 40), muted.value);
    const level = audioOsdModel(65, 0);
    try std.testing.expectEqual(@as(i32, 65), level.value);
    try std.testing.expect(!level.muted);
    try std.testing.expect(!level.unavailable);
}

test "syncAudioOsd tracks changes and keeps the last level while muted" {
    var session: client.Session = .{ .display = undefined };
    var app: App = .{ .session = &session };
    app.data.info.audio = 65;
    app.syncAudioOsd();
    try std.testing.expectEqual(@as(c_int, 65), app.last_audio);
    try std.testing.expectEqual(@as(i32, 65), app.last_audio_level);
    try std.testing.expectEqual(@as(i32, 65), app.osd_model.value);
    try std.testing.expect(!app.osd_model.muted);
    app.data.info.audio = -1;
    app.syncAudioOsd();
    try std.testing.expect(app.osd_model.muted);
    try std.testing.expectEqual(@as(i32, 65), app.osd_model.value);
    app.data.info.audio = -2;
    app.syncAudioOsd();
    try std.testing.expect(app.osd_model.unavailable);
    try std.testing.expectEqual(@as(i32, 0), app.osd_model.value);
}

test "osd volume preview and volume commands update the OSD model" {
    var session: client.Session = .{ .display = undefined };
    var app: App = .{ .session = &session };
    App.applyCommand(&app, .{ .osd_volume = 65 });
    try std.testing.expectEqual(@as(i32, 65), app.osd_model.value);
    try std.testing.expect(!app.osd_model.muted);
    try std.testing.expect(!app.osd_model.unavailable);
    app.data.info.audio = 60;
    App.applyCommand(&app, .volume_up);
    try std.testing.expectEqual(@as(i32, 65), app.osd_model.value);
    // The predicted model uses the live info value, which updates on dispatch.
    App.applyCommand(&app, .volume_down);
    try std.testing.expectEqual(@as(i32, 55), app.osd_model.value);
    App.applyCommand(&app, .volume_mute);
    try std.testing.expect(app.osd_model.muted);
    try std.testing.expectEqual(@as(i32, 60), app.osd_model.value);
}

test "a closed layer stays closed until its output changes" {
    var session: client.Session = .{ .display = undefined };
    var app: App = .{ .session = &session };
    session.output_names[0] = 42;
    session.g.outputs[0] = @ptrFromInt(0x1000);
    app.slots[0].output_name = 42;
    try app.syncOutputs();
    try std.testing.expect(app.slots[0].layer == null);

    session.output_names[0] = 0;
    session.g.outputs[0] = null;
    try app.syncOutputs();
    try std.testing.expectEqual(@as(u32, 0), app.slots[0].output_name);
}
