const std = @import("std");
const p = @import("protocols.zig");

extern "c" fn memfd_create(name: [*:0]const u8, flags: c_uint) c_int;
extern "c" fn ftruncate(fd: c_int, length: i64) c_int;
extern "c" fn mmap(addr: ?*anyopaque, length: usize, prot: c_int, flags: c_int, fd: c_int, offset: i64) ?*anyopaque;
extern "c" fn munmap(addr: ?*anyopaque, length: usize) c_int;
extern "c" fn close(fd: c_int) c_int;

const MFD_CLOEXEC: c_uint = 0x1;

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
        const self: *ShmBuffer = @ptrCast(@alignCast(data.?));
        if (self.buffer == buffer) self.busy = false;
    }

    pub fn destroy(self: *ShmBuffer) void {
        if (self.buffer) |b| p.darth_buffer_destroy(b);
        if (self.pool) |pool| p.darth_shm_pool_destroy(pool);
        if (self.byte_len > 0) _ = munmap(self.ptr, self.byte_len);
        if (self.fd >= 0) _ = close(self.fd);
        self.* = .{};
    }

    fn byteSize(w: u32, h: u32) !usize {
        if (w == 0 or h == 0) return error.EmptyBuffer;
        const size = @as(u64, w) * h;
        if (size > std.math.maxInt(i32) / 4) return error.BufferTooLarge;
        return @intCast(size * 4);
    }

    pub fn init(self: *ShmBuffer, shm: *p.wl_shm, w: u32, h: u32) !void {
        const size = try byteSize(w, h);
        const stride = w * 4;
        const fd = memfd_create("darth-shm", MFD_CLOEXEC);
        if (fd < 0) return error.MemfdFailed;
        errdefer _ = close(fd);
        if (ftruncate(fd, @intCast(size)) != 0) return error.FtruncateFailed;
        const map = mmap(null, size, 3, 1, fd, 0);
        if (map == null or @intFromPtr(map) == std.math.maxInt(usize)) return error.MmapFailed;
        errdefer _ = munmap(map, size);
        const pool = p.darth_shm_create_pool(shm, fd, @intCast(size)) orelse return error.PoolFailed;
        errdefer p.darth_shm_pool_destroy(pool);
        const buffer = p.darth_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), @intCast(stride), p.WL_SHM_FORMAT_ARGB8888) orelse return error.BufferFailed;
        errdefer p.darth_buffer_destroy(buffer);
        if (p.wl_proxy_add_listener(@ptrCast(buffer), @ptrCast(&buffer_listener), self) != 0) return error.ListenerFailed;
        self.* = .{
            .pool = pool,
            .buffer = buffer,
            .ptr = @ptrCast(@alignCast(map)),
            .byte_len = size,
            .w = w,
            .h = h,
            .fd = fd,
        };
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

test "a stale release cannot unlock a replacement buffer" {
    var b = ShmBuffer{ .busy = true, .buffer = @ptrFromInt(0x2000) };
    ShmBuffer.onRelease(&b, @ptrFromInt(0x1000));
    try std.testing.expect(!canCommit(&b));
    ShmBuffer.onRelease(&b, b.buffer);
    try std.testing.expect(canCommit(&b));
}

test "shm pool size must fit the signed Wayland size field" {
    try std.testing.expectEqual(@as(usize, 144000), try ShmBuffer.byteSize(1000, 36));
    try std.testing.expectError(error.BufferTooLarge, ShmBuffer.byteSize(1 << 29, 1));
    try std.testing.expectError(error.BufferTooLarge, ShmBuffer.byteSize(0xffffffff, 0xffffffff));
}
