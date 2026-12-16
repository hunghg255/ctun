//! cloudflared: which release asset this machine runs, where it is kept,
//! and how it is downloaded. The same choices as the `ctun` CLI, so both
//! share the binary they download.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

pub const version = "2026.12.0";
pub const release_base = "https://github.com/cloudflare/cloudflared/releases/download/";

pub const license_url = "https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/license/";
pub const terms_url = "https://www.cloudflare.com/terms/";
pub const privacy_url = "https://www.cloudflare.com/privacypolicy/";

pub const exe_suffix = if (builtin.os.tag == .windows) ".exe" else "";

/// The release asset for `os` and `arch`, or null where cloudflared has none.
pub fn asset(os: std.Target.Os.Tag, arch: std.Target.Cpu.Arch) ?[]const u8 {
    return switch (os) {
        .linux => switch (arch) {
            .aarch64 => "cloudflared-linux-arm64",
            .arm => "cloudflared-linux-arm",
            .x86_64 => "cloudflared-linux-amd64",
            .x86 => "cloudflared-linux-386",
            else => null,
        },
        .macos => switch (arch) {
            .aarch64 => "cloudflared-darwin-arm64.tgz",
            .x86_64 => "cloudflared-darwin-amd64.tgz",
            else => null,
        },
        .windows => switch (arch) {
            // Windows on ARM runs the x64 build through emulation.
            .aarch64, .x86_64 => "cloudflared-windows-amd64.exe",
            .x86 => "cloudflared-windows-386.exe",
            else => null,
        },
        else => null,
    };
}

pub fn nativeAsset() ?[]const u8 {
    return asset(builtin.os.tag, builtin.cpu.arch);
}

/// The directory the CLI keeps cloudflared in: `CTUN_CACHE_DIR`, else
/// `%LOCALAPPDATA%\ctun`, `~/Library/Caches/ctun` or `$XDG_CACHE_HOME/ctun`.
pub fn cacheDir(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("CTUN_CACHE_DIR")) |d| if (d.len > 0) return gpa.dupe(u8, d);
    const home = env.get("HOME") orelse env.get("USERPROFILE") orelse ".";
    return switch (builtin.os.tag) {
        .windows => if (env.get("LOCALAPPDATA")) |l|
            std.fs.path.join(gpa, &.{ l, "ctun" })
        else
            std.fs.path.join(gpa, &.{ home, "AppData", "Local", "ctun" }),
        .macos => std.fs.path.join(gpa, &.{ home, "Library", "Caches", "ctun" }),
        else => if (env.get("XDG_CACHE_HOME")) |x|
            std.fs.path.join(gpa, &.{ x, "ctun" })
        else
            std.fs.path.join(gpa, &.{ home, ".cache", "ctun" }),
    };
}

/// `<cache>/cloudflared.<version>[.exe]`. Caller frees it.
pub fn binPath(gpa: std.mem.Allocator, cache_dir: []const u8) ![]u8 {
    const name = try std.fmt.allocPrint(gpa, "cloudflared.{s}{s}", .{ version, exe_suffix });
    defer gpa.free(name);
    return std.fs.path.join(gpa, &.{ cache_dir, name });
}

pub fn exists(io: Io, path: []const u8) bool {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return stat.kind == .file;
}

pub const Progress = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque, done: u64, total: ?u64) void,
};

/// Downloads cloudflared to `to`. It goes to a temporary file first and is
/// renamed into place, so an interrupted download leaves no broken binary.
/// `cancelled` is checked between chunks.
pub fn install(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, to: []const u8, progress: ?Progress, cancelled: *const std.atomic.Value(bool)) !void {
    const name = nativeAsset() orelse return error.UnsupportedPlatform;
    // CTUN_CLOUDFLARED_BASE_URL: a mirror, laid out as GitHub's releases.
    const base = env.get("CTUN_CLOUDFLARED_BASE_URL") orelse release_base;
    const url = try std.fmt.allocPrint(gpa, "{s}{s}/{s}", .{ base, version, name });
    defer gpa.free(url);

    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(to)) |dir| try cwd.createDirPath(io, dir);
    const tmp = try std.fmt.allocPrint(gpa, "{s}.download", .{to});
    defer gpa.free(tmp);
    defer cwd.deleteFile(io, tmp) catch {};

    {
        var file = try cwd.createFile(io, tmp, .{ .permissions = .executable_file });
        defer file.close(io);
        try download(gpa, io, env, url, file, progress, cancelled);
    }
    try place(gpa, io, tmp, std.mem.endsWith(u8, name, ".tgz"), to, false);
}

/// Installs a cloudflared the user downloaded by hand to `to`: the binary,
/// or macOS's `.tgz`. It is copied, made executable, and must answer
/// `--version` as cloudflared does (`error.NotCloudflared` otherwise).
pub fn installFrom(gpa: std.mem.Allocator, io: Io, src: []const u8, to: []const u8) !void {
    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(to)) |dir| try cwd.createDirPath(io, dir);
    const tmp = try std.fmt.allocPrint(gpa, "{s}.copy", .{to});
    defer gpa.free(tmp);
    defer cwd.deleteFile(io, tmp) catch {};
    {
        var in = try cwd.openFile(io, src, .{});
        defer in.close(io);
        var out = try cwd.createFile(io, tmp, .{ .permissions = .executable_file });
        defer out.close(io);
        var in_buf: [64 << 10]u8 = undefined;
        var out_buf: [64 << 10]u8 = undefined;
        var r = in.reader(io, &in_buf);
        var w = out.writer(io, &out_buf);
        _ = try r.interface.streamRemaining(&w.interface);
        try w.interface.flush();
    }
    const tgz = std.ascii.endsWithIgnoreCase(src, ".tgz") or std.ascii.endsWithIgnoreCase(src, ".tar.gz");
    try place(gpa, io, tmp, tgz, to, true);
}

/// Moves the binary at `tmp` (or the one in the `.tgz` at `tmp`) to `to`,
/// after checking it is cloudflared when `check`.
fn place(gpa: std.mem.Allocator, io: Io, tmp: []const u8, tgz: bool, to: []const u8, check: bool) !void {
    const cwd = Io.Dir.cwd();
    if (tgz) {
        // macOS ships tar; the archive holds a single `cloudflared`.
        const dir = try std.fmt.allocPrint(gpa, "{s}.d", .{to});
        defer gpa.free(dir);
        defer cwd.deleteTree(io, dir) catch {};
        try cwd.createDirPath(io, dir);
        var child = try std.process.spawn(io, .{
            .argv = &.{ "tar", "-xzf", tmp, "-C", dir },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
        });
        const term = try child.wait(io);
        if (term != .exited or term.exited != 0) return error.ExtractFailed;
        const extracted = try std.fs.path.join(gpa, &.{ dir, "cloudflared" });
        defer gpa.free(extracted);
        if (check) try verify(gpa, io, extracted);
        try cwd.rename(extracted, cwd, to, io);
    } else {
        if (check) try verify(gpa, io, tmp);
        try cwd.rename(tmp, cwd, to, io);
    }
}

/// Whether `path` runs and says `cloudflared version ...`.
pub fn verify(gpa: std.mem.Allocator, io: Io, path: []const u8) !void {
    const r = std.process.run(gpa, io, .{
        .argv = &.{ path, "--version" },
        .stdout_limit = .limited(64 << 10),
        .stderr_limit = .limited(64 << 10),
        .create_no_window = true,
    }) catch return error.NotCloudflared;
    defer gpa.free(r.stdout);
    defer gpa.free(r.stderr);
    if (std.ascii.findIgnoreCase(r.stdout, "cloudflared version") == null and
        std.ascii.findIgnoreCase(r.stderr, "cloudflared version") == null) return error.NotCloudflared;
}

/// A `cloudflared` on the PATH (Homebrew, winget, a Linux package), or null.
/// Caller frees it.
pub fn findInPath(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map) !?[]u8 {
    const path = env.get("PATH") orelse env.get("Path") orelse return null;
    var it = std.mem.tokenizeScalar(u8, path, std.fs.path.delimiter);
    while (it.next()) |dir| {
        const candidate = try std.fs.path.join(gpa, &.{ dir, "cloudflared" ++ exe_suffix });
        if (exists(io, candidate)) return candidate;
        gpa.free(candidate);
    }
    return null;
}

/// The release's page, to download cloudflared by hand.
pub const release_page = "https://github.com/cloudflare/cloudflared/releases/tag/" ++ version;

fn download(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, url: []const u8, file: Io.File, progress: ?Progress, cancelled: *const std.atomic.Value(bool)) !void {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    // HTTPS_PROXY and friends, as curl and the CLI's fetch follow them.
    client.initDefaultProxies(arena.allocator(), env) catch {};

    const uri = try std.Uri.parse(url);
    var req = try client.request(.GET, uri, .{
        .redirect_behavior = .init(10),
        .headers = .{ .user_agent = .{ .override = "ctun-desktop" } },
    });
    defer req.deinit();
    try req.sendBodiless();
    var redirect_buf: [8192]u8 = undefined;
    var res = try req.receiveHead(&redirect_buf);
    if (res.head.status != .ok) return error.HttpStatus;

    const total = res.head.content_length;
    var transfer: [16 << 10]u8 = undefined;
    const body = res.reader(&transfer);
    var out_buf: [64 << 10]u8 = undefined;
    var w = file.writer(io, &out_buf);
    var buf: [64 << 10]u8 = undefined;
    var done: u64 = 0;
    while (true) {
        if (cancelled.load(.acquire)) return error.Cancelled;
        var chunk: Io.Writer = .fixed(&buf);
        const n = body.stream(&chunk, .limited(buf.len)) catch |err| switch (err) {
            error.EndOfStream => break,
            error.ReadFailed => return res.bodyErr() orelse error.ReadFailed,
            error.WriteFailed => unreachable,
        };
        try w.interface.writeAll(buf[0..n]);
        done += n;
        if (progress) |p| p.func(p.ctx, done, total);
    }
    try w.interface.flush();
    if (total) |t| if (t != done) return error.IncompleteDownload;
}

test asset {
    try std.testing.expectEqualStrings("cloudflared-darwin-arm64.tgz", asset(.macos, .aarch64).?);
    try std.testing.expectEqualStrings("cloudflared-linux-amd64", asset(.linux, .x86_64).?);
    try std.testing.expectEqualStrings("cloudflared-windows-amd64.exe", asset(.windows, .aarch64).?);
    try std.testing.expect(asset(.freebsd, .x86_64) == null);
}

test binPath {
    const p = try binPath(std.testing.allocator, "/cache/ctun");
    defer std.testing.allocator.free(p);
    // `\` on Windows.
    try std.testing.expectEqualStrings("/cache/ctun" ++ std.fs.path.sep_str ++ "cloudflared." ++ version ++ exe_suffix, p);
}

const fake_cloudflared =
    \\#!/bin/sh
    \\[ "$1" = "--version" ] && echo "cloudflared version 2026.12.0 (built 2026-12-01)"
    \\
;

test findInPath {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "cloudflared", .data = fake_cloudflared });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);

    var env: std.process.Environ.Map = .init(gpa);
    defer env.deinit();
    const path = try std.fmt.allocPrint(gpa, "/nonexistent:{s}", .{dir});
    defer gpa.free(path);
    try env.put("PATH", path);
    const found = (try findInPath(gpa, io, &env)).?;
    defer gpa.free(found);
    try std.testing.expect(std.mem.endsWith(u8, found, "/cloudflared"));

    try env.put("PATH", "/nonexistent");
    try std.testing.expect(try findInPath(gpa, io, &env) == null);
}

test installFrom {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // Downloaded by a browser: not executable yet.
    try tmp.dir.writeFile(io, .{ .sub_path = "downloaded", .data = fake_cloudflared });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "hello" });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);
    const src = try std.fs.path.join(gpa, &.{ dir, "downloaded" });
    defer gpa.free(src);
    const to = try std.fs.path.join(gpa, &.{ dir, "cache", "cloudflared.test" });
    defer gpa.free(to);

    try installFrom(gpa, io, src, to);
    try verify(gpa, io, to);

    const bad = try std.fs.path.join(gpa, &.{ dir, "notes.txt" });
    defer gpa.free(bad);
    const to2 = try std.fs.path.join(gpa, &.{ dir, "cache", "other" });
    defer gpa.free(to2);
    try std.testing.expectError(error.NotCloudflared, installFrom(gpa, io, bad, to2));
    try std.testing.expect(!exists(io, to2));
}
