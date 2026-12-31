const std = @import("std");
const rect = @import("../render/rect.zig");
const layout = @import("layout.zig");
const mango = @import("../adapters/mango.zig");
const live = @import("../services/live.zig");
const bar = @import("bar.zig");

const primary: u32 = 0xffeef0f6;
const secondary: u32 = 0xffc7cbd9;
const accent: u32 = bar.ACCENT_ARGB;
const muted: u32 = 0xff85899a;
const alert: u32 = 0xffff9ca8;

extern "c" fn darth_text(font: *live.Font, pixels: ?[*]u32, stride: c_int, height: c_int, left: c_int, width: c_int, text: [*]const u8, len: c_int, color: u32) c_int;
extern "c" fn darth_blend(dst: *u32, color: u32, alpha: c_uint) void;

const Painter = struct {
    canvas: *rect.Canvas,
    font: *live.Font,

    fn text(self: Painter, x: u32, width: u32, value: []const u8, color: u32) u32 {
        const pixels = if (x == 0) null else self.canvas.pixels().ptr;
        return @intCast(darth_text(self.font, pixels, @intCast(self.canvas.w), @intCast(self.canvas.h), @intCast(x), @intCast(width), value.ptr, @intCast(@min(value.len, 512)), color));
    }

    fn measure(self: Painter, value: []const u8) u32 {
        return self.text(0, self.canvas.w, value, primary);
    }

    fn pixel(self: Painter, x: u32, y: u32, color: u32, alpha: u8) void {
        if (x < self.canvas.w and y < self.canvas.h) darth_blend(&self.canvas.pixels()[y * self.canvas.w + x], color, alpha);
    }

    fn pill(self: Painter, x: u32, width: u32, color: u32) void {
        const top = self.canvas.h / 2 - 4;
        for (0..8) |row| {
            const dy = @as(f32, @floatFromInt(row)) - 3.5;
            for (0..width) |col| {
                const dx = @max(@abs(@as(f32, @floatFromInt(col)) + 0.5 - @as(f32, @floatFromInt(width)) / 2) - @as(f32, @floatFromInt(width - 8)) / 2, 0);
                const coverage = std.math.clamp(4.5 - @sqrt(dx * dx + dy * dy), 0, 1);
                self.pixel(x + @as(u32, @intCast(col)), top + @as(u32, @intCast(row)), color, @intFromFloat(coverage * 255));
            }
        }
    }

    fn icon(self: Painter, x: u32, rows: []const u16, color: u32) void {
        const y = (self.canvas.h - @as(u32, @intCast(rows.len))) / 2;
        for (rows, 0..) |row, i| {
            for (0..16) |col| {
                if (row & (@as(u16, 0x8000) >> @intCast(col)) != 0)
                    self.pixel(x + @as(u32, @intCast(col)), y + @as(u32, @intCast(i)), color, 255);
            }
        }
    }
};

const window = [_]u16{ 0x7ffe, 0xc003, 0xffff, 0xc003, 0xc003, 0xc003, 0xc003, 0xc003, 0xc003, 0x7ffe };
const wifi = [_]u16{ 0x03c0, 0x1c38, 0x6006, 0x83c1, 0x1c38, 0x2004, 0x03c0, 0x0c30, 0, 0x0180, 0x0180 };
const wired = [_]u16{ 0x7ffe, 0x4002, 0x4002, 0x4002, 0x4002, 0x4002, 0x7ffe, 0x0180, 0x0180, 0x0ff0 };
const bluetooth = [_]u16{ 0x0180, 0x01c0, 0x0160, 0x1930, 0x0d60, 0x07c0, 0x0380, 0x07c0, 0x0d60, 0x1930, 0x0160, 0x01c0, 0x0180 };
const speaker = [_]u16{ 0x0300, 0x0704, 0x0d02, 0x790a, 0x4105, 0x4105, 0x790a, 0x0d02, 0x0704, 0x0300 };
const silent = [_]u16{ 0x0300, 0x0700, 0x0d00, 0x7911, 0x410a, 0x4104, 0x790a, 0x0d11, 0x0700, 0x0300 };
const battery = [_]u16{ 0x7ff8, 0x8004, 0x8004, 0x8007, 0x8007, 0x8004, 0x8004, 0x7ff8 };

fn title(p: Painter, area: layout.Island, monitor: ?mango.Monitor) void {
    if (area.w < 54) return;
    var label: []const u8 = "Desktop";
    var color = secondary;
    if (monitor) |output| {
        if (output.active_client) |client| {
            label = client.title orelse "";
            if (label.len == 0) label = client.appid orelse "Desktop";
            color = primary;
        }
    }
    p.icon(area.x + 14, &window, accent);
    _ = p.text(area.x + 40, area.w - 54, label, color);
}

const Tags = struct {
    start: u32,
    step: u32,
    count: u32,

    fn init(area: layout.Island, count: usize) ?Tags {
        if (count == 0 or area.w < 32) return null;
        const visible: u32 = @intCast(@min(count, (area.w - 16) / 12));
        const step = @min(32, (area.w - 16) / visible);
        return .{ .start = area.x + (area.w - step * visible) / 2, .step = step, .count = visible };
    }
};

pub fn tagAt(width: u32, x: u32, monitor: mango.Monitor) ?u32 {
    const area = layout.barIslands(width, bar.BAR_HEIGHT)[1];
    const tags = Tags.init(area, monitor.tags.len) orelse return null;
    if (x < tags.start or x >= tags.start + tags.step * tags.count) return null;
    return monitor.tags[(x - tags.start) / tags.step].index;
}

fn drawTags(p: Painter, area: layout.Island, monitor: ?mango.Monitor) void {
    const output = monitor orelse {
        const label = "MangoWC";
        const width = p.measure(label);
        if (area.w > width + 16) _ = p.text(area.x + (area.w - width) / 2, width, label, secondary);
        return;
    };
    const tags = Tags.init(area, output.tags.len) orelse return;
    for (output.tags[0..tags.count], 0..) |tag, i| {
        const width: u32 = if (tag.is_active) @min(24, tags.step - 4) else 8;
        const x = tags.start + @as(u32, @intCast(i)) * tags.step + (tags.step - width) / 2;
        const color = if (tag.is_urgent) alert else if (tag.is_active) accent else if (tag.client_count > 0) primary else muted;
        p.pill(x, width, color);
    }
}

fn status(p: Painter, area: layout.Island, info: *const live.Info) void {
    if (area.w < 24) return;
    const clock = std.mem.sliceTo(&info.clock, 0);
    const date = std.mem.sliceTo(&info.date, 0);
    const clock_width = p.measure(clock);
    const date_width = p.measure(date);
    var battery_buf: [8]u8 = undefined;
    var volume_buf: [8]u8 = undefined;
    const charge = std.fmt.bufPrint(&battery_buf, "{d}%", .{info.status.battery}) catch return;
    const volume = std.fmt.bufPrint(&volume_buf, "{d}%", .{info.audio}) catch return;
    const charge_width = 34 + p.measure(charge);
    const volume_width = 34 + if (info.audio < 0) @as(u32, 0) else p.measure(volume);
    var available = area.w -| (clock_width + 24);
    const show_battery = info.status.battery >= 0 and available >= charge_width;
    if (show_battery) available -= charge_width;
    const show_volume = info.audio >= -1 and available >= volume_width;
    if (show_volume) available -= volume_width;
    const show_date = available >= date_width + 9;
    if (show_date) available -= date_width + 9;
    const show_network = info.status.network >= 0 and available >= 28;
    if (show_network) available -= 28;
    const show_bt = info.status.bluetooth >= 0 and available >= 28;
    if (show_bt) available -= 28;
    var x = area.x + 12 + available / 2;
    x += p.text(x, area.x + area.w -| (x + 8), clock, primary);
    if (show_date) x += 9 + p.text(x + 9, date_width, date, secondary);
    if (show_network) {
        p.icon(x + 12, if (info.status.wifi == 1) &wifi else &wired, if (info.status.network >= 50) accent else muted);
        x += 28;
    }
    if (show_bt) {
        p.icon(x + 12, &bluetooth, if (info.status.bluetooth == 1) accent else muted);
        x += 28;
    }
    if (show_volume) {
        p.icon(x + 12, if (info.audio < 0) &silent else &speaker, secondary);
        x += 34;
        if (info.audio >= 0) x += p.text(x, volume_width - 34, volume, primary);
    }
    if (show_battery) {
        const color = if (info.status.charging == 1) accent else if (info.status.battery <= 15) alert else primary;
        p.icon(x + 12, &battery, color);
        const fill = @as(u32, @intCast(info.status.battery)) * 10 / 100;
        for (0..fill) |col| {
            for (0..4) |row| p.pixel(x + 14 + @as(u32, @intCast(col)), p.canvas.h / 2 - 2 + @as(u32, @intCast(row)), color, 255);
        }
        _ = p.text(x + 34, charge_width - 34, charge, color);
    }
}

pub fn draw(canvas: *rect.Canvas, info: *const live.Info, monitor: ?mango.Monitor) void {
    if (canvas.h < 16) return;
    const painter = Painter{ .canvas = canvas, .font = info.font orelse return };
    const areas = layout.barIslands(canvas.w, canvas.h);
    title(painter, areas[0], monitor);
    drawTags(painter, areas[1], monitor);
    status(painter, areas[2], info);
}

test "tag hit targets use the same layout as the pills" {
    const monitor: mango.Monitor = .{ .name = "test", .tags = &.{ .{ .index = 1 }, .{ .index = 4 }, .{ .index = 7 } } };
    try std.testing.expectEqual(@as(?u32, 4), tagAt(1252, 626, monitor));
    try std.testing.expectEqual(@as(?u32, 1), tagAt(1252, 594, monitor));
    try std.testing.expectEqual(@as(?u32, null), tagAt(1252, 20, monitor));
}

test "bar renders a long title and device status within each island" {
    const font = darth_font_create() orelse return error.FontUnavailable;
    defer darth_font_destroy(font);
    const info: live.Info = .{
        .font = font,
        .clock = "12:34\x00".*,
        .date = "Thu, 31 Dec\x00\x00\x00\x00\x00".*,
        .status = .{ .network = 70, .wifi = 1, .bluetooth = 1, .battery = 100, .charging = 1 },
        .audio = 50,
    };
    const monitor: mango.Monitor = .{
        .name = "DP-1",
        .active_client = .{ .title = "Darth Shell · Projects · Terminal · A very long window title spanning the entire display" },
        .tags = &.{.{ .index = 1, .is_active = true }},
    };
    for ([_]u32{ 320, 768, 1024, 1252, 1440 }) |width| {
        var pixels: [1440 * 36]u32 = @splat(0);
        var canvas: rect.Canvas = .{};
        try canvas.init(&pixels, width, 36, bar.CANVAS_COLORS);
        defer canvas.deinit();
        draw(&canvas, &info, monitor);
        const areas = layout.barIslands(width, 36);
        for (areas) |area| {
            var filled = false;
            for (0..36) |row| {
                for (pixels[row * width + area.x ..][0..area.w]) |pixel| {
                    if (pixel != 0) filled = true;
                }
            }
            try std.testing.expect(filled);
        }
        for (0..36) |row| {
            for (pixels[row * width ..][0..width], 0..) |pixel, x| {
                if (pixel == 0) continue;
                for (areas) |area| {
                    if (x >= area.x and x < area.x + area.w) break;
                } else return error.OutsideIsland;
            }
        }
    }
}

extern "c" fn darth_font_create() ?*live.Font;
extern "c" fn darth_font_destroy(font: ?*live.Font) void;
