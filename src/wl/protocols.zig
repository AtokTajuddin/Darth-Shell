const std = @import("std");

pub const WlInterface = extern struct {
    name: ?[*:0]const u8 = null,
    version: c_int = 0,
    method_count: c_int = 0,
    methods: ?*const anyopaque = null,
    event_count: c_int = 0,
    events: ?*const anyopaque = null,
};

pub const wl_display = opaque {};
pub const wl_registry = opaque {};
pub const wl_compositor = opaque {};
pub const wl_surface = opaque {};
pub const wl_shm = opaque {};
pub const wl_shm_pool = opaque {};
pub const wl_buffer = opaque {};
pub const wl_callback = opaque {};
pub const wl_output = opaque {};
pub const wl_proxy = opaque {};

// Core libwayland-client exports.
pub extern "c" fn wl_display_connect(name: ?[*:0]const u8) ?*wl_display;
pub extern "c" fn wl_display_disconnect(d: *wl_display) void;
pub extern "c" fn wl_display_get_fd(d: *wl_display) c_int;
pub extern "c" fn wl_display_dispatch(d: *wl_display) c_int;
pub extern "c" fn wl_display_dispatch_pending(d: *wl_display) c_int;
pub extern "c" fn wl_display_roundtrip(d: *wl_display) c_int;
pub extern "c" fn wl_display_flush(d: *wl_display) c_int;
pub extern "c" fn wl_display_prepare_read(d: *wl_display) c_int;
pub extern "c" fn wl_display_read_events(d: *wl_display) c_int;
pub extern "c" fn wl_display_cancel_read(d: *wl_display) void;
pub extern "c" fn wl_display_get_error(d: *wl_display) c_int;
pub extern "c" fn wl_proxy_add_listener(proxy: *anyopaque, implementation: *const anyopaque, data: ?*anyopaque) c_int;
pub extern "c" fn wl_proxy_destroy(proxy: *anyopaque) void;
pub extern "c" fn wl_proxy_get_version(proxy: *anyopaque) u32;

// Thin wrappers compiled from src/wl/shim.c over the wayland-scanner headers.
pub extern "c" fn darth_iface_wl_registry() *const WlInterface;
pub extern "c" fn darth_iface_wl_compositor() *const WlInterface;
pub extern "c" fn darth_iface_wl_shm() *const WlInterface;
pub extern "c" fn darth_iface_wl_output() *const WlInterface;
pub extern "c" fn darth_iface_wl_surface() *const WlInterface;
pub extern "c" fn darth_iface_wl_buffer() *const WlInterface;
pub extern "c" fn darth_iface_wl_callback() *const WlInterface;
pub extern "c" fn darth_iface_layer_shell() *const WlInterface;
pub extern "c" fn darth_iface_layer_surface() *const WlInterface;
pub extern "c" fn darth_display_get_registry(d: *wl_display) ?*wl_proxy;
pub extern "c" fn darth_registry_bind(r: *wl_registry, name: u32, iface: *const WlInterface, version: u32) ?*wl_proxy;
pub extern "c" fn darth_compositor_create_surface(c: *wl_compositor) ?*wl_surface;
pub extern "c" fn darth_shm_create_pool(shm: *wl_shm, fd: c_int, size: i32) ?*wl_shm_pool;
pub extern "c" fn darth_shm_pool_create_buffer(pool: *wl_shm_pool, offset: i32, width: i32, height: i32, stride: i32, format: u32) ?*wl_buffer;
pub extern "c" fn darth_seat_bind(registry: *wl_registry, name: u32, version: u32) ?*wl_proxy;
pub extern "c" fn darth_seat_destroy(seat: *wl_proxy) void;
pub extern "c" fn darth_seat_input(seat: *wl_proxy, ctx: *anyopaque, click: *const fn (*anyopaque, *wl_surface, i32, i32) callconv(.c) void, motion: *const fn (*anyopaque, *wl_surface, i32, i32) callconv(.c) void, key: *const fn (*anyopaque, u32) callconv(.c) void) void;
pub extern "c" fn darth_seat_enable_keyboard(seat: *wl_proxy, on: c_int) void;
pub extern "c" fn darth_set_input_region(compositor: *wl_compositor, surface: *wl_surface, x: i32, width: i32, height: i32) void;
pub extern "c" fn darth_output_release(output: *wl_output) void;
pub extern "c" fn darth_shm_pool_destroy(p: *wl_shm_pool) void;
pub extern "c" fn darth_buffer_destroy(b: *wl_buffer) void;
pub extern "c" fn darth_surface_attach(s: *wl_surface, b: ?*wl_buffer, x: i32, y: i32) void;
pub extern "c" fn darth_surface_damage(s: *wl_surface, x: i32, y: i32, w: i32, h: i32) void;
pub extern "c" fn darth_surface_damage_buffer(s: *wl_surface, x: i32, y: i32, w: i32, h: i32) void;
pub extern "c" fn darth_surface_destroy(s: *wl_surface) void;
pub extern "c" fn darth_surface_commit(s: *wl_surface) void;
pub extern "c" fn darth_surface_frame(s: *wl_surface) ?*wl_callback;
pub extern "c" fn darth_surface_ignore_input(compositor: *wl_compositor, surface: *wl_surface) void;
pub extern "c" fn darth_layer_shell_get_surface(shell: *wl_proxy, s: *wl_surface, o: ?*wl_output, layer: u32, namespace: [*:0]const u8) ?*wl_proxy;
pub extern "c" fn darth_layer_surface_set_size(ls: *wl_proxy, w: u32, h: u32) void;
pub extern "c" fn darth_layer_surface_set_anchor(ls: *wl_proxy, anchor: u32) void;
pub extern "c" fn darth_layer_surface_set_exclusive_zone(ls: *wl_proxy, zone: i32) void;
pub extern "c" fn darth_layer_surface_set_margin(ls: *wl_proxy, top: i32, right: i32, bottom: i32, left: i32) void;
pub extern "c" fn darth_layer_surface_set_keyboard_interactivity(ls: *wl_proxy, kb: u32) void;
pub extern "c" fn darth_layer_surface_ack_configure(ls: *wl_proxy, serial: u32) void;
pub extern "c" fn darth_layer_surface_destroy(ls: *wl_proxy) void;

// Protocol constants (wlr-layer-shell-unstable-v1).
pub const ZWLR_LAYER_SHELL_V1_LAYER_TOP: u32 = 2;
pub const ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY: u32 = 3;
pub const ANCHOR_TOP: u32 = 1;
pub const ANCHOR_BOTTOM: u32 = 2;
pub const ANCHOR_LEFT: u32 = 4;
pub const ANCHOR_RIGHT: u32 = 8;
pub const KEYBOARD_INTERACTIVITY_NONE: u32 = 0;
pub const KEYBOARD_INTERACTIVITY_EXCLUSIVE: u32 = 1;
pub const WL_SHM_FORMAT_ARGB8888: u32 = 0;

pub fn ifaceName(iface: *const WlInterface) []const u8 {
    return std.mem.span(iface.name.?);
}

test "protocol symbols" {
    try std.testing.expectEqualStrings("wl_registry", ifaceName(darth_iface_wl_registry()));
    try std.testing.expectEqualStrings("wl_compositor", ifaceName(darth_iface_wl_compositor()));
    try std.testing.expectEqualStrings("wl_shm", ifaceName(darth_iface_wl_shm()));
    try std.testing.expectEqualStrings("wl_output", ifaceName(darth_iface_wl_output()));
    try std.testing.expectEqualStrings("zwlr_layer_shell_v1", ifaceName(darth_iface_layer_shell()));
    try std.testing.expectEqualStrings("zwlr_layer_surface_v1", ifaceName(darth_iface_layer_surface()));
}
