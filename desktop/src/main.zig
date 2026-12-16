//! ctun desktop: tunnel local servers to the world through Cloudflare
//! Quick Tunnels, in a window of native UI drawn by myzig. Each tunnel runs
//! its own cloudflared; several run at once.
const std = @import("std");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const ui = myzig.ui;
const cloudflared = @import("cloudflared.zig");
const qr = @import("qr.zig");
const target = @import("target.zig");
const session_mod = @import("session.zig");
const Session = session_mod.Session;

pub const version = "0.2.1";

/// How long cloudflared has to give a URL and an edge connection
/// (`CTUN_START_TIMEOUT_MS` changes it). Cloudflare's quick tunnel service
/// is slow at times; waiting for the URL's DNS is not counted.
const default_start_timeout_ms = 90_000;
/// How long a stopping cloudflared has before it is killed.
const stop_grace_ms = 5_000;
const max_log_lines = 300;

pub const Phase = enum {
    installing,
    starting,
    /// A URL; waiting for the first edge connection, or for its DNS.
    connecting,
    online,
    stopping,
    stopped,
    failed,

    pub fn running(p: Phase) bool {
        return switch (p) {
            .installing, .starting, .connecting, .online, .stopping => true,
            .stopped, .failed => false,
        };
    }
};

/// One tunnel: a local server, its cloudflared, and what it said.
pub const Tunnel = struct {
    state: *State,
    id: u32,
    phase: Phase = .starting,
    session: ?*Session = null,
    /// Bumped by every start, so timers of an earlier run do nothing.
    run: u32 = 0,

    local_url: std.ArrayList(u8) = .empty,
    public_url: std.ArrayList(u8) = .empty,
    location: std.ArrayList(u8) = .empty,
    edge_ip: std.ArrayList(u8) = .empty,
    message: std.ArrayList(u8) = .empty,
    /// The cloudflared it runs: ctun's download, or one on the PATH.
    bin: std.ArrayList(u8) = .empty,
    bin_from_path: bool = false,
    /// The download, 0 to 1; negative while its size is unknown.
    progress: f32 = -1,
    /// The failure was the download: offer to pick cloudflared by hand.
    install_failed: bool = false,
    /// An edge connection is registered.
    connected: bool = false,
    /// The URL's hostname resolves (true), could not be checked (false), or
    /// is not known yet (null).
    dns: ?bool = null,

    code: ?*qr.Qr = null,
    show_qr: bool = false,
    logs: std.ArrayList([]u8) = .empty,
    show_logs: bool = false,
    /// Remove was clicked: taken out of the list after the frame's cards.
    removing: bool = false,
    /// The app stopped it for taking too long: its failure is the timeout,
    /// not the "stopped" its session reports.
    timed_out: bool = false,

    fn gpa(t: *Tunnel) std.mem.Allocator {
        return t.state.gpa;
    }

    fn deinit(t: *Tunnel) void {
        const a = t.gpa();
        t.local_url.deinit(a);
        t.public_url.deinit(a);
        t.location.deinit(a);
        t.edge_ip.deinit(a);
        t.message.deinit(a);
        t.bin.deinit(a);
        for (t.logs.items) |l| a.free(l);
        t.logs.deinit(a);
        if (t.code) |c| a.destroy(c);
    }

    pub fn set(t: *Tunnel, list: *std.ArrayList(u8), text: []const u8) void {
        list.clearRetainingCapacity();
        list.appendSlice(t.gpa(), text) catch {};
    }

    /// Starts (or starts again) its cloudflared.
    fn launch(t: *Tunnel) void {
        t.public_url.clearRetainingCapacity();
        t.location.clearRetainingCapacity();
        t.edge_ip.clearRetainingCapacity();
        t.message.clearRetainingCapacity();
        t.progress = -1;
        t.install_failed = false;
        t.connected = false;
        t.dns = null;
        t.timed_out = false;
        for (t.logs.items) |l| t.gpa().free(l);
        t.logs.clearRetainingCapacity();
        t.run +%= 1;

        const session = Session.create(t.gpa(), t.state.io, t.state.env, .{
            .local_url = t.local_url.items,
            .bin_path = t.bin.items,
        }, .{ .ctx = t, .func = onEvent }) catch return t.fail("Out of memory.");
        session.start() catch {
            session.deinit();
            return t.fail("Could not start the tunnel's thread.");
        };
        t.session = session;
        t.phase = .starting;
        t.state.after(t.state.start_timeout_ms, t, .start_timeout);
    }

    pub fn stop(t: *Tunnel) void {
        const session = t.session orelse return;
        if (t.phase == .stopping) return;
        t.phase = .stopping;
        session.stop(false);
        t.state.after(stop_grace_ms, t, .stop_timeout);
    }

    fn fail(t: *Tunnel, why: []const u8) void {
        t.set(&t.message, why);
        t.phase = .failed;
    }

    pub fn copyUrl(t: *Tunnel) void {
        if (t.public_url.items.len == 0) return;
        myzig.clipboard.writeText(t.public_url.items);
        _ = t.state.toasts.success("Copied the public URL");
        t.state.redraw();
    }

    pub fn openUrl(t: *Tunnel) void {
        if (t.public_url.items.len == 0) return;
        _ = myzig.shell.openUrl(t.public_url.items);
    }

    fn onEvent(ctx: *anyopaque, session: *Session, e: session_mod.Event) void {
        const t: *Tunnel = @ptrCast(@alignCast(ctx));
        if (t.session != session) return;
        t.apply(e);
        if (e == .finished) {
            t.session = null;
            session.deinit();
        }
        t.state.redraw();
    }

    /// What an event changes. Separate from the session for tests.
    pub fn apply(t: *Tunnel, e: session_mod.Event) void {
        switch (e) {
            .installing => t.phase = .installing,
            .progress => |p| t.progress = if (p.total) |n| if (n > 0) @as(f32, @floatFromInt(p.done)) / @as(f32, @floatFromInt(n)) else -1 else -1,
            .started => if (t.phase != .stopping) {
                t.phase = .starting;
            },
            .log => |line| t.addLog(line),
            .url => |u| {
                t.set(&t.public_url, u);
                t.makeCode();
                // The first tunnel shows its QR code; later ones keep the list short.
                t.show_qr = t.state.tunnels.items.len <= 1;
                t.updateReady();
            },
            .connected => |c| {
                t.set(&t.location, c.location);
                t.set(&t.edge_ip, c.ip);
                t.connected = true;
                t.updateReady();
            },
            .dns => |d| {
                t.dns = d.ok;
                t.updateReady();
            },
            .finished => |f| {
                t.public_url.clearRetainingCapacity();
                t.install_failed = f.install_failed;
                if (t.timed_out) {
                    t.phase = .failed; // keeps the timeout's message
                } else if (f.stopped or f.message.len == 0) {
                    t.phase = .stopped;
                } else {
                    t.set(&t.message, f.message);
                    t.phase = .failed;
                }
            },
        }
    }

    /// Online once cloudflared has an edge connection and the URL resolves:
    /// a browser opened earlier gets "not found", which the system then
    /// remembers for minutes.
    fn updateReady(t: *Tunnel) void {
        if (t.phase == .stopping or t.public_url.items.len == 0) return;
        t.phase = if (t.connected and t.dns != null) .online else .connecting;
    }

    pub fn ready(t: *const Tunnel) bool {
        return t.phase == .online;
    }

    fn addLog(t: *Tunnel, line: []const u8) void {
        if (t.logs.items.len >= max_log_lines) t.gpa().free(t.logs.orderedRemove(0));
        const copy = t.gpa().dupe(u8, line) catch return;
        t.logs.append(t.gpa(), copy) catch t.gpa().free(copy);
    }

    fn makeCode(t: *Tunnel) void {
        if (t.code == null) t.code = t.gpa().create(qr.Qr) catch return;
        qr.encode(t.public_url.items, .{}, t.code.?) catch {
            t.gpa().destroy(t.code.?);
            t.code = null;
        };
    }

    /// Gives up on a tunnel that has no URL or no edge connection in time.
    /// One that only waits for its DNS keeps going: it works already.
    pub fn startTimedOut(t: *Tunnel) void {
        switch (t.phase) {
            .starting, .connecting => {
                if (t.connected) return;
                const session = t.session orelse return;
                t.timed_out = true;
                session.stop(true);
                const secs = t.state.start_timeout_ms / 1000;
                t.fail(if (t.public_url.items.len == 0)
                    t.state.print("Cloudflare gave no quick tunnel within {d} seconds. Its service is busy at times: press Restart to try again.", .{secs})
                else
                    t.state.print("cloudflared could not connect to Cloudflare's edge within {d} seconds. Check that this network allows it (port 7844), then press Restart.", .{secs}));
                t.state.redraw();
            },
            else => {},
        }
    }

    // The tunnel's card

    fn card(t: *Tunnel, c: *ui.Context) void {
        const th = c.theme;
        const s = t.state;
        ui.keyed(c, t.id);
        ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 10, .border = if (t.phase == .failed) th.danger else null });
        defer ui.end(c);

        {
            ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
            defer ui.end(c);
            statusBadge(c, t.phase);
            ui.text(c, t.local_url.items, .{ .size = 13, .mono = true });
            ui.spacer(c);
            if (t.phase.running()) {
                if (ui.button(c, if (t.phase == .stopping) "Stopping…" else "Stop", .{ .variant = .danger, .size = 13, .disabled = t.phase == .stopping }).clicked) t.stop();
            } else {
                if (ui.button(c, "Restart", .{ .size = 13 }).clicked) s.restart(t);
                if (ui.button(c, "Remove", .{ .variant = .ghost, .size = 13 }).clicked) t.removing = true;
            }
        }
        if (t.bin_from_path and t.phase.running()) ui.textf(c, .{ .size = 12, .color = th.muted, .wrap = true }, "Using {s}", .{t.bin.items});

        switch (t.phase) {
            .installing => {
                ui.text(c, "Downloading cloudflared " ++ cloudflared.version ++ "…", .{ .size = 13 });
                if (t.progress >= 0) {
                    ui.progress(c, t.progress, .fill);
                    ui.textf(c, .{ .size = 12, .color = th.muted }, "{d:.0}%", .{t.progress * 100});
                } else ui.spinner(c, .{});
            },
            .starting => {
                ui.row(c, .{ .gap = 8, .align_items = .center });
                defer ui.end(c);
                ui.spinner(c, .{ .size = 16 });
                ui.text(c, "Starting cloudflared…", .{ .size = 13, .color = th.muted });
            },
            .failed => {
                ui.text(c, if (t.install_failed) "Could not install cloudflared" else if (t.timed_out) "Timed out" else "The tunnel stopped", .{ .size = 13, .weight = .semibold, .color = th.danger });
                ui.text(c, t.message.items, .{ .size = 12, .wrap = true, .mono = true });
                if (t.install_failed) {
                    ui.text(c, "Download cloudflared yourself, then choose the file.", .{ .size = 12, .wrap = true, .color = th.muted });
                    s.manualInstall(c, t);
                }
            },
            else => {},
        }

        if (t.public_url.items.len > 0) t.urlSection(c);
        if (t.logs.items.len > 0) t.logsSection(c);
    }

    fn urlSection(t: *Tunnel, c: *ui.Context) void {
        const th = c.theme;
        ui.text(c, t.public_url.items, .{ .size = 14, .mono = true, .wrap = true });
        {
            ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
            defer ui.end(c);
            if (ui.button(c, "Copy", .{ .variant = .primary, .size = 13 }).clicked) t.copyUrl();
            if (ui.button(c, "Open in browser", .{ .size = 13, .disabled = !t.ready() }).clicked) t.openUrl();
            if (t.code != null) {
                if (ui.button(c, if (t.show_qr) "Hide QR" else "QR code", .{ .variant = .ghost, .size = 13 }).clicked) t.show_qr = !t.show_qr;
            }
        }
        if (t.phase == .online) {
            if (t.location.items.len > 0)
                ui.textf(c, .{ .size = 12, .color = th.success }, "Connected · {s} · {s}", .{ t.location.items, t.edge_ip.items })
            else
                ui.text(c, "Connected", .{ .size = 12, .color = th.success });
            if (t.dns == false) ui.text(c, "Could not confirm the URL's DNS yet. If the browser cannot find the site, wait a moment and reload.", .{ .size = 12, .wrap = true, .color = th.warning });
        } else if (t.phase == .connecting) {
            ui.row(c, .{ .gap = 8, .align_items = .center });
            defer ui.end(c);
            ui.spinner(c, .{ .size = 14 });
            ui.text(c, if (!t.connected) "Waiting for Cloudflare's edge…" else "Waiting for the URL's DNS…", .{ .size = 12, .color = th.muted });
        }
        if (t.show_qr) if (t.code) |code| {
            ui.row(c, .{ .width = .fill, .justify = .center });
            defer ui.end(c);
            ui.column(c, .{ .padding = .all(10), .background = .hex(0xffffff), .radius = 8 });
            defer ui.end(c);
            _ = ui.canvas(c, .{ .w = 180, .h = 180 }, .{}, code, drawCode);
        };
    }

    fn logsSection(t: *Tunnel, c: *ui.Context) void {
        const th = c.theme;
        if (ui.button(c, if (t.show_logs) "Hide logs" else "Show logs", .{ .variant = .ghost, .size = 12 }).clicked) t.show_logs = !t.show_logs;
        if (!t.show_logs) return;
        ui.column(c, .{ .width = .fill, .height = .{ .px = 160 }, .scroll = true, .follow_end = true, .padding = .all(10), .background = th.surface, .border = th.border, .radius = 8, .gap = 2 });
        defer ui.end(c);
        for (t.logs.items) |line| ui.text(c, line, .{ .size = 11, .mono = true, .wrap = true, .color = th.muted });
    }
};

pub const State = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    window: ?*myzig.Window = null,
    /// Where ctun keeps cloudflared (`cloudflared.binPath`).
    bin_path: []const u8,

    target: ui.TextBuffer = .{},
    tunnels: std.ArrayList(*Tunnel) = .empty,
    next_id: u32 = 1,
    /// Why the target could not start: a bad address, a download running.
    form_error: std.ArrayList(u8) = .empty,
    /// cloudflared is missing: Cloudflare's terms are shown, and the local
    /// URL waits in `pending` for them to be accepted.
    consent: bool = false,
    pending: std.ArrayList(u8) = .empty,
    toasts: ui.Toasts = .{},
    start_timeout_ms: u64 = default_start_timeout_ms,
    print_buf: [256]u8 = undefined,
    /// Timers not fired yet, freed with the state when the app quits first.
    timers: std.ArrayList(*Timer) = .empty,

    pub fn deinit(s: *State) void {
        for (s.tunnels.items) |t| {
            t.deinit();
            s.gpa.destroy(t);
        }
        s.tunnels.deinit(s.gpa);
        s.form_error.deinit(s.gpa);
        s.pending.deinit(s.gpa);
        for (s.timers.items) |timer| s.gpa.destroy(timer);
        s.timers.deinit(s.gpa);
    }

    fn redraw(s: *State) void {
        if (s.window) |w| w.redraw();
    }

    /// A short message, valid until the next call.
    fn print(s: *State, comptime fmt: []const u8, args: anytype) []const u8 {
        return std.fmt.bufPrint(&s.print_buf, fmt, args) catch fmt;
    }

    fn setError(s: *State, why: []const u8) void {
        s.form_error.clearRetainingCapacity();
        s.form_error.appendSlice(s.gpa, why) catch {};
    }

    pub fn runningCount(s: *const State) usize {
        var n: usize = 0;
        for (s.tunnels.items) |t| n += @intFromBool(t.phase.running());
        return n;
    }

    pub fn onlineCount(s: *const State) usize {
        var n: usize = 0;
        for (s.tunnels.items) |t| n += @intFromBool(t.phase == .online);
        return n;
    }

    fn installing(s: *const State) bool {
        for (s.tunnels.items) |t| if (t.phase == .installing) return true;
        return false;
    }

    // Actions

    /// Start, from the button or Enter in the field: a new tunnel to the
    /// target, beside those already running.
    pub fn start(s: *State) void {
        s.form_error.clearRetainingCapacity();
        const url = target.resolve(s.gpa, s.target.text()) catch |err| {
            s.setError(switch (err) {
                error.InvalidPort => "Enter a port between 1 and 65535.",
                else => "Enter a port, host:port or URL of your local server.",
            });
            return;
        };
        defer s.gpa.free(url);
        for (s.tunnels.items) |t| if (t.phase.running() and std.mem.eql(u8, t.local_url.items, url)) {
            s.setError("A tunnel to this server is already running.");
            return;
        };

        // ctun's own download first, then one installed on the PATH.
        if (cloudflared.exists(s.io, s.bin_path)) {
            s.startTunnel(url, s.bin_path, false);
        } else if (cloudflared.findInPath(s.gpa, s.io, s.env) catch null) |found| {
            defer s.gpa.free(found);
            s.startTunnel(url, found, true);
        } else if (s.installing()) {
            s.setError("cloudflared is still downloading; start this one when it is done.");
        } else {
            s.pending.clearRetainingCapacity();
            s.pending.appendSlice(s.gpa, url) catch {};
            s.consent = true;
        }
    }

    fn startTunnel(s: *State, url: []const u8, bin: []const u8, from_path: bool) void {
        const t = s.gpa.create(Tunnel) catch return s.setError("Out of memory.");
        t.* = .{ .state = s, .id = s.next_id };
        s.next_id += 1;
        s.tunnels.append(s.gpa, t) catch {
            s.gpa.destroy(t);
            return s.setError("Out of memory.");
        };
        t.set(&t.local_url, url);
        t.set(&t.bin, bin);
        t.bin_from_path = from_path;
        t.launch();
        s.target.set("");
    }

    /// Accepting Cloudflare's terms: download cloudflared and start.
    pub fn accept(s: *State) void {
        if (!s.consent) return;
        s.consent = false;
        s.startTunnel(s.pending.items, s.bin_path, false);
    }

    pub fn decline(s: *State) void {
        s.consent = false;
    }

    /// Picks a cloudflared downloaded by hand, from the system's open panel,
    /// then starts what waited for it: the pending target, or `t` again.
    pub fn chooseFile(s: *State, t: ?*Tunnel) void {
        const paths = (myzig.dialog.open(s.gpa, .{
            .title = "Choose cloudflared",
            .message = "The cloudflared binary, or the .tgz from its release page",
            .button = "Use",
        }) catch return s.setError("Could not open the file panel.")) orelse return;
        defer myzig.dialog.freePaths(s.gpa, paths);
        if (paths.len == 0) return;
        s.useFile(paths[0], t);
    }

    /// Installs the cloudflared at `path` where ctun keeps it, and starts.
    pub fn useFile(s: *State, path: []const u8, t: ?*Tunnel) void {
        cloudflared.installFrom(s.gpa, s.io, path, s.bin_path) catch |err| {
            const why = session_mod.describe(err);
            if (t) |tun| {
                tun.install_failed = true;
                tun.fail(why);
            } else s.setError(why);
            return;
        };
        _ = s.toasts.success("cloudflared is ready");
        if (t) |tun| {
            tun.set(&tun.bin, s.bin_path);
            tun.bin_from_path = false;
            tun.launch();
        } else if (s.consent) {
            s.consent = false;
            s.startTunnel(s.pending.items, s.bin_path, false);
        }
    }

    pub fn openDownloadPage(_: *State) void {
        _ = myzig.shell.openUrl(cloudflared.release_page);
    }

    pub fn restart(s: *State, t: *Tunnel) void {
        if (t.phase.running()) return;
        if (!cloudflared.exists(s.io, t.bin.items)) {
            if (cloudflared.exists(s.io, s.bin_path)) {
                t.set(&t.bin, s.bin_path);
                t.bin_from_path = false;
            } else if (s.installing()) return s.setError("cloudflared is still downloading.");
        }
        t.launch();
    }

    /// Removes a stopped tunnel from the list.
    pub fn remove(s: *State, t: *Tunnel) void {
        if (t.session != null) {
            t.removing = false;
            return;
        }
        for (s.tunnels.items, 0..) |x, i| if (x == t) {
            _ = s.tunnels.orderedRemove(i);
            break;
        };
        t.deinit();
        s.gpa.destroy(t);
    }

    pub fn stopAll(s: *State) void {
        for (s.tunnels.items) |t| t.stop();
    }

    /// The newest online tunnel, for the tray.
    fn latestOnline(s: *State) ?*Tunnel {
        var i = s.tunnels.items.len;
        while (i > 0) {
            i -= 1;
            if (s.tunnels.items[i].phase == .online) return s.tunnels.items[i];
        }
        return null;
    }

    /// The app quits: no cloudflared may outlive it.
    pub fn shutdown(s: *State) void {
        for (s.tunnels.items) |t| {
            const session = t.session orelse continue;
            session.detach();
            session.stop(true);
            session.deinit();
            t.session = null;
        }
    }

    // Timers: a tunnel's id and run, so one removed or restarted since
    // is left alone.

    const TimerKind = enum { start_timeout, stop_timeout };
    const Timer = struct { state: *State, id: u32, run: u32, kind: TimerKind };

    fn after(s: *State, ms: u64, t: *Tunnel, kind: TimerKind) void {
        const timer = s.gpa.create(Timer) catch return;
        timer.* = .{ .state = s, .id = t.id, .run = t.run, .kind = kind };
        s.timers.append(s.gpa, timer) catch {
            s.gpa.destroy(timer);
            return;
        };
        myzig.App.after(ms, timer, fire);
    }

    fn fire(ctx: ?*anyopaque) callconv(.c) void {
        const timer: *Timer = @ptrCast(@alignCast(ctx));
        const s = timer.state;
        for (s.timers.items, 0..) |x, i| if (x == timer) {
            _ = s.timers.swapRemove(i);
            break;
        };
        defer s.gpa.destroy(timer);
        const t = s.find(timer.id) orelse return;
        if (t.run != timer.run) return;
        switch (timer.kind) {
            .start_timeout => t.startTimedOut(),
            .stop_timeout => if (t.phase == .stopping) if (t.session) |session| session.stop(true),
        }
    }

    fn find(s: *State, id: u32) ?*Tunnel {
        for (s.tunnels.items) |t| if (t.id == id) return t;
        return null;
    }

    // The view

    pub fn view(s: *State, c: *ui.Context) void {
        const th = c.theme;
        ui.column(c, .{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 14, .scroll = true });
        defer ui.end(c);

        {
            ui.row(c, .{ .width = .fill, .align_items = .center, .gap = 10 });
            defer ui.end(c);
            ui.text(c, "ctun", .{ .size = 26, .weight = .bold });
            ui.spacer(c);
            const online = s.onlineCount();
            const running = s.runningCount();
            if (online > 0)
                ui.badge(c, c.print("{d} online", .{online}), th.success)
            else if (running > 0)
                ui.badge(c, "Connecting", th.warning)
            else
                ui.badge(c, "Idle", th.muted);
        }
        ui.text(c, "Share local servers through Cloudflare Quick Tunnels.", .{ .size = 13, .color = th.muted, .wrap = true });

        {
            ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 10 });
            defer ui.end(c);
            ui.text(c, "Local server", .{ .size = 12, .weight = .semibold, .color = th.muted });
            {
                ui.row(c, .{ .width = .fill, .gap = 8, .align_items = .center });
                defer ui.end(c);
                const field = ui.textField(c, &s.target, .{
                    .placeholder = "3000, localhost:5173 or http://…",
                    .width = .fill,
                    .label = "Local server",
                });
                if (field.submitted) s.start();
                if (ui.button(c, "Start", .{ .variant = .primary, .disabled = s.consent }).clicked) s.start();
            }
            if (s.form_error.items.len > 0) ui.text(c, s.form_error.items, .{ .size = 12, .wrap = true, .color = th.danger });
        }

        if (s.consent) s.consentCard(c);

        // The newest first.
        var i = s.tunnels.items.len;
        while (i > 0) {
            i -= 1;
            s.tunnels.items[i].card(c);
        }
        // Removed only now: a card must not free its tunnel while drawn.
        var j = s.tunnels.items.len;
        while (j > 0) {
            j -= 1;
            const t = s.tunnels.items[j];
            if (t.removing) s.remove(t);
        }
        if (s.tunnels.items.len == 0 and !s.consent) {
            ui.text(c, "Start a tunnel to share a local server. Several can run at once.", .{ .size = 13, .color = th.muted, .wrap = true });
        }

        _ = ui.toasts(c, &s.toasts);
    }

    fn consentCard(s: *State, c: *ui.Context) void {
        const th = c.theme;
        ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 8, .border = th.warning });
        defer ui.end(c);
        ui.text(c, "Install cloudflared", .{ .size = 14, .weight = .semibold });
        ui.text(c, "ctun runs Cloudflare's cloudflared to open tunnels. Installing it means you accept Cloudflare's license, terms and privacy policy.", .{ .size = 12, .wrap = true, .color = th.muted });
        {
            ui.row(c, .{ .gap = 14 });
            defer ui.end(c);
            if (ui.link(c, "License", .{ .size = 12 })) _ = myzig.shell.openUrl(cloudflared.license_url);
            if (ui.link(c, "Terms", .{ .size = 12 })) _ = myzig.shell.openUrl(cloudflared.terms_url);
            if (ui.link(c, "Privacy Policy", .{ .size = 12 })) _ = myzig.shell.openUrl(cloudflared.privacy_url);
        }
        {
            ui.row(c, .{ .gap = 8 });
            defer ui.end(c);
            if (ui.button(c, "Accept and install", .{ .variant = .primary }).clicked) s.accept();
            if (ui.button(c, "Cancel", .{ .variant = .ghost }).clicked) s.decline();
        }
        ui.divider(c);
        ui.text(c, "No access to GitHub? Download cloudflared yourself, then choose the file.", .{ .size = 12, .wrap = true, .color = th.muted });
        s.manualInstall(c, null);
    }

    /// Choose cloudflared… and the release page, for a download by hand.
    fn manualInstall(s: *State, c: *ui.Context, t: ?*Tunnel) void {
        ui.row(c, .{ .gap = 14, .align_items = .center });
        defer ui.end(c);
        if (ui.button(c, "Choose cloudflared…", .{ .size = 13 }).clicked) s.chooseFile(t);
        if (ui.link(c, "Download page", .{ .size = 12 })) s.openDownloadPage();
    }
};

fn statusBadge(c: *ui.Context, phase: Phase) void {
    const th = c.theme;
    const label: []const u8, const color: ui.Color = switch (phase) {
        .installing => .{ "Installing", th.accent },
        .starting, .connecting => .{ "Connecting", th.warning },
        .online => .{ "Online", th.success },
        .stopping => .{ "Stopping", th.warning },
        .stopped => .{ "Stopped", th.muted },
        .failed => .{ "Error", th.danger },
    };
    ui.badge(c, label, color);
}

/// The QR code, dark modules on the white plate around it.
fn drawCode(code: *qr.Qr, p: *ui.Painter) void {
    const n: f32 = @floatFromInt(code.size);
    // Whole points per module, so no seams show between rows.
    const cell = @max(1, @floor(@min(p.size.w, p.size.h) / n));
    const origin = (@min(p.size.w, p.size.h) - cell * n) / 2;
    const dark: ui.Color = .hex(0x111111);
    for (0..code.size) |y| {
        var x: usize = 0;
        while (x < code.size) {
            if (!code.get(y, x)) {
                x += 1;
                continue;
            }
            // A run of dark modules as one rectangle.
            var end = x + 1;
            while (end < code.size and code.get(y, end)) end += 1;
            p.fillRect(.{
                .x = origin + @as(f32, @floatFromInt(x)) * cell,
                .y = origin + @as(f32, @floatFromInt(y)) * cell,
                .w = @as(f32, @floatFromInt(end - x)) * cell,
                .h = cell,
            }, dark);
            x = end;
        }
    }
}

// The tray

const Tray = struct {
    state: *State,

    fn show(t: *Tray, _: *myzig.menu.Item) void {
        if (t.state.window) |w| {
            w.show();
            w.focus();
        }
    }
    fn copy(t: *Tray, _: *myzig.menu.Item) void {
        if (t.state.latestOnline()) |tun| tun.copyUrl();
    }
    fn open(t: *Tray, _: *myzig.menu.Item) void {
        if (t.state.latestOnline()) |tun| tun.openUrl();
    }
    fn stop(t: *Tray, _: *myzig.menu.Item) void {
        t.state.stopAll();
    }
    fn clicked(t: *Tray, _: *myzig.Tray) void {
        if (t.state.window) |w| {
            w.show();
            w.focus();
        }
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const app = try myzig.App.create(init, .{ .name = "ctun" });
    defer app.destroy();
    try mainthread.init();

    const cache = try cloudflared.cacheDir(gpa, init.environ_map);
    defer gpa.free(cache);
    const bin_path = try cloudflared.binPath(gpa, cache);
    defer gpa.free(bin_path);

    var state: State = .{ .gpa = gpa, .io = app.io, .env = init.environ_map, .bin_path = bin_path };
    if (init.environ_map.get("CTUN_START_TIMEOUT_MS")) |ms| state.start_timeout_ms = std.fmt.parseInt(u64, ms, 10) catch default_start_timeout_ms;
    defer state.deinit();
    defer state.shutdown();

    state.window = try app.newWindow(.{
        .title = "ctun",
        .width = 460,
        .height = 680,
        .content = .{ .view = .init(&state, State.view) },
    });

    var tray_state: Tray = .{ .state = &state };
    _ = app.newTray(.{
        .tooltip = "ctun",
        .symbol = "network",
        .template = true,
        .menu = &.{
            .{ .label = "Show ctun", .click = .of(&tray_state, Tray.show) },
            .{ .label = "Copy Latest URL", .click = .of(&tray_state, Tray.copy) },
            .{ .label = "Open Latest URL", .click = .of(&tray_state, Tray.open) },
            .{ .label = "Stop All Tunnels", .click = .of(&tray_state, Tray.stop) },
            .separator,
            .{ .role = .quit },
        },
        .on_click = .of(&tray_state, Tray.clicked),
    }) catch {}; // a desktop without a tray (GNOME without the extension)

    // `ctun 3000 5173`: tunnels started at once, one per target.
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |a| {
        if (std.mem.startsWith(u8, a, "--")) continue;
        state.target.set(a);
        state.start();
    }
    try app.run();
}

test {
    _ = @import("target.zig");
    _ = @import("logline.zig");
    _ = @import("qr.zig");
    _ = @import("cloudflared.zig");
    _ = @import("dns.zig");
    _ = @import("tests.zig");
}
