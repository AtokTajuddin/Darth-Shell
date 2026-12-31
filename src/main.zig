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
    if (args.len >= 3) {
        const a1 = std.mem.span(args[1]);
        const a2 = std.mem.span(args[2]);
        if (std.mem.eql(u8, a1, "toggle") and std.mem.eql(u8, a2, "dashboard")) return .toggle_dashboard;
        if (std.mem.eql(u8, a1, "toggle") and std.mem.eql(u8, a2, "launcher")) return .toggle_launcher;
        if (std.mem.eql(u8, a1, "dnd") and std.mem.eql(u8, a2, "toggle")) return .dnd_toggle;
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
        print(2, "usage: darth [--version|--probe|toggle dashboard|toggle launcher|close|reload|quit|dnd toggle]\n");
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
    _ = @import("services/apps.zig");
    _ = @import("config.zig");
    _ = @import("ctl.zig");
    _ = @import("app.zig");
}

test "version string" {
    try std.testing.expectEqualStrings("darth 0.1.0-m2", version_string);
}

test "minVersion" {
    try std.testing.expectEqual(@as(u32, 4), client.minVersion(6, 4));
    try std.testing.expectEqual(@as(u32, 2), client.minVersion(2, 4));
}
