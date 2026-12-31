const std = @import("std");
const mango = @import("../adapters/mango.zig");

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
        try self.tick();
    }

    pub fn deinit(self: *Live) void {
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
        try self.arm();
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
        }
    }
};
