const std = @import("std");
const mango = @import("../adapters/mango.zig");
const notify = @import("notify.zig");
const stats = @import("stats.zig");

pub const Font = opaque {};
const System = opaque {};
const Audio = opaque {};

pub const Status = extern struct {
    network: c_int = -1,
    bluetooth: c_int = -1,
    battery: c_int = -1,
    charging: c_int = 0,
    wifi: c_int = -1,
};
pub const Info = struct {
    status: Status = .{},
    // -2 = unavailable, -1 = muted, otherwise volume as a percentage.
    audio: c_int = -2,
    clock: [6]u8 = @splat(0),
    date: [16]u8 = @splat(0),
    font: ?*Font = null,
};

extern "c" fn darth_font_create() ?*Font;
extern "c" fn darth_font_destroy(font: ?*Font) void;
extern "c" fn darth_audio_create() ?*Audio;
extern "c" fn darth_audio_destroy(audio: ?*Audio) void;
extern "c" fn darth_audio_fd(audio: *Audio) c_int;
extern "c" fn darth_audio_dispatch(audio: *Audio) c_int;
extern "c" fn darth_audio_step(audio: *Audio, delta_percent: c_int) c_int;
extern "c" fn darth_audio_toggle_mute(audio: *Audio) c_int;
extern "c" fn darth_status_create() ?*System;
extern "c" fn darth_status_destroy(system: ?*System) void;
extern "c" fn darth_status_fd(system: *System) c_int;
extern "c" fn darth_status_dispatch(system: *System, status: *Status) c_int;
extern "c" fn darth_clock(clock: *[6]u8, date: *[16]u8) void;
extern "c" fn darth_timer_create() c_int;
extern "c" fn darth_timer_arm(fd: c_int, retry_ms: u32) c_int;
extern "c" fn darth_timer_drain(fd: c_int) void;
extern "c" fn darth_epoll_add(epfd: c_int, fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;

pub const Live = struct {
    watch: mango.Watch = .{},
    info: Info = .{},
    system: ?*System = null,
    audio: ?*Audio = null,
    system_fd: c_int = -1,
    audio_fd: c_int = -1,
    timer: c_int = -1,
    epoll: c_int = -1,
    revision: usize = 0,
    notify: ?notify.Service = null,
    notify_fd: c_int = -1,
    last_notify_rev: u32 = 0,
    stats_state: ?stats.Service = null,
    stats: stats.Sample = .{
        .cpu_pct = 0,
        .ram_used_kb = 0,
        .ram_total_kb = 0,
        .disk_pct = 0,
        .net_rx_bps = 0,
        .net_tx_bps = 0,
    },
    // Field name differs from the dnd() method because Zig forbids both
    // sharing one name in the same struct.
    dnd_on: bool = false,

    fn add(self: *Live, fd: c_int) !void {
        if (fd >= 0 and darth_epoll_add(self.epoll, fd) != 0) return error.EpollAddFailed;
    }

    pub fn init(self: *Live, epoll: c_int) !void {
        self.epoll = epoll;
        self.info.font = darth_font_create() orelse return error.FontUnavailable;
        self.timer = darth_timer_create();
        if (self.timer < 0) return error.TimerFailed;
        try self.add(self.timer);
        self.system = darth_status_create();
        if (self.system) |system| {
            _ = darth_status_dispatch(system, &self.info.status);
            self.system_fd = darth_status_fd(system);
            try self.add(self.system_fd);
        }
        self.stats_state = stats.Service.create();
        // Notification daemon is optional: no session bus or a name already
        // owned by another daemon must never block startup.
        if (notify.Service.create()) |service| {
            var svc = service;
            const fd = svc.fd();
            if (fd >= 0) {
                if (self.add(fd)) |_| {
                    self.notify = svc;
                    self.notify_fd = fd;
                    self.last_notify_rev = svc.revision();
                } else |_| {
                    svc.destroy();
                }
            } else {
                svc.destroy();
            }
        }
        try self.tick();
    }

    pub fn deinit(self: *Live) void {
        if (self.notify) |*service| {
            service.destroy();
            self.notify = null;
        }
        self.notify_fd = -1;
        if (self.stats_state) |*state| {
            state.destroy();
            self.stats_state = null;
        }
        self.watch.stop();
        if (self.timer >= 0) _ = close(self.timer);
        darth_audio_destroy(self.audio);
        darth_status_destroy(self.system);
        darth_font_destroy(self.info.font);
    }

    fn arm(self: *Live) !void {
        const delay = if (self.watch.fd < 0) self.watch.retry_ms else 0;
        if (darth_timer_arm(self.timer, delay) != 0) return error.TimerFailed;
        if (delay > 0) self.watch.retry_ms = @min(delay * 2, 10000);
    }

    fn tick(self: *Live) !void {
        const old = self.info.clock;
        darth_clock(&self.info.clock, &self.info.date);
        if (!std.mem.eql(u8, &old, &self.info.clock)) self.revision +%= 1;
        if (self.watch.fd < 0) try self.add(self.watch.start());
        if (self.audio == null) {
            self.audio = darth_audio_create();
            if (self.audio) |audio| {
                self.audio_fd = darth_audio_fd(audio);
                try self.add(self.audio_fd);
            }
        }
        if (self.notify) |*service| {
            _ = service.expire(nowMs());
            self.syncNotifyRevision();
        }
        try self.arm();
    }

    fn syncNotifyRevision(self: *Live) void {
        const service = if (self.notify) |*svc| svc else return;
        const rev = service.revision();
        if (rev != self.last_notify_rev) {
            self.last_notify_rev = rev;
            self.revision +%= 1;
        }
    }

    fn nowMs() u64 {
        var ts: std.c.timespec = undefined;
        if (std.c.clock_gettime(std.posix.CLOCK.MONOTONIC, &ts) < 0) return 0;
        return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / 1_000_000;
    }

    pub fn setDnd(self: *Live, on: bool) void {
        self.dnd_on = on;
        if (self.notify) |*service| {
            service.setDnd(on);
            // The caller bumps the render revision; absorb the service bump.
            self.last_notify_rev = service.revision();
        }
    }

    pub fn dnd(self: *const Live) bool {
        return self.dnd_on;
    }

    /// Adjusts the default sink volume by delta_percent; no-op without audio.
    pub fn volumeStep(self: *Live, delta: i32) void {
        const audio = self.audio orelse return;
        _ = darth_audio_step(audio, @intCast(delta));
    }

    /// Toggles the default sink mute state; no-op without audio.
    pub fn volumeToggleMute(self: *Live) void {
        const audio = self.audio orelse return;
        _ = darth_audio_toggle_mute(audio);
    }

    /// Samples system stats on demand; keeps the previous sample on error.
    pub fn sampleStats(self: *Live) void {
        const state = if (self.stats_state) |*s| s else return;
        self.stats = state.sample() catch return;
    }

    pub fn notifyCount(self: *const Live) usize {
        const service = self.notify orelse return 0;
        var copy = service;
        const n = copy.count();
        return if (n > 0) @intCast(n) else 0;
    }

    pub fn notifyGet(self: *Live, index: usize, out: *notify.Notification) bool {
        const service = if (self.notify) |*svc| svc else return false;
        out.* = service.get(index) catch return false;
        return true;
    }

    pub fn notifyDismiss(self: *Live, id: u32) void {
        const service = if (self.notify) |*svc| svc else return;
        _ = service.dismiss(id);
        self.syncNotifyRevision();
    }

    pub fn notifyInvoke(self: *Live, id: u32, action: i32) void {
        if (action < 0) return;
        const service = if (self.notify) |*svc| svc else return;
        _ = service.invoke(id, @intCast(action));
        self.syncNotifyRevision();
    }

    pub fn dispatch(self: *Live, fd: c_int) !void {
        if (fd == self.timer) {
            darth_timer_drain(fd);
            try self.tick();
        } else if (fd == self.watch.fd) {
            const previous = self.watch.state.revision;
            if (!self.watch.drain()) {
                self.watch.stop();
                try self.arm();
            }
            if (self.watch.state.revision != previous) self.revision +%= 1;
        } else if (fd == self.system_fd) {
            const old = self.info.status;
            if (darth_status_dispatch(self.system.?, &self.info.status) < 0) self.system_fd = -1;
            if (!std.meta.eql(old, self.info.status)) self.revision +%= 1;
        } else if (fd == self.audio_fd) {
            var value = darth_audio_dispatch(self.audio.?);
            if (value == -3) {
                darth_audio_destroy(self.audio);
                self.audio = null;
                self.audio_fd = -1;
                value = -2;
            }
            if (value != self.info.audio) {
                self.info.audio = value;
                self.revision +%= 1;
            }
        } else if (self.notify != null and fd == self.notify_fd) {
            const service = &self.notify.?;
            if (service.dispatch()) |_| {
                self.syncNotifyRevision();
            } else |_| {
                // Bus disconnected: drop the service and ignore the dead fd.
                service.destroy();
                self.notify = null;
                self.notify_fd = -1;
            }
        }
    }
};

test "setDnd stores flag without a notify service" {
    var state: Live = .{};
    try std.testing.expect(!state.dnd());
    state.revision = 7;
    state.setDnd(true);
    try std.testing.expect(state.dnd());
    try std.testing.expectEqual(@as(usize, 7), state.revision);
    state.setDnd(false);
    try std.testing.expect(!state.dnd());
}

test "sampleStats reads values when the state is available" {
    var state: Live = .{};
    state.stats_state = stats.Service.create() orelse return error.SkipZigTest;
    defer if (state.stats_state) |*s| s.destroy();
    state.sampleStats();
    try std.testing.expect(state.stats.ram_total_kb > 0);
    try std.testing.expect(state.stats.ram_used_kb <= state.stats.ram_total_kb);
    try std.testing.expect(state.stats.disk_pct <= 100);
    try std.testing.expectEqual(@as(usize, 0), state.revision);
}

test "volume controls are inert without an audio service" {
    var state: Live = .{};
    state.revision = 3;
    state.volumeStep(5);
    state.volumeStep(-5);
    state.volumeToggleMute();
    try std.testing.expectEqual(@as(usize, 3), state.revision);
}

test "notify wrappers are inert without a service" {
    var state: Live = .{};
    var out: notify.Notification = undefined;
    try std.testing.expectEqual(@as(usize, 0), state.notifyCount());
    try std.testing.expect(!state.notifyGet(0, &out));
    try std.testing.expect(!state.notifyGet(3, &out));
    state.notifyDismiss(1);
    state.notifyInvoke(1, 0);
    state.notifyInvoke(1, -1);
    state.sampleStats();
    try std.testing.expectEqual(@as(u64, 0), state.stats.ram_total_kb);
    try std.testing.expectEqual(@as(usize, 0), state.revision);
}
