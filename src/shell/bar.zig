const std = @import("std");
const rect = @import("../render/rect.zig");
const layout = @import("layout.zig");

pub const BAR_HEIGHT: u32 = 36;
pub const BAR_MARGIN: u32 = 14;
pub const BAR_RADIUS: u32 = 13;
pub const GLASS: rect.Rgba = .{ 15, 18, 27, 148 };
pub const HAIRLINE: rect.Rgba = .{ 255, 255, 255, 26 };

pub fn draw(buf: []u32, w: u32, h: u32) void {
    rect.fill(buf, w, h, 0);
    const islands = layout.barIslands(w, h);
    for (islands) |isl| {
        if (isl.w == 0 or isl.h == 0) continue;
        const ix: i32 = @intCast(isl.x);
        const iy: i32 = @intCast(isl.y);
        if (isl.w > 2 and isl.h > 2 and BAR_RADIUS > 1) {
            rect.roundedRect(buf, w, h, ix + 1, iy + 1, isl.w - 2, isl.h - 2, BAR_RADIUS - 1, GLASS);
        }
        rect.roundedRectBorder(buf, w, h, ix, iy, isl.w, isl.h, BAR_RADIUS, 1, HAIRLINE);
    }
}

test "bar draw: transparent corner, glass fill, hairline edge" {
    var buf: [400 * 36]u32 = @splat(0);
    draw(&buf, 400, 36);
    // Left island corner pixel stays fully transparent.
    try std.testing.expectEqual(@as(u32, 0), (buf[0] >> 24) & 0xff);
    // Interior of left island is glass alpha.
    try std.testing.expectEqual(@as(u32, 148), (buf[18 * 400 + 30] >> 24) & 0xff);
    // Top edge middle of left island is the 1px hairline.
    try std.testing.expectEqual(@as(u32, 26), (buf[0 * 400 + 50] >> 24) & 0xff);
    // Gap between islands stays transparent.
    const gap_x = 125 + 6;
    try std.testing.expectEqual(@as(u32, 0), (buf[18 * 400 + gap_x] >> 24) & 0xff);
}
