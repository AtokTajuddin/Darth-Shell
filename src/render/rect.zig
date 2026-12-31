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
        for (&self.solids, colors) |*solid, color| {
            solid.* = darth_px_solid(color[0], color[1], color[2], color[3]) orelse return error.PixmanSolidFailed;
        }
    }

    pub fn deinit(self: *Canvas) void {
        if (self.dst) |img| darth_px_unref(img);
        for (self.solids) |solid| {
            if (solid) |img| darth_px_unref(img);
        }
        if (self.mask) |img| darth_px_unref(img);
        if (self.mask_buf.len > 0) std.heap.page_allocator.free(self.mask_buf);
        self.* = .{};
    }

    pub fn pixels(self: *Canvas) []u32 {
        return self.ptr[0..self.len];
    }
};

const RoundedRect = struct {
    cx: f32,
    cy: f32,
    half_width: f32,
    half_height: f32,
    radius: f32,

    fn init(x: i32, y: i32, w: u32, h: u32, radius: u32) RoundedRect {
        const half_width = @as(f32, @floatFromInt(w)) / 2;
        const half_height = @as(f32, @floatFromInt(h)) / 2;
        return .{
            .cx = @as(f32, @floatFromInt(x)) + half_width,
            .cy = @as(f32, @floatFromInt(y)) + half_height,
            .half_width = half_width,
            .half_height = half_height,
            .radius = @floatFromInt(@min(radius, @min(w, h) / 2)),
        };
    }

    fn coverage(self: RoundedRect, px: f32, py: f32) u8 {
        const dx = @abs(px - self.cx) - (self.half_width - self.radius);
        const dy = @abs(py - self.cy) - (self.half_height - self.radius);
        const qx = @max(dx, 0);
        const qy = @max(dy, 0);
        const distance = @sqrt(qx * qx + qy * qy) + @min(@max(dx, dy), 0) - self.radius;
        return @intFromFloat(@round(std.math.clamp(0.5 - distance, 0, 1) * 255));
    }
};

pub fn roundedRect(c: *Canvas, x: i32, y: i32, w: u32, h: u32, radius: u32, paint: Paint) void {
    drawRounded(c, x, y, w, h, radius, 0, paint);
}

pub fn roundedRectBorder(c: *Canvas, x: i32, y: i32, w: u32, h: u32, radius: u32, border: u32, paint: Paint) void {
    if (border == 0 or 2 * @as(u64, border) >= @min(w, h)) return;
    drawRounded(c, x, y, w, h, radius, border, paint);
}

fn drawRounded(c: *Canvas, x: i32, y: i32, w: u32, h: u32, radius: u32, border: u32, paint: Paint) void {
    const left: i64 = @max(x, 0);
    const top: i64 = @max(y, 0);
    const right = @min(@as(i64, x) + w, c.w);
    const bottom = @min(@as(i64, y) + h, c.h);
    if (right <= left or bottom <= top) return;

    const outer = RoundedRect.init(x, y, w, h, radius);
    const inner = if (border == 0) null else RoundedRect.init(
        x + @as(i32, @intCast(border)),
        y + @as(i32, @intCast(border)),
        w - 2 * border,
        h - 2 * border,
        radius -| border,
    );

    for (@as(usize, @intCast(top))..@intCast(bottom)) |py| {
        const fy = @as(f32, @floatFromInt(py)) + 0.5;
        const row = py * c.mask_stride;
        for (@as(usize, @intCast(left))..@intCast(right)) |px| {
            const fx = @as(f32, @floatFromInt(px)) + 0.5;
            const alpha = outer.coverage(fx, fy);
            c.mask_buf[row + px] = if (inner) |cutout| alpha -| cutout.coverage(fx, fy) else alpha;
        }
    }
    compositeMask(c, @intCast(left), @intCast(top), @intCast(right - left), @intCast(bottom - top), paint);
}

fn compositeMask(c: *Canvas, x0: i32, y0: i32, cw: u32, ch: u32, paint: Paint) void {
    const dst = c.dst orelse return;
    const src = c.solids[@backingInt(paint)] orelse return;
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
