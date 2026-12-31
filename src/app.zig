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

extern "c" fn darth_epoll_create() c_int;
extern "c" fn darth_epoll_add(epfd: c_int, fd: c_int) c_int;
extern "c" fn darth_epoll_set_out(epfd: c_int, fd: c_int, on: c_int) c_int;
extern "c" fn darth_epoll_wait_events(epfd: c_int, out_fds: [*]c_int, out_events: [*]c_int, max: c_int) c_int;
extern "c" fn darth_errno_is_again() c_int;
extern "c" fn darth_signalfd_create() c_int;
extern "c" fn darth_signalfd_drain(fd: c_int) c_int;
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

pub const App = struct {
    session: *client.Session,
    data: live.Live = .{},
    slots: [client.MAX_OUTPUTS]BarSurface = @splat(BarSurface{}),
    panel: panel.Panel = .{},
    cfg: cfg_mod.Config = .{},
    dnd: bool = false,
    quit: bool = false,
    pointer_x: i32 = 0,
    pointer_y: i32 = 0,

    fn onClick(ctx: *anyopaque, surface: *wl.wl_surface, x: i32, y: i32) callconv(.c) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        self.pointer_x = x;
        self.pointer_y = y;
        if (self.panel.layer != null and self.panel.surface == surface) {
            // Dashboard hit regions arrive with the dashboard renderer.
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

    fn onMotion(ctx: *anyopaque, surface: *wl.wl_surface, x: i32, y: i32) callconv(.c) void {
        _ = surface;
        const self: *App = @ptrCast(@alignCast(ctx));
        self.pointer_x = x;
        self.pointer_y = y;
    }

    fn onKey(ctx: *anyopaque, raw: u32) callconv(.c) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        if (!self.panel.isOpen()) return;
        const key = panel.decodeKey(raw) orelse return;
        switch (key) {
            .escape => self.closePanel(),
            else => {},
        }
    }

    fn openPanel(self: *App) void {
        if (self.panel.isOpen()) return;
        self.panel.show(&self.session.g, &self.cfg) catch |err| {
            std.debug.print("darth: panel: {s}\n", .{@errorName(err)});
            self.panel.deinit();
        };
    }

    fn closePanel(self: *App) void {
        if (!self.panel.isOpen()) return;
        self.panel.deinit();
    }

    fn applyCommand(ctx: *anyopaque, cmd: ctl.Command) void {
        const self: *App = @ptrCast(@alignCast(ctx));
        switch (cmd) {
            .toggle_dashboard => if (self.panel.isOpen()) self.closePanel() else self.openPanel(),
            .close => self.closePanel(),
            .reload => {
                self.cfg = cfg_mod.reload();
                // Reload re-applies the config DND value, overriding a runtime toggle.
                self.data.setDnd(self.cfg.dnd);
                self.dnd = self.cfg.dnd;
                self.data.revision +%= 1;
            },
            .quit => self.quit = true,
            .dnd_toggle => {
                self.data.setDnd(!self.data.dnd());
                self.dnd = self.data.dnd();
                self.data.revision +%= 1;
            }
        }
    }

    // Reconcile after dispatch so a remove/add pair in one batch can reuse a slot.
    fn syncOutputs(self: *App) !void {
        const session = self.session;
        if (session.seat) |seat| {
            wl.darth_seat_input(seat, self, onClick, onMotion, onKey);
            wl.darth_seat_enable_keyboard(seat, @intFromBool(self.panel.isOpen()));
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
        if (self.panel.isOpen()) try self.panel.render(&session.g, &self.data.info);
    }

    pub fn cleanup(self: *App) void {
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

        self.cfg = cfg_mod.reload();
        self.dnd = self.cfg.dnd;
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
            const ready_count: usize = @intCast(n);
            for (fds[0..ready_count], evs[0..ready_count]) |fd, events| {
                if (fd == wl_fd and (events & EV_READ) != 0) wl_ready = true;
                if (fd == sig_fd) sig_ready = true;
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
                if (seen & 4 != 0) self.data.watch.reap();
                if (seen < 0) return error.SignalReadFailed;
                if (seen & 3 != 0) break;
            }
            if (wl.wl_display_dispatch_pending(display) < 0) break;
            if (ctl_ready) {
                if (server) |*s| s.acceptAll(applyCommand, self);
            }
            if (self.quit) break;
            for (fds[0..ready_count]) |fd| {
                if (fd == wl_fd or fd == sig_fd) continue;
                if (server != null and fd == server.?.fd) continue;
                try self.data.dispatch(fd);
            }
        }
    }
};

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
