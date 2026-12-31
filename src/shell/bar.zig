const std = @import("std");
const rect = @import("../render/rect.zig");
const layout = @import("layout.zig");

pub const BAR_HEIGHT: u32 = 36;
pub const BAR_MARGIN: u32 = 14;
pub const BAR_RADIUS: u32 = 13;
pub const GLASS: rect.Rgba = .{ 15, 18, 27, 148 };
pub const HAIRLINE: rect.Rgba = .{ 255, 255, 255, 26 };
/// Design accent token (#C9B8FF). Not used by the M0 bar visuals yet.
pub const ACCENT: rect.Rgba = .{ 201, 184, 255, 255 };
/// Canvas solid slots: primary = glass fill, secondary = hairline border.
pub const CANVAS_COLORS: [2]rect.Rgba = .{ GLASS, HAIRLINE };

pub const BarSize = struct { w: u32, h: u32 };

/// Pure configure-size rule: width 0 fills the output minus side margins
/// (minimal 1px), height 0 falls back to BAR_HEIGHT.
pub fn computeBarSize(configured_w: u32, configured_h: u32, output_w: i32) BarSize {
    var w: u32 = configured_w;
    if (w == 0) {
        const cw: i64 = @as(i64, output_w) - 2 * @as(i64, BAR_MARGIN);
        w = if (cw > 0) @intCast(cw) else 1;
    }
    const h: u32 = if (configured_h == 0) BAR_HEIGHT else configured_h;
    return .{ .w = w, .h = h };
}

pub fn draw(c: *rect.Canvas, w: u32, h: u32) void {
    rect.fill(c.pixels(), w, h, 0);
    const islands = layout.barIslands(w, h);
    for (islands) |isl| {
        if (isl.w == 0 or isl.h == 0) continue;
        const ix: i32 = @intCast(isl.x);
        const iy: i32 = @intCast(isl.y);
        if (isl.w > 2 and isl.h > 2 and BAR_RADIUS > 1) {
            rect.roundedRect(c, ix + 1, iy + 1, isl.w - 2, isl.h - 2, BAR_RADIUS - 1, .primary);
        }
        rect.roundedRectBorder(c, ix, iy, isl.w, isl.h, BAR_RADIUS, 1, .secondary);
    }
}

test "bar draw: transparent corner, premultiplied glass, hairline edge, transparent gap" {
    var buf: [400 * 36]u32 = @splat(0);
    var c: rect.Canvas = .{};
    try c.init(&buf, 400, 36, CANVAS_COLORS);
    defer c.deinit();
    draw(&c, 400, 36);
    // Left island corner pixel stays fully transparent.
    try std.testing.expectEqual(@as(u32, 0), buf[0]);
    // Interior of left island is premultiplied glass.
    try std.testing.expectEqual(@as(u32, 0x94090A10), buf[18 * 400 + 30]);
    // Top edge middle of left island is the premultiplied 1px hairline.
    try std.testing.expectEqual(@as(u32, 0x1A1A1A1A), buf[0 * 400 + 50]);
    // Gap between islands stays transparent.
    const gap_x = 125 + 6;
    try std.testing.expectEqual(@as(u32, 0), buf[18 * 400 + gap_x]);
}

test "accent token premultiplies to opaque #C9B8FF" {
    try std.testing.expectEqual(@as(u32, 0xFFC9B8FF), rect.premultiply(ACCENT[0], ACCENT[1], ACCENT[2], ACCENT[3]));
}

test "computeBarSize: width 0 uses output width minus margins" {
    const s = computeBarSize(0, 0, 1280);
    try std.testing.expectEqual(@as(u32, 1280 - 2 * BAR_MARGIN), s.w);
    try std.testing.expectEqual(@as(u32, BAR_HEIGHT), s.h);
}

test "computeBarSize: explicit width and height are used verbatim" {
    const s = computeBarSize(800, 40, 1280);
    try std.testing.expectEqual(@as(u32, 800), s.w);
    try std.testing.expectEqual(@as(u32, 40), s.h);
}

test "computeBarSize: height 0 falls back to BAR_HEIGHT" {
    const s = computeBarSize(640, 0, 1280);
    try std.testing.expectEqual(@as(u32, 640), s.w);
    try std.testing.expectEqual(@as(u32, BAR_HEIGHT), s.h);
}

test "computeBarSize: second configure changes size" {
    const first = computeBarSize(0, 0, 1280);
    try std.testing.expectEqual(@as(u32, 1252), first.w);
    const second = computeBarSize(0, 0, 1024);
    try std.testing.expectEqual(@as(u32, 996), second.w);
    try std.testing.expect(second.w != first.w);
    const explicit = computeBarSize(640, 40, 1024);
    try std.testing.expectEqual(@as(u32, 640), explicit.w);
    try std.testing.expectEqual(@as(u32, 40), explicit.h);
}

test "computeBarSize: output width 0 or too narrow falls back to 1" {
    try std.testing.expectEqual(@as(u32, 1), computeBarSize(0, 0, 0).w);
    try std.testing.expectEqual(@as(u32, 1), computeBarSize(0, 0, @intCast(2 * BAR_MARGIN)).w);
    try std.testing.expectEqual(@as(u32, 1), computeBarSize(0, 0, 20).w);
    try std.testing.expectEqual(@as(u32, 1), computeBarSize(0, 0, -5).w);
}
