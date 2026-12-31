const std = @import("std");
const rect = @import("../render/rect.zig");
const live = @import("../services/live.zig");

// Pure UI module for the floating volume/brightness OSD pill. draw() clears
// the canvas, paints one glass pill with a hairline border and renders the
// icon, track and value label. No heap allocation happens in draw().

const primary: u32 = 0xffeef0f6;
const secondary: u32 = 0xffc7cbd9;
const muted_color: u32 = 0xff85899a;
const white: u32 = 0xffffffff;
const TRACK_ALPHA: u8 = 26; // white at ~10% for the unfilled track
const TRACK_H: u32 = 8;
const TRACK_RADIUS: u32 = 4;
const ICON_W: u32 = 16;
const PAD_X: i32 = 14;
const GAP: i32 = 10;

pub const Kind = enum { volume, brightness };

pub const Model = struct {
    kind: Kind = .volume,
    value: i32 = 0, // -1 muted, 0..100 level
    muted: bool = false,
    unavailable: bool = false,
    accent: [3]u8 = .{ 201, 184, 255 },
};

extern "c" fn darth_text(font: *live.Font, pixels: ?[*]u32, stride: c_int, height: c_int, left: c_int, width: c_int, text: [*]const u8, len: c_int, color: u32) c_int;
extern "c" fn darth_blend(dst: *u32, color: u32, alpha: c_uint) void;
extern "c" fn darth_font_create() ?*live.Font;
extern "c" fn darth_font_destroy(font: ?*live.Font) void;

const Rect = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
};

fn argb(rgb: [3]u8) u32 {
    return 0xff000000 | (@as(u32, rgb[0]) << 16) | (@as(u32, rgb[1]) << 8) | @as(u32, rgb[2]);
}

const Layout = struct {
    icon: Rect,
    track: Rect,
    label: Rect,

    fn init(w: u32, h: u32, label_w: u32) Layout {
        const icon_y = @divTrunc(@as(i32, @intCast(h)) - @as(i32, @intCast(ICON_W)), 2);
        const icon = Rect{ .x = PAD_X, .y = icon_y, .w = ICON_W, .h = ICON_W };
        const track_x = PAD_X + @as(i32, @intCast(ICON_W)) + GAP;
        const label_x = @as(i32, @intCast(w)) - PAD_X - @as(i32, @intCast(label_w));
        const track_right = label_x - GAP;
        const track_w: u32 = if (track_right > track_x) @intCast(track_right - track_x) else 0;
        const track_y = @divTrunc(@as(i32, @intCast(h)) - @as(i32, @intCast(TRACK_H)), 2);
        return .{
            .icon = icon,
            .track = .{ .x = track_x, .y = track_y, .w = track_w, .h = TRACK_H },
            .label = .{ .x = label_x, .y = 0, .w = label_w, .h = h },
        };
    }
};

// ---- Rounded helpers over premultiplied glass ---------------------------

const Round = struct {
    cx: f32,
    cy: f32,
    hw: f32,
    hh: f32,
    r: f32,

    fn init(r: Rect, radius: u32) ?Round {
        if (r.w == 0 or r.h == 0) return null;
        const hw = @as(f32, @floatFromInt(r.w)) / 2;
        const hh = @as(f32, @floatFromInt(r.h)) / 2;
        return .{
            .cx = @as(f32, @floatFromInt(r.x)) + hw,
            .cy = @as(f32, @floatFromInt(r.y)) + hh,
            .hw = hw,
            .hh = hh,
            .r = @floatFromInt(@min(radius, @min(r.w, r.h) / 2)),
        };
    }

    fn coverage(self: Round, px: f32, py: f32) u8 {
        const dx = @abs(px - self.cx) - (self.hw - self.r);
        const dy = @abs(py - self.cy) - (self.hh - self.r);
        const qx = @max(dx, 0);
        const qy = @max(dy, 0);
        const distance = if (qx == 0 and qy == 0)
            @min(@max(dx, dy), 0) - self.r
        else
            @sqrt(qx * qx + qy * qy) + @min(@max(dx, dy), 0) - self.r;
        return @intFromFloat(@round(std.math.clamp(0.5 - distance, 0, 1) * 255));
    }
};

const Bounds = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

fn clipped(r: Rect, cw: u32, ch: u32) ?Bounds {
    if (r.w == 0 or r.h == 0 or cw == 0 or ch == 0) return null;
    const x0 = @max(r.x, 0);
    const y0 = @max(r.y, 0);
    const x1 = @min(r.x + @as(i32, @intCast(r.w)), @as(i32, @intCast(cw)));
    const y1 = @min(r.y + @as(i32, @intCast(r.h)), @as(i32, @intCast(ch)));
    if (x1 <= x0 or y1 <= y0) return null;
    return .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 };
}

fn fillRound(c: *rect.Canvas, r: Rect, radius: u32, color: u32, alpha: u8) void {
    if (alpha == 0 or r.w == 0 or r.h == 0) return;
    const outer = Round.init(r, radius) orelse return;
    const b = clipped(r, c.w, c.h) orelse return;
    const cw: usize = c.w;
    var py: i32 = b.y0;
    while (py < b.y1) : (py += 1) {
        const fy = @as(f32, @floatFromInt(py)) + 0.5;
        const row_base = @as(usize, @intCast(py)) * cw;
        var px: i32 = b.x0;
        while (px < b.x1) : (px += 1) {
            const cov = outer.coverage(@as(f32, @floatFromInt(px)) + 0.5, fy);
            if (cov == 0) continue;
            const eff: u8 = @intCast((@as(u32, cov) * alpha + 127) / 255);
            if (eff == 0) continue;
            darth_blend(&c.ptr[row_base + @as(usize, @intCast(px))], color, eff);
        }
    }
}

// ---- Text and icon painter ----------------------------------------------

const Painter = struct {
    canvas: *rect.Canvas,
    font: *live.Font,

    fn measure(self: Painter, value: []const u8) i32 {
        if (value.len == 0 or self.canvas.w == 0) return 0;
        const n = darth_text(self.font, null, @intCast(self.canvas.w), 16, 0, @intCast(self.canvas.w), value.ptr, @intCast(@min(value.len, 512)), primary);
        return if (n > 0) n else 0;
    }

    fn at(self: Painter, x: i32, y: i32, w: u32, h: u32, value: []const u8, color: u32) void {
        if (value.len == 0 or w == 0 or h == 0 or self.canvas.w == 0 or self.canvas.h == 0) return;
        const x0 = @max(x, 0);
        const y0 = @max(y, 0);
        const x1 = @min(x + @as(i32, @intCast(w)), @as(i32, @intCast(self.canvas.w)));
        const y1 = @min(y + @as(i32, @intCast(h)), @as(i32, @intCast(self.canvas.h)));
        if (x1 <= x0 or y1 <= y0) return;
        const pixels: [*]u32 = self.canvas.ptr + @as(usize, @intCast(y0)) * @as(usize, self.canvas.w) + @as(usize, @intCast(x0));
        _ = darth_text(self.font, pixels, @intCast(self.canvas.w), @intCast(y1 - y0), 0, @intCast(x1 - x0), value.ptr, @intCast(@min(value.len, 512)), color);
    }

    fn right(self: Painter, r: Rect, value: []const u8, color: u32) void {
        const mw = self.measure(value);
        if (mw <= 0) return;
        const mwu: u32 = @intCast(mw);
        if (mwu >= r.w) return self.at(r.x, r.y, r.w, r.h, value, color);
        self.at(r.x + @as(i32, @intCast(r.w - mwu)), r.y, mwu, r.h, value, color);
    }
};

fn drawIcon(p: Painter, x: i32, y: i32, rows: []const u16, color: u32) void {
    const cw_i: i32 = @intCast(p.canvas.w);
    const ch_i: i32 = @intCast(p.canvas.h);
    for (rows, 0..) |row, ry| {
        const py = y + @as(i32, @intCast(ry));
        if (py < 0 or py >= ch_i) continue;
        const base = @as(usize, @intCast(py)) * @as(usize, p.canvas.w);
        var col: u32 = 0;
        while (col < ICON_W) : (col += 1) {
            if (row & (@as(u16, 0x8000) >> @as(u4, @intCast(col))) == 0) continue;
            const px = x + @as(i32, @intCast(col));
            if (px < 0 or px >= cw_i) continue;
            darth_blend(&p.canvas.ptr[base + @as(usize, @intCast(px))], color, 255);
        }
    }
}

const ic_speaker = [_]u16{ 0x0300, 0x0704, 0x0d02, 0x790a, 0x4105, 0x4105, 0x790a, 0x0d02, 0x0704, 0x0300 };
const ic_silent = [_]u16{ 0x0300, 0x0700, 0x0d00, 0x7911, 0x410a, 0x4104, 0x790a, 0x0d11, 0x0700, 0x0300 };
const ic_sun = [_]u16{
    0x0000, 0x0100, 0x0100, 0x1010,
    0x0380, 0x07c0, 0x0fe0, 0x6fec,
    0x0fe0, 0x07c0, 0x0380, 0x1010,
    0x0100, 0x0100, 0x0000, 0x0000,
};

pub fn draw(canvas: *rect.Canvas, font: *live.Font, model: *const Model) void {
    if (canvas.w < 80 or canvas.h < 24) return;
    rect.fill(canvas.pixels(), canvas.w, canvas.h, 0);
    rect.roundedRect(canvas, 1, 1, canvas.w - 2, canvas.h - 2, 17, .primary);
    rect.roundedRectBorder(canvas, 0, 0, canvas.w, canvas.h, 18, 1, .secondary);

    const p = Painter{ .canvas = canvas, .font = font };
    const accent = argb(model.accent);
    const unavailable = model.unavailable or model.value <= -2;
    const silenced = unavailable or model.muted or model.value < 0;
    const level: u32 = if (silenced) 0 else @intCast(std.math.clamp(model.value, 0, 100));

    var label_buf: [16]u8 = undefined;
    const label: []const u8 = if (unavailable)
        "Unavailable"
    else if (silenced)
        "Muted"
    else
        std.fmt.bufPrint(&label_buf, "{d}%", .{level}) catch "";
    const mw = p.measure(label);
    const label_w: u32 = if (mw > 0) @intCast(mw) else 0;
    const l = Layout.init(canvas.w, canvas.h, label_w);

    if (l.track.w > 0) {
        fillRound(canvas, l.track, TRACK_RADIUS, white, TRACK_ALPHA);
        if (level > 0) {
            const fw: u32 = @intCast((@as(u64, l.track.w) * level) / 100);
            if (fw > 0) {
                const filled = Rect{ .x = l.track.x, .y = l.track.y, .w = fw, .h = l.track.h };
                fillRound(canvas, filled, TRACK_RADIUS, accent, 255);
            }
        }
    }

    const icon_color: u32 = if (silenced) muted_color else secondary;
    const rows: []const u16 = switch (model.kind) {
        .volume => if (silenced) ic_silent[0..] else ic_speaker[0..],
        .brightness => ic_sun[0..],
    };
    const icon_y = @divTrunc(@as(i32, @intCast(canvas.h)) - @as(i32, @intCast(rows.len)), 2);
    drawIcon(p, l.icon.x, icon_y, rows, icon_color);
    p.right(l.label, label, if (silenced) muted_color else primary);
}

// ---- Tests --------------------------------------------------------------

const test_colors: [2]rect.Rgba = .{ .{ 15, 18, 27, 148 }, .{ 255, 255, 255, 26 } };
const TEST_W: u32 = 250;
const TEST_H: u32 = 48;
const glass_px: u32 = 0x94090a10;
const test_sentinel: u32 = 0x40123456;

fn renderTest(font: *live.Font, buf: []u32, model: *const Model) !void {
    @memset(buf, test_sentinel);
    var canvas: rect.Canvas = .{};
    try canvas.init(buf, TEST_W, TEST_H, test_colors);
    defer canvas.deinit();
    draw(&canvas, font, model);
}

fn countNonGlass(buf: []const u32, r: Rect) usize {
    var n: usize = 0;
    var y: i32 = @max(r.y, 0);
    const y_end: i32 = @min(r.y + @as(i32, @intCast(r.h)), @as(i32, @intCast(TEST_H)));
    while (y < y_end) : (y += 1) {
        var x: i32 = @max(r.x, 0);
        const x_end: i32 = @min(r.x + @as(i32, @intCast(r.w)), @as(i32, @intCast(TEST_W)));
        while (x < x_end) : (x += 1) {
            if (buf[@as(usize, @intCast(y)) * TEST_W + @as(usize, @intCast(x))] != glass_px) n += 1;
        }
    }
    return n;
}

fn countAccent(buf: []const u32, rgb: [3]u8) usize {
    const target = argb(rgb);
    var n: usize = 0;
    for (buf) |px| {
        if (px == target) n += 1;
    }
    return n;
}

fn countDiff(a: []const u32, b: []const u32, r: Rect) usize {
    var n: usize = 0;
    var y: i32 = @max(r.y, 0);
    const y_end: i32 = @min(r.y + @as(i32, @intCast(r.h)), @as(i32, @intCast(TEST_H)));
    while (y < y_end) : (y += 1) {
        var x: i32 = @max(r.x, 0);
        const x_end: i32 = @min(r.x + @as(i32, @intCast(r.w)), @as(i32, @intCast(TEST_W)));
        while (x < x_end) : (x += 1) {
            const idx = @as(usize, @intCast(y)) * TEST_W + @as(usize, @intCast(x));
            if (a[idx] != b[idx]) n += 1;
        }
    }
    return n;
}

test "osd: volume 65 paints icon, track and label inside the glass pill" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    var buf: [TEST_W * TEST_H]u32 = undefined;
    const model = Model{ .kind = .volume, .value = 65 };
    try renderTest(font, &buf, &model);

    // Corners stay transparent after clearing.
    try std.testing.expectEqual(@as(u32, 0), buf[0]);
    try std.testing.expectEqual(@as(u32, 0), buf[TEST_W - 1]);
    try std.testing.expectEqual(@as(u32, 0), buf[(TEST_H - 1) * TEST_W]);
    try std.testing.expectEqual(@as(u32, 0), buf[TEST_H * TEST_W - 1]);
    // Interior away from content is the premultiplied glass color.
    try std.testing.expectEqual(glass_px, buf[8 * TEST_W + 125]);

    const l = Layout.init(TEST_W, TEST_H, 30);
    try std.testing.expect(countNonGlass(&buf, l.icon) > 0);
    try std.testing.expect(countNonGlass(&buf, l.track) > 0);
    try std.testing.expect(countNonGlass(&buf, .{ .x = TEST_W - 60, .y = 8, .w = 46, .h = 32 }) > 0);
    try std.testing.expect(countAccent(&buf, model.accent) > 0);
}

test "osd: muted differs from normal and draws no accent fill" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    var normal: [TEST_W * TEST_H]u32 = undefined;
    var muted: [TEST_W * TEST_H]u32 = undefined;
    const n = Model{ .kind = .volume, .value = 65 };
    const m = Model{ .kind = .volume, .value = 65, .muted = true };
    try renderTest(font, &normal, &n);
    try renderTest(font, &muted, &m);

    const all = Rect{ .x = 0, .y = 0, .w = TEST_W, .h = TEST_H };
    try std.testing.expect(countDiff(&normal, &muted, all) > 0);
    try std.testing.expect(countDiff(&normal, &muted, .{ .x = 14, .y = 16, .w = 16, .h = 16 }) > 0);
    try std.testing.expect(countDiff(&normal, &muted, .{ .x = TEST_W - 60, .y = 8, .w = 46, .h = 32 }) > 0);
    try std.testing.expect(countAccent(&normal, n.accent) > 0);
    try std.testing.expectEqual(@as(usize, 0), countAccent(&muted, m.accent));

    // value -1 also means muted.
    var minus: [TEST_W * TEST_H]u32 = undefined;
    const mm = Model{ .kind = .volume, .value = -1 };
    try renderTest(font, &minus, &mm);
    try std.testing.expectEqual(@as(usize, 0), countAccent(&minus, mm.accent));
}

test "osd: accent fill width grows with value from 0 to 100" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    var b0: [TEST_W * TEST_H]u32 = undefined;
    var b50: [TEST_W * TEST_H]u32 = undefined;
    var b100: [TEST_W * TEST_H]u32 = undefined;
    const m0 = Model{ .kind = .volume, .value = 0 };
    const m50 = Model{ .kind = .volume, .value = 50 };
    const m100 = Model{ .kind = .volume, .value = 100 };
    try renderTest(font, &b0, &m0);
    try renderTest(font, &b50, &m50);
    try renderTest(font, &b100, &m100);

    const c0 = countAccent(&b0, m0.accent);
    const c50 = countAccent(&b50, m50.accent);
    const c100 = countAccent(&b100, m100.accent);
    try std.testing.expectEqual(@as(usize, 0), c0);
    try std.testing.expect(c50 > 0);
    try std.testing.expect(c100 > c50);
}

test "osd: brightness draws the sun icon on the same track and label" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    var volume_buf: [TEST_W * TEST_H]u32 = undefined;
    var bright_buf: [TEST_W * TEST_H]u32 = undefined;
    const v = Model{ .kind = .volume, .value = 50 };
    const b = Model{ .kind = .brightness, .value = 50 };
    try renderTest(font, &volume_buf, &v);
    try renderTest(font, &bright_buf, &b);

    const icon_region = Rect{ .x = 14, .y = 16, .w = 16, .h = 16 };
    try std.testing.expect(countDiff(&volume_buf, &bright_buf, icon_region) > 0);
    try std.testing.expect(countNonGlass(&bright_buf, icon_region) > 0);
    try std.testing.expect(countAccent(&bright_buf, b.accent) > 0);
    try std.testing.expect(countNonGlass(&bright_buf, .{ .x = TEST_W - 60, .y = 8, .w = 46, .h = 32 }) > 0);
}

test "osd: tiny canvases are ignored without drawing" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const model = Model{ .kind = .volume, .value = 50 };

    var empty: rect.Canvas = .{};
    draw(&empty, font, &model);

    var narrow: [79 * 24]u32 = @splat(test_sentinel);
    {
        var c: rect.Canvas = .{};
        try c.init(&narrow, 79, 24, test_colors);
        defer c.deinit();
        draw(&c, font, &model);
    }
    for (narrow) |px| try std.testing.expectEqual(test_sentinel, px);

    var short: [80 * 23]u32 = @splat(test_sentinel);
    {
        var c: rect.Canvas = .{};
        try c.init(&short, 80, 23, test_colors);
        defer c.deinit();
        draw(&c, font, &model);
    }
    for (short) |px| try std.testing.expectEqual(test_sentinel, px);
}
