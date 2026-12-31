const std = @import("std");

const PixmanImage = opaque {};
extern "c" fn darth_px_dst(data: [*]u32, w: c_int, h: c_int) ?*PixmanImage;
extern "c" fn darth_px_solid(r: u8, g: u8, b: u8, a: u8) ?*PixmanImage;
extern "c" fn darth_px_mask(m: [*]const u8, w: c_int, h: c_int, stride: c_int) ?*PixmanImage;
extern "c" fn darth_px_over(src: *PixmanImage, mask: ?*PixmanImage, dst: *PixmanImage, mask_x: c_int, mask_y: c_int, dst_x: c_int, dst_y: c_int, w: c_int, h: c_int) void;
extern "c" fn darth_px_unref(img: *PixmanImage) void;

pub const Rgba = [4]u8; // r, g, b, a (straight alpha)

pub fn premultiply(r: u8, g: u8, b: u8, a: u8) u32 {
    const pr: u32 = (@as(u32, r) * a + 127) / 255;
    const pg: u32 = (@as(u32, g) * a + 127) / 255;
    const pb: u32 = (@as(u32, b) * a + 127) / 255;
    return (@as(u32, a) << 24) | (pr << 16) | (pg << 8) | pb;
}

pub fn fill(buf: []u32, w: u32, h: u32, color: u32) void {
    @memset(buf[0 .. w * h], color);
}

/// Per-buffer render state. All pixman images (dst, the two solid fills and the
/// a8 mask) are created once in init(), never inside draw(). The a8 mask scratch
/// is buffer-sized so any rect inside the buffer is supported; its stride is
/// padded to 4 bytes for pixman's fast paths.
pub const Paint = enum(u1) { primary = 0, secondary = 1 };

pub const Canvas = struct {
    dst: ?*PixmanImage = null,
    solids: [2]?*PixmanImage = .{ null, null },
    mask: ?*PixmanImage = null,
    w: u32 = 0,
    h: u32 = 0,
    ptr: [*]u32 = undefined,
    len: usize = 0,
    mask_buf: []u8 = &.{},
    mask_stride: u32 = 0,

    pub fn init(self: *Canvas, buf: []u32, w: u32, h: u32, colors: [2]Rgba) !void {
        if (w == 0 or h == 0 or buf.len < @as(usize, w) * h) return error.EmptyCanvas;
        const stride: u32 = (w + 3) & ~@as(u32, 3);
        const mask_mem = try std.heap.page_allocator.alloc(u8, @as(usize, stride) * @as(usize, h));
        self.* = .{
            .w = w,
            .h = h,
            .ptr = buf.ptr,
            .len = @as(usize, w) * h,
            .mask_buf = mask_mem,
            .mask_stride = stride,
        };
        errdefer self.deinit();
        self.dst = darth_px_dst(buf.ptr, @intCast(w), @intCast(h)) orelse return error.PixmanDstFailed;
        self.mask = darth_px_mask(mask_mem.ptr, @intCast(w), @intCast(h), @intCast(stride)) orelse return error.PixmanMaskFailed;
        var i: usize = 0;
        while (i < colors.len) : (i += 1) {
            const c = colors[i];
            self.solids[i] = darth_px_solid(c[0], c[1], c[2], c[3]) orelse return error.PixmanSolidFailed;
        }
    }

    pub fn deinit(self: *Canvas) void {
        if (self.dst) |img| darth_px_unref(img);
        var i: usize = 0;
        while (i < self.solids.len) : (i += 1) {
            if (self.solids[i]) |img| darth_px_unref(img);
        }
        if (self.mask) |img| darth_px_unref(img);
        if (self.mask_buf.len > 0) std.heap.page_allocator.free(self.mask_buf);
        self.* = .{};
    }

    pub fn pixels(self: *Canvas) []u32 {
        return self.ptr[0..self.len];
    }
};

fn coverage(px: f32, py: f32, rx: f32, ry: f32, rw: f32, rh: f32, r: f32) u8 {
    const cx = rx + rw / 2.0;
    const cy = ry + rh / 2.0;
    const hw = rw / 2.0 - r;
    const hh = rh / 2.0 - r;
    const ax = @abs(px - cx);
    const ay = @abs(py - cy);
    const qx = @max(ax - hw, 0.0);
    const qy = @max(ay - hh, 0.0);
    const outside = @min(@max(ax - hw, ay - hh), 0.0);
    const d = @sqrt(qx * qx + qy * qy) + outside - r;
    const cov = std.math.clamp(0.5 - d, 0.0, 1.0);
    return @intFromFloat(@round(cov * 255.0));
}

/// Composite a solid-color rounded rectangle with 1px analytic AA over the canvas.
pub fn roundedRect(c: *Canvas, x: i32, y: i32, rw: u32, rh: u32, radius_in: u32, paint: Paint) void {
    if (rw == 0 or rh == 0 or c.w == 0 or c.h == 0) return;
    const x0: i32 = @max(x, 0);
    const y0: i32 = @max(y, 0);
    const x1: i32 = @min(x + @as(i32, @intCast(rw)), @as(i32, @intCast(c.w)));
    const y1: i32 = @min(y + @as(i32, @intCast(rh)), @as(i32, @intCast(c.h)));
    if (x1 <= x0 or y1 <= y0) return;
    const cw: u32 = @intCast(x1 - x0);
    const ch: u32 = @intCast(y1 - y0);
    const stride: usize = c.mask_stride;
    const radius: u32 = @min(radius_in, @min(rw, rh) / 2);
    const r: f32 = @floatFromInt(radius);
    const ux0: u32 = @intCast(x0);
    const uy0: u32 = @intCast(y0);
    const ux1: u32 = @intCast(x1);
    const uy1: u32 = @intCast(y1);
    var py: u32 = uy0;
    while (py < uy1) : (py += 1) {
        const fy = @as(f32, @floatFromInt(py)) + 0.5;
        const row = @as(usize, py) * stride;
        var px: u32 = ux0;
        while (px < ux1) : (px += 1) {
            const fx = @as(f32, @floatFromInt(px)) + 0.5;
            c.mask_buf[row + px] = coverage(fx, fy, @floatFromInt(x), @floatFromInt(y), @floatFromInt(rw), @floatFromInt(rh), r);
        }
    }
    compositeMask(c, x0, y0, cw, ch, paint);
}

/// Composite a 1px (or border-wide) rounded-rect outline over the canvas.
pub fn roundedRectBorder(c: *Canvas, x: i32, y: i32, rw: u32, rh: u32, radius_in: u32, border: u32, paint: Paint) void {
    if (rw == 0 or rh == 0 or c.w == 0 or c.h == 0 or border == 0) return;
    if (rw <= 2 * border or rh <= 2 * border) return;
    const x0: i32 = @max(x, 0);
    const y0: i32 = @max(y, 0);
    const x1: i32 = @min(x + @as(i32, @intCast(rw)), @as(i32, @intCast(c.w)));
    const y1: i32 = @min(y + @as(i32, @intCast(rh)), @as(i32, @intCast(c.h)));
    if (x1 <= x0 or y1 <= y0) return;
    const cw: u32 = @intCast(x1 - x0);
    const ch: u32 = @intCast(y1 - y0);
    const stride: usize = c.mask_stride;
    const radius: u32 = @min(radius_in, @min(rw, rh) / 2);
    const inner_rw = rw - 2 * border;
    const inner_rh = rh - 2 * border;
    const inner_radius: u32 = if (radius > border) @min(radius - border, @min(inner_rw, inner_rh) / 2) else 0;
    const b: i32 = @intCast(border);
    const ux0: u32 = @intCast(x0);
    const uy0: u32 = @intCast(y0);
    const ux1: u32 = @intCast(x1);
    const uy1: u32 = @intCast(y1);
    var py: u32 = uy0;
    while (py < uy1) : (py += 1) {
        const fy = @as(f32, @floatFromInt(py)) + 0.5;
        const row = @as(usize, py) * stride;
        var px: u32 = ux0;
        while (px < ux1) : (px += 1) {
            const fx = @as(f32, @floatFromInt(px)) + 0.5;
            const outer = coverage(fx, fy, @floatFromInt(x), @floatFromInt(y), @floatFromInt(rw), @floatFromInt(rh), @floatFromInt(radius));
            const inner = coverage(fx, fy, @floatFromInt(x + b), @floatFromInt(y + b), @floatFromInt(inner_rw), @floatFromInt(inner_rh), @floatFromInt(inner_radius));
            c.mask_buf[row + px] = if (outer > inner) outer - inner else 0;
        }
    }
    compositeMask(c, x0, y0, cw, ch, paint);
}

fn compositeMask(c: *Canvas, x0: i32, y0: i32, cw: u32, ch: u32, paint: Paint) void {
    const dst = c.dst orelse return;
    const src = c.solids[@intFromEnum(paint)] orelse return;
    const mask = c.mask orelse return;
    darth_px_over(src, mask, dst, x0, y0, x0, y0, @intCast(cw), @intCast(ch));
}

const TEST_COLORS: [2]Rgba = .{ .{ 15, 18, 27, 148 }, .{ 255, 255, 255, 26 } };

test "premultiply rounds correctly" {
    try std.testing.expectEqual(@as(u32, 0x94756B94), premultiply(201, 184, 255, 148));
    try std.testing.expectEqual(@as(u32, 0x94090A10), premultiply(15, 18, 27, 148));
    try std.testing.expectEqual(@as(u32, 0x1A1A1A1A), premultiply(255, 255, 255, 26));
}

test "fill clears buffer to transparent" {
    var buf: [40 * 40]u32 = @splat(0xDEADBEEF);
    fill(&buf, 40, 40, 0);
    for (buf) |px| try std.testing.expectEqual(@as(u32, 0), px);
}

test "roundedRect glass pixel is premultiplied ARGB" {
    var buf: [40 * 40]u32 = @splat(0);
    var c: Canvas = .{};
    try c.init(&buf, 40, 40, TEST_COLORS);
    defer c.deinit();
    roundedRect(&c, 0, 0, 40, 40, 13, .primary);
    // (0,0) is outside the 13px corner radius.
    try std.testing.expectEqual(@as(u32, 0), buf[0]);
    // Center pixel fully covered: premultiplied glass (15,18,27,148).
    try std.testing.expectEqual(@as(u32, 0x94090A10), buf[20 * 40 + 20]);
}

test "roundedRect hairline edge over glass is premultiplied" {
    var buf: [40 * 40]u32 = @splat(0);
    var c: Canvas = .{};
    try c.init(&buf, 40, 40, TEST_COLORS);
    defer c.deinit();
    roundedRect(&c, 1, 1, 38, 38, 12, .primary);
    roundedRectBorder(&c, 0, 0, 40, 40, 13, 1, .secondary);
    // Top edge center pixel is hairline (premultiplied white 10%), interior is glass.
    try std.testing.expectEqual(@as(u32, 0x1A1A1A1A), buf[0 * 40 + 20]);
    try std.testing.expectEqual(@as(u32, 0x94090A10), buf[20 * 40 + 20]);
}

test "roundedRect supports rects larger than the old 1024x128 mask" {
    const bw: u32 = 1100;
    const bh: u32 = 140;
    const buf = try std.testing.allocator.alloc(u32, bw * bh);
    defer std.testing.allocator.free(buf);
    @memset(buf, 0);
    var c: Canvas = .{};
    try c.init(buf, bw, bh, TEST_COLORS);
    defer c.deinit();
    const rx: i32 = 20;
    const ry: i32 = 10;
    const rw: u32 = 1060;
    const rh: u32 = 120;
    roundedRect(&c, rx + 1, ry + 1, rw - 2, rh - 2, 12, .primary);
    roundedRectBorder(&c, rx, ry, rw, rh, 13, 1, .secondary);
    // Outer corner pixel is fully transparent.
    try std.testing.expectEqual(@as(u32, 0), buf[@as(usize, @intCast(ry)) * bw + @as(usize, @intCast(rx))]);
    // Interior is premultiplied glass.
    const cx: usize = @intCast(rx + @as(i32, @intCast(rw / 2)));
    const cy: usize = @intCast(ry + @as(i32, @intCast(rh / 2)));
    try std.testing.expectEqual(@as(u32, 0x94090A10), buf[cy * bw + cx]);
    // Top edge center is the premultiplied 1px hairline.
    try std.testing.expectEqual(@as(u32, 0x1A1A1A1A), buf[@as(usize, @intCast(ry)) * bw + cx]);
}
