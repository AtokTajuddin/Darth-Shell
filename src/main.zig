const std = @import("std");
const client = @import("wl/client.zig");
const wl = @import("wl/protocols.zig");
const shm = @import("wl/shm.zig");
const bar = @import("shell/bar.zig");

pub const version_string = "darth 0.1.0-m0";

fn print(fd: c_int, s: []const u8) void {
    _ = std.c.write(fd, s.ptr, s.len);
}

const LayerSurfaceListener = extern struct {
    configure: ?*const fn (data: ?*anyopaque, ls: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void = null,
    closed: ?*const fn (data: ?*anyopaque, ls: ?*wl.wl_proxy) callconv(.c) void = null,
};

const BarSurface = struct {
    session: *client.Session = undefined,
    output_index: usize = 0,
    surface: *wl.wl_surface = undefined,
    layer_surface: *wl.wl_proxy = undefined,
    buf: shm.ShmBuffer = .{},
    buf_created: bool = false,
    w: u32 = 0,
    h: u32 = 0,

    fn onConfigure(data: ?*anyopaque, ls: ?*wl.wl_proxy, serial: u32, width: u32, height: u32) callconv(.c) void {
        _ = ls;
        const self: *BarSurface = @ptrCast(@alignCast(data.?));
        wl.darth_layer_surface_ack_configure(self.layer_surface, serial);
        var w: u32 = width;
        if (w == 0) {
            const ow: i64 = @as(i64, self.session.output_states[self.output_index].width);
            const cw: i64 = ow - 2 * @as(i64, bar.BAR_MARGIN);
            w = if (cw > 0) @intCast(cw) else 1;
        }
        const h: u32 = if (height == 0) bar.BAR_HEIGHT else height;
        self.render(w, h);
    }

    fn onClosed(data: ?*anyopaque, ls: ?*wl.wl_proxy) callconv(.c) void {
        _ = data;
        _ = ls;
        std.process.exit(0);
    }

    fn render(self: *BarSurface, w: u32, h: u32) void {
        if (self.buf_created) {
            self.buf.destroy();
            self.buf_created = false;
        }
        self.buf.init(self.session.g.shm.?, w, h) catch return;
        self.buf_created = true;
        bar.draw(self.buf.pixels(), w, h);
        self.buf.busy = true;
        wl.darth_surface_attach(self.surface, self.buf.buffer, 0, 0);
        wl.darth_surface_damage_buffer(self.surface, 0, 0, @intCast(w), @intCast(h));
        wl.darth_surface_commit(self.surface);
        self.w = w;
        self.h = h;
    }
};

const layer_listener = LayerSurfaceListener{ .configure = BarSurface.onConfigure, .closed = BarSurface.onClosed };

const App = struct {
    session: *client.Session,
    slots: [client.MAX_OUTPUTS]BarSurface = @splat(BarSurface{}),
    active: [client.MAX_OUTPUTS]bool = @splat(false),

    fn setup(self: *App) !void {
        const s = self.session;
        for (0..s.g.output_count) |i| {
            const out = s.g.outputs[i] orelse continue;
            const surface = wl.darth_compositor_create_surface(s.g.compositor.?) orelse return error.SurfaceFailed;
            const ls = wl.darth_layer_shell_get_surface(s.g.layer_shell.?, surface, out, wl.ZWLR_LAYER_SHELL_V1_LAYER_TOP, "darth") orelse return error.LayerSurfaceFailed;
            const slot = &self.slots[i];
            slot.* = .{
                .session = s,
                .output_index = i,
                .surface = surface,
                .layer_surface = ls,
            };
            self.active[i] = true;
            wl.darth_layer_surface_set_size(ls, 0, bar.BAR_HEIGHT);
            wl.darth_layer_surface_set_anchor(ls, wl.ANCHOR_TOP | wl.ANCHOR_LEFT | wl.ANCHOR_RIGHT);
            wl.darth_layer_surface_set_exclusive_zone(ls, 0);
            wl.darth_layer_surface_set_margin(ls, @intCast(bar.BAR_MARGIN), @intCast(bar.BAR_MARGIN), 0, @intCast(bar.BAR_MARGIN));
            wl.darth_layer_surface_set_keyboard_interactivity(ls, wl.KEYBOARD_INTERACTIVITY_NONE);
            _ = wl.wl_proxy_add_listener(@ptrCast(ls), @ptrCast(&layer_listener), slot);
            wl.darth_surface_commit(surface);
        }
    }

    fn run(self: *App) !void {
        while (true) {
            if (wl.wl_display_dispatch(self.session.display) < 0) break;
        }
    }
};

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
            defer wl.wl_display_disconnect(session.display);
            const g = session.g;
            print(1, try std.fmt.bufPrint(&buf, "probe compositor={d} shm={d} layer_shell={d} outputs={d}\n", .{ g.compositor_version, g.shm_version, g.layer_shell_version, g.output_count }));
            return;
        }
    }
    const session = client.connectSession() catch |err| {
        print(2, try std.fmt.bufPrint(&buf, "darth: {s}\n", .{@errorName(err)}));
        std.process.exit(1);
    };
    var app: App = .{ .session = session };
    try app.setup();
    try app.run();
}

test {
    _ = @import("wl/protocols.zig");
    _ = @import("wl/client.zig");
    _ = @import("wl/shm.zig");
    _ = @import("render/rect.zig");
    _ = @import("shell/layout.zig");
    _ = @import("shell/bar.zig");
}

test "version string" {
    try std.testing.expectEqualStrings("darth 0.1.0-m0", version_string);
}

test "minVersion" {
    try std.testing.expectEqual(@as(u32, 4), client.minVersion(6, 4));
    try std.testing.expectEqual(@as(u32, 2), client.minVersion(2, 4));
}
