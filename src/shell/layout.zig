const std = @import("std");

pub const Island = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,
};

const DESIRED_LEFT: u32 = 300;
const DESIRED_CENTER: u32 = 380;
const DESIRED_RIGHT: u32 = 320;
const GAP: u32 = 12;

/// Three non-overlapping islands (left, center, right) for a surface of the given width.
pub fn barIslands(width: u32, height: u32) [3]Island {
    const widest_side = @max(DESIRED_LEFT, DESIRED_RIGHT);
    if (width >= DESIRED_CENTER + 2 * (widest_side + GAP)) {
        return .{
            .{ .x = 0, .y = 0, .w = DESIRED_LEFT, .h = height },
            .{ .x = (width - DESIRED_CENTER) / 2, .y = 0, .w = DESIRED_CENTER, .h = height },
            .{ .x = width - DESIRED_RIGHT, .y = 0, .w = DESIRED_RIGHT, .h = height },
        };
    }
    if (width <= 2 * GAP + 3) {
        return .{
            .{ .x = 0, .y = 0, .w = 0, .h = height },
            .{ .x = width / 2, .y = 0, .w = 0, .h = height },
            .{ .x = width, .y = 0, .w = 0, .h = height },
        };
    }
    const each = (width - 2 * GAP) / 3;
    const used = each * 3 + 2 * GAP;
    const pad = (width - used) / 2;
    return .{
        .{ .x = pad, .y = 0, .w = each, .h = height },
        .{ .x = pad + each + GAP, .y = 0, .w = each, .h = height },
        .{ .x = pad + 2 * (each + GAP), .y = 0, .w = each, .h = height },
    };
}

fn overlaps(a: Island, b: Island) bool {
    if (a.w == 0 or b.w == 0) return false;
    return a.x < b.x + b.w and b.x < a.x + a.w;
}

test "barIslands wide: pinned edges, centered middle" {
    const isl = barIslands(1892, 36);
    try std.testing.expectEqual(@as(u32, 0), isl[0].x);
    try std.testing.expectEqual(@as(u32, 300), isl[0].w);
    try std.testing.expectEqual(@as(u32, 380), isl[1].w);
    const center_mid = isl[1].x + isl[1].w / 2;
    try std.testing.expect(@abs(@as(i64, center_mid) - 946) <= 1);
    try std.testing.expectEqual(@as(u32, 1892), isl[2].x + isl[2].w);
    try std.testing.expect(!overlaps(isl[0], isl[1]));
    try std.testing.expect(!overlaps(isl[1], isl[2]));
}

test "barIslands narrow: still three non-overlapping islands" {
    for ([_]u32{ 500, 400, 300, 120, 1024, 1043, 1044 }) |width| {
        const isl = barIslands(width, 36);
        try std.testing.expect(!overlaps(isl[0], isl[1]));
        try std.testing.expect(!overlaps(isl[1], isl[2]));
        try std.testing.expect(isl[2].x + isl[2].w <= width);
        try std.testing.expect(isl[0].x + isl[0].w + GAP <= isl[1].x);
        try std.testing.expect(isl[1].x + isl[1].w + GAP <= isl[2].x);
        try std.testing.expect(isl[0].w > 0);
    }
    const isl = barIslands(500, 36);
    const mid = isl[1].x + isl[1].w / 2;
    try std.testing.expect(@abs(@as(i64, mid) - 250) <= 1);
}
