const std = @import("std");
const p = @import("protocols.zig");

pub const MAX_OUTPUTS = 16;

pub const Globals = struct {
    compositor: ?*p.wl_compositor = null,
    shm: ?*p.wl_shm = null,
    layer_shell: ?*p.wl_proxy = null,
    outputs: [MAX_OUTPUTS]?*p.wl_output = @splat(null),
    output_count: usize = 0,
    compositor_version: u32 = 0,
    shm_version: u32 = 0,
    layer_shell_version: u32 = 0,
};

pub const OutputState = struct {
    scale: u32 = 1,
    done_count: u32 = 0,
    name_buf: [32]u8 = @splat(0),
    name_len: usize = 0,
    width: i32 = 0,
    height: i32 = 0,
};

const RegistryListener = extern struct {
    global: ?*const fn (data: ?*anyopaque, registry: ?*p.wl_registry, name: u32, iface: [*:0]const u8, version: u32) callconv(.c) void = null,
    global_remove: ?*const fn (data: ?*anyopaque, registry: ?*p.wl_registry, name: u32) callconv(.c) void = null,
};

const OutputListener = extern struct {
    geometry: ?*const fn (data: ?*anyopaque, out: ?*p.wl_output, x: i32, y: i32, pw: i32, ph: i32, subpixel: i32, make: [*:0]const u8, model: [*:0]const u8, transform: i32) callconv(.c) void = null,
    mode: ?*const fn (data: ?*anyopaque, out: ?*p.wl_output, flags: u32, w: i32, h: i32, refresh: i32) callconv(.c) void = null,
    done: ?*const fn (data: ?*anyopaque, out: ?*p.wl_output) callconv(.c) void = null,
    scale: ?*const fn (data: ?*anyopaque, out: ?*p.wl_output, factor: i32) callconv(.c) void = null,
    name: ?*const fn (data: ?*anyopaque, out: ?*p.wl_output, name: [*:0]const u8) callconv(.c) void = null,
    description: ?*const fn (data: ?*anyopaque, out: ?*p.wl_output, description: [*:0]const u8) callconv(.c) void = null,
};

pub fn minVersion(offered: u32, wanted: u32) u32 {
    return @min(offered, wanted);
}

fn bind(registry: *p.wl_registry, name: u32, iface: *const p.WlInterface, version: u32) ?*p.wl_proxy {
    return p.darth_registry_bind(registry, name, iface, version);
}

/// Heap-allocated so listener callbacks keep stable pointers into it.
pub const Session = struct {
    display: *p.wl_display,
    g: Globals = .{},
    output_states: [MAX_OUTPUTS]OutputState = @splat(OutputState{}),
    closed: bool = false,
    seat: ?*p.wl_proxy = null,
    seat_name: u32 = 0,
    /// Registry names of the bound required globals (0 = not bound).
    compositor_name: u32 = 0,
    shm_name: u32 = 0,
    layer_shell_name: u32 = 0,
    /// Registry name of the wl_output bound into each output slot (0 = available).
    output_names: [MAX_OUTPUTS]u32 = @splat(0),

    pub fn disconnect(self: *Session) void {
        if (self.seat) |seat| p.darth_seat_destroy(seat);
        p.wl_display_disconnect(self.display);
        std.heap.page_allocator.destroy(self);
    }

    fn global(data: ?*anyopaque, registry_opt: ?*p.wl_registry, name: u32, iface: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Session = @ptrCast(@alignCast(data.?));
        const registry = registry_opt.?;
        const iface_name = std.mem.span(iface);
        if (std.mem.eql(u8, iface_name, "wl_compositor")) {
            const v = minVersion(version, 4);
            if (bind(registry, name, p.darth_iface_wl_compositor(), v)) |proxy| {
                self.g.compositor = @ptrCast(proxy);
                self.g.compositor_version = v;
                self.compositor_name = name;
            }
        } else if (std.mem.eql(u8, iface_name, "wl_shm")) {
            const v = minVersion(version, 1);
            if (bind(registry, name, p.darth_iface_wl_shm(), v)) |proxy| {
                self.g.shm = @ptrCast(proxy);
                self.g.shm_version = v;
                self.shm_name = name;
            }
        } else if (std.mem.eql(u8, iface_name, "zwlr_layer_shell_v1")) {
            const v = minVersion(version, 4);
            if (bind(registry, name, p.darth_iface_layer_shell(), v)) |proxy| {
                self.g.layer_shell = proxy;
                self.g.layer_shell_version = v;
                self.layer_shell_name = name;
            }
        } else if (std.mem.eql(u8, iface_name, "wl_seat") and self.seat == null) {
            self.seat = p.darth_seat_bind(registry, name, minVersion(version, 5));
            self.seat_name = name;
        } else if (std.mem.eql(u8, iface_name, "wl_output")) {
            const idx = std.mem.indexOfScalar(u32, &self.output_names, 0) orelse return;
            const v = minVersion(version, 4);
            if (bind(registry, name, p.darth_iface_wl_output(), v)) |proxy| {
                const out: *p.wl_output = @ptrCast(proxy);
                if (p.wl_proxy_add_listener(@ptrCast(out), @ptrCast(&output_listener), &self.output_states[idx]) != 0) {
                    p.darth_output_release(out);
                    return;
                }
                self.g.outputs[idx] = out;
                self.output_names[idx] = name;
                self.g.output_count += 1;
            }
        }
    }

    fn globalRemove(data: ?*anyopaque, registry: ?*p.wl_registry, name: u32) callconv(.c) void {
        _ = registry;
        if (name == 0) return;
        const self: *Session = @ptrCast(@alignCast(data.?));
        if (self.compositor_name != 0 and name == self.compositor_name) {
            self.compositor_name = 0;
            self.g.compositor = null;
            self.closed = true;
        }
        if (self.shm_name != 0 and name == self.shm_name) {
            self.shm_name = 0;
            self.g.shm = null;
            self.closed = true;
        }
        if (self.layer_shell_name != 0 and name == self.layer_shell_name) {
            self.layer_shell_name = 0;
            self.g.layer_shell = null;
            self.closed = true;
        }
        if (name == self.seat_name) {
            if (self.seat) |seat| p.darth_seat_destroy(seat);
            self.seat = null;
            self.seat_name = 0;
        }
        if (self.removeOutput(name)) |output| p.darth_output_release(output);
    }

    fn removeOutput(self: *Session, name: u32) ?*p.wl_output {
        const idx = std.mem.indexOfScalar(u32, &self.output_names, name) orelse return null;
        const output = self.g.outputs[idx] orelse return null;
        self.g.outputs[idx] = null;
        self.output_names[idx] = 0;
        self.output_states[idx] = .{};
        self.g.output_count -= 1;
        return output;
    }

    fn onGeometry(data: ?*anyopaque, out: ?*p.wl_output, x: i32, y: i32, pw: i32, ph: i32, subpixel: i32, make: [*:0]const u8, model: [*:0]const u8, transform: i32) callconv(.c) void {
        _ = data;
        _ = out;
        _ = x;
        _ = y;
        _ = pw;
        _ = ph;
        _ = subpixel;
        _ = make;
        _ = model;
        _ = transform;
    }

    fn onMode(data: ?*anyopaque, out: ?*p.wl_output, flags: u32, w: i32, h: i32, refresh: i32) callconv(.c) void {
        _ = out;
        _ = refresh;
        const st: *OutputState = @ptrCast(@alignCast(data.?));
        if ((flags & 1) != 0) { // WL_OUTPUT_MODE_CURRENT
            st.width = w;
            st.height = h;
        }
    }

    fn onDone(data: ?*anyopaque, out: ?*p.wl_output) callconv(.c) void {
        _ = out;
        const st: *OutputState = @ptrCast(@alignCast(data.?));
        st.done_count += 1;
    }

    fn onScale(data: ?*anyopaque, out: ?*p.wl_output, factor: i32) callconv(.c) void {
        _ = out;
        const st: *OutputState = @ptrCast(@alignCast(data.?));
        if (factor > 0) st.scale = @intCast(factor);
    }

    fn onName(data: ?*anyopaque, out: ?*p.wl_output, name: [*:0]const u8) callconv(.c) void {
        _ = out;
        const st: *OutputState = @ptrCast(@alignCast(data.?));
        const s = std.mem.span(name);
        const n = @min(s.len, st.name_buf.len);
        @memcpy(st.name_buf[0..n], s[0..n]);
        st.name_len = n;
    }

    fn onDescription(data: ?*anyopaque, out: ?*p.wl_output, description: [*:0]const u8) callconv(.c) void {
        _ = data;
        _ = out;
        _ = description;
    }
};

const registry_listener = RegistryListener{ .global = Session.global, .global_remove = Session.globalRemove };
const output_listener = OutputListener{
    .geometry = Session.onGeometry,
    .mode = Session.onMode,
    .done = Session.onDone,
    .scale = Session.onScale,
    .name = Session.onName,
    .description = Session.onDescription,
};

test "output listener: mode, scale, done, name and no-op events" {
    var s: Session = .{ .display = undefined };
    const st: *OutputState = &s.output_states[0];
    try std.testing.expect(output_listener.geometry != null);
    try std.testing.expect(output_listener.mode != null);
    try std.testing.expect(output_listener.done != null);
    try std.testing.expect(output_listener.scale != null);
    try std.testing.expect(output_listener.name != null);
    try std.testing.expect(output_listener.description != null);

    // WL_OUTPUT_MODE_CURRENT (flag 1) updates the stored size.
    output_listener.mode.?(st, null, 1, 1920, 1080, 60000);
    try std.testing.expectEqual(@as(i32, 1920), st.width);
    try std.testing.expectEqual(@as(i32, 1080), st.height);
    // Non-current modes are ignored.
    output_listener.mode.?(st, null, 0, 3840, 2160, 60000);
    try std.testing.expectEqual(@as(i32, 1920), st.width);
    try std.testing.expectEqual(@as(i32, 1080), st.height);

    output_listener.scale.?(st, null, 2);
    try std.testing.expectEqual(@as(u32, 2), st.scale);
    output_listener.scale.?(st, null, 0);
    try std.testing.expectEqual(@as(u32, 2), st.scale);

    output_listener.done.?(st, null);
    output_listener.done.?(st, null);
    try std.testing.expectEqual(@as(u32, 2), st.done_count);

    output_listener.name.?(st, null, "DP-3");
    try std.testing.expectEqual(@as(usize, 4), st.name_len);
    try std.testing.expectEqualStrings("DP-3", st.name_buf[0..st.name_len]);

    // Over-long names are truncated to name_buf without overflowing.
    const long_name = "HDMI-A-1-very-long-output-name-0123456789";
    output_listener.name.?(st, null, long_name);
    try std.testing.expectEqual(st.name_buf.len, st.name_len);
    try std.testing.expectEqualStrings(long_name[0..st.name_buf.len], st.name_buf[0..]);

    // Geometry and description are accepted without changing state or crashing.
    output_listener.geometry.?(st, null, 0, 0, 600, 340, 0, "Mango", "virtual", 0);
    output_listener.description.?(st, null, "Virtual output");
    try std.testing.expectEqual(@as(i32, 1920), st.width);
    try std.testing.expectEqual(@as(i32, 1080), st.height);
}

test "global_remove: unknown name is a no-op" {
    var s: Session = .{ .display = undefined };
    registry_listener.global_remove.?(&s, null, 42);
    try std.testing.expect(!s.closed);
}

test "global_remove: removing an output name clears its slot and state" {
    var s: Session = .{ .display = undefined };
    const out: *p.wl_output = @ptrFromInt(0x1000);
    s.g.outputs[0] = out;
    s.g.outputs[1] = out;
    s.g.output_count = 2;
    s.output_names[0] = 9;
    s.output_names[1] = 10;
    s.output_states[0] = .{ .width = 1920, .height = 1080, .scale = 2, .done_count = 3 };
    try std.testing.expectEqual(out, s.removeOutput(9).?);
    try std.testing.expect(s.g.outputs[0] == null);
    try std.testing.expect(s.g.outputs[1] != null);
    try std.testing.expectEqual(@as(u32, 0), s.output_names[0]);
    try std.testing.expectEqual(@as(u32, 10), s.output_names[1]);
    try std.testing.expectEqual(@as(usize, 1), s.g.output_count);
    try std.testing.expect(s.removeOutput(9) == null);
    try std.testing.expectEqual(@as(i32, 0), s.output_states[0].width);
    try std.testing.expectEqual(@as(u32, 1), s.output_states[0].scale);
    try std.testing.expect(!s.closed);
}

test "global_remove: required globals clear pointer and close the session" {
    var sc: Session = .{ .display = undefined };
    sc.g.compositor = @ptrFromInt(0x1000);
    sc.compositor_name = 5;
    registry_listener.global_remove.?(&sc, null, 5);
    try std.testing.expect(sc.g.compositor == null);
    try std.testing.expect(sc.closed);

    var ss: Session = .{ .display = undefined };
    ss.g.shm = @ptrFromInt(0x2000);
    ss.shm_name = 6;
    registry_listener.global_remove.?(&ss, null, 6);
    try std.testing.expect(ss.g.shm == null);
    try std.testing.expect(ss.closed);

    var sl: Session = .{ .display = undefined };
    sl.g.layer_shell = @ptrFromInt(0x3000);
    sl.layer_shell_name = 7;
    registry_listener.global_remove.?(&sl, null, 7);
    try std.testing.expect(sl.g.layer_shell == null);
    try std.testing.expect(sl.closed);
}

pub fn connect() !*p.wl_display {
    return p.wl_display_connect(null) orelse error.WaylandConnectFailed;
}

pub fn connectSession() !*Session {
    const display = try connect();
    const session = std.heap.page_allocator.create(Session) catch |err| {
        p.wl_display_disconnect(display);
        return err;
    };
    session.* = .{ .display = display };
    errdefer session.disconnect();
    const reg_proxy = p.darth_display_get_registry(display) orelse return error.RegistryFailed;
    const registry: *p.wl_registry = @ptrCast(reg_proxy);
    _ = p.wl_proxy_add_listener(@ptrCast(registry), @ptrCast(&registry_listener), session);
    if (p.wl_display_roundtrip(display) < 0) return error.RoundtripFailed;
    if (p.wl_display_roundtrip(display) < 0) return error.RoundtripFailed;
    if (session.g.compositor == null or session.g.shm == null or session.g.layer_shell == null) {
        return error.MissingRequiredGlobals;
    }
    return session;
}
