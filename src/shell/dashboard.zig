const std = @import("std");
const rect = @import("../render/rect.zig");
const live = @import("../services/live.zig");
const stats = @import("../services/stats.zig");

// Pure UI module for the 780x540 dashboard panel content. It draws on top of
// the panel glass painted by panel.zig and never owns the card background.
// All layout is computed once in Layout.init and shared by draw and hit.

const primary: u32 = 0xffeef0f6;
const secondary: u32 = 0xffc7cbd9;
const muted: u32 = 0xff85899a;
const alert: u32 = 0xffff9ca8;
const on_accent: u32 = 0xff1b1433;
const white: u32 = 0xffffffff;

const CARD_ALPHA: u8 = 14; // premultiplied white 5.5% over glass
const HAIRLINE_ALPHA: u8 = 14; // rgba(255,255,255,~14)
const ACCENT_FILL_ALPHA: u8 = 215;

const month_names = [_][]const u8{
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
};
const weekday_names = [7][]const u8{ "MO", "TU", "WE", "TH", "FR", "SA", "SU" };

pub const Stats = struct {
    cpu_pct: u32 = 0,
    ram_used_kb: u64 = 0,
    ram_total_kb: u64 = 0,
    disk_pct: u32 = 0,
    net_rx_bps: u64 = 0,
    net_tx_bps: u64 = 0,
};

pub const Notification = struct {
    id: u32,
    app: []const u8,
    summary: []const u8,
    body: []const u8,
    urgency: u8 = 1,
    age: []const u8 = "",
};

pub const Model = struct {
    clock: []const u8 = "",
    date: []const u8 = "",
    year: i32 = 2026,
    month: u8 = 12,
    today: u8 = 31,
    dnd: bool = false,
    wifi: bool = true,
    bluetooth: bool = true,
    volume: i32 = -2,
    stats: Stats = .{},
    notifications: []const Notification = &.{},
    accent: [3]u8 = .{ 201, 184, 255 },
};

pub const Action = union(enum) {
    none,
    close,
    dnd_toggle,
    dismiss: u32,
    prev_month,
    next_month,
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

fn contains(r: Rect, x: i32, y: i32) bool {
    if (r.w == 0 or r.h == 0) return false;
    return x >= r.x and y >= r.y and
        x < r.x + @as(i32, @intCast(r.w)) and
        y < r.y + @as(i32, @intCast(r.h));
}

fn argb(rgb: [3]u8) u32 {
    return 0xff000000 | (@as(u32, rgb[0]) << 16) | (@as(u32, rgb[1]) << 8) | @as(u32, rgb[2]);
}

const Scale = struct {
    w: u32,
    h: u32,

    fn x(self: Scale, v: i32) i32 {
        return @intCast(@divTrunc(@as(i64, v) * @as(i64, self.w) + 390, 780));
    }

    fn y(self: Scale, v: i32) i32 {
        return @intCast(@divTrunc(@as(i64, v) * @as(i64, self.h) + 270, 540));
    }

    fn wd(self: Scale, v: u32) u32 {
        return @max(1, @as(u32, @intCast(@divTrunc(@as(i64, v) * @as(i64, self.w) + 390, 780))));
    }

    fn ht(self: Scale, v: u32) u32 {
        return @max(1, @as(u32, @intCast(@divTrunc(@as(i64, v) * @as(i64, self.h) + 270, 540))));
    }

    fn rect(self: Scale, x0: i32, y0: i32, w0: u32, h0: u32) Rect {
        return .{ .x = self.x(x0), .y = self.y(y0), .w = self.wd(w0), .h = self.ht(h0) };
    }

    fn radius(self: Scale, design: u32) u32 {
        const denom: i64 = 780 * 540;
        const span: i64 = @min(@as(i64, self.w) * 540, @as(i64, self.h) * 780);
        const num: i64 = @as(i64, @intCast(design)) * span;
        return @max(1, @as(u32, @intCast(@divTrunc(num + @divTrunc(denom, 2), denom))));
    }
};

// Design coordinates (780x540):
//   left column  x=18..383   header 18..62, tiles 76..196, volume 210..236
//   right column x=397..762  calendar 18..220, stats 234..334,
//                            notifications header 348..376, rows 384..522
const Layout = struct {
    scale: Scale,
    radius: u32,
    clock: Rect,
    date: Rect,
    close: Rect,
    tiles: [8]Rect,
    volume_icon: Rect,
    volume_track: Rect,
    calendar: Rect,
    cal_title: Rect,
    prev: Rect,
    next: Rect,
    cal_weekday: Rect,
    cal_grid: Rect,
    cal_col_w: u32,
    cal_row_h: u32,
    cal_row_pitch: u32,
    stats: [4]Rect,
    notif_title: Rect,
    dnd_chip: Rect,
    notif_rows: [3]Rect,
    dismiss: [3]Rect,

    fn init(w: u32, h: u32) Layout {
        const s = Scale{ .w = w, .h = h };
        var l: Layout = undefined;
        l.scale = s;
        l.radius = s.radius(14);
        l.clock = s.rect(18, 18, 320, 26);
        l.date = s.rect(18, 43, 300, 17);
        l.close = s.rect(355, 18, 28, 28);
        for (0..8) |i| {
            const col: i32 = @intCast(i % 4);
            const row: i32 = @intCast(i / 4);
            l.tiles[i] = s.rect(18 + col * 93, 76 + row * 64, 85, 56);
        }
        l.volume_icon = s.rect(18, 215, 16, 16);
        l.volume_track = s.rect(44, 210, 339, 26);
        l.calendar = s.rect(397, 18, 365, 202);
        l.cal_title = s.rect(409, 26, 275, 26);
        l.prev = s.rect(692, 26, 26, 26);
        l.next = s.rect(724, 26, 26, 26);
        l.cal_weekday = s.rect(411, 56, 336, 14);
        l.cal_grid = s.rect(411, 72, 336, 142);
        l.cal_col_w = s.wd(48);
        l.cal_row_h = s.ht(22);
        l.cal_row_pitch = s.ht(24);
        l.stats[0] = s.rect(397, 234, 178, 46); // CPU
        l.stats[1] = s.rect(583, 234, 178, 46); // RAM
        l.stats[2] = s.rect(397, 288, 178, 46); // Disk
        l.stats[3] = s.rect(583, 288, 178, 46); // Net
        l.notif_title = s.rect(399, 348, 180, 28);
        l.dnd_chip = s.rect(686, 348, 76, 28);
        for (0..3) |i| {
            const y0: i32 = 384 + @as(i32, @intCast(i)) * 48;
            l.notif_rows[i] = s.rect(397, y0, 365, 42);
            l.dismiss[i] = s.rect(730, y0 + 7, 28, 28);
        }
        return l;
    }
};

// ---- Month grid ---------------------------------------------------------

fn isLeap(year: i32) bool {
    return (@mod(year, 4) == 0 and @mod(year, 100) != 0) or @mod(year, 400) == 0;
}

fn daysFromCivil(year: i32, month: u8, day: u8) i64 {
    const y: i64 = @as(i64, year) - (if (month <= 2) @as(i64, 1) else 0);
    const era: i64 = @divFloor(y, 400);
    const yoe: i64 = y - era * 400;
    const m: i64 = @intCast(month);
    const mp: i64 = if (m > 2) m - 3 else m + 9;
    const doy: i64 = @divFloor(153 * mp + 2, 5) + @as(i64, day) - 1;
    const doe: i64 = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

// Monday-first calendar grid: 7 columns, 6 rows, 0 = empty cell.
pub fn monthGrid(year: i32, month: u8) [42]u8 {
    var cells: [42]u8 = @splat(0);
    if (month < 1 or month > 12) return cells;
    const days: u8 = switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeap(year)) 29 else 28,
        else => return cells,
    };
    // 1970-01-01 was a Thursday; Monday = 0 means Thursday = 3.
    const first: u8 = @intCast(@mod(daysFromCivil(year, month, 1) + 3, 7));
    var d: u8 = 1;
    while (d <= days) : (d += 1) {
        cells[@as(usize, first) + @as(usize, d - 1)] = d;
    }
    return cells;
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

const ic_wifi = [_]u16{ 0x03c0, 0x1c38, 0x6006, 0x83c1, 0x1c38, 0x2004, 0x03c0, 0x0c30, 0, 0x0180, 0x0180 };
const ic_bt = [_]u16{ 0x0180, 0x01c0, 0x0160, 0x1930, 0x0d60, 0x07c0, 0x0380, 0x07c0, 0x0d60, 0x1930, 0x0160, 0x01c0, 0x0180 };
const ic_speaker = [_]u16{ 0x0300, 0x0704, 0x0d02, 0x790a, 0x4105, 0x4105, 0x790a, 0x0d02, 0x0704, 0x0300 };
const ic_silent = [_]u16{ 0x0300, 0x0700, 0x0d00, 0x7911, 0x410a, 0x4104, 0x790a, 0x0d11, 0x0700, 0x0300 };
const ic_moon = [_]u16{
    0b0000000000000000, 0b0000000000000000, 0b0000111000000000, 0b0001110000000000,
    0b0011110000000000, 0b0011110000000000, 0b0111110000000000, 0b0111111000000000,
    0b0111111000000000, 0b0111111100000000, 0b0011111111000000, 0b0011111111111000,
    0b0001111111110000, 0b0000111111100000, 0b0000000000000000, 0b0000000000000000,
};
const ic_night = [_]u16{
    0b0000000000000000, 0b0000000000000000, 0b0000011111100000, 0b0001100011111000,
    0b0001000011111000, 0b0010000011111100, 0b0010000011111100, 0b0010000011111100,
    0b0010000011111100, 0b0010000011111100, 0b0010000011111100, 0b0001000011111000,
    0b0001100011111000, 0b0000011111100000, 0b0000000000000000, 0b0000000000000000,
};
const ic_plane = [_]u16{
    0b0000000000000000, 0b0000000110000000, 0b0000000110000000, 0b0000001111000000,
    0b0000001111000000, 0b0000011111100000, 0b0111111111111110, 0b0111111111111110,
    0b0000011111100000, 0b0000001111000000, 0b0000001111000000, 0b0000000110000000,
    0b0000000110000000, 0b0000001001000000, 0b0000011111100000, 0b0000000000000000,
};
const ic_shot = [_]u16{
    0b0000000000000000, 0b0011110000111100, 0b0010000000000100, 0b0010000000000100,
    0b0010000000000100, 0b0000000000000000, 0b0000000110000000, 0b0000001111000000,
    0b0000001111000000, 0b0000000110000000, 0b0000000000000000, 0b0010000000000100,
    0b0010000000000100, 0b0011110000111100, 0b0000000000000000, 0b0000000000000000,
};
const ic_lock = [_]u16{
    0b0000000000000000, 0b0000011111100000, 0b0000110000110000, 0b0000110000110000,
    0b0000110000110000, 0b0001111111111000, 0b0011111111111100, 0b0011100000011100,
    0b0011100110011100, 0b0011100110011100, 0b0011100000011100, 0b0011111111111100,
    0b0011111111111100, 0b0001111111111000, 0b0000000000000000, 0b0000000000000000,
};
const ic_power = [_]u16{
    0b0000000000000000, 0b0000000110000000, 0b0000001111000000, 0b0000010110100000,
    0b0000100110010000, 0b0001000110001000, 0b0001000110001000, 0b0010000110000100,
    0b0010000000000100, 0b0010000000000100, 0b0001000000001000, 0b0001000000001000,
    0b0000100000010000, 0b0000010000100000, 0b0000001111000000, 0b0000000000000000,
};

// ---- Draw helpers ------------------------------------------------------

fn button(canvas: *rect.Canvas, p: Painter, r: Rect, rad: u32, glyph: []const u8, color: u32) void {
    fillRound(canvas, r, rad, white, 12);
    strokeRound(canvas, r, rad, white, HAIRLINE_ALPHA);
    p.centered(r, glyph, color);
}

fn drawVolume(canvas: *rect.Canvas, p: Painter, l: Layout, model: *const Model, accent: u32) void {
    const v = model.volume;
    const rows: []const u16 = if (v < 0) ic_silent[0..] else ic_speaker[0..];
    const icon_color: u32 = if (v == -2) muted else if (v == -1) alert else secondary;
    drawIcon(p, l.volume_icon.x, l.volume_icon.y, rows, icon_color);

    const t = l.volume_track;
    fillRound(canvas, t, l.scale.radius(10), white, 16);
    strokeRound(canvas, t, l.scale.radius(10), white, HAIRLINE_ALPHA);

    const inset_x = l.scale.wd(2);
    const inner_w = t.w -| (2 * inset_x);
    const inner_h = t.h -| 2;
    var fill_end: i32 = t.x;
    if (v >= 0 and inner_w > 0 and inner_h > 0) {
        const clamped: u32 = @intCast(std.math.clamp(v, 0, 100));
        const fw: u32 = inner_w * clamped / 100;
        if (fw > 0) {
            const fr = Rect{ .x = t.x + @as(i32, @intCast(inset_x)), .y = t.y + 1, .w = fw, .h = inner_h };
            fillRound(canvas, fr, l.scale.radius(8), accent, ACCENT_FILL_ALPHA);
            fill_end = fr.x + @as(i32, @intCast(fw));
        }
    }

    var val_buf: [24]u8 = undefined;
    var val: []const u8 = "";
    if (v == -2) {
        val = "Unavailable";
    } else if (v == -1) {
        val = "Muted";
    } else {
        val = std.fmt.bufPrint(&val_buf, "{d}%", .{std.math.clamp(v, 0, 100)}) catch "";
    }
    const inner = Rect{
        .x = t.x + @as(i32, @intCast(l.scale.wd(9))),
        .y = t.y,
        .w = t.w -| l.scale.wd(18),
        .h = t.h,
    };
    var color: u32 = if (v < 0) muted else primary;
    const mw = p.measure(val);
    if (mw > 0) {
        const mwu: u32 = @intCast(mw);
        if (mwu < inner.w) {
            const x = inner.x + @as(i32, @intCast(inner.w - mwu));
            if (v >= 0 and fill_end > x) color = on_accent;
            p.at(x, inner.y, mwu, inner.h, val, color);
        } else {
            p.left(inner, val, color);
        }
    }
}

fn drawCalendar(canvas: *rect.Canvas, p: Painter, l: Layout, model: *const Model, accent: u32) void {
    const cw_i: i32 = @intCast(l.cal_col_w);
    for (0..7) |col| {
        const wr = Rect{
            .x = l.cal_grid.x + @as(i32, @intCast(col)) * cw_i,
            .y = l.cal_weekday.y,
            .w = l.cal_col_w,
            .h = l.cal_weekday.h,
        };
        p.centered(wr, weekday_names[col], muted);
    }
    const grid = monthGrid(model.year, model.month);
    for (grid, 0..) |day, idx| {
        if (day == 0) continue;
        const col = idx % 7;
        const row = idx / 7;
        const cell = Rect{
            .x = l.cal_grid.x + @as(i32, @intCast(col)) * cw_i,
            .y = l.cal_grid.y + @as(i32, @intCast(row)) * @as(i32, @intCast(l.cal_row_pitch)),
            .w = l.cal_col_w,
            .h = l.cal_row_h,
        };
        var num_buf: [3]u8 = undefined;
        const num = std.fmt.bufPrint(&num_buf, "{d}", .{day}) catch continue;
        if (day == model.today) {
            const inset = l.scale.wd(2);
            const pill = Rect{
                .x = cell.x + @as(i32, @intCast(inset)),
                .y = cell.y,
                .w = cell.w -| (2 * inset),
                .h = cell.h,
            };
            fillRound(canvas, pill, l.scale.radius(8), accent, ACCENT_FILL_ALPHA);
            p.centered(cell, num, on_accent);
        } else {
            p.centered(cell, num, secondary);
        }
    }
}

fn drawStats(canvas: *rect.Canvas, p: Painter, l: Layout, model: *const Model, accent: u32) void {
    const labels = [4][]const u8{ "CPU", "RAM", "Disk", "Net" };
    var bufs: [4][64]u8 = undefined;
    var values = [4][]const u8{ "", "", "", "" };
    values[0] = stats.fmtPercent(model.stats.cpu_pct, &bufs[0]);
    values[1] = stats.fmtRam(model.stats.ram_used_kb, model.stats.ram_total_kb, &bufs[1]);
    values[2] = stats.fmtPercent(model.stats.disk_pct, &bufs[2]);
    var rate_buf: [48]u8 = undefined;
    const rate = stats.fmtRate(model.stats.net_rx_bps, &rate_buf);
    values[3] = std.fmt.bufPrint(&bufs[3], "\u{2193} {s}", .{rate}) catch "";

    const ram_pct: u32 = if (model.stats.ram_total_kb == 0) 0 else @intCast(@min(@as(u128, 100), (@as(u128, model.stats.ram_used_kb) * 100) / @as(u128, model.stats.ram_total_kb)));
    const net_pct: u32 = @intCast(@min(@as(u128, 100), (@as(u128, model.stats.net_rx_bps) * 100) / @as(u128, 5 * 1024 * 1024)));
    const fracs = [4]u32{ @min(model.stats.cpu_pct, 100), ram_pct, @min(model.stats.disk_pct, 100), net_pct };

    for (l.stats, 0..) |r, i| {
        fillRound(canvas, r, l.radius, white, CARD_ALPHA);
        strokeRound(canvas, r, l.radius, white, HAIRLINE_ALPHA);
        const pad = l.scale.wd(10);
        const head = Rect{
            .x = r.x + @as(i32, @intCast(pad)),
            .y = r.y + @as(i32, @intCast(l.scale.ht(6))),
            .w = r.w -| (2 * pad),
            .h = l.scale.ht(16),
        };
        p.left(head, labels[i], muted);
        p.right(head, values[i], primary);

        const bar_h = l.scale.ht(4);
        const bar_y = r.y + @as(i32, @intCast(r.h)) - @as(i32, @intCast(l.scale.ht(10))) - @as(i32, @intCast(bar_h));
        const bar = Rect{ .x = r.x + @as(i32, @intCast(pad)), .y = bar_y, .w = r.w -| (2 * pad), .h = bar_h };
        fillRound(canvas, bar, l.scale.radius(2), white, 20);
        const fw: u32 = @intCast((@as(u64, bar.w) * @as(u64, fracs[i])) / 100);
        if (fw > 0) {
            const fr = Rect{ .x = bar.x, .y = bar.y, .w = fw, .h = bar.h };
            fillRound(canvas, fr, l.scale.radius(2), accent, ACCENT_FILL_ALPHA);
        }
    }
}

fn drawNotifications(canvas: *rect.Canvas, p: Painter, l: Layout, model: *const Model, accent: u32) void {
    p.left(l.notif_title, "Notifications", primary);
    if (model.notifications.len > 3) {
        var buf: [24]u8 = undefined;
        const more = std.fmt.bufPrint(&buf, "+{d} more", .{model.notifications.len - 3}) catch "";
        const avail_w = @max(0, l.dnd_chip.x - @as(i32, @intCast(l.scale.wd(8))) - l.notif_title.x);
        const avail = Rect{
            .x = l.notif_title.x,
            .y = l.notif_title.y,
            .w = @intCast(avail_w),
            .h = l.notif_title.h,
        };
        p.right(avail, more, muted);
    }

    const chip_radius = l.scale.radius(9);
    if (model.dnd) {
        fillRound(canvas, l.dnd_chip, chip_radius, accent, ACCENT_FILL_ALPHA);
    } else {
        fillRound(canvas, l.dnd_chip, chip_radius, white, CARD_ALPHA);
        strokeRound(canvas, l.dnd_chip, chip_radius, white, HAIRLINE_ALPHA);
    }
    p.centered(l.dnd_chip, if (model.dnd) "DND on" else "DND off", if (model.dnd) on_accent else secondary);

    const pad = l.scale.wd(12);
    if (model.notifications.len == 0) {
        const r = l.notif_rows[0];
        fillRound(canvas, r, l.radius, white, CARD_ALPHA);
        strokeRound(canvas, r, l.radius, white, HAIRLINE_ALPHA);
        const inner = Rect{
            .x = r.x + @as(i32, @intCast(pad)),
            .y = r.y,
            .w = r.w -| (2 * pad),
            .h = r.h,
        };
        p.left(inner, "No notifications", muted);
        return;
    }

    const count = @min(model.notifications.len, 3);
    for (model.notifications[0..count], 0..) |n, i| {
        const r = l.notif_rows[i];
        fillRound(canvas, r, l.radius, white, CARD_ALPHA);
        strokeRound(canvas, r, l.radius, white, HAIRLINE_ALPHA);

        const dot_w = l.scale.wd(8);
        const dot_h = l.scale.ht(8);
        const dot = Rect{
            .x = r.x + @as(i32, @intCast(l.scale.wd(12))),
            .y = r.y + @as(i32, @intCast((r.h -| dot_h) / 2)),
            .w = dot_w,
            .h = dot_h,
        };
        const dot_color: u32 = if (n.urgency >= 2) alert else if (n.urgency == 0) muted else accent;
        fillRound(canvas, dot, l.scale.radius(4), dot_color, 255);

        const dr = l.dismiss[i];
        fillRound(canvas, dr, l.scale.radius(8), white, 12);
        strokeRound(canvas, dr, l.scale.radius(8), white, HAIRLINE_ALPHA);
        p.centered(dr, "\u{00d7}", secondary);

        const text_x = r.x + @as(i32, @intCast(l.scale.wd(28)));
        var text_right = dr.x - @as(i32, @intCast(l.scale.wd(6)));
        if (n.age.len > 0) {
            const mw = p.measure(n.age);
            if (mw > 0) {
                const room: u32 = @intCast(@max(0, text_right - text_x));
                const aw: u32 = @min(@as(u32, @intCast(mw)), room / 2);
                if (aw > 0) {
                    const ar = Rect{
                        .x = text_right - @as(i32, @intCast(aw)),
                        .y = r.y,
                        .w = aw,
                        .h = r.h,
                    };
                    p.left(ar, n.age, muted);
                    text_right = ar.x - @as(i32, @intCast(l.scale.wd(6)));
                }
            }
        }
        const text_w: u32 = @intCast(@max(0, text_right - text_x));
        if (text_w > 0) {
            const line1 = Rect{ .x = text_x, .y = r.y + @as(i32, @intCast(l.scale.ht(5))), .w = text_w, .h = l.scale.ht(16) };
            const line2 = Rect{ .x = text_x, .y = r.y + @as(i32, @intCast(l.scale.ht(21))), .w = text_w, .h = l.scale.ht(16) };
            p.left(line1, n.app, primary);
            const second: []const u8 = if (n.summary.len > 0) n.summary else n.body;
            p.left(line2, second, secondary);
        }
    }
}

// ---- Public draw and hit -----------------------------------------------

pub fn draw(canvas: *rect.Canvas, font: *live.Font, model: *const Model) void {
    if (canvas.w < 8 or canvas.h < 8) return;
    const l = Layout.init(canvas.w, canvas.h);
    const p = Painter{ .canvas = canvas, .font = font };
    const accent = argb(model.accent);
    const rad = l.radius;

    // Header: clock, date and close.
    p.left(l.clock, model.clock, primary);
    p.left(l.date, model.date, secondary);
    button(canvas, p, l.close, l.scale.radius(9), "\u{00d7}", secondary);

    // Quick tiles 4x2.
    const tile_labels = [8][]const u8{ "Wi-Fi", "Bluetooth", "DND", "Night", "Airplane", "Shot", "Lock", "Power" };
    const tile_icons = [8][]const u16{
        ic_wifi[0..], ic_bt[0..], ic_moon[0..], ic_night[0..],
        ic_plane[0..], ic_shot[0..], ic_lock[0..], ic_power[0..],
    };
    const tile_on = [8]bool{ model.wifi, model.bluetooth, model.dnd, false, false, false, false, false };
    for (0..8) |i| {
        const r = l.tiles[i];
        const col: i32 = @intCast(i % 4);
        const row: i32 = @intCast(i / 4);
        const dx: i32 = 18 + col * 93;
        const dy: i32 = 76 + row * 64;
        const danger = i == 7;
        if (tile_on[i]) {
            fillRound(canvas, r, rad, accent, ACCENT_FILL_ALPHA);
        } else if (danger) {
            fillRound(canvas, r, rad, alert, 26);
            strokeRound(canvas, r, rad, alert, 40);
        } else {
            fillRound(canvas, r, rad, white, CARD_ALPHA);
            strokeRound(canvas, r, rad, white, HAIRLINE_ALPHA);
        }
        const icon_color: u32 = if (tile_on[i]) on_accent else if (danger) alert else secondary;
        const label_color: u32 = if (tile_on[i]) on_accent else if (danger) alert else primary;
        drawIcon(p, l.scale.x(dx + 9), l.scale.y(dy + 7), tile_icons[i], icon_color);
        const label_rect = l.scale.rect(dx + 8, dy + 33, 69, 16);
        p.left(label_rect, tile_labels[i], label_color);
    }

    // Volume row.
    drawVolume(canvas, p, l, model, accent);

    // Calendar card.
    fillRound(canvas, l.calendar, rad, white, CARD_ALPHA);
    strokeRound(canvas, l.calendar, rad, white, HAIRLINE_ALPHA);
    var title_buf: [32]u8 = undefined;
    const title: []const u8 = if (model.month >= 1 and model.month <= 12)
        std.fmt.bufPrint(&title_buf, "{s} {d}", .{ month_names[model.month - 1], model.year }) catch ""
    else
        "Calendar";
    p.left(l.cal_title, title, primary);
    const btn_rad = l.scale.radius(9);
    button(canvas, p, l.prev, btn_rad, "<", secondary);
    button(canvas, p, l.next, btn_rad, ">", secondary);
    drawCalendar(canvas, p, l, model, accent);

    // Stats 2x2.
    drawStats(canvas, p, l, model, accent);

    // Notifications header + rows.
    drawNotifications(canvas, p, l, model, accent);
}

pub fn hit(w: u32, h: u32, x: i32, y: i32) Action {
    if (w == 0 or h == 0) return .none;
    if (x < 0 or y < 0 or x >= @as(i32, @intCast(w)) or y >= @as(i32, @intCast(h))) return .none;
    const l = Layout.init(w, h);
    if (contains(l.close, x, y)) return .close;
    if (contains(l.tiles[2], x, y)) return .dnd_toggle;
    if (contains(l.dnd_chip, x, y)) return .dnd_toggle;
    if (contains(l.prev, x, y)) return .prev_month;
    if (contains(l.next, x, y)) return .next_month;
    for (l.dismiss, 0..) |r, i| {
        if (contains(r, x, y)) return .{ .dismiss = @intCast(i) };
    }
    return .none;
}

/// `hit` has no model argument, so a `.dismiss` payload is the visible row slot
/// (0..2). Callers resolve that slot to the notification id with this helper
/// before calling notify.dismiss().
pub fn dismissId(model: *const Model, action: Action) ?u32 {
    const slot = switch (action) {
        .dismiss => |s| s,
        else => return null,
    };
    if (slot >= 3 or @as(usize, slot) >= model.notifications.len) return null;
    return model.notifications[@as(usize, slot)].id;
}

// ---- Tests -------------------------------------------------------------

fn allocBuffer() ![]u32 {
    const buf = try std.testing.allocator.alloc(u32, 780 * 540);
    return buf;
}

const test_colors: [2]rect.Rgba = .{ .{ 15, 18, 27, 148 }, .{ 255, 255, 255, 26 } };
const test_sentinel: u32 = 0x40123456;

fn renderTest(font: *live.Font, buf: []u32, model: *const Model) !void {
    @memset(buf, test_sentinel);
    var canvas: rect.Canvas = .{};
    try canvas.init(buf, 780, 540, test_colors);
    defer canvas.deinit();
    draw(&canvas, font, model);
}

fn countChanged(buf: []const u32, r: Rect, sentinel: u32) usize {
    var n: usize = 0;
    const x0: usize = @intCast(@max(r.x, 0));
    const y0: usize = @intCast(@max(r.y, 0));
    const x1: usize = @intCast(@min(r.x + @as(i32, @intCast(r.w)), 780));
    const y1: usize = @intCast(@min(r.y + @as(i32, @intCast(r.h)), 540));
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            if (buf[y * 780 + x] != sentinel) n += 1;
        }
    }
    return n;
}

fn expectOnlyInColumns(buf: []const u32, sentinel: u32) !void {
    for (0..540) |y| {
        for (0..780) |x| {
            if (buf[y * 780 + x] == sentinel) continue;
            const inside_left = x >= 18 and x < 383 and y >= 18 and y < 236;
            const inside_right = x >= 397 and x < 762 and y >= 18 and y < 522;
            if (!inside_left and !inside_right) return error.PaintedOutsideContent;
        }
    }
}

fn expectBandEmpty(buf: []const u32, x0: usize, x1: usize, y0: usize, y1: usize, sentinel: u32) !void {
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            try std.testing.expectEqual(sentinel, buf[y * 780 + x]);
        }
    }
}

fn center(r: Rect) [2]i32 {
    return .{ r.x + @as(i32, @intCast(r.w / 2)), r.y + @as(i32, @intCast(r.h / 2)) };
}

fn expectAction(expected: Action, actual: Action) !void {
    try std.testing.expectEqual(std.meta.activeTag(expected), std.meta.activeTag(actual));
    switch (expected) {
        .dismiss => |slot| try std.testing.expectEqual(slot, actual.dismiss),
        else => {},
    }
}

test "monthGrid: December 2026 starts Tuesday with 31 days" {
    const g = monthGrid(2026, 12);
    try std.testing.expectEqual(@as(u8, 0), g[0]);
    try std.testing.expectEqual(@as(u8, 1), g[1]);
    try std.testing.expectEqual(@as(u8, 31), g[31]);
    try std.testing.expectEqual(@as(u8, 0), g[32]);
    var n: usize = 0;
    for (g) |v| {
        if (v != 0) n += 1;
    }
    try std.testing.expectEqual(@as(usize, 31), n);
}

test "monthGrid: February leap and common years" {
    const feb24 = monthGrid(2024, 2);
    try std.testing.expectEqual(@as(u8, 29), feb24[31]);
    try std.testing.expectEqual(@as(u8, 0), feb24[32]);
    var n24: usize = 0;
    for (feb24) |v| {
        if (v != 0) n24 += 1;
    }
    try std.testing.expectEqual(@as(usize, 29), n24);

    const feb26 = monthGrid(2026, 2);
    try std.testing.expectEqual(@as(u8, 28), feb26[33]);
    try std.testing.expectEqual(@as(u8, 0), feb26[34]);
    var n26: usize = 0;
    for (feb26) |v| {
        if (v != 0) n26 += 1;
    }
    try std.testing.expectEqual(@as(usize, 28), n26);
}

test "monthGrid: January 2026 starts Thursday" {
    const g = monthGrid(2026, 1);
    try std.testing.expectEqual(@as(u8, 0), g[2]);
    try std.testing.expectEqual(@as(u8, 1), g[3]);
    try std.testing.expectEqual(@as(u8, 31), g[33]);
}

test "monthGrid: invalid months return zeros" {
    for ([_]u8{ 0, 13, 99, 255 }) |m| {
        const g = monthGrid(2026, m);
        for (g) |v| try std.testing.expectEqual(@as(u8, 0), v);
    }
}

test "hit maps controls to actions using the shared layout" {
    const l = Layout.init(780, 540);
    try std.testing.expectEqual(@as(i32, 686), l.dnd_chip.x);
    try std.testing.expectEqual(@as(i32, 348), l.dnd_chip.y);
    try std.testing.expectEqual(@as(u32, 76), l.dnd_chip.w);
    try std.testing.expectEqual(@as(u32, 28), l.dnd_chip.h);

    const close_c = center(l.close);
    try expectAction(.close, hit(780, 540, close_c[0], close_c[1]));

    const dnd_tile = center(l.tiles[2]);
    try expectAction(.dnd_toggle, hit(780, 540, dnd_tile[0], dnd_tile[1]));
    const chip = center(l.dnd_chip);
    try expectAction(.dnd_toggle, hit(780, 540, chip[0], chip[1]));

    const wifi_tile = center(l.tiles[0]);
    try expectAction(.none, hit(780, 540, wifi_tile[0], wifi_tile[1]));

    const prev_c = center(l.prev);
    try expectAction(.prev_month, hit(780, 540, prev_c[0], prev_c[1]));
    const next_c = center(l.next);
    try expectAction(.next_month, hit(780, 540, next_c[0], next_c[1]));

    for (0..3) |i| {
        const d = center(l.dismiss[i]);
        try expectAction(.{ .dismiss = @intCast(i) }, hit(780, 540, d[0], d[1]));
    }

    // Empty background inside the left column and in the column gap.
    try expectAction(.none, hit(780, 540, 200, 400));
    try expectAction(.none, hit(780, 540, 390, 300));
    try expectAction(.none, hit(780, 540, 10, 10));

    // Out of bounds.
    try expectAction(.none, hit(780, 540, -1, 10));
    try expectAction(.none, hit(780, 540, 780, 10));
    try expectAction(.none, hit(780, 540, 10, 540));
    try expectAction(.none, hit(780, 540, 10, -1));
    try expectAction(.none, hit(0, 0, 0, 0));
}

test "hit scales with the canvas size" {
    const l = Layout.init(390, 270);
    const close_c = center(l.close);
    try expectAction(.close, hit(390, 270, close_c[0], close_c[1]));
    const chip = center(l.dnd_chip);
    try expectAction(.dnd_toggle, hit(390, 270, chip[0], chip[1]));
    const d = center(l.dismiss[1]);
    try expectAction(.{ .dismiss = 1 }, hit(390, 270, d[0], d[1]));
    try expectAction(.none, hit(390, 270, 390, 10));
    try expectAction(.none, hit(390, 270, 195, 135));
}

test "dismissId resolves the hit slot to the notification id" {
    const notes = [_]Notification{
        .{ .id = 7, .app = "A", .summary = "s", .body = "" },
        .{ .id = 8, .app = "B", .summary = "s", .body = "" },
        .{ .id = 9, .app = "C", .summary = "s", .body = "" },
    };
    const model = Model{ .notifications = notes[0..] };
    try std.testing.expectEqual(@as(?u32, 7), dismissId(&model, .{ .dismiss = 0 }));
    try std.testing.expectEqual(@as(?u32, 8), dismissId(&model, .{ .dismiss = 1 }));
    try std.testing.expectEqual(@as(?u32, 9), dismissId(&model, .{ .dismiss = 2 }));
    try std.testing.expectEqual(@as(?u32, null), dismissId(&model, .{ .dismiss = 3 }));
    try std.testing.expectEqual(@as(?u32, null), dismissId(&model, .close));
}

test "draw paints every section inside the panel columns" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try allocBuffer();
    defer std.testing.allocator.free(buf);

    const notes = [_]Notification{
        .{ .id = 7, .app = "Discord", .summary = "Alex: meeting starts at 10, ok?", .body = "ignored", .urgency = 1, .age = "2m" },
        .{ .id = 8, .app = "Darth Shell", .summary = "Build finished \u{00b7} 0 errors", .body = "", .urgency = 2, .age = "5m" },
        .{ .id = 9, .app = "Calendar", .summary = "", .body = "Operating Systems lecture \u{00b7} 08:00", .urgency = 0, .age = "1h" },
    };
    const model = Model{
        .clock = "23:40",
        .date = "Thu \u{00b7} 31 Dec",
        .year = 2026,
        .month = 12,
        .today = 31,
        .dnd = true,
        .wifi = true,
        .bluetooth = false,
        .volume = 42,
        .stats = .{ .cpu_pct = 18, .ram_used_kb = 4404019, .ram_total_kb = 16777216, .disk_pct = 54, .net_rx_bps = 2202010, .net_tx_bps = 1024 },
        .notifications = notes[0..],
    };
    try renderTest(font, buf, &model);

    const l = Layout.init(780, 540);
    try std.testing.expect(countChanged(buf, .{ .x = 18, .y = 18, .w = 365, .h = 44 }, test_sentinel) > 0); // header
    try std.testing.expect(countChanged(buf, .{ .x = 18, .y = 76, .w = 365, .h = 120 }, test_sentinel) > 0); // tiles
    try std.testing.expect(countChanged(buf, l.volume_track, test_sentinel) > 0);
    try std.testing.expect(countChanged(buf, l.calendar, test_sentinel) > 0);
    try std.testing.expect(countChanged(buf, .{ .x = 397, .y = 234, .w = 365, .h = 100 }, test_sentinel) > 0); // stats
    try std.testing.expect(countChanged(buf, .{ .x = 397, .y = 348, .w = 365, .h = 174 }, test_sentinel) > 0); // notifications

    // Background corners and panel margins stay untouched.
    try std.testing.expectEqual(test_sentinel, buf[0]);
    try std.testing.expectEqual(test_sentinel, buf[779]);
    try std.testing.expectEqual(test_sentinel, buf[539 * 780]);
    try std.testing.expectEqual(test_sentinel, buf[539 * 780 + 779]);
    try expectOnlyInColumns(buf, test_sentinel);
}

test "draw handles empty notifications and unavailable or muted volume" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try allocBuffer();
    defer std.testing.allocator.free(buf);
    const l = Layout.init(780, 540);

    var model = Model{ .clock = "09:05", .date = "Mon \u{00b7} 01 Jan", .year = 2026, .month = 1, .today = 1, .volume = -2, .notifications = &.{} };
    try renderTest(font, buf, &model);
    try std.testing.expect(countChanged(buf, l.notif_rows[0], test_sentinel) > 0);
    try std.testing.expect(countChanged(buf, l.volume_track, test_sentinel) > 0);
    try expectOnlyInColumns(buf, test_sentinel);

    model.volume = -1;
    try renderTest(font, buf, &model);
    try std.testing.expect(countChanged(buf, l.volume_track, test_sentinel) > 0);
    try expectOnlyInColumns(buf, test_sentinel);

    model.volume = 0;
    try renderTest(font, buf, &model);
    try expectOnlyInColumns(buf, test_sentinel);
}

test "long notification strings clip inside their cards" {
    const font = darth_font_create() orelse return error.SkipZigTest;
    defer darth_font_destroy(font);
    const buf = try allocBuffer();
    defer std.testing.allocator.free(buf);

    var long_text: [400]u8 = undefined;
    @memset(&long_text, 'W');
    var long_age: [40]u8 = @splat('9');
    var notes: [5]Notification = undefined;
    for (&notes, 0..) |*n, i| {
        n.* = .{
            .id = @intCast(i + 1),
            .app = long_text[0..120],
            .summary = long_text[0..300],
            .body = long_text[0..],
            .urgency = @intCast(i % 3),
            .age = long_age[0..],
        };
    }
    const model = Model{
        .clock = "23:59",
        .date = "Thu \u{00b7} 31 Dec",
        .year = 2026,
        .month = 12,
        .today = 31,
        .dnd = false,
        .volume = 100,
        .stats = .{ .cpu_pct = 100, .ram_used_kb = 16777216, .ram_total_kb = 16777216, .disk_pct = 100, .net_rx_bps = 100 * 1024 * 1024 },
        .notifications = notes[0..],
    };
    try renderTest(font, buf, &model);

    const l = Layout.init(780, 540);
    try std.testing.expect(countChanged(buf, l.notif_rows[0], test_sentinel) > 0);
    try std.testing.expect(countChanged(buf, l.notif_rows[1], test_sentinel) > 0);
    try std.testing.expect(countChanged(buf, l.notif_rows[2], test_sentinel) > 0);
    try expectOnlyInColumns(buf, test_sentinel);
    // The 6px gaps between notification rows stay untouched.
    try expectBandEmpty(buf, 397, 762, 426, 432, test_sentinel);
    try expectBandEmpty(buf, 397, 762, 474, 480, test_sentinel);
    // The gap between columns and the outer margins stay untouched.
    try expectBandEmpty(buf, 383, 397, 0, 540, test_sentinel);
    try expectBandEmpty(buf, 0, 18, 0, 540, test_sentinel);
    try expectBandEmpty(buf, 762, 780, 0, 540, test_sentinel);
}
