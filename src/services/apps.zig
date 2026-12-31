const std = @import("std");

const Apps = opaque {};

pub const App = extern struct {
    id: u32,
    name: [96]u8,
    exec: [512]u8,
    icon: [128]u8,
    comment: [160]u8,
    desktop_id: [160]u8,
    terminal: u8,
};

extern "c" fn darth_apps_create() ?*Apps;
extern "c" fn darth_apps_destroy(state: ?*Apps) void;
extern "c" fn darth_apps_count(state: *Apps) c_int;
extern "c" fn darth_apps_get(state: *Apps, index: c_int, out: *App) c_int;
extern "c" fn darth_apps_launch(state: *Apps, id: u32) c_int;
extern "c" fn darth_apps_reload(state: *Apps) c_int;
extern "c" fn darth_apps_reap() c_int;

/// Slice of a fixed C char buffer up to the first NUL byte.
pub fn text(buf: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, buf, 0) orelse buf.len;
    return buf[0..end];
}

pub const Service = struct {
    handle: *Apps,

    pub fn create() ?Service {
        const handle = darth_apps_create() orelse return null;
        return .{ .handle = handle };
    }

    pub fn destroy(self: *Service) void {
        darth_apps_destroy(self.handle);
    }

    pub fn count(self: *Service) usize {
        const n = darth_apps_count(self.handle);
        return if (n > 0) @intCast(n) else 0;
    }

    pub fn get(self: *Service, index: usize) error{InvalidIndex}!App {
        var out: App = undefined;
        if (index > std.math.maxInt(c_int)) return error.InvalidIndex;
        if (darth_apps_get(self.handle, @intCast(index), &out) != 0) return error.InvalidIndex;
        return out;
    }

    /// Map C errno results to caller-facing errors without exposing errno
    /// numbers everywhere: -ENOENT is 2 and -ENOTSUP is 95 on Linux.
    pub fn launch(self: *Service, id: u32) error{ NotFound, Unsupported, LaunchFailed }!void {
        const rc = darth_apps_launch(self.handle, id);
        if (rc == 0) return;
        if (rc == -2) return error.NotFound;
        if (rc == -95) return error.Unsupported;
        return error.LaunchFailed;
    }

    pub fn reload(self: *Service) bool {
        return darth_apps_reload(self.handle) == 0;
    }

    /// Reap intermediate children from previous launches. Safe to call every
    /// event-loop tick; only pids created by apps.c are waited on.
    pub fn reap(self: *Service) usize {
        _ = self;
        const n = darth_apps_reap();
        return if (n > 0) @intCast(n) else 0;
    }
};

fn lowerAscii(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn startsWithIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or haystack.len < needle.len) return false;
    for (needle, 0..) |c, i| {
        if (lowerAscii(haystack[i]) != lowerAscii(c)) return false;
    }
    return true;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (startsWithIgnoreCase(haystack[i..], needle)) return true;
    }
    return false;
}

fn isPrefixMatch(app: *const App, query: []const u8) bool {
    return startsWithIgnoreCase(text(&app.name), query) or
        startsWithIgnoreCase(text(&app.desktop_id), query);
}

fn isSubstringMatch(app: *const App, query: []const u8) bool {
    return containsIgnoreCase(text(&app.name), query) or
        containsIgnoreCase(text(&app.desktop_id), query);
}

/// Filter and rank applications for the launcher. Matching is ASCII
/// case-insensitive over name and desktop_id. Prefix matches come first, then
/// substring matches; within each tier the alphabetical index order from the
/// C service is preserved. An empty (or whitespace-only) query returns the
/// first `max` applications in alphabetical order.
pub fn filter(index: *Service, query: []const u8, out: []App, max: usize) usize {
    const limit = @min(max, out.len);
    if (limit == 0) return 0;
    const count = index.count();
    const trimmed = std.mem.trim(u8, query, " \t\n\r");
    if (trimmed.len == 0) {
        const n = @min(limit, count);
        var i: usize = 0;
        while (i < n) : (i += 1) out[i] = index.get(i) catch return i;
        return n;
    }
    var written: usize = 0;
    var i: usize = 0;
    while (i < count and written < limit) : (i += 1) {
        const app = index.get(i) catch continue;
        if (isPrefixMatch(&app, trimmed)) {
            out[written] = app;
            written += 1;
        }
    }
    i = 0;
    while (i < count and written < limit) : (i += 1) {
        const app = index.get(i) catch continue;
        if (!isPrefixMatch(&app, trimmed) and isSubstringMatch(&app, trimmed)) {
            out[written] = app;
            written += 1;
        }
    }
    return written;
}

// ---- Test fixture helpers ----------------------------------------------

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
extern "c" fn open(path: [*:0]const u8, flags: c_int, mode: c_uint) c_int;
extern "c" fn write(fd: c_int, buf: [*]const u8, len: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn unlink(path: [*:0]const u8) c_int;
extern "c" fn rmdir(path: [*:0]const u8) c_int;
extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
extern "c" fn getpid() c_int;
extern "c" fn usleep(usec: c_uint) c_int;

const create_flags: c_int = 0o1 | 0o100 | 0o1000; // O_WRONLY | O_CREAT | O_TRUNC

/// Format into a NUL-terminated slice without allocating.
fn cstrFmt(buf: []u8, comptime fmt: []const u8, args: anytype) ![:0]u8 {
    if (buf.len == 0) return error.PathTooLong;
    const s = std.fmt.bufPrint(buf[0 .. buf.len - 1], fmt, args) catch return error.PathTooLong;
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

const SavedEnv = struct {
    name: [*:0]const u8,
    had: bool,
    value: [512]u8 = undefined,
    len: usize = 0,

    fn save(name: [*:0]const u8) SavedEnv {
        var saved = SavedEnv{ .name = name, .had = false };
        if (getenv(name)) |raw| {
            const slice = std.mem.span(raw);
            if (slice.len < saved.value.len) {
                @memcpy(saved.value[0..slice.len], slice);
                saved.len = slice.len;
                saved.had = true;
            }
        }
        return saved;
    }

    fn restore(self: *const SavedEnv) void {
        if (!self.had) {
            _ = unsetenv(self.name);
            return;
        }
        var buf: [513]u8 = undefined;
        @memcpy(buf[0..self.len], self.value[0..self.len]);
        buf[self.len] = 0;
        const z = buf[0..self.len :0];
        _ = setenv(self.name, z.ptr, 1);
    }
};

fn ensureDir(path: []const u8) !void {
    var buf: [512]u8 = undefined;
    const z = cstrFmt(&buf, "{s}", .{path}) catch return error.PathTooLong;
    if (mkdir(z.ptr, 0o755) != 0) return error.MkdirFailed;
}

fn writeFile(path: []const u8, data: []const u8) !void {
    var buf: [512]u8 = undefined;
    const z = cstrFmt(&buf, "{s}", .{path}) catch return error.PathTooLong;
    const fd = open(z.ptr, create_flags, 0o644);
    if (fd < 0) return error.OpenFailed;
    defer _ = close(fd);
    var off: usize = 0;
    while (off < data.len) {
        const n = write(fd, data.ptr + off, data.len - off);
        if (n <= 0) return error.WriteFailed;
        off += @intCast(n);
    }
}

fn fileExists(path: []const u8) bool {
    var buf: [512]u8 = undefined;
    const z = cstrFmt(&buf, "{s}", .{path}) catch return false;
    return access(z.ptr, 0) == 0;
}

const FixtureFile = struct { path: []const u8, body: []const u8 };

const fixture_dirs = [_][]const u8{
    "home",
    "home/applications",
    "home/applications/nested",
    "home/applications/nested/deep",
    "home/applications/a",
    "home/applications/a/b",
    "home/applications/a/b/c",
    "home/applications/a/b/c/d",
    "home/applications/a/b/c/d/e",
    "xdg2",
    "xdg2/applications",
};

const fixture_files = [_]FixtureFile{
    .{
        .path = "home/applications/alpha.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Alpha Tool
        \\Comment=First tool
        \\Icon=alpha
        \\Exec=/usr/bin/alpha --flag "%f" --name=%%literal
        \\Categories=Utility;
        \\
        ,
    },
    .{
        .path = "home/applications/foot.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=foot
        \\Comment=Terminal emulator
        \\Icon=foot
        \\Exec=foot %u
        \\
        ,
    },
    .{
        .path = "home/applications/hidden.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Hidden App
        \\Exec=hidden
        \\Hidden=true
        \\
        ,
    },
    .{
        .path = "home/applications/nodisplay.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=NoDisplay App
        \\Exec=nodisplay
        \\NoDisplay=true
        \\
        ,
    },
    .{
        .path = "home/applications/notapp.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Link
        \\Name=Link Entry
        \\Exec=link
        \\
        ,
    },
    .{
        .path = "home/applications/localized.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Plain Name
        \\Name[de]=Lokaler Name
        \\Comment=Localized entry
        \\Exec=/usr/bin/plain "quoted arg" %F --tail
        \\[Desktop Action extra]
        \\Name=Action Name
        \\Exec=ignored %u
        \\
        ,
    },
    .{
        .path = "home/applications/noexec.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=No Exec
        \\
        ,
    },
    .{
        .path = "home/applications/nocomment.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Bare App
        \\Exec=bare
        \\
        ,
    },
    .{
        .path = "home/applications/term.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Terminal App
        \\Comment=Needs a terminal
        \\Terminal=true
        \\Exec=htop
        \\
        ,
    },
    .{
        .path = "home/applications/xterm.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Xterm
        \\Comment=Terminal emulator
        \\Exec=xterm %F
        \\
        ,
    },
    .{
        .path = "home/applications/nested/child.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Zeta Viewer
        \\Comment=Subdir app
        \\Exec=viewer %F
        \\
        ,
    },
    .{
        .path = "home/applications/nested/deep/leaf.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Nested Leaf
        \\Exec=leaf
        \\
        ,
    },
    .{
        .path = "home/applications/a/b/c/d/ok.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Depth Four
        \\Exec=depth
        \\
        ,
    },
    .{
        .path = "home/applications/a/b/c/d/e/too_deep.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Too Deep
        \\Exec=deep
        \\
        ,
    },
    .{
        .path = "xdg2/applications/foot.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Dup Foot
        \\Exec=dup-foot
        \\
        ,
    },
    .{
        .path = "xdg2/applications/other.desktop",
        .body =
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Other App
        \\Comment=Second dir
        \\Exec=other
        \\
        ,
    },
};

const expected_names = [_][]const u8{
    "Alpha Tool",
    "Bare App",
    "Depth Four",
    "foot",
    "Marker Touch",
    "Nested Leaf",
    "Other App",
    "Plain Name",
    "Terminal App",
    "Xterm",
    "Zeta Viewer",
};

fn createFixture(root: []const u8) !void {
    try ensureDir(root);
    for (fixture_dirs) |rel| {
        var buf: [512]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ root, rel });
        try ensureDir(path);
    }
    for (fixture_files) |file| {
        var buf: [512]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ root, file.path });
        try writeFile(path, file.body);
    }
    var body_buf: [512]u8 = undefined;
    const body = try std.fmt.bufPrint(&body_buf,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Marker Touch
        \\Comment=Temporary marker
        \\Exec=/usr/bin/touch "{s}/marker file"
        \\
    , .{root});
    var path_buf: [512]u8 = undefined;
    const launch_path = try std.fmt.bufPrint(&path_buf, "{s}/home/applications/launch.desktop", .{root});
    try writeFile(launch_path, body);
}

fn cleanupFixture(root: []const u8) void {
    var buf: [512]u8 = undefined;
    const extra = [_][]const u8{ "home/applications/launch.desktop", "home/applications/late.desktop", "marker file" };
    for (fixture_files) |file| {
        const path = cstrFmt(&buf, "{s}/{s}", .{ root, file.path }) catch continue;
        _ = unlink(path.ptr);
    }
    for (extra) |rel| {
        const path = cstrFmt(&buf, "{s}/{s}", .{ root, rel }) catch continue;
        _ = unlink(path.ptr);
    }
    var i: usize = fixture_dirs.len;
    while (i > 0) {
        i -= 1;
        const path = cstrFmt(&buf, "{s}/{s}", .{ root, fixture_dirs[i] }) catch continue;
        _ = rmdir(path.ptr);
    }
    const root_z = cstrFmt(&buf, "{s}", .{root}) catch return;
    _ = rmdir(root_z.ptr);
}

fn findByName(svc: *Service, name: []const u8) ?App {
    const n = svc.count();
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const app = svc.get(i) catch continue;
        if (std.mem.eql(u8, text(&app.name), name)) return app;
    }
    return null;
}

// ---- Tests -------------------------------------------------------------

test "App layout matches C ABI" {
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(App, "id"));
    try std.testing.expectEqual(@as(usize, 4), @offsetOf(App, "name"));
    try std.testing.expectEqual(@as(usize, 100), @offsetOf(App, "exec"));
    try std.testing.expectEqual(@as(usize, 612), @offsetOf(App, "icon"));
    try std.testing.expectEqual(@as(usize, 740), @offsetOf(App, "comment"));
    try std.testing.expectEqual(@as(usize, 900), @offsetOf(App, "desktop_id"));
    try std.testing.expectEqual(@as(usize, 1060), @offsetOf(App, "terminal"));
    try std.testing.expectEqual(@as(usize, 1064), @sizeOf(App));
}

test "text slices at first NUL" {
    const raw = [_]u8{ 'a', 'b', 0, 'c', 0 };
    try std.testing.expectEqualStrings("ab", text(&raw));
    try std.testing.expectEqualStrings("abc", text("abc"));
}

test "desktop index scans fixture dirs, filters and sorts entries" {
    const home_saved = SavedEnv.save("XDG_DATA_HOME");
    defer home_saved.restore();
    const dirs_saved = SavedEnv.save("XDG_DATA_DIRS");
    defer dirs_saved.restore();
    const term_saved = SavedEnv.save("TERMINAL");
    defer term_saved.restore();

    var root_buf: [128]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, "/tmp/darth-apps-test-{d}", .{getpid()});
    defer cleanupFixture(root);
    createFixture(root) catch |err| {
        std.debug.print("fixture create failed: {s}\n", .{@errorName(err)});
        return err;
    };

    var path_buf: [512]u8 = undefined;
    const home_dir = try cstrFmt(&path_buf, "{s}/home", .{root});
    _ = setenv("XDG_DATA_HOME", home_dir.ptr, 1);
    var path_buf2: [512]u8 = undefined;
    const xdg2_dir = try cstrFmt(&path_buf2, "{s}/xdg2", .{root});
    _ = setenv("XDG_DATA_DIRS", xdg2_dir.ptr, 1);

    var svc = Service.create() orelse return error.CreateFailed;
    defer svc.destroy();

    try std.testing.expectEqual(@as(usize, 11), svc.count());
    var indexed: [11]App = undefined;
    for (0..11) |i| indexed[i] = try svc.get(i);
    for (expected_names, 0..) |want, i| {
        try std.testing.expectEqualStrings(want, text(&indexed[i].name));
    }

    // Skipped entries and duplicate desktop ids never enter the index.
    try std.testing.expect(findByName(&svc, "Hidden App") == null);
    try std.testing.expect(findByName(&svc, "NoDisplay App") == null);
    try std.testing.expect(findByName(&svc, "Link Entry") == null);
    try std.testing.expect(findByName(&svc, "No Exec") == null);
    try std.testing.expect(findByName(&svc, "Too Deep") == null);
    try std.testing.expect(findByName(&svc, "Dup Foot") == null);
    try std.testing.expect(findByName(&svc, "Action Name") == null);

    const alpha = findByName(&svc, "Alpha Tool").?;
    try std.testing.expectEqualStrings("alpha", text(&alpha.icon));
    try std.testing.expectEqualStrings("First tool", text(&alpha.comment));
    try std.testing.expectEqualStrings("alpha.desktop", text(&alpha.desktop_id));
    try std.testing.expectEqualStrings("/usr/bin/alpha --flag \"\" --name=%literal", text(&alpha.exec));
    try std.testing.expectEqual(@as(u8, 0), alpha.terminal);

    const plain = findByName(&svc, "Plain Name").?;
    try std.testing.expectEqualStrings("Localized entry", text(&plain.comment));
    try std.testing.expectEqualStrings("localized.desktop", text(&plain.desktop_id));
    try std.testing.expectEqualStrings("/usr/bin/plain \"quoted arg\"  --tail", text(&plain.exec));

    const foot = findByName(&svc, "foot").?;
    try std.testing.expectEqual(@as(u8, 0), foot.terminal);
    try std.testing.expectEqualStrings("foot", std.mem.trimEnd(u8, text(&foot.exec), " "));

    const term_app = findByName(&svc, "Terminal App").?;
    try std.testing.expectEqual(@as(u8, 1), term_app.terminal);

    const bare = findByName(&svc, "Bare App").?;
    try std.testing.expectEqualStrings("", text(&bare.comment));
    try std.testing.expectEqualStrings("nocomment.desktop", text(&bare.desktop_id));

    const zeta = findByName(&svc, "Zeta Viewer").?;
    try std.testing.expectEqualStrings("nested-child.desktop", text(&zeta.desktop_id));
    const leaf = findByName(&svc, "Nested Leaf").?;
    try std.testing.expectEqualStrings("nested-deep-leaf.desktop", text(&leaf.desktop_id));
    const depth = findByName(&svc, "Depth Four").?;
    try std.testing.expectEqualStrings("a-b-c-d-ok.desktop", text(&depth.desktop_id));

    for (0..svc.count()) |i| {
        const app = try svc.get(i);
        try std.testing.expect(app.id != 0);
        var j: usize = 0;
        while (j < i) : (j += 1) {
            const prev = try svc.get(j);
            try std.testing.expect(prev.id != app.id);
        }
    }
    try std.testing.expectError(error.InvalidIndex, svc.get(11));
}

test "reload picks up new desktop files" {
    const home_saved = SavedEnv.save("XDG_DATA_HOME");
    defer home_saved.restore();
    const dirs_saved = SavedEnv.save("XDG_DATA_DIRS");
    defer dirs_saved.restore();

    var root_buf: [128]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, "/tmp/darth-apps-reload-{d}", .{getpid()});
    defer cleanupFixture(root);
    try createFixture(root);

    var home_buf: [512]u8 = undefined;
    const home_dir = try cstrFmt(&home_buf, "{s}/home", .{root});
    _ = setenv("XDG_DATA_HOME", home_dir.ptr, 1);
    var xdg_buf: [512]u8 = undefined;
    const xdg2_dir = try cstrFmt(&xdg_buf, "{s}/xdg2", .{root});
    _ = setenv("XDG_DATA_DIRS", xdg2_dir.ptr, 1);

    var svc = Service.create() orelse return error.CreateFailed;
    defer svc.destroy();
    try std.testing.expectEqual(@as(usize, 11), svc.count());

    var path_buf: [512]u8 = undefined;
    const late_path = try std.fmt.bufPrint(&path_buf, "{s}/home/applications/late.desktop", .{root});
    try writeFile(late_path,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Late Added
        \\Exec=late
        \\
    );

    try std.testing.expect(svc.reload());
    try std.testing.expectEqual(@as(usize, 12), svc.count());
    const late = findByName(&svc, "Late Added").?;
    try std.testing.expectEqualStrings("late.desktop", text(&late.desktop_id));
    const late_at_four = try svc.get(4);
    try std.testing.expectEqualStrings("Late Added", text(&late_at_four.name));
}

test "filter ranks prefix matches first and keeps alphabetical order" {
    const home_saved = SavedEnv.save("XDG_DATA_HOME");
    defer home_saved.restore();
    const dirs_saved = SavedEnv.save("XDG_DATA_DIRS");
    defer dirs_saved.restore();

    var root_buf: [128]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, "/tmp/darth-apps-filter-{d}", .{getpid()});
    defer cleanupFixture(root);
    try createFixture(root);

    var home_buf: [512]u8 = undefined;
    const home_dir = try cstrFmt(&home_buf, "{s}/home", .{root});
    _ = setenv("XDG_DATA_HOME", home_dir.ptr, 1);
    var xdg_buf: [512]u8 = undefined;
    const xdg2_dir = try cstrFmt(&xdg_buf, "{s}/xdg2", .{root});
    _ = setenv("XDG_DATA_DIRS", xdg2_dir.ptr, 1);

    var svc = Service.create() orelse return error.CreateFailed;
    defer svc.destroy();

    var out: [64]App = undefined;

    var n = filter(&svc, "", &out, 3);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqualStrings("Alpha Tool", text(&out[0].name));
    try std.testing.expectEqualStrings("Bare App", text(&out[1].name));
    try std.testing.expectEqualStrings("Depth Four", text(&out[2].name));

    n = filter(&svc, "   ", &out, 2);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("Alpha Tool", text(&out[0].name));

    n = filter(&svc, "term", &out, 10);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("Terminal App", text(&out[0].name));
    try std.testing.expectEqualStrings("Xterm", text(&out[1].name));

    n = filter(&svc, "TERM", &out, 10);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("Terminal App", text(&out[0].name));
    try std.testing.expectEqualStrings("Xterm", text(&out[1].name));

    // "Other App" matches by prefix while every other app only matches the
    // "o" inside ".desktop" by substring, so it leads alphabetically despite
    // coming later in the index.
    n = filter(&svc, "o", &out, 3);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqualStrings("Other App", text(&out[0].name));
    try std.testing.expectEqualStrings("Alpha Tool", text(&out[1].name));
    try std.testing.expectEqualStrings("Bare App", text(&out[2].name));

    try std.testing.expectEqual(@as(usize, 0), filter(&svc, "zzzz", &out, 10));
    try std.testing.expectEqual(@as(usize, 0), filter(&svc, "", &out, 0));
}

test "launch executes a desktop entry directly and reports errors" {
    const home_saved = SavedEnv.save("XDG_DATA_HOME");
    defer home_saved.restore();
    const dirs_saved = SavedEnv.save("XDG_DATA_DIRS");
    defer dirs_saved.restore();
    const term_saved = SavedEnv.save("TERMINAL");
    defer term_saved.restore();

    var root_buf: [128]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, "/tmp/darth-apps-launch-{d}", .{getpid()});
    defer cleanupFixture(root);
    try createFixture(root);

    var home_buf: [512]u8 = undefined;
    const home_dir = try cstrFmt(&home_buf, "{s}/home", .{root});
    _ = setenv("XDG_DATA_HOME", home_dir.ptr, 1);
    var xdg_buf: [512]u8 = undefined;
    const xdg2_dir = try cstrFmt(&xdg_buf, "{s}/xdg2", .{root});
    _ = setenv("XDG_DATA_DIRS", xdg2_dir.ptr, 1);

    var svc = Service.create() orelse return error.CreateFailed;
    defer svc.destroy();

    const marker = findByName(&svc, "Marker Touch").?;
    try svc.launch(marker.id);
    var marker_buf: [512]u8 = undefined;
    const marker_path = try std.fmt.bufPrint(&marker_buf, "{s}/marker file", .{root});
    var tries: usize = 0;
    while (tries < 300 and !fileExists(marker_path)) : (tries += 1) _ = usleep(10_000);
    try std.testing.expect(fileExists(marker_path));

    var marker_z_buf: [512]u8 = undefined;
    const marker_z = try cstrFmt(&marker_z_buf, "{s}", .{marker_path});
    _ = unlink(marker_z.ptr);
    _ = svc.reap();

    try std.testing.expectError(error.NotFound, svc.launch(std.math.maxInt(u32)));

    _ = setenv("TERMINAL", "", 1);
    const term_app = findByName(&svc, "Terminal App").?;
    try std.testing.expectError(error.Unsupported, svc.launch(term_app.id));
}
