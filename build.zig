const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Generate Wayland protocol headers + glue from vendored XML.
    const mkdir = b.addSystemCommand(&.{ "mkdir", "-p", "zig-out/proto" });
    const protos = [_]struct { xml: []const u8, base: []const u8 }{
        .{ .xml = "protocols/wayland.xml", .base = "wayland" },
        .{ .xml = "protocols/xdg-shell.xml", .base = "xdg-shell" },
        .{ .xml = "protocols/wlr-layer-shell-unstable-v1.xml", .base = "wlr-layer-shell-unstable-v1" },
    };
    var gens: [6]*std.Build.Step.Run = undefined;
    var gen_idx: usize = 0;
    for (protos) |p| {
        const hdr = b.addSystemCommand(&.{ "wayland-scanner", "client-header", p.xml, b.fmt("zig-out/proto/{s}-client-protocol.h", .{p.base}) });
        const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code", p.xml, b.fmt("zig-out/proto/{s}-private-code.c", .{p.base}) });
        hdr.step.dependOn(&mkdir.step);
        code.step.dependOn(&mkdir.step);
        gens[gen_idx] = hdr;
        gen_idx += 1;
        gens[gen_idx] = code;
        gen_idx += 1;
    }

    mod.addIncludePath(b.path("zig-out/proto"));
    mod.addCSourceFiles(.{ .files = &.{
        "zig-out/proto/wayland-private-code.c",
        "zig-out/proto/xdg-shell-private-code.c",
        "zig-out/proto/wlr-layer-shell-unstable-v1-private-code.c",
        "src/wl/shim.c",
        "src/wl/sys.c",
        "src/app_shim.c",
        "src/render/pixman_shim.c",
        "src/render/text.c",
        "src/adapters/mango.c",
        "src/services/status.c",
        "src/services/audio.c",
        "src/services/notify.c",
        "src/services/stats.c",
        "src/services/apps.c",
    }, .flags = &.{} });
    mod.linkSystemLibrary("wayland-client", .{});
    mod.linkSystemLibrary("xkbcommon", .{});
    mod.linkSystemLibrary("pixman-1", .{});
    mod.linkSystemLibrary("freetype2", .{});
    mod.linkSystemLibrary("harfbuzz", .{});
    mod.linkSystemLibrary("fontconfig", .{});
    mod.linkSystemLibrary("libsystemd", .{});
    mod.linkSystemLibrary("libpipewire-0.3", .{});
    mod.linkSystemLibrary("m", .{});

    const exe = b.addExecutable(.{ .name = "darth", .root_module = mod });
    for (gens) |g| exe.step.dependOn(&g.step);
    b.installArtifact(exe);

    mod.addAnonymousImport("mango_fixture", .{ .root_source_file = b.path("tests/fixtures/mango-all-monitors.json") });
    const tests = b.addTest(.{ .root_module = mod });
    for (gens) |g| tests.step.dependOn(&g.step);
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}
