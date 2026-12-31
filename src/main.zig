const std = @import("std");

pub const version_string = "darth 0.1.0-m0";

fn print(fd: c_int, s: []const u8) void {
    _ = std.c.write(fd, s.ptr, s.len);
}

pub fn main(init: std.process.Init) !void {
    const args = init.minimal.args.vector;
    if (args.len > 1 and std.mem.eql(u8, std.mem.span(args[1]), "--version")) {
        print(1, version_string ++ "\n");
        return;
    }
    print(2, "darth: not implemented yet\n");
    std.process.exit(1);
}

test { _ = @import("wl/protocols.zig"); }

test "version string" {
    try std.testing.expectEqualStrings("darth 0.1.0-m0", version_string);
}
