const std = @import("std");
const client = @import("wl/client.zig");
const wl = @import("wl/protocols.zig");

pub const version_string = "darth 0.1.0-m0";

fn print(fd: c_int, s: []const u8) void {
    _ = std.c.write(fd, s.ptr, s.len);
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
            const display = client.connect() catch {
                print(2, "probe: cannot connect to wayland display\n");
                std.process.exit(1);
            };
            defer wl.wl_display_disconnect(display);
            const g = client.collectGlobals(display) catch |err| {
                print(2, try std.fmt.bufPrint(&buf, "probe: failed: {s}\n", .{@errorName(err)}));
                std.process.exit(1);
            };
            print(1, try std.fmt.bufPrint(&buf, "probe compositor={d} shm={d} layer_shell={d} outputs={d}\n", .{ g.compositor_version, g.shm_version, g.layer_shell_version, g.output_count }));
            return;
        }
    }
    print(2, "darth: not implemented yet\n");
    std.process.exit(1);
}

test {
    _ = @import("wl/protocols.zig");
    _ = @import("wl/client.zig");
}

test "version string" {
    try std.testing.expectEqualStrings("darth 0.1.0-m0", version_string);
}

test "minVersion" {
    try std.testing.expectEqual(@as(u32, 4), client.minVersion(6, 4));
    try std.testing.expectEqual(@as(u32, 2), client.minVersion(2, 4));
}
