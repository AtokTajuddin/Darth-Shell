const std = @import("std");

const State = opaque {};

pub const Sample = extern struct {
    cpu_pct: u32,
    ram_used_kb: u64,
    ram_total_kb: u64,
    disk_pct: u32,
    net_rx_bps: u64,
    net_tx_bps: u64,
};

extern "c" fn darth_stats_create() ?*State;
extern "c" fn darth_stats_destroy(state: ?*State) void;
extern "c" fn darth_stats_sample(state: *State, out: *Sample) c_int;

pub const Service = struct {
    handle: ?*State = null,

    pub fn create() ?Service {
        const handle = darth_stats_create() orelse return null;
        return .{ .handle = handle };
    }

    pub fn destroy(self: *Service) void {
        darth_stats_destroy(self.handle);
        self.handle = null;
    }

    /// Returns error.Unavailable when a required source cannot be read.
    pub fn sample(self: *Service) error{Unavailable}!Sample {
        const handle = self.handle orelse return error.Unavailable;
        var out: Sample = undefined;
        if (darth_stats_sample(handle, &out) != 0) return error.Unavailable;
        return out;
    }
};

const kb_per_gib: u128 = 1024 * 1024;
const bytes_per_mib: u128 = 1024 * 1024;

fn formatTenths(buf: []u8, tenths: u64) []const u8 {
    const whole = tenths / 10;
    const frac = tenths % 10;
    if (frac == 0) return std.fmt.bufPrint(buf, "{d}", .{whole}) catch buf[0..0];
    return std.fmt.bufPrint(buf, "{d}.{d}", .{ whole, frac }) catch buf[0..0];
}

/// Formats memory as "used / total GB" in GiB with one decimal, dropping a
/// trailing ".0". Below 1 GiB total it switches to whole MB.
pub fn fmtRam(used_kb: u64, total_kb: u64, buf: []u8) []const u8 {
    if (@as(u128, total_kb) < kb_per_gib) {
        const used_mb: u64 = @intCast((@as(u128, used_kb) + 512) / 1024);
        const total_mb: u64 = @intCast((@as(u128, total_kb) + 512) / 1024);
        return std.fmt.bufPrint(buf, "{d} / {d} MB", .{ used_mb, total_mb }) catch buf[0..0];
    }
    const used_tenths: u64 = @intCast((@as(u128, used_kb) * 10 + kb_per_gib / 2) / kb_per_gib);
    const total_tenths: u64 = @intCast((@as(u128, total_kb) * 10 + kb_per_gib / 2) / kb_per_gib);
    var used_buf: [32]u8 = undefined;
    var total_buf: [32]u8 = undefined;
    const used = formatTenths(&used_buf, used_tenths);
    const total = formatTenths(&total_buf, total_tenths);
    return std.fmt.bufPrint(buf, "{s} / {s} GB", .{ used, total }) catch buf[0..0];
}

/// Formats a byte rate using binary units (1024): "B/s", "KB/s", "MB/s".
/// KB/s is whole, MB/s keeps one decimal with a trailing ".0" dropped.
pub fn fmtRate(bytes_per_s: u64, buf: []u8) []const u8 {
    if (bytes_per_s < 1024) {
        return std.fmt.bufPrint(buf, "{d} B/s", .{bytes_per_s}) catch buf[0..0];
    }
    if (bytes_per_s < 1024 * 1024) {
        const kb: u64 = @intCast((@as(u128, bytes_per_s) + 512) / 1024);
        return std.fmt.bufPrint(buf, "{d} KB/s", .{kb}) catch buf[0..0];
    }
    const tenths: u64 = @intCast((@as(u128, bytes_per_s) * 10 + bytes_per_mib / 2) / bytes_per_mib);
    const whole = tenths / 10;
    const frac = tenths % 10;
    if (frac == 0) return std.fmt.bufPrint(buf, "{d} MB/s", .{whole}) catch buf[0..0];
    return std.fmt.bufPrint(buf, "{d}.{d} MB/s", .{ whole, frac }) catch buf[0..0];
}

/// Formats a whole percentage, e.g. "18%".
pub fn fmtPercent(pct: u32, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}%", .{pct}) catch buf[0..0];
}

test "sample layout matches C ABI" {
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Sample, "cpu_pct"));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(Sample, "ram_used_kb"));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(Sample, "ram_total_kb"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(Sample, "disk_pct"));
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(Sample, "net_rx_bps"));
    try std.testing.expectEqual(@as(usize, 40), @offsetOf(Sample, "net_tx_bps"));
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(Sample));
}

test "fmtRam matches the required format" {
    var buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings("4.2 / 16 GB", fmtRam(4404019, 16777216, &buf));
    try std.testing.expectEqualStrings("0.5 / 2 GB", fmtRam(512 * 1024, 2048 * 1024, &buf));
    try std.testing.expectEqualStrings("128 / 512 MB", fmtRam(128 * 1024, 512 * 1024, &buf));
    try std.testing.expectEqualStrings("0 / 0 MB", fmtRam(0, 0, &buf));
}

test "fmtRate matches the required format" {
    var buf: [48]u8 = undefined;
    try std.testing.expectEqualStrings("0 B/s", fmtRate(0, &buf));
    try std.testing.expectEqualStrings("1023 B/s", fmtRate(1023, &buf));
    try std.testing.expectEqualStrings("512 KB/s", fmtRate(524288, &buf));
    try std.testing.expectEqualStrings("1 MB/s", fmtRate(1048576, &buf));
    try std.testing.expectEqualStrings("2.1 MB/s", fmtRate(2202010, &buf));
}

test "fmtPercent matches the required format" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("18%", fmtPercent(18, &buf));
    try std.testing.expectEqualStrings("0%", fmtPercent(0, &buf));
    try std.testing.expectEqualStrings("100%", fmtPercent(100, &buf));
}

test "sample reads live system values" {
    var svc = Service.create() orelse return error.SkipZigTest;
    defer svc.destroy();
    const first = try svc.sample();
    if (@as(u64, first.ram_total_kb) == 0) return error.TestUnexpectedResult;
    if (first.ram_used_kb > first.ram_total_kb) return error.TestUnexpectedResult;
    if (first.disk_pct > 100 or first.cpu_pct > 100) return error.TestUnexpectedResult;
    const second = try svc.sample();
    if (@as(u64, second.ram_total_kb) == 0) return error.TestUnexpectedResult;
    if (second.ram_used_kb > second.ram_total_kb) return error.TestUnexpectedResult;
    if (second.disk_pct > 100 or second.cpu_pct > 100) return error.TestUnexpectedResult;
    std.debug.print("stats sample: cpu={d}% ram={d}/{d} kB disk={d}% rx={d} B/s tx={d} B/s\n", .{
        second.cpu_pct, second.ram_used_kb, second.ram_total_kb, second.disk_pct, second.net_rx_bps, second.net_tx_bps,
    });
}
