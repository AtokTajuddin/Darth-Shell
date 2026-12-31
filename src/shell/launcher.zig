const std = @import("std");
const rect = @import("../render/rect.zig");
const live = @import("../services/live.zig");

// Pure UI module for the keyboard-first launcher overlay. It draws only the
// foreground content (search row, result rows, footer hints) on top of the dim
// backdrop and glass cards painted by the panel wrapper. No heap allocation
// happens in draw() or hit(); layout is shared by both.

const primary: u32 = 0xffeef0f6;
const secondary: u32 = 0xffc7cbd9;
const muted: u32 = 0xff85899a;
const white: u32 = 0xffffffff;
const selected_text: u32 = 0xffefe9ff;
const hint_text: u32 = 0xff9fa4b4;

const SELECTED_TINT_ALPHA: u8 = 41; // accent at ~16%
const SELECTED_EDGE_ALPHA: u8 = 71; // accent hairline at ~28%
const CHIP_ALPHA: u8 = 20; // white at 8%
const TILE_EDGE_ALPHA: u8 = 36; // white at 14%

pub const VISIBLE_ROWS: usize = 6;

const MARGIN: u32 = 16;
const MAX_WIDTH: u32 = 640;
const SEARCH_H: u32 = 54;
const GAP: u32 = 10;
const CARD_PAD: u32 = 8;
const ROW_H: u32 = 48;
const TILE: u32 = 30;

pub const Item = struct {
    name: []const u8,
    comment: []const u8 = "",
};

pub const Model = struct {
    query: []const u8 = "",
    items: []const Item = &.{},
    selected: usize = 0,
    accent: [3]u8 = .{ 201, 184, 255 },
};

pub const Rect = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,
};

pub const Layout = struct {
    search: Rect,
    magnifier: Rect,
    query: Rect,
    esc: Rect,
    results: Rect,
    rows: [VISIBLE_ROWS]Rect,
    tiles: [VISIBLE_ROWS]Rect,
    hint: Rect,
    visible_rows: usize,
    show_esc: bool,
};

extern "c" fn darth_text(font: *live.Font, pixels: ?[*]u32, stride: c_int, height: c_int, left: c_int, width: c_int, text: [*]const u8, len: c_int, color: u32) c_int;
extern "c" fn darth_blend(dst: *u32, color: u32, alpha: c_uint) void;
extern "c" fn darth_font_create() ?*live.Font;
extern "c" fn darth_font_destroy(font: ?*live.Font) void;

fn contains(r: Rect, x: i32, y: i32) bool {
    if (r.w == 0 or r.h == 0) return false;
    return x >= r.x and y >= r.y and
        x < r.x + @as(i32, @intCast(r.w)) and
        y < r.y + @as(i32, @intCast(r.h));
}

fn argb(rgb: [3]u8) u32 {
    return 0xff000000 | (@as(u32, rgb[0]) << 16) | (@as(u32, rgb[1]) << 8) | @as(u32, rgb[2]);
}

/// Clamp a selection index into 0..len-1; an empty list always selects 0.
pub fn clampSelected(selected: usize, len: usize) usize {
    if (len == 0) return 0;
    return @min(selected, len - 1);
}

/// Move the selection by delta (keyboard up/down) and clamp to the list.
pub fn moveSelection(selected: usize, len: usize, delta: i32) usize {
    if (len == 0) return 0;
    const current: i64 = @intCast(clampSelected(selected, len));
    const max: i64 = @intCast(len - 1);
    const next: i64 = current + @as(i64, delta);
    return @intCast(std.math.clamp(next, 0, max));
}

/// First item index visible in the six-row window. Scrolls just enough to keep
/// the selected row on screen; short lists never scroll.
pub fn windowStart(selected: usize, len: usize) usize {
    if (len <= VISIBLE_ROWS) return 0;
    const sel = clampSelected(selected, len);
    if (sel < VISIBLE_ROWS) return 0;
    return @min(sel - (VISIBLE_ROWS - 1), len - VISIBLE_ROWS);
}

pub fn layout(w: u32, h: u32, item_count: usize) Layout {
    _ = h;
    const content_w: u32 = if (w > MARGIN * 2) @min(w - MARGIN * 2, MAX_WIDTH) else w;
    const x0: i32 = @intCast((w - content_w) / 2);
    const search = Rect{ .x = x0, .y = 16, .w = content_w, .h = SEARCH_H };
    const magnifier = Rect{
        .x = search.x + 16,
        .y = search.y + @as(i32, @intCast((SEARCH_H - 16) / 2)),
        .w = 16,
        .h = 16,
    };
    const show_esc = content_w >= 160;
    const esc_w: u32 = if (show_esc) 38 else 0;
    const esc = Rect{
        .x = search.x + @as(i32, @intCast(search.w)) - 16 - @as(i32, @intCast(esc_w)),
        .y = search.y + 16,
        .w = esc_w,
        .h = 22,
    };
    const query_x = magnifier.x + 28;
    const query_right = if (show_esc)
        esc.x - 12
    else
        search.x + @as(i32, @intCast(search.w)) - 16;
    const query_w: u32 = if (query_right > query_x) @intCast(query_right - query_x) else 0;
    const query = Rect{ .x = query_x, .y = search.y, .w = query_w, .h = SEARCH_H };
    const row_count: usize = @min(@max(item_count, 1), VISIBLE_ROWS);
    const results_y = search.y + @as(i32, @intCast(SEARCH_H)) + @as(i32, @intCast(GAP));
    const results = Rect{
        .x = x0,
        .y = results_y,
        .w = content_w,
        .h = CARD_PAD * 2 + ROW_H * @as(u32, @intCast(row_count)),
    };
    var rows: [VISIBLE_ROWS]Rect = undefined;
    var tiles: [VISIBLE_ROWS]Rect = undefined;
    const row_w = content_w -| (CARD_PAD * 2);
    for (0..VISIBLE_ROWS) |i| {
        const ry = results.y + @as(i32, @intCast(CARD_PAD)) +
            @as(i32, @intCast(i)) * @as(i32, @intCast(ROW_H));
        rows[i] = Rect{ .x = results.x + @as(i32, @intCast(CARD_PAD)), .y = ry, .w = row_w, .h = ROW_H };
        tiles[i] = Rect{ .x = rows[i].x + 12, .y = ry + 9, .w = TILE, .h = TILE };
    }
    const hint = Rect{
        .x = x0,
        .y = results.y + @as(i32, @intCast(results.h)) + @as(i32, @intCast(GAP)),
        .w = content_w,
        .h = 16,
    };
    return .{
        .search = search,
        .magnifier = magnifier,
        .query = query,
        .esc = esc,
        .results = results,
        .rows = rows,
        .tiles = tiles,
        .hint = hint,
        .visible_rows = if (item_count > 0) @min(item_count, VISIBLE_ROWS) else 0,
        .show_esc = show_esc,
    };
}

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

fn strokeRound(c: *rect.Canvas, r: Rect, radius: u32, color: u32, alpha: u8) void {
    if (alpha == 0 or r.w < 3 or r.h < 3) return;
    const outer = Round.init(r, radius) orelse return;
    const inner_rect = Rect{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = r.h - 2 };
    const inner = Round.init(inner_rect, radius -| 1) orelse return;
    const b = clipped(r, c.w, c.h) orelse return;
    const cw: usize = c.w;
    var py: i32 = b.y0;
    while (py < b.y1) : (py += 1) {
        const fy = @as(f32, @floatFromInt(py)) + 0.5;
        const row_base = @as(usize, @intCast(py)) * cw;
        var px: i32 = b.x0;
        while (px < b.x1) : (px += 1) {
            const fx = @as(f32, @floatFromInt(px)) + 0.5;
            const cov = outer.coverage(fx, fy) -| inner.coverage(fx, fy);
            if (cov == 0) continue;
            const eff: u8 = @intCast((@as(u32, cov) * alpha + 127) / 255);
            if (eff == 0) continue;
            darth_blend(&c.ptr[row_base + @as(usize, @intCast(px))], color, eff);
        }
    }
}

// ---- Text and icon painter ---------------------------------------------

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

    fn left(self: Painter, r: Rect, value: []const u8, color: u32) void {
        self.at(r.x, r.y, r.w, r.h, value, color);
    }

    fn right(self: Painter, r: Rect, value: []const u8, color: u32) void {
        const mw = self.measure(value);
        if (mw <= 0) return;
        const mwu: u32 = @intCast(mw);
        if (mwu >= r.w) return self.left(r, value, color);
        self.at(r.x + @as(i32, @intCast(r.w - mwu)), r.y, mwu, r.h, value, color);
    }

    fn centered(self: Painter, r: Rect, value: []const u8, color: u32) void {
        const mw = self.measure(value);
        if (mw <= 0) return;
        const mwu: u32 = @intCast(mw);
        if (mwu >= r.w) return self.left(r, value, color);
        self.at(r.x + @as(i32, @intCast((r.w - mwu) / 2)), r.y, mwu, r.h, value, color);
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
        while (col < 16) : (col += 1) {
            if (row & (@as(u16, 0x8000) >> @as(u4, @intCast(col))) == 0) continue;
            const px = x + @as(i32, @intCast(col));
            if (px < 0 or px >= cw_i) continue;
            darth_blend(&p.canvas.ptr[base + @as(usize, @intCast(px))], color, 255);
        }
    }
}

const ic_search = [_]u16{
    0b0000000000000000,
    0b0000011111100000,
    0b0001100000011000,
    0b0010000000000100,
    0b0010000000000100,
    0b0010000000000100,
    0b0010000000000100,
    0b0010000000000100,
    0b0001100000011000,
    0b0000011111100000,
    0b0000000000110000,
    0b0000000000011000,
    0b0000000000001100,
    0b0000000000000110,
    0b0000000000000011,
    0b0000000000000000,
};

const tile_colors = [_]u32{
    0xff818cf8,
    0xffa78bfa,
    0xff60a5fa,
    0xff34d399,
    0xfffb7185,
    0xfffbbf24,
};

fn tileColor(name: []const u8) u32 {
    var hash: u32 = 2166136261;
    for (name) |b| {
        hash ^= b;
        hash *%= 16777619;
    }
    return tile_colors[@as(usize, hash) % tile_colors.len];
}

fn initialOf(name: []const u8) ?u8 {
    if (name.len == 0) return null;
    const c = name[0];
    if (c == ' ') return null;
    return if (c >= 'a' and c <= 'z') c - 32 else c;
}

// ---- Public draw and hit -----------------------------------------------

pub fn draw(canvas: *rect.Canvas, font: *live.Font, model: *const Model) void {
    if (canvas.w < 64 or canvas.h < 64) return;
    const l = layout(canvas.w, canvas.h, model.items.len);
    const p = Painter{ .canvas = canvas, .font = font };
    const accent = argb(model.accent);

    // Search row content: magnifier, query or placeholder, esc chip.
    drawIcon(p, l.magnifier.x, l.magnifier.y, ic_search[0..], secondary);
    if (model.query.len == 0) {
        p.left(l.query, "Search applications", muted);
    } else {
        p.left(l.query, model.query, primary);
    }
    if (l.show_esc) {
        fillRound(canvas, l.esc, 7, white, CHIP_ALPHA);
        p.centered(l.esc, "esc", secondary);
    }

    // Result rows.
    const total = model.items.len;
    const count = @min(total, VISIBLE_ROWS);
    if (count == 0) {
        const row = l.rows[0];
        const inner = Rect{
            .x = row.x + 12,
            .y = row.y,
            .w = row.w -| 24,
            .h = row.h,
        };
        p.left(inner, "No results", muted);
    } else {
        const sel = clampSelected(model.selected, total);
        const start = windowStart(model.selected, total);
        var slot: usize = 0;
        while (slot < count) : (slot += 1) {
            const item_index = start + slot;
            if (item_index >= total) break;
            const item = model.items[item_index];
            const row = l.rows[slot];
            const is_selected = item_index == sel;

            if (is_selected) {
                fillRound(canvas, row, 12, accent, SELECTED_TINT_ALPHA);
                strokeRound(canvas, row, 12, accent, SELECTED_EDGE_ALPHA);
                const bar = Rect{ .x = row.x + 3, .y = row.y + 13, .w = 3, .h = 22 };
                fillRound(canvas, bar, 2, accent, 255);
            }

            const tile = l.tiles[slot];
            fillRound(canvas, tile, 9, tileColor(item.name), 255);
            strokeRound(canvas, tile, 9, white, TILE_EDGE_ALPHA);
            if (initialOf(item.name)) |initial| {
                const buf = [_]u8{initial};
                p.centered(tile, &buf, white);
            }

            const text_x = tile.x + @as(i32, @intCast(TILE)) + 12;
            const text_right = row.x + @as(i32, @intCast(row.w)) - 12;
            const avail: u32 = if (text_right > text_x) @intCast(text_right - text_x) else 0;
            if (avail > 0) {
                var comment_w: u32 = 0;
                if (item.comment.len > 0) {
                    const mw = p.measure(item.comment);
                    const mwu: u32 = if (mw > 0) @intCast(mw) else 0;
                    comment_w = @min(mwu, avail / 2);
                }
                const gap: u32 = if (comment_w > 0) 12 else 0;
                const name_w = avail -| comment_w -| gap;
                if (name_w > 0) {
                    const name_rect = Rect{ .x = text_x, .y = row.y, .w = name_w, .h = row.h };
                    p.left(name_rect, item.name, if (is_selected) selected_text else primary);
                }
                if (comment_w > 0) {
                    const comment_rect = Rect{
                        .x = text_right - @as(i32, @intCast(comment_w)),
                        .y = row.y,
                        .w = comment_w,
                        .h = row.h,
                    };
                    p.right(comment_rect, item.comment, muted);
                }
            }
        }
    }

    // Footer hints.
    p.centered(l.hint, "↑↓ navigate  ↵ open  esc close", hint_text);
}

/// Return the visible row slot (0..VISIBLE_ROWS-1) under the pointer, or null.
/// Callers map the slot to an item with windowStart(selected, items.len).
pub fn hit(w: u32, h: u32, x: i32, y: i32) ?usize {
    if (w == 0 or h == 0) return null;
    if (x < 0 or y < 0 or x >= @as(i32, @intCast(w)) or y >= @as(i32, @intCast(h))) return null;
    const l = layout(w, h, VISIBLE_ROWS);
    for (0..VISIBLE_ROWS) |i| {
        if (contains(l.rows[i], x, y)) return i;
    }
    return null;
}

// ---- Tests -------------------------------------------------------------

const test_colors: [2]rect.Rgba = .{ .{ 15, 18, 27, 148 }, .{ 255, 255, 255, 26 } };
const test_sentinel: u32 = 0x40123456;
const TEST_W: u32 = 640;
const TEST_H: u32 = 420;

fn allocBuffer() ![]u32 {
    return std.testing.allocator.alloc(u32, TEST_W * TEST_H);
}

fn renderTest(font: *live.Font, buf: []u32, model: *const Model) !void {
    @memset(buf, test_sentinel);
    var canvas: rect.Canvas = .{};
    try canvas.init(buf, TEST_W, TEST_H, test_colors);
    defer canvas.deinit();
    draw(&canvas, font, model);
}

fn countChanged(buf: []const u32, r: Rect) usize {
    var n: usize = 0;
    const x0: usize = @intCast(@max(r.x, 0));
    const y0: usize = @intCast(@max(r.y, 0));
    const x1: usize = @intCast(@min(r.x + @as(i32, @intCast(r.w)), @as(i32, @intCast(TEST_W))));
    const y1: usize = @intCast(@min(r.y + @as(i32, @intCast(r.h)), @as(i32, @intCast(TEST_H))));
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            if (buf[y * TEST_W + x] != test_sentinel) n += 1;
        }
    }
    return n;
}

fn countDiff(a: []const u32, b: []const u32, r: Rect) usize {
    var n: usize = 0;
    const x0: usize = @intCast(@max(r.x, 0));
    const y0: usize = @intCast(@max(r.y, 0));
    const x1: usize = @intCast(@min(r.x + @as(i32, @intCast(r.w)), @as(i32, @intCast(TEST_W))));
    const y1: usize = @intCast(@min(r.y + @as(i32, @intCast(r.h)), @as(i32, @intCast(TEST_H))));
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            if (a[y * TEST_W + x] != b[y * TEST_W + x]) n += 1;
        }
    }
    return n;
}

fn expectOnlyInContent(buf: []const u32, l: Layout) !void {
    for (0..TEST_H) |y| {
        for (0..TEST_W) |x| {
            if (buf[y * TEST_W + x] == test_sentinel) continue;
            const px: i32 = @intCast(x);
            const py: i32 = @intCast(y);
            if (contains(l.search, px, py) or contains(l.results, px, py) or contains(l.hint, px, py)) continue;
            return error.PaintedOutsideContent;
        }
    }
}

test "launcher: moveSelection and clampSelected clamp empty and edge cases" {
    try std.testing.expectEqual(@as(usize, 0), clampSelected(0, 0));
    try std.testing.expectEqual(@as(usize, 0), clampSelected(9, 0));
    try std.testing.expectEqual(@as(usize, 0), clampSelected(0, 4));
    try std.testing.expectEqual(@as(usize, 3), clampSelected(3, 4));
    try std.testing.expectEqual(@as(usize, 3), clampSelected(7, 4));

    try std.testing.expectEqual(@as(usize, 0), moveSelection(0, 0, 1));
    try std.testing.expectEqual(@as(usize, 0), moveSelection(5, 0, -1));
    try std.testing.expectEqual(@as(usize, 1), moveSelection(0, 5, 1));
    try std.testing.expectEqual(@as(usize, 4), moveSelection(4, 5, 1));
    try std.testing.expectEqual(@as(usize, 0), moveSelection(0, 5, -1));
    try std.testing.expectEqual(@as(usize, 0), moveSelection(2, 5, -10));
    try std.testing.expectEqual(@as(usize, 4), moveSelection(2, 5, 10));
    try std.testing.expectEqual(@as(usize, 1), moveSelection(3, 3, -1));
    try std.testing.expectEqual(@as(usize, 0), moveSelection(1, 1, 1));
}

test "launcher: windowStart scrolls the six-row window to keep selection visible" {
    try std.testing.expectEqual(@as(usize, 0), windowStart(0, 0));
    try std.testing.expectEqual(@as(usize, 0), windowStart(3, 4));
    try std.testing.expectEqual(@as(usize, 0), windowStart(5, 10));
    try std.testing.expectEqual(@as(usize, 1), windowStart(6, 10));
    try std.testing.expectEqual(@as(usize, 4), windowStart(9, 10));
    try std.testing.expectEqual(@as(usize, 4), windowStart(99, 10));
    try std.testing.expectEqual(@as(usize, 0), windowStart(0, 6));
}

test "launcher: hit returns row slot centers and ignores points outside rows" {
    const l = layout(TEST_W, TEST_H, VISIBLE_ROWS);
    for (0..VISIBLE_ROWS) |i| {
        const r = l.rows[i];
        const cx = r.x + @as(i32, @intCast(r.w / 2));
        const cy = r.y + @as(i32, @intCast(r.h / 2));
        try std.testing.expectEqual(@as(?usize, i), hit(TEST_W, TEST_H, cx, cy));
    }
    try std.testing.expectEqual(@as(?usize, null), hit(TEST_W, TEST_H, l.search.x + 10, l.search.y + 10));
    try std.testing.expectEqual(@as(?usize, null), hit(TEST_W, TEST_H, 4, 4));
    try std.testing.expectEqual(@as(?usize, null), hit(TEST_W, TEST_H, 639, 419));
    try std.testing.expectEqual(@as(?usize, null), hit(TEST_W, TEST_H, -1, 100));
    try std.testing.expectEqual(@as(?usize, null), hit(TEST_W, TEST_H, 640, 100));
    try std.testing.expectEqual(@as(?usize, null), hit(0, 0, 0, 0));
}

test "launcher: draw paints search, results and selected row; selection moves highlight" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try allocBuffer();
    defer std.testing.allocator.free(buf);
    const buf2 = try allocBuffer();
    defer std.testing.allocator.free(buf2);

    const items = [_]Item{
        .{ .name = "foot", .comment = "Terminal emulator" },
        .{ .name = "kitty", .comment = "Terminal emulator" },
        .{ .name = "Darth Shell", .comment = "Design notes" },
        .{ .name = "Files", .comment = "File manager" },
    };
    var model = Model{ .query = "term", .items = items[0..], .selected = 0 };
    try renderTest(font, buf, &model);
    const l = layout(TEST_W, TEST_H, items.len);
    try std.testing.expect(countChanged(buf, l.search) > 0);
    try std.testing.expect(countChanged(buf, l.rows[0]) > 0);
    try std.testing.expect(countChanged(buf, l.rows[3]) > 0);
    try std.testing.expect(countChanged(buf, l.hint) > 0);
    try expectOnlyInContent(buf, l);

    // The 10px gap between the search card and results card stays empty.
    const gap_y0: usize = @intCast(l.search.y + @as(i32, @intCast(l.search.h)));
    const gap_y1: usize = @intCast(l.results.y);
    for (gap_y0..gap_y1) |y| {
        for (0..TEST_W) |x| {
            try std.testing.expectEqual(test_sentinel, buf[y * TEST_W + x]);
        }
    }

    model.selected = 2;
    try renderTest(font, buf2, &model);
    try std.testing.expect(countDiff(buf, buf2, l.rows[0]) > 0);
    try std.testing.expect(countDiff(buf, buf2, l.rows[2]) > 0);
    try std.testing.expectEqual(@as(usize, 0), countDiff(buf, buf2, l.rows[1]));
    try std.testing.expectEqual(@as(usize, 0), countDiff(buf, buf2, l.rows[3]));
}

test "launcher: draw scrolls the visible window and renders empty placeholder" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try allocBuffer();
    defer std.testing.allocator.free(buf);

    var items: [10]Item = undefined;
    const names = [_][]const u8{ "App 0", "App 1", "App 2", "App 3", "App 4", "App 5", "App 6", "App 7", "App 8", "App 9" };
    for (&items, 0..) |*item, i| item.* = .{ .name = names[i], .comment = "Utility" };
    const model = Model{ .items = items[0..], .selected = 8 };
    try renderTest(font, buf, &model);
    const l = layout(TEST_W, TEST_H, items.len);
    try std.testing.expectEqual(@as(usize, 6), l.visible_rows);
    try std.testing.expect(countChanged(buf, l.rows[0]) > 0);
    try std.testing.expect(countChanged(buf, l.rows[5]) > 0);
    try expectOnlyInContent(buf, l);

    const empty = Model{};
    try renderTest(font, buf, &empty);
    const el = layout(TEST_W, TEST_H, 0);
    try std.testing.expectEqual(@as(usize, 0), el.visible_rows);
    try std.testing.expect(countChanged(buf, el.rows[0]) > 0);
    try expectOnlyInContent(buf, el);
}

test "launcher: long query and item names clip inside search and results cards" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try allocBuffer();
    defer std.testing.allocator.free(buf);

    var long_query: [300]u8 = undefined;
    @memset(&long_query, 'W');
    var long_name: [200]u8 = undefined;
    @memset(&long_name, 'M');
    var long_comment: [300]u8 = undefined;
    @memset(&long_comment, 'C');
    const items = [_]Item{
        .{ .name = long_name[0..], .comment = long_comment[0..] },
        .{ .name = "A very long application name that should clip before the comment column", .comment = "And a comment that is also far too long for this row" },
        .{ .name = "Short", .comment = long_comment[0..] },
        .{ .name = "x", .comment = "" },
    };
    const model = Model{ .query = long_query[0..], .items = items[0..], .selected = 1 };
    try renderTest(font, buf, &model);
    const l = layout(TEST_W, TEST_H, items.len);
    try std.testing.expect(countChanged(buf, l.search) > 0);
    try std.testing.expect(countChanged(buf, l.rows[0]) > 0);
    try std.testing.expect(countChanged(buf, l.rows[1]) > 0);
    try expectOnlyInContent(buf, l);
}
