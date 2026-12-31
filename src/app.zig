const std = @import("std");
const client = @import("wl/client.zig");
const wl = @import("wl/protocols.zig");
const shm = @import("wl/shm.zig");
const rect = @import("render/rect.zig");
const bar = @import("shell/bar.zig");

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

/// One bar layer surface per output: two shm buffers, per-buffer canvases, and
/// commit gating via buffer busy state + wl_surface.frame.
const BarSurface = struct {
    session: *client.Session = undefined,
    output_index: usize = 0,
    surface: *wl.wl_surface = undefined,
    layer_surface: *wl.wl_proxy = undefined,
    created: bool = false,
    bufs: [2]shm.ShmBuffer = .{ .{}, .{} },
    canvases: [2]rect.Canvas = .{ .{}, .{} },
    has_bufs: bool = false,
    bufs_w: u32 = 0,
    bufs_h: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    dirty: bool = false,
    frame_cb: ?*wl.wl_callback = null,

    fn onConfigure(data: ?*anyopaque, ls: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void {
        _ = ls;
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        wl.darth_layer_surface_ack_configure(self.layer_surface, serial);
        const ow = self.session.output_states[self.output_index].width;
        const size = bar.computeBarSize(width, height, ow);
        self.w = size.w;
        self.h = size.h;
        self.dirty = true;
        self.tryRender();
    }

    fn onClosed(data: ?*anyopaque, ls: ?*wl.wl_proxy) callconv(.c) void {
        _ = ls;
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        self.session.closed = true;
    }

    fn onFrameDone(data: ?*anyopaque, cb: ?*wl.wl_callback, time: u32) callconv(.c) void {
        _ = time;
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        if (cb) |c| wl.wl_proxy_destroy(@ptrCast(c));
        self.frame_cb = null;
        if (self.dirty) self.tryRender();
    }

    fn onBufferRelease(ctx: ?*anyopaque) callconv(.c) void {
        const self: *BarSurface = @ptrCast(@alignCast(ctx.?));
        if (self.dirty) self.tryRender();
    }

    fn buffersFree(self: *BarSurface) bool {
        for (&self.bufs) |*b| {
            if (!shm.canCommit(b)) return false;
        }
        return true;
    }

    fn destroyBuffers(self: *BarSurface) void {
        var i: usize = 0;
        while (i < 2) : (i += 1) {
            self.canvases[i].deinit();
            self.bufs[i].destroy();
        }
        self.has_bufs = false;
    }

    /// (Re)create the two shm buffers + canvases for a new size. Only destroys
    /// the old pair once both have been released by the compositor.
    fn recreateBuffers(self: *BarSurface, w: u32, h: u32) bool {
        if (self.has_bufs) {
            if (!self.buffersFree()) return false;
            self.destroyBuffers();
        }
        const shm_obj = self.session.g.shm orelse return false;
        var i: usize = 0;
        while (i < 2) : (i += 1) {
            self.bufs[i].init(shm_obj, w, h) catch {
                self.destroyBuffers();
                return false;
            };
            self.bufs[i].owner = self;
            self.bufs[i].on_release = BarSurface.onBufferRelease;
            self.canvases[i].init(self.bufs[i].pixels(), w, h, bar.CANVAS_COLORS) catch {
                self.destroyBuffers();
                return false;
            };
        }
        self.has_bufs = true;
        self.bufs_w = w;
        self.bufs_h = h;
        return true;
    }

    fn tryRender(self: *BarSurface) void {
        if (!self.created) return;
        if (self.w == 0 or self.h == 0) return;
        // At most one commit per frame; dirty work runs when the callback fires.
        if (self.frame_cb != null) return;
        if (!self.has_bufs or self.bufs_w != self.w or self.bufs_h != self.h) {
            if (!self.recreateBuffers(self.w, self.h)) return;
        }
        var idx: usize = 0;
        if (shm.canCommit(&self.bufs[0])) {
            idx = 0;
        } else if (shm.canCommit(&self.bufs[1])) {
            idx = 1;
        } else {
            return; // both busy; retry on wl_buffer.release
        }
        bar.draw(&self.canvases[idx], self.w, self.h);
        self.bufs[idx].busy = true;
        wl.darth_surface_attach(self.surface, self.bufs[idx].buffer, 0, 0);
        if (self.session.g.compositor_version >= 4) {
            wl.darth_surface_damage_buffer(self.surface, 0, 0, @intCast(self.w), @intCast(self.h));
        } else {
            wl.darth_surface_damage(self.surface, 0, 0, @intCast(self.w), @intCast(self.h));
        }
        if (wl.darth_surface_frame(self.surface)) |cb| {
            self.frame_cb = cb;
            _ = wl.wl_proxy_add_listener(@ptrCast(cb), @ptrCast(&callback_listener), self);
        }
        wl.darth_surface_commit(self.surface);
        self.dirty = false;
    }

    fn destroySlot(self: *BarSurface) void {
        if (!self.created) return;
        if (self.frame_cb) |cb| {
            wl.wl_proxy_destroy(@ptrCast(cb));
            self.frame_cb = null;
        }
        self.destroyBuffers();
        wl.darth_layer_surface_destroy(self.layer_surface);
        wl.darth_surface_destroy(self.surface);
        self.created = false;
    }
};

const layer_listener = LayerSurfaceListener{ .configure = BarSurface.onConfigure, .closed = BarSurface.onClosed };
const callback_listener = CallbackListener{ .done = BarSurface.onFrameDone };

/// Readiness bit reported by darth_epoll_wait_events() for readable fds
/// (EPOLLIN, and EPOLLHUP/EPOLLERR which must also bounce the loop).
const EV_READ: c_int = 1;

/// Loop transition for a wl_display_flush() result. A negative result with
/// EAGAIN means the socket buffer is full: wait for EPOLLOUT instead of spinning.
pub const FlushOutcome = enum { ok, wait_writable, fatal };

pub fn flushOutcome(res: i32, eagain: bool) FlushOutcome {
    if (res >= 0) return .ok;
    return if (eagain) .wait_writable else .fatal;
}

pub const App = struct {
    session: *client.Session,
    slots: [client.MAX_OUTPUTS]BarSurface = @splat(BarSurface{}),
    quit: bool = false,

    pub fn setup(self: *App) !void {
        const s = self.session;
        for (0..s.g.output_count) |i| {
            const out = s.g.outputs[i] orelse continue;
            const surface = wl.darth_compositor_create_surface(s.g.compositor.?) orelse return error.SurfaceFailed;
            const ls = wl.darth_layer_shell_get_surface(s.g.layer_shell.?, surface, out, wl.ZWLR_LAYER_SHELL_V1_LAYER_TOP, "darth") orelse return error.LayerSurfaceFailed;
            const slot = &self.slots[i];
            slot.* = .{
                .session = s,
                .output_index = i,
                .surface = surface,
                .layer_surface = ls,
                .created = true,
            };
            wl.darth_layer_surface_set_size(ls, 0, bar.BAR_HEIGHT);
            wl.darth_layer_surface_set_anchor(ls, wl.ANCHOR_TOP | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT);
            wl.darth_layer_surface_set_exclusive_zone(ls, 0);
            wl.darth_layer_surface_set_margin(ls, @intCast(bar.BAR_MARGIN), @intCast(bar.BAR_MARGIN), 0, @intCast(bar.BAR_MARGIN));
            wl.darth_layer_surface_set_keyboard_interactivity(ls, wl.KEYBOARD_INTERACTIVITY_NONE);
            _ = wl.wl_proxy_add_listener(@ptrCast(ls), @ptrCast(&layer_listener), slot);
            wl.darth_surface_commit(surface);
        }
    }

    pub fn cleanup(self: *App) void {
        for (&self.slots) |*slot| slot.destroySlot();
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

        var out_armed = false;
        run: while (!self.session.closed and !self.quit) {
            if (wl.wl_display_prepare_read(display) != 0) {
                // Events already queued: dispatch them before sleeping.
                if (wl.wl_display_dispatch_pending(display) < 0) break;
                continue;
            }
            // Flush outgoing requests. EAGAIN arms EPOLLOUT so the next wakeup
            // retries the flush here; a completed/fatal flush disarms it.
            const flush_res = wl.wl_display_flush(display);
            switch (flushOutcome(flush_res, darth_errno_is_again() != 0)) {
                .ok => if (out_armed) {
                    if (darth_epoll_set_out(ep_fd, wl_fd, 0) != 0) {
                        wl.wl_display_cancel_read(display);
                        break :run;
                    }
                    out_armed = false;
                },
                .wait_writable => if (!out_armed) {
                    if (darth_epoll_set_out(ep_fd, wl_fd, 1) != 0) {
                        wl.wl_display_cancel_read(display);
                        break :run;
                    }
                    out_armed = true;
                },
                .fatal => {
                    wl.wl_display_cancel_read(display);
                    break :run;
                },
            }

            var fds: [8]c_int = undefined;
            var evs: [8]c_int = undefined;
            const n = darth_epoll_wait_events(ep_fd, @ptrCast(&fds), @ptrCast(&evs), @intCast(fds.len));
            if (n < 0) {
                wl.wl_display_cancel_read(display);
                break;
            }
            var wl_ready = false;
            var sig_ready = false;
            var i: usize = 0;
            while (i < @as(usize, @intCast(n))) : (i += 1) {
                if (fds[i] == wl_fd and (evs[i] & EV_READ) != 0) wl_ready = true;
                if (fds[i] == sig_fd) sig_ready = true;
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
                // SIGINT/SIGTERM -> clean exit (code 0); SIGCHLD ignored for M0.
                if (seen < 0 or (seen & 3) != 0) self.quit = true;
            }
            if (wl.wl_display_dispatch_pending(display) < 0) break;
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
