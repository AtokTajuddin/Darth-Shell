const std = @import("std");
const p = @import("protocols.zig");

extern "c" fn memfd_create(name: [*:0]const u8, flags: c_uint) c_int;
extern "c" fn ftruncate(fd: c_int, length: i64) c_int;
extern "c" fn mmap(addr: ?*anyopaque, length: usize, prot: c_int, flags: c_int, fd: c_int, offset: i64) ?*anyopaque;
extern "c" fn munmap(addr: ?*anyopaque, length: usize) c_int;
extern "c" fn close(fd: c_int) c_int;

const BufferListener = extern struct {
    release: ?*const fn (data: ?*anyopaque, buffer: ?*p.wl_buffer) callconv(.c) void = null,
};

pub const ShmBuffer = struct {
    pool: ?*p.wl_shm_pool = null,
    buffer: ?*p.wl_buffer = null,
    ptr: [*]u32 = undefined,
    byte_len: usize = 0,
    w: u32 = 0,
    h: u32 = 0,
    fd: c_int = -1,
    busy: bool = false,

    pub fn pixels(self: *ShmBuffer) []u32 {
        return self.ptr[0 .. @as(usize, self.w) * self.h];
    }

    pub fn onRelease(data: ?*anyopaque, buffer: ?*p.wl_buffer) callconv(.c) void {
        _ = buffer;
        const self: *ShmBuffer = @ptrCast(@alignCast(data.?));
        self.busy = false;
    }

    pub fn destroy(self: *ShmBuffer) void {
        if (self.buffer) |b| p.darth_buffer_destroy(b);
        if (self.pool) |pool| p.darth_shm_pool_destroy(pool);
        if (self.byte_len > 0) _ = munmap(self.ptr, self.byte_len);
        if (self.fd >= 0) _ = close(self.fd);
        self.buffer = null;
        self.pool = null;
        self.fd = -1;
        self.byte_len = 0;
        self.busy = false;
    }

    pub fn init(self: *ShmBuffer, shm: *p.wl_shm, w: u32, h: u32) !void {
        const stride: usize = @as(usize, w) * 4;
        const size: usize = stride * h;
        if (w == 0 or h == 0 or size == 0) return error.EmptyBuffer;
        const fd = memfd_create("darth-shm", 0);
        if (fd < 0) return error.MemfdFailed;
        errdefer _ = close(fd);
        if (ftruncate(fd, @intCast(size)) != 0) return error.FtruncateFailed;
        const map = mmap(null, size, 3, 1, fd, 0);
        if (map == null or @intFromPtr(map) == std.math.maxInt(usize)) return error.MmapFailed;
        errdefer _ = munmap(map, size);
        const pool = p.darth_shm_create_pool(shm, fd, @intCast(size)) orelse return error.PoolFailed;
        errdefer p.darth_shm_pool_destroy(pool);
        const buffer = p.darth_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), @intCast(stride), p.WL_SHM_FORMAT_ARGB8888) orelse return error.BufferFailed;
        self.* = .{
            .pool = pool,
            .buffer = buffer,
            .ptr = @ptrCast(@alignCast(map)),
            .byte_len = size,
            .w = w,
            .h = h,
            .fd = fd,
            .busy = false,
        };
        _ = p.wl_proxy_add_listener(@ptrCast(buffer), @ptrCast(&buffer_listener), self);
    }
};

const buffer_listener = BufferListener{ .release = ShmBuffer.onRelease };

pub fn canCommit(b: *const ShmBuffer) bool {
    return !b.busy;
}

test "buffer busy state gates commit" {
    var b = ShmBuffer{ .busy = true };
    try std.testing.expect(!canCommit(&b));
    ShmBuffer.onRelease(&b, null);
    try std.testing.expect(canCommit(&b));
    b.busy = true;
    try std.testing.expect(!canCommit(&b));
}
