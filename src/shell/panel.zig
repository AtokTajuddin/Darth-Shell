const std = @import("std");
const client = @import("../wl/client.zig");
const wl = @import("../wl/protocols.zig");
const shm = @import("../wl/shm.zig");
const rect = @import("../render/rect.zig");
const bar = @import("bar.zig");
const live = @import("../services/live.zig");
const config = @import("../config.zig");

extern "c" fn darth_text(font: *live.Font, pixels: ?[*]u32, stride: c_int, height: c_int, left: c_int, width: c_int, text: [*]const u8, len: c_int, color: u32) c_int;

pub const RADIUS: u32 = 24;
pub const MARGIN_TOP: i32 = 62;
pub const MARGIN_RIGHT: i32 = 14;

/// Raw key codes shared with src/wl/shim.c.
const KEY_ESCAPE: u32 = 1;
const KEY_ENTER: u32 = 2;
const KEY_TAB: u32 = 3;
const KEY_UP: u32 = 4;
const KEY_DOWN: u32 = 5;
const KEY_LEFT: u32 = 6;
const KEY_RIGHT: u32 = 7;
const KEY_BACKSPACE: u32 = 8;
const KEY_CHAR_BASE: u32 = 0x100;

pub const Key = union(enum) {
    escape,
    enter,
    tab,
    up,
    down,
    left,
    right,
    backspace,
    char: u8,
};

pub fn decodeKey(raw: u32) ?Key {
    if (raw >= KEY_CHAR_BASE + 0x20 and raw <= KEY_CHAR_BASE + 0x7e) {
        return .{ .char = @intCast(raw - KEY_CHAR_BASE) };
    }
    return switch (raw) {
        KEY_ESCAPE => .escape,
        KEY_ENTER => .enter,
        KEY_TAB => .tab,
        KEY_UP => .up,
        KEY_DOWN => .down,
        KEY_LEFT => .left,
        KEY_RIGHT => .right,
        KEY_BACKSPACE => .backspace,
        else => null,
    };
}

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

pub const Panel = struct {
    surface: ?*wl.wl_surface = null,
    layer: ?*wl.wl_proxy = null,
    frames: [2]FrameBuffer = @splat(FrameBuffer{}),
    pending: ?Configure = null,
    frame_cb: ?*wl.wl_callback = null,
    width: u32 = 0,
    height: u32 = 0,
    rendered: bool = false,

    const Configure = struct { serial: u32, width: u32, height: u32 };

    pub fn isOpen(self: *const Panel) bool {
        return self.layer != null;
    }

    fn onConfigure(data: ?*anyopaque, _: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        self.pending = .{ .serial = serial, .width = width, .height = height };
    }

    fn onClosed(data: ?*anyopaque, _: ?*wl.wl_proxy) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn onFrameDone(data: ?*anyopaque, cb: ?*wl.wl_callback, _: u32) callconv(.c) void {
        const self: *Panel = @ptrCast(@alignCast(data.?));
        wl.wl_proxy_destroy(@ptrCast(cb.?));
        self.frame_cb = null;
    }

    pub fn show(self: *Panel, globals: *const client.Globals, cfg: *const config.Config) !void {
        if (self.layer != null) self.deinit();
        const surface = wl.darth_compositor_create_surface(globals.compositor.?) orelse return error.SurfaceFailed;
        errdefer wl.darth_surface_destroy(surface);
        const layer = wl.darth_layer_shell_get_surface(globals.layer_shell.?, surface, null, wl.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "darth-panel") orelse return error.LayerSurfaceFailed;
        errdefer wl.darth_layer_surface_destroy(layer);
        if (wl.wl_proxy_add_listener(@ptrCast(layer), @ptrCast(&layer_listener), self) != 0) return error.ListenerFailed;
        self.* = .{ .surface = surface, .layer = layer, .width = cfg.dashboard_width, .height = cfg.dashboard_height };

        wl.darth_layer_surface_set_size(layer, self.width, self.height);
        wl.darth_layer_surface_set_anchor(layer, wl.ANCHOR_TOP | wl.ANCHOR_RIGHT);
        wl.darth_layer_surface_set_exclusive_zone(layer, 0);
        wl.darth_layer_surface_set_margin(layer, MARGIN_TOP, MARGIN_RIGHT, 0, 0);
        wl.darth_layer_surface_set_keyboard_interactivity(layer, wl.KEYBOARD_INTERACTIVITY_EXCLUSIVE);
        wl.darth_surface_commit(surface);
    }

    pub fn deinit(self: *Panel) void {
        if (self.frame_cb) |cb| wl.wl_proxy_destroy(@ptrCast(cb));
        if (self.layer) |layer| wl.darth_layer_surface_destroy(layer);
        for (&self.frames) |*frame| frame.deinit();
        if (self.surface) |surface| wl.darth_surface_destroy(surface);
        self.* = .{};
    }

    fn ensureSize(self: *Panel, pool: *wl.wl_shm, size: bar.BarSize) !void {
        const current = &self.frames[0].buffer;
        if (current.w == size.w and current.h == size.h) return;
        for (&self.frames) |*frame| frame.deinit();
        errdefer for (&self.frames) |*frame| frame.deinit();
        for (&self.frames) |*frame| try frame.init(pool, size);
    }

    /// Draws once after show and after each configure; returns early while a frame is pending.
    pub fn render(self: *Panel, globals: *const client.Globals, info: *const live.Info) !void {
        if (self.layer == null or self.surface == null) return;
        if (self.pending == null and (self.frames[0].buffer.w == 0 or self.rendered)) return;
        if (self.frame_cb != null) return;
        if (self.pending) |cfg| {
            const w = if (cfg.width > 0) cfg.width else self.width;
            const h = if (cfg.height > 0) cfg.height else self.height;
            try self.ensureSize(globals.shm.?, .{ .w = w, .h = h });
        } else if (self.frames[0].buffer.w == 0) return;

        for (&self.frames) |*frame| {
            if (!shm.canCommit(&frame.buffer)) continue;
            const size = bar.BarSize{ .w = frame.buffer.w, .h = frame.buffer.h };
            draw(&frame.canvas, info);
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
            return;
        }
    }
};

const layer_listener = LayerListener{ .configure = Panel.onConfigure, .closed = Panel.onClosed };
const callback_listener = CallbackListener{ .done = Panel.onFrameDone };

/// Draws the panel placeholder: one rounded glass surface plus two labels.
/// The dashboard renderer replaces drawContent() in the next round.
pub fn draw(canvas: *rect.Canvas, info: *const live.Info) void {
    rect.fill(canvas.pixels(), canvas.w, canvas.h, 0);
    if (canvas.w < 2 or canvas.h < 2) return;
    if (canvas.w > 2 and canvas.h > 2 and RADIUS > 1) {
        rect.roundedRect(canvas, 1, 1, canvas.w - 2, canvas.h - 2, RADIUS - 1, .primary);
    }
    rect.roundedRectBorder(canvas, 0, 0, canvas.w, canvas.h, RADIUS, 1, .secondary);
    drawContent(canvas, info);
}

fn drawContent(canvas: *rect.Canvas, info: *const live.Info) void {
    const font = info.font orelse return;
    const title_top = if (canvas.h / 2 > 60) canvas.h / 2 - 60 else 0;
    drawCentered(canvas, font, title_top, 80, "Dashboard", 0xffeef0f6);
    if (canvas.h > 120) drawCentered(canvas, font, canvas.h / 2 + 16, 32, "Esc to close", 0xff85899a);
}

fn drawCentered(c: *rect.Canvas, font: *live.Font, top: u32, region_h: u32, text: []const u8, color: u32) void {
    if (top >= c.h) return;
    const rh = @min(region_h, c.h - top);
    if (rh == 0) return;
    const measured = darth_text(font, null, @intCast(c.w), @intCast(rh), 0, @intCast(c.w), text.ptr, @intCast(text.len), color);
    if (measured <= 0) return;
    const left: c_int = @intCast(@max(@divTrunc(@as(i32, @intCast(c.w)) - measured, 2), 0));
    const pixels: [*]u32 = c.pixels().ptr + @as(usize, top) * @as(usize, c.w);
    _ = darth_text(font, pixels, @intCast(c.w), @intCast(rh), left, @intCast(@as(i32, @intCast(c.w)) - left), text.ptr, @intCast(text.len), color);
}

test "decodeKey maps bytes from shim into panel keys" {
    try std.testing.expectEqual(@as(?Key, .escape), decodeKey(1));
    try std.testing.expectEqual(@as(?Key, .enter), decodeKey(2));
    try std.testing.expectEqual(@as(?Key, .tab), decodeKey(3));
    try std.testing.expectEqual(@as(?Key, .up), decodeKey(4));
    try std.testing.expectEqual(@as(?Key, .down), decodeKey(5));
    try std.testing.expectEqual(@as(?Key, .left), decodeKey(6));
    try std.testing.expectEqual(@as(?Key, .right), decodeKey(7));
    try std.testing.expectEqual(@as(?Key, .backspace), decodeKey(8));
    try std.testing.expectEqual(@as(?Key, Key{ .char = 'a' }), decodeKey(0x100 + 'a'));
    try std.testing.expectEqual(@as(?Key, Key{ .char = ' ' }), decodeKey(0x100 + ' '));
    try std.testing.expectEqual(@as(?Key, null), decodeKey(0));
    try std.testing.expectEqual(@as(?Key, null), decodeKey(9));
    try std.testing.expectEqual(@as(?Key, null), decodeKey(0x100 + 0x1f));
    try std.testing.expectEqual(@as(?Key, null), decodeKey(0x100 + 0x7f));
}
