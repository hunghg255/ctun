//! One tunnel: a thread of its own installs cloudflared when it is missing,
//! runs `cloudflared tunnel --url <local>`, and reads its log. What it
//! finds goes to the main thread as events, in order; the last is always
//! `finished`, after which the session can be freed (`deinit`).
const std = @import("std");
const builtin = @import("builtin");
const mainthread = @import("mainthread");
const cloudflared = @import("cloudflared.zig");
const logline = @import("logline.zig");
const dns = @import("dns.zig");
const Io = std.Io;

const windows = builtin.os.tag == .windows;

extern "kernel32" fn TerminateProcess(h: std.os.windows.HANDLE, code: u32) callconv(.winapi) std.os.windows.BOOL;

pub const Event = union(enum) {
    /// cloudflared is missing: downloading it.
    installing,
    progress: struct { done: u64, total: ?u64 },
    /// cloudflared started.
    started,
    log: []const u8,
    url: []const u8,
    connected: logline.Connection,
    /// The URL's hostname resolves: browsers can open it now. `ok` false:
    /// the resolver could not be asked, so this is a guess.
    dns: struct { ok: bool },
    /// The last event. `message` says why, when it failed or exited by itself.
    finished: struct {
        code: ?u8 = null,
        message: []const u8 = "",
        stopped: bool = false,
        /// It failed while downloading cloudflared: offer to pick one by hand.
        install_failed: bool = false,
    },
};

pub const Listener = struct {
    ctx: *anyopaque,
    /// On the main thread. The event's strings live for the call.
    func: *const fn (ctx: *anyopaque, s: *Session, e: Event) void,
};

pub const Options = struct {
    /// The local server, as `target.resolve` gives it.
    local_url: []const u8,
    /// Where cloudflared is, or is downloaded to.
    bin_path: []const u8,
    /// Check the local server's certificate (cloudflared's default is not to,
    /// for the self-signed ones local servers use).
    verify_tls: bool = false,
};

/// The child's state, shared by the thread that reaps it and the main
/// thread that signals it, so no signal reaches a reaped (reused) id.
const Proc = enum(u8) { none, running, signalling, reaped };

pub const Session = struct {
    gpa: std.mem.Allocator,
    io: Io,
    env: *const std.process.Environ.Map,
    listener: Listener,
    local_url: []u8,
    bin_path: []u8,
    verify_tls: bool,
    thread: ?std.Thread = null,
    cancelled: std.atomic.Value(bool) = .init(false),
    proc: std.atomic.Value(Proc) = .init(.none),
    child_id: ?std.process.Child.Id = null,
    /// Once the main thread stops listening (the app quits), events are dropped.
    detached: std.atomic.Value(bool) = .init(false),
    last_percent: i32 = -1,
    /// Downloading cloudflared, for `finished.install_failed`.
    installing: bool = false,
    /// Asks whether the URL's hostname resolves, once there is a URL.
    dns_thread: ?std.Thread = null,
    host_buf: [256]u8 = undefined,
    host_len: usize = 0,
    /// cloudflared's log ended: the DNS thread stops asking.
    ended: std.atomic.Value(bool) = .init(false),

    pub fn create(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, opts: Options, listener: Listener) !*Session {
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.* = .{
            .gpa = gpa,
            .io = io,
            .env = env,
            .listener = listener,
            .local_url = try gpa.dupe(u8, opts.local_url),
            .bin_path = undefined,
            .verify_tls = opts.verify_tls,
        };
        errdefer gpa.free(s.local_url);
        s.bin_path = try gpa.dupe(u8, opts.bin_path);
        return s;
    }

    /// Starts the thread. Main thread, after `mainthread.init`.
    pub fn start(s: *Session) !void {
        s.thread = try std.Thread.spawn(.{}, run, .{s});
    }

    /// Asks cloudflared to stop: SIGINT, which closes its connections
    /// cleanly, or a kill when `hard` (and always on Windows). A download in
    /// progress stops at its next chunk.
    pub fn stop(s: *Session, hard: bool) void {
        s.cancelled.store(true, .release);
        if (s.proc.cmpxchgStrong(.running, .signalling, .acq_rel, .acquire) != null) return;
        defer s.proc.store(.running, .release);
        const id = s.child_id orelse return;
        if (windows) {
            _ = TerminateProcess(id, 1);
        } else {
            std.posix.kill(id, if (hard) .KILL else .INT) catch {};
        }
    }

    /// Waits for the thread and frees the session. After `finished`, or
    /// after `stop(true)` when the app quits.
    pub fn deinit(s: *Session) void {
        if (s.thread) |t| t.join();
        s.gpa.free(s.local_url);
        s.gpa.free(s.bin_path);
        s.gpa.destroy(s);
    }

    /// Stops listening: events still on their way are dropped. For quitting.
    pub fn detach(s: *Session) void {
        s.detached.store(true, .release);
    }

    fn run(s: *Session) void {
        var last_error: [512]u8 = undefined;
        var last_error_len: usize = 0;
        const result = s.work(&last_error, &last_error_len);
        s.ended.store(true, .release);
        if (s.dns_thread) |t| t.join();
        const stopped = s.cancelled.load(.acquire);
        switch (result) {
            .exited => |code| {
                const why = last_error[0..last_error_len];
                const msg = if (stopped) "" else if (why.len > 0) why else "cloudflared exited";
                s.post(.{ .finished = .{ .code = code, .message = msg, .stopped = stopped } });
            },
            .failed => |err| s.post(.{ .finished = .{ .message = if (stopped) "" else describe(err), .stopped = stopped, .install_failed = s.installing } }),
        }
    }

    const Result = union(enum) { exited: ?u8, failed: anyerror };

    fn work(s: *Session, last_error: *[512]u8, last_error_len: *usize) Result {
        if (!cloudflared.exists(s.io, s.bin_path)) {
            s.post(.installing);
            s.installing = true;
            cloudflared.install(s.gpa, s.io, s.env, s.bin_path, .{ .ctx = s, .func = onProgress }, &s.cancelled) catch |err| return .{ .failed = err };
            s.installing = false;
        }
        if (s.cancelled.load(.acquire)) return .{ .exited = null };

        var argv_buf: [8][]const u8 = undefined;
        var argv: std.ArrayList([]const u8) = .initBuffer(&argv_buf);
        argv.appendSliceAssumeCapacity(&.{ s.bin_path, "tunnel", "--no-autoupdate", "--url", s.local_url });
        if (!s.verify_tls) argv.appendAssumeCapacity("--no-tls-verify");

        var child = std.process.spawn(s.io, .{
            .argv = argv.items,
            .stdin = .ignore,
            // cloudflared logs to stderr.
            .stdout = .ignore,
            .stderr = .pipe,
            .create_no_window = true,
        }) catch |err| return .{ .failed = err };
        s.child_id = child.id;
        s.proc.store(.running, .release);
        s.post(.started);
        // Stopped while it started: the signal had no process to reach.
        if (s.cancelled.load(.acquire)) s.stop(false);

        var buf: [16 << 10]u8 = undefined;
        var reader = child.stderr.?.reader(s.io, &buf);
        var have_url = false;
        var have_conn = false;
        while (true) {
            const line_opt = reader.interface.takeDelimiter('\n') catch |err| switch (err) {
                error.StreamTooLong => {
                    _ = reader.interface.discardDelimiterInclusive('\n') catch break;
                    continue;
                },
                error.ReadFailed => break,
            };
            const raw = line_opt orelse break;
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (line.len == 0) continue;
            s.post(.{ .log = line[0..@min(line.len, 1000)] });
            switch (logline.parse(line)) {
                .url => |u| if (!have_url) {
                    have_url = true;
                    s.post(.{ .url = u });
                    const host = dns.hostOf(u);
                    if (host.len <= s.host_buf.len) {
                        @memcpy(s.host_buf[0..host.len], host);
                        s.host_len = host.len;
                        s.dns_thread = std.Thread.spawn(.{}, waitForDns, .{s}) catch null;
                    }
                    if (s.dns_thread == null) s.post(.{ .dns = .{ .ok = false } });
                },
                .connected => |c| if (!have_conn) {
                    have_conn = true;
                    s.post(.{ .connected = c });
                },
                .err => |m| {
                    const n = @min(m.len, last_error.len);
                    @memcpy(last_error[0..n], m[0..n]);
                    last_error_len.* = n;
                },
                .other => {},
            }
        }

        // Its stderr closed: it exited (or is about to). Mark it reaped
        // before it is, so `stop` sends nothing to a reused id.
        while (s.proc.cmpxchgWeak(.running, .reaped, .acq_rel, .acquire) != null) std.Thread.yield() catch {};
        const term = child.wait(s.io) catch return .{ .exited = null };
        return .{ .exited = switch (term) {
            .exited => |c| c,
            else => null,
        } };
    }

    /// Asks the resolver every second or two until the hostname resolves.
    /// A resolver that cannot be asked for 20 seconds is given up on.
    fn waitForDns(s: *Session) void {
        const host = s.host_buf[0..s.host_len];
        var failures: u32 = 0;
        var attempt: u32 = 0;
        while (!s.ended.load(.acquire) and !s.cancelled.load(.acquire)) : (attempt += 1) {
            if (dns.resolves(s.gpa, s.io, s.env, host)) |ok| {
                if (ok) return s.post(.{ .dns = .{ .ok = true } });
            } else |_| {
                failures += 1;
                if (failures >= 10) return s.post(.{ .dns = .{ .ok = false } });
            }
            // 1 s, then 2 s apart; checking `ended` meanwhile.
            const wait_ms: u32 = if (attempt < 5) 1000 else 2000;
            var waited: u32 = 0;
            while (waited < wait_ms and !s.ended.load(.acquire) and !s.cancelled.load(.acquire)) : (waited += 100) {
                s.io.sleep(.fromMilliseconds(100), .awake) catch {};
            }
        }
    }

    fn onProgress(ctx: *anyopaque, done: u64, total: ?u64) void {
        const s: *Session = @ptrCast(@alignCast(ctx));
        const t = total orelse 0;
        const percent: i32 = if (t > 0) @intCast(done * 100 / t) else -1;
        if (t > 0 and percent == s.last_percent) return;
        s.last_percent = percent;
        s.post(.{ .progress = .{ .done = done, .total = total } });
    }

    const Msg = struct {
        session: *Session,
        event: Event,
        arena: std.heap.ArenaAllocator,
    };

    /// Copies the event's strings and hands it to the main thread.
    fn post(s: *Session, e: Event) void {
        if (s.detached.load(.acquire)) return;
        const msg = s.gpa.create(Msg) catch return;
        msg.* = .{ .session = s, .event = e, .arena = .init(s.gpa) };
        const a = msg.arena.allocator();
        const ok = blk: {
            switch (msg.event) {
                .log => |*v| v.* = a.dupe(u8, v.*) catch break :blk false,
                .url => |*v| v.* = a.dupe(u8, v.*) catch break :blk false,
                .connected => |*c| {
                    c.id = a.dupe(u8, c.id) catch break :blk false;
                    c.ip = a.dupe(u8, c.ip) catch break :blk false;
                    c.location = a.dupe(u8, c.location) catch break :blk false;
                },
                .finished => |*f| f.message = a.dupe(u8, f.message) catch break :blk false,
                else => {},
            }
            break :blk true;
        };
        if (!ok or !mainthread.post(msg, deliver)) {
            msg.arena.deinit();
            s.gpa.destroy(msg);
        }
    }

    fn deliver(ctx: ?*anyopaque) callconv(.c) void {
        const msg: *Msg = @ptrCast(@alignCast(ctx));
        const s = msg.session;
        // The listener may free the session (on `finished`): not `s.gpa` after it.
        const gpa = s.gpa;
        defer {
            msg.arena.deinit();
            gpa.destroy(msg);
        }
        if (s.detached.load(.acquire)) return;
        s.listener.func(s.listener.ctx, s, msg.event);
    }
};

/// A sentence for an error of the download or the start.
pub fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.UnsupportedPlatform => "cloudflared has no build for this platform",
        error.HttpStatus => "Could not download cloudflared (bad HTTP status)",
        error.IncompleteDownload => "The cloudflared download was cut short",
        error.ExtractFailed => "Could not extract cloudflared",
        error.FileNotFound => "cloudflared was not found",
        error.NotCloudflared => "That file is not cloudflared",
        error.AccessDenied, error.PermissionDenied => "cloudflared is not allowed to run",
        error.ConnectionRefused, error.ConnectionResetByPeer, error.ConnectionTimedOut, error.NetworkUnreachable, error.HostUnreachable, error.TemporaryNameServerFailure, error.NameServerFailure, error.UnknownHostName, error.ReadFailed => "Network error while downloading cloudflared",
        else => @errorName(err),
    };
}
