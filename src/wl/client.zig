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

    fn global(data: ?*anyopaque, registry_opt: ?*p.wl_registry, name: u32, iface: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Session = @ptrCast(@alignCast(data.?));
        const registry = registry_opt.?;
        const iface_name = std.mem.span(iface);
        if (std.mem.eql(u8, iface_name, "wl_compositor")) {
            const v = minVersion(version, 4);
            if (bind(registry, name, p.darth_iface_wl_compositor(), v)) |proxy| {
                self.g.compositor = @ptrCast(proxy);
                self.g.compositor_version = v;
            }
        } else if (std.mem.eql(u8, iface_name, "wl_shm")) {
            const v = minVersion(version, 1);
            if (bind(registry, name, p.darth_iface_wl_shm(), v)) |proxy| {
                self.g.shm = @ptrCast(proxy);
                self.g.shm_version = v;
            }
        } else if (std.mem.eql(u8, iface_name, "zwlr_layer_shell_v1")) {
            const v = minVersion(version, 4);
            if (bind(registry, name, p.darth_iface_layer_shell(), v)) |proxy| {
                self.g.layer_shell = proxy;
                self.g.layer_shell_version = v;
            }
        } else if (std.mem.eql(u8, iface_name, "wl_output")) {
            if (self.g.output_count >= MAX_OUTPUTS) return;
            const v = minVersion(version, 4);
            if (bind(registry, name, p.darth_iface_wl_output(), v)) |proxy| {
                const out: *p.wl_output = @ptrCast(proxy);
                const idx = self.g.output_count;
                self.g.outputs[idx] = out;
                self.g.output_count += 1;
                _ = p.wl_proxy_add_listener(@ptrCast(out), @ptrCast(&output_listener), &self.output_states[idx]);
            }
        }
    }

    fn globalRemove(data: ?*anyopaque, registry: ?*p.wl_registry, name: u32) callconv(.c) void {
        _ = data;
        _ = registry;
        _ = name;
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

pub fn connect() !*p.wl_display {
    return p.wl_display_connect(null) orelse error.WaylandConnectFailed;
}

pub fn connectSession() !*Session {
    const display = try connect();
    errdefer p.wl_display_disconnect(display);
    const session = try std.heap.page_allocator.create(Session);
    errdefer std.heap.page_allocator.destroy(session);
    session.* = .{ .display = display };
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
