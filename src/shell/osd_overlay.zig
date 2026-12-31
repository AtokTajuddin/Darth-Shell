const std = @import("std");
const client = @import("../wl/client.zig");
const wl = @import("../wl/protocols.zig");
const shm = @import("../wl/shm.zig");
const rect = @import("../render/rect.zig");
const bar = @import("bar.zig");
const live = @import("../services/live.zig");
const osd = @import("osd.zig");

// Floating volume OSD surface: layer-shell OVERLAY namespace "darth-osd",
// anchored bottom center, fixed 250x48 pill, no keyboard focus and an empty
// input region so pointer events reach whatever is underneath.

pub const WIDTH: u32 = 250;
pub const HEIGHT: u32 = 48;
pub const MARGIN_BOTTOM: i32 = 104;

const LayerListener = extern struct {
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

pub const OsdOverlay = struct {
    surface: ?*wl.wl_surface = null,
    layer: ?*wl.wl_proxy = null,
    frames: [2]FrameBuffer = @splat(FrameBuffer{}),
    pending: ?Configure = null,
    frame_cb: ?*wl.wl_callback = null,
    width: u32 = WIDTH,
    height: u32 = HEIGHT,
    rendered: bool = false,
    last_revision: usize = 0,

    const Configure = struct { serial: u32, width: u32, height: u32 };

    pub fn isOpen(self: *const OsdOverlay) bool {
        return self.layer != null;
    }

    fn onConfigure(data: ?*anyopaque, _: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void {
        const self: *OsdOverlay = @ptrCast(@alignCast(data.?));
        self.pending = .{ .serial = serial, .width = width, .height = height };
    }

    fn onClosed(data: ?*anyopaque, _: ?*wl.wl_proxy) callconv(.c) void {
        const self: *OsdOverlay = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn onFrameDone(data: ?*anyopaque, cb: ?*wl.wl_callback, _: u32) callconv(.c) void {
        const self: *OsdOverlay = @ptrCast(@alignCast(data.?));
        wl.wl_proxy_destroy(@ptrCast(cb.?));
        self.frame_cb = null;
    }

    /// Creates the OSD surface if needed, with an explicit pill size.
    pub fn show(self: *OsdOverlay, globals: *const client.Globals) !void {
        if (self.layer != null) self.deinit();
        const compositor = globals.compositor orelse return error.SurfaceFailed;
        const surface = wl.darth_compositor_create_surface(compositor) orelse return error.SurfaceFailed;
        errdefer wl.darth_surface_destroy(surface);
        const layer = wl.darth_layer_shell_get_surface(globals.layer_shell.?, surface, null, wl.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "darth-osd") orelse return error.LayerSurfaceFailed;
        errdefer wl.darth_layer_surface_destroy(layer);
        if (wl.wl_proxy_add_listener(@ptrCast(layer), @ptrCast(&layer_listener), self) != 0) return error.ListenerFailed;
        self.* = .{ .surface = surface, .layer = layer };

        wl.darth_surface_ignore_input(compositor, surface);
        wl.darth_layer_surface_set_size(layer, WIDTH, HEIGHT);
        wl.darth_layer_surface_set_anchor(layer, wl.ANCHOR_BOTTOM);
        wl.darth_layer_surface_set_exclusive_zone(layer, 0);
        wl.darth_layer_surface_set_margin(layer, 0, 0, MARGIN_BOTTOM, 0);
        wl.darth_layer_surface_set_keyboard_interactivity(layer, wl.KEYBOARD_INTERACTIVITY_NONE);
        wl.darth_surface_commit(surface);
    }

    pub fn deinit(self: *OsdOverlay) void {
        if (self.frame_cb) |cb| wl.wl_proxy_destroy(@ptrCast(cb));
        if (self.layer) |layer| wl.darth_layer_surface_destroy(layer);
        for (&self.frames) |*frame| frame.deinit();
        if (self.surface) |surface| wl.darth_surface_destroy(surface);
        self.* = .{};
    }

    fn ensureSize(self: *OsdOverlay, pool: *wl.wl_shm, size: bar.BarSize) !void {
        const current = &self.frames[0].buffer;
        if (current.w == size.w and current.h == size.h) return;
        for (&self.frames) |*frame| frame.deinit();
        errdefer for (&self.frames) |*frame| frame.deinit();
        for (&self.frames) |*frame| try frame.init(pool, size);
    }

    /// Redraws on configure, first paint or a newer data revision; returns
    /// early while a frame callback is pending, like the dashboard panel.
    pub fn render(self: *OsdOverlay, globals: *const client.Globals, font: *live.Font, model: *const osd.Model, revision: usize) !void {
        if (self.layer == null or self.surface == null) return;
        if (self.pending == null and (self.frames[0].buffer.w == 0 or (self.rendered and self.last_revision == revision))) return;
        if (self.frame_cb != null) return;
        if (self.pending) |cfg| {
            const w = if (cfg.width > 0) cfg.width else self.width;
            const h = if (cfg.height > 0) cfg.height else self.height;
            try self.ensureSize(globals.shm.?, .{ .w = w, .h = h });
        } else if (self.frames[0].buffer.w == 0) return;

        for (&self.frames) |*frame| {
            if (!shm.canCommit(&frame.buffer)) continue;
            const size = bar.BarSize{ .w = frame.buffer.w, .h = frame.buffer.h };
            osd.draw(&frame.canvas, font, model);
            const cb = wl.darth_surface_frame(self.surface.?) orelse return error.FrameFailed;
            errdefer wl.wl_proxy_destroy(@ptrCast(cb));
            if (wl.wl_proxy_add_listener(@ptrCast(cb), @ptrCast(&callback_listener), self) != 0) return error.ListenerFailed;
            self.frame_cb = cb;
            if (self.pending) |cfg| wl.darth_layer_surface_ack_configure(self.layer.?, cfg.serial);
            wl.darth_surface_attach(self.surface.?, frame.buffer.buffer, 0, 0);
            const width: i32 = @intCast(size.w);
            const height: i32 = @intCast(size.h);
            if (globals.compositor_version >= 4) {
                wl.darth_surface_damage_buffer(self.surface.?, 0, 0, width, height);
            } else {
                wl.darth_surface_damage(self.surface.?, 0, 0, width, height);
            }
            wl.darth_surface_commit(self.surface.?);
            frame.buffer.busy = true;
            self.pending = null;
            self.rendered = true;
            self.last_revision = revision;
            return;
        }
    }
};

const layer_listener = LayerListener{ .configure = OsdOverlay.onConfigure, .closed = OsdOverlay.onClosed };
const callback_listener = CallbackListener{ .done = OsdOverlay.onFrameDone };

test "osd overlay: fixed pill size and bottom margin" {
    try std.testing.expectEqual(@as(u32, 250), WIDTH);
    try std.testing.expectEqual(@as(u32, 48), HEIGHT);
    try std.testing.expectEqual(@as(i32, 104), MARGIN_BOTTOM);
}

test "osd overlay: deinit on a closed overlay is a no-op" {
    var overlay: OsdOverlay = .{};
    overlay.deinit();
    try std.testing.expect(!overlay.isOpen());
    try std.testing.expectEqual(@as(u32, WIDTH), overlay.width);
    try std.testing.expectEqual(@as(u32, HEIGHT), overlay.height);
}
