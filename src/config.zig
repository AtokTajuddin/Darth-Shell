const std = @import("std");

pub const Config = struct {
    dashboard_width: u32 = 780,
    dashboard_height: u32 = 540,
    dnd: bool = false,
    accent: [3]u8 = .{ 201, 184, 255 },
};

pub fn defaults() Config {
    return .{};
}

extern "c" fn darth_read_file(path: [*:0]const u8, buf: [*]u8, max: c_ulong) c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn write(fd: c_int, buf: [*]const u8, len: usize) isize;

fn warn(msg: []const u8) void {
    _ = write(2, msg.ptr, msg.len);
}

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub fn parseAccentHex(s: []const u8) ?[3]u8 {
    var t = std.mem.trim(u8, s, " \t\r\n");
    if (t.len == 7 and t[0] == '#') t = t[1..];
    if (t.len != 6) return null;
    var out: [3]u8 = undefined;
    for (0..3) |i| {
        const hi = hexDigit(t[i * 2]) orelse return null;
        const lo = hexDigit(t[i * 2 + 1]) orelse return null;
        out[i] = hi * 16 + lo;
    }
    return out;
}

/// Parses config.zon text. Missing fields keep their defaults.
pub fn parse(allocator: std.mem.Allocator, zon_text: [:0]const u8) !Config {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSliceNoAlloc(Config, .{
        .gpa = allocator,
        .arena = arena.allocator(),
        .source = zon_text,
        .diagnostics = &diagnostics,
        .ignore_unknown_fields = true,
    });
}

/// Applies a palette.json accent override in place. Returns false when the
/// text has no valid "accent" color.
pub fn applyPalette(cfg: *Config, json_text: []const u8) bool {
    const key = "\"accent\"";
    const key_index = std.mem.indexOf(u8, json_text, key) orelse return false;
    var i = key_index + key.len;
    while (i < json_text.len and std.ascii.isWhitespace(json_text[i])) i += 1;
    if (i >= json_text.len or json_text[i] != ':') return false;
    i += 1;
    while (i < json_text.len and std.ascii.isWhitespace(json_text[i])) i += 1;
    if (i >= json_text.len or json_text[i] != '"') return false;
    i += 1;
    const start = i;
    while (i < json_text.len and json_text[i] != '"') i += 1;
    if (i >= json_text.len) return false;
    const accent = parseAccentHex(json_text[start..i]) orelse return false;
    cfg.accent = accent;
    return true;
}

fn configDir(buf: []u8) ?[]const u8 {
    if (getenv("XDG_CONFIG_HOME")) |value| {
        const v = std.mem.span(value);
        if (v.len > 0) return std.fmt.bufPrint(buf, "{s}/darth", .{v}) catch null;
    }
    const home_ptr = getenv("HOME") orelse return null;
    const home = std.mem.span(home_ptr);
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/.config/darth", .{home}) catch null;
}

fn readFile(path_buf: *[600]u8, file_buf: *[4097]u8, suffix: []const u8, dir: []const u8) ?[]u8 {
    const path = std.fmt.bufPrint(path_buf, "{s}/{s}", .{ dir, suffix }) catch return null;
    if (path.len >= path_buf.len) return null;
    path_buf[path.len] = 0;
    const path_z: [*:0]const u8 = @ptrCast(path_buf);
    const n = darth_read_file(path_z, file_buf, file_buf.len - 1);
    if (n < 0) return null;
    const len: usize = @intCast(n);
    file_buf[len] = 0;
    return file_buf[0..len];
}

pub fn load(allocator: std.mem.Allocator) Config {
    var cfg = defaults();
    var dir_buf: [512]u8 = undefined;
    const dir = configDir(&dir_buf) orelse return cfg;
    var path_buf: [600]u8 = undefined;
    var file_buf: [4097]u8 = undefined;
    if (readFile(&path_buf, &file_buf, "config.zon", dir)) |text| {
        cfg = parse(allocator, file_buf[0..text.len :0]) catch blk: {
            warn("darth: config.zon malformed, using defaults\n");
            break :blk defaults();
        };
    }
    if (readFile(&path_buf, &file_buf, "palette.json", dir)) |text| {
        if (!applyPalette(&cfg, text)) {
            warn("darth: palette.json malformed, keeping accent\n");
        }
    }
    return cfg;
}

pub fn reload() Config {
    return load(std.heap.page_allocator);
}

test "defaults" {
    const cfg = defaults();
    try std.testing.expectEqual(@as(u32, 780), cfg.dashboard_width);
    try std.testing.expectEqual(@as(u32, 540), cfg.dashboard_height);
    try std.testing.expect(!cfg.dnd);
    try std.testing.expectEqual([3]u8{ 201, 184, 255 }, cfg.accent);
}

test "parse valid zon" {
    const cfg = try parse(std.testing.allocator,
        \\.{
        \\    .dashboard_width = 900,
        \\    .dashboard_height = 600,
        \\    .dnd = true,
        \\    .accent = .{ 255, 0, 128 },
        \\}
    );
    try std.testing.expectEqual(@as(u32, 900), cfg.dashboard_width);
    try std.testing.expectEqual(@as(u32, 600), cfg.dashboard_height);
    try std.testing.expect(cfg.dnd);
    try std.testing.expectEqual([3]u8{ 255, 0, 128 }, cfg.accent);
}

test "parse partial zon keeps defaults" {
    const cfg = try parse(std.testing.allocator, ".{ .dashboard_width = 640 }");
    try std.testing.expectEqual(@as(u32, 640), cfg.dashboard_width);
    try std.testing.expectEqual(@as(u32, 540), cfg.dashboard_height);
    try std.testing.expectEqual([3]u8{ 201, 184, 255 }, cfg.accent);
}

test "parse malformed zon fails" {
    try std.testing.expectError(error.ParseZon, parse(std.testing.allocator, ".{ .dashboard_width = "));
}

test "parseAccentHex accepts valid and rejects invalid" {
    try std.testing.expectEqual([3]u8{ 201, 184, 255 }, parseAccentHex("#c9b8ff").?);
    try std.testing.expectEqual([3]u8{ 255, 136, 0 }, parseAccentHex("#FF8800").?);
    try std.testing.expect(parseAccentHex("") == null);
    try std.testing.expect(parseAccentHex("#") == null);
    try std.testing.expect(parseAccentHex("#12345") == null);
    try std.testing.expect(parseAccentHex("#1234567") == null);
    try std.testing.expect(parseAccentHex("#gg0000") == null);
}

test "palette accent overrides config accent" {
    var cfg = Config{};
    try std.testing.expect(applyPalette(&cfg, "{\"accent\":\"#ff8800\"}"));
    try std.testing.expectEqual([3]u8{ 255, 136, 0 }, cfg.accent);
    try std.testing.expect(!applyPalette(&cfg, "{\"accent\":\"#zzzzzz\"}"));
    try std.testing.expectEqual([3]u8{ 255, 136, 0 }, cfg.accent);
    try std.testing.expect(!applyPalette(&cfg, "{}"));
    try std.testing.expectEqual([3]u8{ 255, 136, 0 }, cfg.accent);
}
