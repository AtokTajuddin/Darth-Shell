const std = @import("std");
const client = @import("../wl/client.zig");
const wl = @import("../wl/protocols.zig");
const shm = @import("../wl/shm.zig");
const rect = @import("../render/rect.zig");
const bar = @import("bar.zig");
const launcher = @import("launcher.zig");
const live = @import("../services/live.zig");

// Full-output overlay surface for the launcher: layer-shell OVERLAY namespace
// "darth-launcher", exclusive keyboard, exclusive zone 0. The wrapper paints
// the dim backdrop and the two glass cards behind the pure launcher renderer.

pub const RADIUS_SEARCH: u32 = 18;
pub const RADIUS_RESULTS: u32 = 20;
/// Premultiplied rgba(4, 7, 13, 107) dim backdrop (~42% alpha).
pub const DIM_COLOR: u32 = rect.premultiply(4, 7, 13, 107);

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

pub const LauncherOverlay = struct {
    surface: ?*wl.wl_surface = null,
    layer: ?*wl.wl_proxy = null,
    frames: [2]FrameBuffer = @splat(FrameBuffer{}),
    pending: ?Configure = null,
    frame_cb: ?*wl.wl_callback = null,
    width: u32 = 0,
    height: u32 = 0,
    rendered: bool = false,
    last_revision: usize = 0,

    const Configure = struct { serial: u32, width: u32, height: u32 };

    pub fn isOpen(self: *const LauncherOverlay) bool {
        return self.layer != null;
    }

    fn onConfigure(data: ?*anyopaque, _: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void {
        const self: *LauncherOverlay = @ptrCast(@alignCast(data.?));
        self.pending = .{ .serial = serial, .width = width, .height = height };
    }

    fn onClosed(data: ?*anyopaque, _: ?*wl.wl_proxy) callconv(.c) void {
        const self: *LauncherOverlay = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn onFrameDone(data: ?*anyopaque, cb: ?*wl.wl_callback, _: u32) callconv(.c) void {
        const self: *LauncherOverlay = @ptrCast(@alignCast(data.?));
        wl.wl_proxy_destroy(@ptrCast(cb.?));
        self.frame_cb = null;
    }

    /// Creates the overlay on the overlay layer. Size 0x0 with all four anchors
    /// lets the compositor assign the usable output area; width/height are the
    /// output size used as the buffer-size fallback when configure reports zero.
    pub fn show(self: *LauncherOverlay, globals: *const client.Globals, width: u32, height: u32) !void {
        if (self.layer != null) self.deinit();
        if (width == 0 or height == 0) return error.EmptySize;
        const surface = wl.darth_compositor_create_surface(globals.compositor.?) orelse return error.SurfaceFailed;
        errdefer wl.darth_surface_destroy(surface);
        const layer = wl.darth_layer_shell_get_surface(globals.layer_shell.?, surface, null, wl.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "darth-launcher") orelse return error.LayerSurfaceFailed;
        errdefer wl.darth_layer_surface_destroy(layer);
        if (wl.wl_proxy_add_listener(@ptrCast(layer), @ptrCast(&layer_listener), self) != 0) return error.ListenerFailed;
        self.* = .{ .surface = surface, .layer = layer, .width = width, .height = height };

        wl.darth_layer_surface_set_size(layer, 0, 0);
        wl.darth_layer_surface_set_anchor(layer, wl.ANCHOR_TOP | wl.ANCHOR_BOTTOM | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT);
        wl.darth_layer_surface_set_exclusive_zone(layer, 0);
        wl.darth_layer_surface_set_margin(layer, 0, 0, 0, 0);
        wl.darth_layer_surface_set_keyboard_interactivity(layer, wl.KEYBOARD_INTERACTIVITY_EXCLUSIVE);
        wl.darth_surface_commit(surface);
    }

    pub fn deinit(self: *LauncherOverlay) void {
        if (self.frame_cb) |cb| wl.wl_proxy_destroy(@ptrCast(cb));
        if (self.layer) |layer| wl.darth_layer_surface_destroy(layer);
        for (&self.frames) |*frame| frame.deinit();
        if (self.surface) |surface| wl.darth_surface_destroy(surface);
        self.* = .{};
    }

    fn ensureSize(self: *LauncherOverlay, pool: *wl.wl_shm, size: bar.BarSize) !void {
        const current = &self.frames[0].buffer;
        if (current.w == size.w and current.h == size.h) return;
        for (&self.frames) |*frame| frame.deinit();
        errdefer for (&self.frames) |*frame| frame.deinit();
        for (&self.frames) |*frame| try frame.init(pool, size);
    }

    /// Redraws on configure, first paint or a newer data revision; returns
    /// early while a frame callback is pending, like the dashboard panel.
    pub fn render(self: *LauncherOverlay, globals: *const client.Globals, font: *live.Font, model: *const launcher.Model, revision: usize) !void {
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
            draw(&frame.canvas, font, model);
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

const layer_listener = LayerListener{ .configure = LauncherOverlay.onConfigure, .closed = LauncherOverlay.onClosed };
const callback_listener = CallbackListener{ .done = LauncherOverlay.onFrameDone };

fn drawCard(canvas: *rect.Canvas, r: launcher.Rect, radius: u32) void {
    if (r.w < 3 or r.h < 3 or radius < 2) return;
    rect.roundedRect(canvas, r.x + 1, r.y + 1, r.w - 2, r.h - 2, radius - 1, .primary);
    rect.roundedRectBorder(canvas, r.x, r.y, r.w, r.h, radius, 1, .secondary);
}

/// Dim backdrop, search and results glass cards, then foreground content.
pub fn draw(canvas: *rect.Canvas, font: *live.Font, model: *const launcher.Model) void {
    rect.fill(canvas.pixels(), canvas.w, canvas.h, DIM_COLOR);
    if (canvas.w < 2 or canvas.h < 2) return;
    const l = launcher.layout(canvas.w, canvas.h, model.items.len);
    drawCard(canvas, l.search, RADIUS_SEARCH);
    drawCard(canvas, l.results, RADIUS_RESULTS);
    launcher.draw(canvas, font, model);
}

fn rectContains(r: launcher.Rect, x: i32, y: i32) bool {
    if (r.w == 0 or r.h == 0) return false;
    return x >= r.x and y >= r.y and
        x < r.x + @as(i32, @intCast(r.w)) and
        y < r.y + @as(i32, @intCast(r.h));
}

/// True when the point falls inside the search or results card, used to keep
/// clicks on the cards from dismissing the overlay.
pub fn insideCards(w: u32, h: u32, item_count: usize, x: i32, y: i32) bool {
    if (w == 0 or h == 0) return false;
    const l = launcher.layout(w, h, item_count);
    return rectContains(l.search, x, y) or rectContains(l.results, x, y);
}

// ---- Tests -------------------------------------------------------------

extern "c" fn darth_font_create() ?*live.Font;
extern "c" fn darth_font_destroy(font: ?*live.Font) void;

const TEST_W: u32 = 640;
const TEST_H: u32 = 420;
const TEST_COLORS: [2]rect.Rgba = .{ bar.GLASS, bar.HAIRLINE };

test "launcher overlay: dim backdrop pixel is premultiplied rgba(4,7,13,107)" {
    try std.testing.expectEqual(@as(u32, 0x6B020305), DIM_COLOR);
    try std.testing.expectEqual(DIM_COLOR, rect.premultiply(4, 7, 13, 107));
}

test "launcher overlay: insideCards matches the search and results cards only" {
    const l = launcher.layout(TEST_W, TEST_H, 2);
    try std.testing.expect(insideCards(TEST_W, TEST_H, 2, l.search.x + 4, l.search.y + 4));
    try std.testing.expect(insideCards(TEST_W, TEST_H, 2, l.results.x + 4, l.results.y + 4));
    try std.testing.expect(!insideCards(TEST_W, TEST_H, 2, 4, 4));
    try std.testing.expect(!insideCards(TEST_W, TEST_H, 2, l.hint.x + 4, l.hint.y + 4));
    try std.testing.expect(!insideCards(TEST_W, TEST_H, 2, -1, 10));
    try std.testing.expect(!insideCards(0, 0, 2, 4, 4));
}

test "launcher overlay: draw fills the dim backdrop and paints both cards" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try std.testing.allocator.alloc(u32, TEST_W * TEST_H);
    defer std.testing.allocator.free(buf);
    @memset(buf, 0);
    var canvas: rect.Canvas = .{};
    try canvas.init(buf, TEST_W, TEST_H, TEST_COLORS);
    defer canvas.deinit();

    const model = launcher.Model{};
    draw(&canvas, font, &model);
    const l = launcher.layout(TEST_W, TEST_H, 0);
    const corner = 10 * TEST_W + 10;
    try std.testing.expectEqual(DIM_COLOR, buf[corner]);
    const search_px = @as(usize, @intCast(l.search.y + 30)) * TEST_W + @as(usize, @intCast(l.search.x + 200));
    try std.testing.expect(buf[search_px] != DIM_COLOR);
    const results_px = @as(usize, @intCast(l.results.y + 20)) * TEST_W + @as(usize, @intCast(l.results.x + 200));
    try std.testing.expect(buf[results_px] != DIM_COLOR);
    // Desktop pixels outside the cards keep the dim alpha channel.
    try std.testing.expectEqual(@as(u32, 107), buf[corner] >> 24);
}
