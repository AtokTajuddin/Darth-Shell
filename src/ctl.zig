const std = @import("std");

pub const Command = union(enum) {
    toggle_dashboard,
    toggle_launcher,
    close,
    reload,
    quit,
    dnd_toggle,
    volume_up,
    volume_down,
    volume_mute,
    osd_volume: u8,
};

pub fn parseCommand(line: []const u8) ?Command {
    const t = std.mem.trim(u8, line, " \t\r\n");
    if (std.mem.eql(u8, t, "toggle dashboard")) return .toggle_dashboard;
    if (std.mem.eql(u8, t, "toggle launcher")) return .toggle_launcher;
    if (std.mem.eql(u8, t, "close")) return .close;
    if (std.mem.eql(u8, t, "reload")) return .reload;
    if (std.mem.eql(u8, t, "quit")) return .quit;
    if (std.mem.eql(u8, t, "dnd toggle")) return .dnd_toggle;
    if (std.mem.eql(u8, t, "volume up")) return .volume_up;
    if (std.mem.eql(u8, t, "volume down")) return .volume_down;
    if (std.mem.eql(u8, t, "volume mute")) return .volume_mute;
    if (std.mem.startsWith(u8, t, "osd volume ")) {
        const value = std.fmt.parseInt(u8, t["osd volume ".len..], 10) catch return null;
        if (value > 100) return null;
        return .{ .osd_volume = value };
    }
    return null;
}

pub fn commandLine(cmd: Command, buf: []u8) []const u8 {
    return switch (cmd) {
        .toggle_dashboard => "toggle dashboard\n",
        .toggle_launcher => "toggle launcher\n",
        .close => "close\n",
        .reload => "reload\n",
        .quit => "quit\n",
        .dnd_toggle => "dnd toggle\n",
        .volume_up => "volume up\n",
        .volume_down => "volume down\n",
        .volume_mute => "volume mute\n",
        .osd_volume => |value| std.fmt.bufPrint(buf, "osd volume {d}\n", .{value}) catch "",
    };
}

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn getuid() c_uint;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn socket(domain: c_int, kind: c_int, protocol: c_int) c_int;
extern "c" fn bind(fd: c_int, addr: *const sockaddr_un, len: c_uint) c_int;
extern "c" fn listen(fd: c_int, backlog: c_int) c_int;
extern "c" fn accept4(fd: c_int, addr: ?*anyopaque, len: ?*anyopaque, flags: c_int) c_int;
extern "c" fn connect(fd: c_int, addr: *const sockaddr_un, len: c_uint) c_int;
extern "c" fn read(fd: c_int, buf: [*]u8, len: usize) isize;
extern "c" fn write(fd: c_int, buf: [*]const u8, len: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: c_uint) c_int;
extern "c" fn unlink(path: [*:0]const u8) c_int;

const sockaddr_un = extern struct {
    family: u16,
    path: [108]u8,
};

const AF_UNIX: c_int = @intCast(std.posix.AF.UNIX);
const SOCK_STREAM: c_int = @intCast(std.posix.SOCK.STREAM);
const SOCK_NONBLOCK: c_int = @intCast(std.posix.SOCK.NONBLOCK);
const SOCK_CLOEXEC: c_int = @intCast(std.posix.SOCK.CLOEXEC);

pub fn socketPath(buf: []u8) []const u8 {
    if (getenv("XDG_RUNTIME_DIR")) |dir| {
        const d = std.mem.span(dir);
        if (d.len > 0) {
            if (std.fmt.bufPrint(buf, "{s}/darth.sock", .{d})) |p| return p else |_| {}
        }
    }
    return std.fmt.bufPrint(buf, "/tmp/darth-{d}.sock", .{getuid()}) catch "";
}

fn fillAddr(addr: *sockaddr_un, path: []const u8) c_uint {
    addr.* = .{ .family = @intCast(std.posix.AF.UNIX), .path = @splat(0) };
    @memcpy(addr.path[0..path.len], path);
    return @intCast(@offsetOf(sockaddr_un, "path") + path.len + 1);
}

pub const Server = struct {
    fd: c_int = -1,
    path_buf: [108]u8 = @splat(0),
    bound: bool = false,

    pub fn init() !Server {
        var self: Server = .{};
        var buf: [256]u8 = undefined;
        const path = socketPath(&buf);
        if (path.len == 0 or path.len >= self.path_buf.len) return error.SocketPathTooLong;
        @memcpy(self.path_buf[0..path.len], path);
        self.path_buf[path.len] = 0;
        const path_z: [*:0]const u8 = @ptrCast(&self.path_buf);
        _ = unlink(path_z);
        const fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        if (fd < 0) return error.SocketFailed;
        errdefer _ = close(fd);
        var addr: sockaddr_un = undefined;
        const addr_len = fillAddr(&addr, path);
        if (bind(fd, &addr, addr_len) != 0) return error.BindFailed;
        errdefer _ = unlink(path_z);
        if (listen(fd, 8) != 0) return error.ListenFailed;
        if (chmod(path_z, 0o600) != 0) return error.ChmodFailed;
        self.fd = fd;
        self.bound = true;
        return self;
    }

    pub fn deinit(self: *Server) void {
        if (self.fd >= 0) _ = close(self.fd);
        if (self.bound) _ = unlink(@ptrCast(&self.path_buf));
        self.* = .{};
    }

    /// Drains all pending connections; each one carries one line up to 128 bytes.
    pub fn acceptAll(self: *Server, handler: *const fn (ctx: *anyopaque, cmd: Command) void, ctx: *anyopaque) void {
        while (true) {
            const client = accept4(self.fd, null, null, SOCK_NONBLOCK | SOCK_CLOEXEC);
            if (client < 0) break;
            defer _ = close(client);
            var buf: [128]u8 = undefined;
            const n = read(client, &buf, buf.len);
            if (n <= 0) continue;
            const got: usize = @intCast(n);
            // Partial lines are treated as a closed client.
            const newline = std.mem.indexOfScalar(u8, buf[0..got], '\n') orelse continue;
            const cmd = parseCommand(buf[0..newline]) orelse {
                _ = write(client, "err\n".ptr, 4);
                continue;
            };
            handler(ctx, cmd);
            _ = write(client, "ok\n".ptr, 3);
        }
    }
};

/// Sends one command to the running shell and waits for its ok/err reply.
/// A connection closed before the command was read is retried; the server
/// accepts non-blocking, so a fresh connection can close before our write.
pub fn send(cmd: Command) !void {
    var attempt: usize = 0;
    while (attempt < 4) : (attempt += 1) {
        sendOnce(cmd) catch |err| switch (err) {
            error.SendFailed, error.ReplyFailed => continue,
            else => return err,
        };
        return;
    }
    return error.SendFailed;
}

fn sendOnce(cmd: Command) !void {
    var buf: [256]u8 = undefined;
    const path = socketPath(&buf);
    if (path.len == 0 or path.len >= 108) return error.SocketPathTooLong;
    const fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return error.SocketFailed;
    defer _ = close(fd);
    var addr: sockaddr_un = undefined;
    const addr_len = fillAddr(&addr, path);
    if (connect(fd, &addr, addr_len) != 0) return error.ConnectFailed;
    var line_buf: [32]u8 = undefined;
    const line = commandLine(cmd, &line_buf);
    var written: usize = 0;
    while (written < line.len) {
        const n = write(fd, line.ptr + written, line.len - written);
        if (n <= 0) return error.SendFailed;
        written += @intCast(n);
    }
    var reply: [16]u8 = undefined;
    const rn = read(fd, &reply, reply.len);
    if (rn < 2) return error.ReplyFailed;
    if (reply[0] != 'o' or reply[1] != 'k') return error.CommandRejected;
}

/// True when another instance answers on the control socket.
pub fn probe() bool {
    var buf: [256]u8 = undefined;
    const path = socketPath(&buf);
    if (path.len == 0 or path.len >= 108) return false;
    const fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return false;
    defer _ = close(fd);
    var addr: sockaddr_un = undefined;
    const addr_len = fillAddr(&addr, path);
    return connect(fd, &addr, addr_len) == 0;
}

test "parseCommand handles every command and ignores invalid lines" {
    try std.testing.expectEqual(@as(?Command, .toggle_dashboard), parseCommand("toggle dashboard"));
    try std.testing.expectEqual(@as(?Command, .toggle_dashboard), parseCommand("  toggle dashboard\r\n"));
    try std.testing.expectEqual(@as(?Command, .toggle_launcher), parseCommand("toggle launcher"));
    try std.testing.expectEqual(@as(?Command, .toggle_launcher), parseCommand("  toggle launcher\r\n"));
    var line_buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("toggle launcher\n", commandLine(.toggle_launcher, &line_buf));
    try std.testing.expectEqual(@as(?Command, .close), parseCommand("close"));
    try std.testing.expectEqual(@as(?Command, .reload), parseCommand("reload"));
    try std.testing.expectEqual(@as(?Command, .quit), parseCommand("quit"));
    try std.testing.expectEqual(@as(?Command, .dnd_toggle), parseCommand("dnd toggle"));
    try std.testing.expectEqual(@as(?Command, .volume_up), parseCommand("volume up"));
    try std.testing.expectEqual(@as(?Command, .volume_down), parseCommand("volume down"));
    try std.testing.expectEqual(@as(?Command, .volume_mute), parseCommand("volume mute"));
    try std.testing.expectEqual(@as(?Command, .{ .osd_volume = 65 }), parseCommand("osd volume 65"));
    try std.testing.expectEqual(@as(?Command, .{ .osd_volume = 0 }), parseCommand("osd volume 0"));
    try std.testing.expectEqual(@as(?Command, .{ .osd_volume = 100 }), parseCommand("osd volume 100"));
    try std.testing.expectEqualStrings("volume up\n", commandLine(.volume_up, &line_buf));
    try std.testing.expectEqualStrings("volume down\n", commandLine(.volume_down, &line_buf));
    try std.testing.expectEqualStrings("volume mute\n", commandLine(.volume_mute, &line_buf));
    try std.testing.expectEqualStrings("osd volume 65\n", commandLine(.{ .osd_volume = 65 }, &line_buf));
    try std.testing.expectEqual(@as(?Command, null), parseCommand(""));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("toggle"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("close now"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("unknown"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("volume"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("volume louder"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("osd volume"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("osd volume 101"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("osd volume -1"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("osd volume abc"));
    try std.testing.expectEqual(@as(?Command, null), parseCommand("osd volume 65 extra"));
}

test "socketPath uses XDG_RUNTIME_DIR and falls back to /tmp" {
    var buf: [256]u8 = undefined;
    const original = getenv("XDG_RUNTIME_DIR");
    _ = setenv("XDG_RUNTIME_DIR", "/run/user/1000", 1);
    try std.testing.expectEqualStrings("/run/user/1000/darth.sock", socketPath(&buf));
    _ = setenv("XDG_RUNTIME_DIR", "", 1);
    const fallback = socketPath(&buf);
    try std.testing.expect(std.mem.startsWith(u8, fallback, "/tmp/darth-"));
    try std.testing.expect(std.mem.endsWith(u8, fallback, ".sock"));
    // Restore via setenv: unsetenv leaves a null slot in environ, which
    // later std.debug.print calls (Io.Threaded.Environ.scan) cannot handle.
    _ = setenv("XDG_RUNTIME_DIR", original orelse "", 1);
}
