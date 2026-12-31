const std = @import("std");

const PixmanImage = opaque {};
extern "c" fn darth_px_dst(data: [*]u32, w: c_int, h: c_int) ?*PixmanImage;
extern "c" fn darth_px_solid(r: u8, g: u8, b: u8, a: u8) ?*PixmanImage;
extern "c" fn darth_px_mask(m: [*]const u8, w: c_int, h: c_int, stride: c_int) ?*PixmanImage;
extern "c" fn darth_px_over(src: *PixmanImage, mask: ?*PixmanImage, dst: *PixmanImage, x: c_int, y: c_int, w: c_int, h: c_int) void;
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

// Bounded scratch for the alpha mask; islands are at most a few hundred px wide.
const MAX_MASK_PIXELS: usize = 1024 * 128;
var mask_scratch: [MAX_MASK_PIXELS]u8 = undefined;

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

/// Composite a solid-color rounded rectangle with 1px analytic AA over buf.
pub fn roundedRect(buf: []u32, w: u32, h: u32, x: i32, y: i32, rw: u32, rh: u32, radius_in: u32, color: Rgba) void {
    if (rw == 0 or rh == 0 or w == 0 or h == 0) return;
    const x0: i32 = @max(x, 0);
    const y0: i32 = @max(y, 0);
    const x1: i32 = @min(x + @as(i32, @intCast(rw)), @as(i32, @intCast(w)));
    const y1: i32 = @min(y + @as(i32, @intCast(rh)), @as(i32, @intCast(h)));
    if (x1 <= x0 or y1 <= y0) return;
    const cw: u32 = @intCast(x1 - x0);
    const ch: u32 = @intCast(y1 - y0);
    const stride: usize = (@as(usize, cw) + 3) & ~@as(usize, 3);
    if (stride * ch > MAX_MASK_PIXELS) return;
    const radius: u32 = @min(radius_in, @min(rw, rh) / 2);
    const r: f32 = @floatFromInt(radius);
    var my: u32 = 0;
    while (my < ch) : (my += 1) {
        const py = @as(f32, @floatFromInt(y0 + @as(i32, @intCast(my)))) + 0.5;
        var mx: u32 = 0;
        while (mx < cw) : (mx += 1) {
            const px = @as(f32, @floatFromInt(x0 + @as(i32, @intCast(mx)))) + 0.5;
            mask_scratch[@as(usize, my) * stride + mx] = coverage(px, py, @floatFromInt(x), @floatFromInt(y), @floatFromInt(rw), @floatFromInt(rh), r);
        }
    }
    compositeMask(buf, w, h, x0, y0, cw, ch, stride, color);
}

/// Composite a 1px (or border-wide) rounded-rect outline over buf.
pub fn roundedRectBorder(buf: []u32, w: u32, h: u32, x: i32, y: i32, rw: u32, rh: u32, radius_in: u32, border: u32, color: Rgba) void {
    if (rw == 0 or rh == 0 or w == 0 or h == 0 or border == 0) return;
    if (rw <= 2 * border or rh <= 2 * border) return;
    const x0: i32 = @max(x, 0);
    const y0: i32 = @max(y, 0);
    const x1: i32 = @min(x + @as(i32, @intCast(rw)), @as(i32, @intCast(w)));
    const y1: i32 = @min(y + @as(i32, @intCast(rh)), @as(i32, @intCast(h)));
    if (x1 <= x0 or y1 <= y0) return;
    const cw: u32 = @intCast(x1 - x0);
    const ch: u32 = @intCast(y1 - y0);
    const stride: usize = (@as(usize, cw) + 3) & ~@as(usize, 3);
    if (stride * ch > MAX_MASK_PIXELS) return;
    const radius: u32 = @min(radius_in, @min(rw, rh) / 2);
    const inner_rw = rw - 2 * border;
    const inner_rh = rh - 2 * border;
    const inner_radius: u32 = if (radius > border) @min(radius - border, @min(inner_rw, inner_rh) / 2) else 0;
    const b: i32 = @intCast(border);
    var my: u32 = 0;
    while (my < ch) : (my += 1) {
        const py = @as(f32, @floatFromInt(y0 + @as(i32, @intCast(my)))) + 0.5;
        var mx: u32 = 0;
        while (mx < cw) : (mx += 1) {
            const px = @as(f32, @floatFromInt(x0 + @as(i32, @intCast(mx)))) + 0.5;
            const outer = coverage(px, py, @floatFromInt(x), @floatFromInt(y), @floatFromInt(rw), @floatFromInt(rh), @floatFromInt(radius));
            const inner = coverage(px, py, @floatFromInt(x + b), @floatFromInt(y + b), @floatFromInt(inner_rw), @floatFromInt(inner_rh), @floatFromInt(inner_radius));
            mask_scratch[@as(usize, my) * stride + mx] = if (outer > inner) outer - inner else 0;
        }
    }
    compositeMask(buf, w, h, x0, y0, cw, ch, stride, color);
}

fn compositeMask(buf: []u32, w: u32, h: u32, x0: i32, y0: i32, cw: u32, ch: u32, stride: usize, color: Rgba) void {
    const dst = darth_px_dst(buf.ptr, @intCast(w), @intCast(h)) orelse return;
    defer darth_px_unref(dst);
    const src = darth_px_solid(color[0], color[1], color[2], color[3]) orelse return;
    defer darth_px_unref(src);
    const mask = darth_px_mask(&mask_scratch, @intCast(cw), @intCast(ch), @intCast(stride)) orelse return;
    defer darth_px_unref(mask);
    darth_px_over(src, mask, dst, x0, y0, @intCast(cw), @intCast(ch));
}

test "premultiply rounds correctly" {
    try std.testing.expectEqual(@as(u32, 0x94756B94), premultiply(201, 184, 255, 148));
}

test "fill clears buffer to transparent" {
    var buf: [40 * 40]u32 = @splat(0xDEADBEEF);
    fill(&buf, 40, 40, 0);
    for (buf) |px| try std.testing.expectEqual(@as(u32, 0), px);
}

test "roundedRect alpha: transparent corner, opaque center" {
    var buf: [40 * 40]u32 = @splat(0);
    roundedRect(&buf, 40, 40, 0, 0, 40, 40, 13, .{ 15, 18, 27, 148 });
    // (0,0) is outside the 13px corner radius.
    try std.testing.expectEqual(@as(u32, 0), (buf[0] >> 24) & 0xff);
    // Center pixel fully covered.
    try std.testing.expectEqual(@as(u32, 148), (buf[20 * 40 + 20] >> 24) & 0xff);
}

test "roundedRect hairline edge over glass" {
    var buf: [40 * 40]u32 = @splat(0);
    roundedRect(&buf, 40, 40, 1, 1, 38, 38, 12, .{ 15, 18, 27, 148 });
    roundedRectBorder(&buf, 40, 40, 0, 0, 40, 40, 13, 1, .{ 255, 255, 255, 26 });
    // Top edge center pixel is hairline (alpha 26), interior is glass (alpha 148).
    try std.testing.expectEqual(@as(u32, 26), (buf[0 * 40 + 20] >> 24) & 0xff);
    try std.testing.expectEqual(@as(u32, 148), (buf[20 * 40 + 20] >> 24) & 0xff);
}
