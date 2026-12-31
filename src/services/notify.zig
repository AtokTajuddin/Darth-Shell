const std = @import("std");

const Notify = opaque {};

pub const Notification = extern struct {
    id: u32,
    app: [64]u8,
    summary: [128]u8,
    body: [256]u8,
    urgency: u8,
    expire_at_ms: u64,
    action_count: u8,
    action_key: [4][32]u8,
    action_label: [4][48]u8,
};

extern "c" fn darth_notify_create() ?*Notify;
extern "c" fn darth_notify_destroy(state: ?*Notify) void;
extern "c" fn darth_notify_fd(state: *Notify) c_int;
extern "c" fn darth_notify_dispatch(state: *Notify, revision: *u32) c_int;
extern "c" fn darth_notify_count(state: *Notify) c_int;
extern "c" fn darth_notify_get(state: *Notify, index: c_int, out: *Notification) c_int;
extern "c" fn darth_notify_dismiss(state: *Notify, id: u32) c_int;
extern "c" fn darth_notify_invoke(state: *Notify, id: u32, action_index: c_int) c_int;
extern "c" fn darth_notify_set_dnd(state: *Notify, on: c_int) void;
extern "c" fn darth_notify_dnd(state: *Notify) c_int;
extern "c" fn darth_notify_expire(state: *Notify, now_ms: u64, revision: *u32) c_int;
extern "c" fn darth_notify_revision(state: *Notify) u32;

/// Slice of a fixed C char buffer up to the first NUL byte.
pub fn text(buf: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, buf, 0) orelse buf.len;
    return buf[0..end];
}

pub const Service = struct {
    handle: *Notify,
    seen_revision: u32 = 0,

    pub fn create() ?Service {
        const handle = darth_notify_create() orelse return null;
        return .{ .handle = handle };
    }

    pub fn destroy(self: *Service) void {
        darth_notify_destroy(self.handle);
    }

    pub fn fd(self: *Service) c_int {
        return darth_notify_fd(self.handle);
    }

    /// Drain pending bus traffic. Returns true when the revision changed.
    /// Caller must drop the service when this returns error.BusDisconnected.
    pub fn dispatch(self: *Service) error{BusDisconnected}!bool {
        var rev: u32 = 0;
        const result = darth_notify_dispatch(self.handle, &rev);
        const changed = rev != self.seen_revision;
        self.seen_revision = rev;
        if (result < 0) return error.BusDisconnected;
        return changed;
    }

    pub fn count(self: *Service) c_int {
        return darth_notify_count(self.handle);
    }

    pub fn get(self: *Service, index: usize) error{InvalidIndex}!Notification {
        var out: Notification = undefined;
        if (index > std.math.maxInt(c_int)) return error.InvalidIndex;
        if (darth_notify_get(self.handle, @intCast(index), &out) != 0) return error.InvalidIndex;
        return out;
    }

    pub fn dismiss(self: *Service, id: u32) bool {
        return darth_notify_dismiss(self.handle, id) == 0;
    }

    pub fn invoke(self: *Service, id: u32, action_index: usize) bool {
        if (action_index > std.math.maxInt(c_int)) return false;
        return darth_notify_invoke(self.handle, id, @intCast(action_index)) == 0;
    }

    pub fn setDnd(self: *Service, on: bool) void {
        darth_notify_set_dnd(self.handle, @intFromBool(on));
    }

    pub fn dnd(self: *Service) bool {
        return darth_notify_dnd(self.handle) != 0;
    }

    /// Remove timed out entries. Returns true when at least one entry expired.
    pub fn expire(self: *Service, now_ms: u64) bool {
        var rev: u32 = 0;
        const removed = darth_notify_expire(self.handle, now_ms, &rev);
        const changed = rev != self.seen_revision;
        self.seen_revision = rev;
        return removed > 0 and changed;
    }

    pub fn revision(self: *Service) u32 {
        return darth_notify_revision(self.handle);
    }
};

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn system(command: [*:0]const u8) c_int;
extern "c" fn usleep(usec: c_uint) c_int;

fn runCommand(command: [*:0]const u8) void {
    _ = system(command);
}

fn pump(svc: *Service, want_count: c_int, want_summary: ?[]const u8) bool {
    var tries: usize = 0;
    while (tries < 500) : (tries += 1) {
        _ = svc.dispatch() catch return false;
        if (svc.count() >= want_count) {
            if (want_summary) |want| {
                const newest: usize = @intCast(svc.count() - 1);
                const item = svc.get(newest) catch {
                    _ = usleep(10_000);
                    continue;
                };
                if (!std.mem.eql(u8, text(&item.summary), want)) {
                    _ = usleep(10_000);
                    continue;
                }
            }
            _ = svc.dispatch() catch {};
            return true;
        }
        _ = usleep(10_000);
    }
    return false;
}

test "notification layout matches C ABI" {
    try std.testing.expectEqual(@as(usize, 456), @offsetOf(Notification, "expire_at_ms"));
    try std.testing.expectEqual(@as(usize, 464), @offsetOf(Notification, "action_count"));
    try std.testing.expectEqual(@as(usize, 465), @offsetOf(Notification, "action_key"));
    try std.testing.expectEqual(@as(usize, 593), @offsetOf(Notification, "action_label"));
    try std.testing.expectEqual(@as(usize, 792), @sizeOf(Notification));
}

test "text slices at first NUL" {
    const raw = [_]u8{ 'a', 'b', 0, 'c', 0 };
    try std.testing.expectEqualStrings("ab", text(&raw));
    try std.testing.expectEqualStrings("abc", text("abc"));
}

test "functional notifications over private session bus" {
    if (getenv("DARTH_NOTIFY_FUNCTIONAL") == null) return error.SkipZigTest;
    if (getenv("DBUS_SESSION_BUS_ADDRESS") == null) return error.SkipZigTest;

    var svc = Service.create() orelse return error.CreateFailed;
    defer svc.destroy();
    try std.testing.expect(svc.fd() >= 0);
    try std.testing.expectEqual(@as(c_int, 0), svc.count());
    try std.testing.expectEqual(@as(u32, 0), svc.revision());
    try std.testing.expect(!svc.dnd());

    // A second server must fail while the well-known name is owned.
    try std.testing.expect(Service.create() == null);

    // 1. New notification through the real notify-send client.
    var t1 = try std.Thread.spawn(.{}, runCommand, .{"timeout 5 notify-send -a DarthTest -u critical -t 500 'Hello' 'World'"});
    try std.testing.expect(pump(&svc, 1, "Hello"));
    t1.join();
    const first = try svc.get(0);
    try std.testing.expect(first.id != 0);
    try std.testing.expectEqualStrings("DarthTest", text(&first.app));
    try std.testing.expectEqualStrings("Hello", text(&first.summary));
    try std.testing.expectEqualStrings("World", text(&first.body));
    try std.testing.expectEqual(@as(u8, 2), first.urgency);
    try std.testing.expectEqual(@as(u8, 0), first.action_count);
    try std.testing.expect(first.expire_at_ms != 0);
    try std.testing.expect(svc.revision() >= 1);
    try std.testing.expect(!(try svc.dispatch()));

    // 2. Replace keeps the id and updates the entry in place.
    var replace_buf: [256]u8 = undefined;
    const replace_cmd = try std.mem.printSentinel(&replace_buf, "timeout 5 notify-send -a DarthTest -r {d} -t 500 'Replaced' 'New body'", .{first.id}, 0);
    var t2 = try std.Thread.spawn(.{}, runCommand, .{replace_cmd.ptr});
    try std.testing.expect(pump(&svc, 1, "Replaced"));
    t2.join();
    try std.testing.expectEqual(@as(c_int, 1), svc.count());
    const replaced = try svc.get(0);
    try std.testing.expectEqual(first.id, replaced.id);
    try std.testing.expectEqualStrings("New body", text(&replaced.body));

    // 3. DND stores new entries, timeout 0 never expires.
    svc.setDnd(true);
    try std.testing.expect(svc.dnd());
    var t3 = try std.Thread.spawn(.{}, runCommand, .{"timeout 5 notify-send -a DarthTest -t 0 'Persistent' 'Stays'"});
    try std.testing.expect(pump(&svc, 2, "Persistent"));
    t3.join();
    try std.testing.expect(svc.dnd());
    svc.setDnd(false);
    try std.testing.expect(!svc.dnd());
    const persistent = try svc.get(1);
    try std.testing.expectEqualStrings("Persistent", text(&persistent.summary));
    try std.testing.expectEqual(@as(u64, 0), persistent.expire_at_ms);

    // 4. Dismiss removes the entry by id.
    try std.testing.expect(svc.dismiss(first.id));
    try std.testing.expectEqual(@as(c_int, 1), svc.count());
    try std.testing.expect(!svc.dismiss(first.id));

    // 5. Expire sweeps only entries with a deadline.
    var t4 = try std.Thread.spawn(.{}, runCommand, .{"timeout 5 notify-send -a DarthTest -t 100 'Short' 'Bye'"});
    try std.testing.expect(pump(&svc, 2, "Short"));
    t4.join();
    try std.testing.expect(svc.expire(std.math.maxInt(u64)));
    try std.testing.expectEqual(@as(c_int, 1), svc.count());
    try std.testing.expect(!svc.expire(std.math.maxInt(u64)));
    try std.testing.expect(svc.dismiss(persistent.id));
    try std.testing.expectEqual(@as(c_int, 0), svc.count());

    // 6. Actions are stored and invoking removes the entry.
    var t5 = try std.Thread.spawn(.{}, runCommand, .{"timeout 5 notify-send -a DarthTest -A default=Open --wait 'Action' 'Pick'"});
    try std.testing.expect(pump(&svc, 1, "Action"));
    const action = try svc.get(0);
    try std.testing.expectEqual(@as(u8, 1), action.action_count);
    try std.testing.expectEqualStrings("default", text(&action.action_key[0]));
    try std.testing.expectEqualStrings("Open", text(&action.action_label[0]));
    try std.testing.expect(!svc.invoke(action.id, 1));
    try std.testing.expect(svc.invoke(action.id, 0));
    try std.testing.expectEqual(@as(c_int, 0), svc.count());
    t5.join();
}
