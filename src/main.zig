const std = @import("std");
const client = @import("wl/client.zig");
const app_mod = @import("app.zig");
const config = @import("config.zig");
const ctl = @import("ctl.zig");

pub const version_string = "darth 0.1.0-m2";

fn print(fd: c_int, s: []const u8) void {
    _ = std.c.write(fd, s.ptr, s.len);
}

fn parseCli(args: []const [*:0]const u8) ?ctl.Command {
    if (args.len >= 4) {
        const a1 = std.mem.span(args[1]);
        const a2 = std.mem.span(args[2]);
        const a3 = std.mem.span(args[3]);
        if (args.len == 4 and std.mem.eql(u8, a1, "osd") and std.mem.eql(u8, a2, "volume")) {
            const value = std.fmt.parseInt(u8, a3, 10) catch return null;
            if (value > 100) return null;
            return .{ .osd_volume = value };
        }
        return null;
    }
    if (args.len == 3) {
        const a1 = std.mem.span(args[1]);
        const a2 = std.mem.span(args[2]);
        if (std.mem.eql(u8, a1, "toggle") and std.mem.eql(u8, a2, "dashboard")) return .toggle_dashboard;
        if (std.mem.eql(u8, a1, "toggle") and std.mem.eql(u8, a2, "launcher")) return .toggle_launcher;
        if (std.mem.eql(u8, a1, "dnd") and std.mem.eql(u8, a2, "toggle")) return .dnd_toggle;
        if (std.mem.eql(u8, a1, "volume") and std.mem.eql(u8, a2, "up")) return .volume_up;
        if (std.mem.eql(u8, a1, "volume") and std.mem.eql(u8, a2, "down")) return .volume_down;
        if (std.mem.eql(u8, a1, "volume") and std.mem.eql(u8, a2, "mute")) return .volume_mute;
        return null;
    }
    if (args.len == 2) {
        const a1 = std.mem.span(args[1]);
        if (std.mem.eql(u8, a1, "close")) return .close;
        if (std.mem.eql(u8, a1, "reload")) return .reload;
        if (std.mem.eql(u8, a1, "quit")) return .quit;
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const args = init.minimal.args.vector;
    var buf: [256]u8 = undefined;
    if (args.len > 1) {
        const a1 = std.mem.span(args[1]);
        if (std.mem.eql(u8, a1, "--version")) {
            print(1, version_string ++ "\n");
            return;
        }
        if (std.mem.eql(u8, a1, "--probe")) {
            const session = client.connectSession() catch |err| {
                print(2, try std.fmt.bufPrint(&buf, "probe: failed: {s}\n", .{@errorName(err)}));
                std.process.exit(1);
            };
            defer session.disconnect();
            const g = session.g;
            print(1, try std.fmt.bufPrint(&buf, "probe compositor={d} shm={d} layer_shell={d} outputs={d}\n", .{ g.compositor_version, g.shm_version, g.layer_shell_version, g.output_count }));
            return;
        }
        if (parseCli(args)) |cmd| {
            ctl.send(cmd) catch |err| {
                print(2, try std.fmt.bufPrint(&buf, "darth: {s}: {s}\n", .{ a1, @errorName(err) }));
                std.process.exit(1);
            };
            return;
        }
        print(2, "usage: darth [--version|--probe|toggle dashboard|toggle launcher|volume up|volume down|volume mute|osd volume <0-100>|close|reload|quit|dnd toggle]\n");
        std.process.exit(1);
    }
    if (ctl.probe()) {
        print(2, "darth: already running\n");
        std.process.exit(1);
    }
    const session = client.connectSession() catch |err| {
        print(2, try std.fmt.bufPrint(&buf, "darth: {s}\n", .{@errorName(err)}));
        std.process.exit(1);
    };
    var app: app_mod.App = .{ .session = session };
    defer session.disconnect();
    defer app.cleanup();
    try app.run();
}

test {
    _ = @import("wl/protocols.zig");
    _ = @import("wl/client.zig");
    _ = @import("wl/shm.zig");
    _ = @import("render/rect.zig");
    _ = @import("shell/layout.zig");
    _ = @import("shell/bar.zig");
    _ = @import("shell/panel.zig");
    _ = @import("shell/launcher.zig");
    _ = @import("shell/launcher_overlay.zig");
    _ = @import("shell/osd.zig");
    _ = @import("shell/osd_overlay.zig");
    _ = @import("services/apps.zig");
    _ = @import("config.zig");
    _ = @import("ctl.zig");
    _ = @import("app.zig");
}

test "version string" {
    try std.testing.expectEqualStrings("darth 0.1.0-m2", version_string);
}

test "parseCli accepts volume commands and the OSD preview" {
    const up = [_][*:0]const u8{ "darth", "volume", "up" };
    const down = [_][*:0]const u8{ "darth", "volume", "down" };
    const mute = [_][*:0]const u8{ "darth", "volume", "mute" };
    const osd = [_][*:0]const u8{ "darth", "osd", "volume", "65" };
    const osd_bad = [_][*:0]const u8{ "darth", "osd", "volume", "101" };
    const launcher = [_][*:0]const u8{ "darth", "toggle", "launcher" };
    try std.testing.expectEqual(@as(?ctl.Command, .volume_up), parseCli(&up));
    try std.testing.expectEqual(@as(?ctl.Command, .volume_down), parseCli(&down));
    try std.testing.expectEqual(@as(?ctl.Command, .volume_mute), parseCli(&mute));
    try std.testing.expectEqual(@as(?ctl.Command, .{ .osd_volume = 65 }), parseCli(&osd));
    try std.testing.expectEqual(@as(?ctl.Command, null), parseCli(&osd_bad));
    try std.testing.expectEqual(@as(?ctl.Command, .toggle_launcher), parseCli(&launcher));
}

test "minVersion" {
    try std.testing.expectEqual(@as(u32, 4), client.minVersion(6, 4));
    try std.testing.expectEqual(@as(u32, 2), client.minVersion(2, 4));
}
