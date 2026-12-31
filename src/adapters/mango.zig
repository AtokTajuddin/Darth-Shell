const std = @import("std");

extern "c" fn darth_mango_watch(pid: *c_int) c_int;
extern "c" fn darth_mango_reap() c_int;
extern "c" fn close(fd: c_int) c_int;
pub extern "c" fn darth_mango_view(tag: u32) void;

pub const Tag = struct {
    index: u32 = 0,
    is_active: bool = false,
    is_urgent: bool = false,
    client_count: u32 = 0,
};

pub const Monitor = struct {
    name: []const u8,
    active: bool = false,
    tags: []const Tag = &.{},
    active_client: ?struct {
        title: ?[]const u8 = null,
        appid: ?[]const u8 = null,
    } = null,
};

const Snapshot = struct { monitors: []const Monitor };

pub const State = struct {
    monitors: []const Monitor = &.{},
    revision: usize = 0,

    pub fn lookup(self: *const State, name: []const u8) ?Monitor {
        for (self.monitors) |monitor| {
            if (std.mem.eql(u8, monitor.name, name)) return monitor;
        }
        if (name.len == 0 and self.monitors.len == 1) return self.monitors[0];
        return null;
    }
};

pub const Watch = struct {
    fd: c_int = -1,
    pid: c_int = -1,
    used: usize = 0,
    discarding: bool = false,
    line: [64 * 1024]u8 = undefined,
    // Alternate arenas so a truncated or malformed event cannot invalidate the current snapshot.
    storage: [2][256 * 1024]u8 = undefined,
    state: State = .{},
    retry_ms: u32 = 500,

    pub fn start(self: *Watch) c_int {
        self.fd = darth_mango_watch(&self.pid);
        return self.fd;
    }

    pub fn stop(self: *Watch) void {
        if (self.fd >= 0) _ = close(self.fd);
        self.fd = -1;
        if (self.pid > 0) {
            _ = std.c.kill(self.pid, .KILL);
            _ = std.c.waitpid(self.pid, null, 0);
        }
        self.pid = -1;
        self.used = 0;
        self.discarding = false;
        self.state.monitors = &.{};
        self.state.revision +%= 1;
    }

    pub fn reap(self: *Watch) void {
        while (true) {
            const pid = darth_mango_reap();
            if (pid <= 0) return;
            if (self.pid == pid) self.pid = -1;
        }
    }

    fn parse(self: *Watch) void {
        var arena = std.heap.FixedBufferAllocator.init(&self.storage[(self.state.revision +% 1) % 2]);
        const snapshot = std.json.parseFromSliceLeaky(Snapshot, arena.allocator(), self.line[0..self.used], .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return;
        self.state.monitors = snapshot.monitors;
        self.state.revision +%= 1;
        self.retry_ms = 500;
    }

    fn feed(self: *Watch, bytes: []const u8) void {
        for (bytes) |byte| {
            if (byte == '\n') {
                if (!self.discarding and self.used != 0) self.parse();
                self.discarding = false;
                self.used = 0;
            } else if (self.used == self.line.len) {
                self.discarding = true;
            } else {
                self.line[self.used] = byte;
                self.used += 1;
            }
        }
    }

    pub fn drain(self: *Watch) bool {
        var buf: [4096]u8 = undefined;
        while (true) {
            const n = std.c.read(self.fd, &buf, buf.len);
            if (n == 0) return false;
            if (n < 0) switch (std.c.errno(n)) {
                .INTR => continue,
                .AGAIN => return true,
                else => return false,
            };
            self.feed(buf[0..@intCast(n)]);
        }
    }
};

test "fragmented and malformed events preserve the last per-output state" {
    var watch: Watch = .{};
    watch.feed("{\"monitors\":[{\"name\":\"DP-1\",\"active_client\":{\"title\":\"Editor\"},");
    watch.feed("\"tags\":[{\"index\":2,\"is_active\":true}]},{\"name\":\"HDMI-1\",\"active_client\":null}]}\n");
    watch.feed("{bad}\n{\"monitors\":[{\"name\":\"wrong\",\"tags\":false}]}\n");
    try std.testing.expectEqualStrings("Editor", watch.state.lookup("DP-1").?.active_client.?.title.?);
    try std.testing.expect(watch.state.lookup("DP-1").?.tags[0].is_active);
    try std.testing.expect(watch.state.lookup("HDMI-1").?.active_client == null);
    try std.testing.expect(watch.state.lookup("other") == null);
}

test "MangoWC 0.19.23 headless snapshot provides all nine tags" {
    var watch: Watch = .{};
    watch.feed(@embedFile("mango_fixture"));
    const monitor = watch.state.lookup("HEADLESS-1").?;
    try std.testing.expectEqual(@as(usize, 9), monitor.tags.len);
    try std.testing.expect(monitor.tags[0].is_active);
    try std.testing.expect(monitor.active_client.?.title == null);
}

test "oversized lines are discarded until the next newline" {
    var watch: Watch = .{};
    const chunk: [1024]u8 = @splat(120);
    for (0..65) |_| watch.feed(&chunk);
    watch.feed("\n" ++ @embedFile("mango_fixture"));
    try std.testing.expect(watch.state.lookup("HEADLESS-1") != null);
}
