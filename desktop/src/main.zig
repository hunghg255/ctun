//! ctun desktop: tunnel a local server to the world through a Cloudflare
//! Quick Tunnel, in a window of native UI drawn by myzig.
const std = @import("std");
const myzig = @import("myzig");
const mainthread = @import("mainthread");
const ui = myzig.ui;
const cloudflared = @import("cloudflared.zig");
const qr = @import("qr.zig");
const target = @import("target.zig");
const session_mod = @import("session.zig");
const Session = session_mod.Session;

pub const version = "0.1.0";

/// How long cloudflared has to give a URL and an edge connection.
const start_timeout_ms = 60_000;
/// How long a stopping cloudflared has before it is killed.
const stop_grace_ms = 5_000;
const max_log_lines = 300;

pub const Phase = enum {
    idle,
    /// cloudflared is missing: the user is asked to accept Cloudflare's terms.
    consent,
    installing,
    starting,
    /// A URL, waiting for the first edge connection.
    connecting,
    online,
    stopping,
    failed,

    pub fn busy(p: Phase) bool {
        return switch (p) {
            .installing, .starting, .connecting, .stopping => true,
            else => false,
        };
    }

    pub fn running(p: Phase) bool {
        return switch (p) {
            .installing, .starting, .connecting, .online, .stopping => true,
            else => false,
        };
    }
};

pub const State = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    window: ?*myzig.Window = null,
    /// Where cloudflared is kept (`cloudflared.binPath`).
    bin_path: []const u8,

    target: ui.TextBuffer = .{},
    phase: Phase = .idle,
    session: ?*Session = null,
    /// Bumped by every start, so timers of an earlier run do nothing.
    run_id: u32 = 0,

    local_url: std.ArrayList(u8) = .empty,
    public_url: std.ArrayList(u8) = .empty,
    location: std.ArrayList(u8) = .empty,
    edge_ip: std.ArrayList(u8) = .empty,
    message: std.ArrayList(u8) = .empty,
    /// The download, 0 to 1; negative while its size is unknown.
    progress: f32 = -1,
    /// The cloudflared this run uses: `bin_path`, or one on the PATH.
    bin_in_use: std.ArrayList(u8) = .empty,
    bin_from_path: bool = false,
    /// The last failure was the download: offer to pick cloudflared by hand.
    install_failed: bool = false,

    code: ?*qr.Qr = null,
    logs: std.ArrayList([]u8) = .empty,
    show_logs: bool = false,
    toasts: ui.Toasts = .{},

    pub fn deinit(s: *State) void {
        s.local_url.deinit(s.gpa);
        s.public_url.deinit(s.gpa);
        s.location.deinit(s.gpa);
        s.edge_ip.deinit(s.gpa);
        s.message.deinit(s.gpa);
        s.bin_in_use.deinit(s.gpa);
        for (s.logs.items) |l| s.gpa.free(l);
        s.logs.deinit(s.gpa);
        if (s.code) |c| s.gpa.destroy(c);
    }

    fn setText(s: *State, list: *std.ArrayList(u8), text: []const u8) void {
        list.clearRetainingCapacity();
        list.appendSlice(s.gpa, text) catch {};
    }

    pub fn setLocalForTest(s: *State, url: []const u8) void {
        s.setText(&s.local_url, url);
    }

    fn redraw(s: *State) void {
        if (s.window) |w| w.redraw();
    }

    // Actions

    /// Start, from the button or Enter in the field.
    pub fn start(s: *State) void {
        if (s.phase.running()) return;
        if (!s.resolveTarget()) return;
        // ctun's own download first, then one installed on the PATH.
        if (cloudflared.exists(s.io, s.bin_path)) {
            s.useBin(s.bin_path, false);
        } else if (cloudflared.findInPath(s.gpa, s.io, s.env) catch null) |found| {
            defer s.gpa.free(found);
            s.useBin(found, true);
        } else {
            s.phase = .consent;
            return;
        }
        s.launch();
    }

    /// The target field to `local_url`; false (and why) when it is not valid.
    fn resolveTarget(s: *State) bool {
        const url = target.resolve(s.gpa, s.target.text()) catch |err| {
            s.install_failed = false;
            s.fail(switch (err) {
                error.InvalidPort => "Enter a port between 1 and 65535.",
                else => "Enter a port, host:port or URL of your local server.",
            });
            return false;
        };
        defer s.gpa.free(url);
        s.setText(&s.local_url, url);
        s.message.clearRetainingCapacity();
        return true;
    }

    fn useBin(s: *State, path: []const u8, from_path: bool) void {
        s.setText(&s.bin_in_use, path);
        s.bin_from_path = from_path;
    }

    /// Accepting Cloudflare's terms: download cloudflared and start.
    pub fn accept(s: *State) void {
        if (s.phase != .consent) return;
        s.useBin(s.bin_path, false);
        s.launch();
    }

    /// Picks a cloudflared downloaded by hand, from the system's open panel.
    pub fn chooseFile(s: *State) void {
        if (s.phase.running()) return;
        const paths = (myzig.dialog.open(s.gpa, .{
            .title = "Choose cloudflared",
            .message = "The cloudflared binary, or the .tgz from its release page",
            .button = "Use",
        }) catch return s.fail("Could not open the file panel.")) orelse return;
        defer myzig.dialog.freePaths(s.gpa, paths);
        if (paths.len == 0) return;
        s.useFile(paths[0]);
    }

    /// Installs the cloudflared at `path` where ctun keeps it, and starts.
    pub fn useFile(s: *State, path: []const u8) void {
        cloudflared.installFrom(s.gpa, s.io, path, s.bin_path) catch |err| {
            s.install_failed = true;
            s.fail(session_mod.describe(err));
            return;
        };
        s.install_failed = false;
        _ = s.toasts.success("cloudflared is ready");
        if (!s.resolveTarget()) return;
        s.useBin(s.bin_path, false);
        s.launch();
    }

    pub fn openDownloadPage(_: *State) void {
        _ = myzig.shell.openUrl(cloudflared.release_page);
    }

    pub fn decline(s: *State) void {
        if (s.phase == .consent) s.phase = .idle;
    }

    fn launch(s: *State) void {
        s.public_url.clearRetainingCapacity();
        s.location.clearRetainingCapacity();
        s.edge_ip.clearRetainingCapacity();
        s.message.clearRetainingCapacity();
        s.progress = -1;
        for (s.logs.items) |l| s.gpa.free(l);
        s.logs.clearRetainingCapacity();
        s.run_id +%= 1;

        const session = Session.create(s.gpa, s.io, s.env, .{
            .local_url = s.local_url.items,
            .bin_path = s.bin_in_use.items,
        }, .{ .ctx = s, .func = onEvent }) catch return s.fail("Out of memory.");
        session.start() catch {
            session.deinit();
            return s.fail("Could not start the tunnel's thread.");
        };
        s.session = session;
        s.phase = .starting;
        myzig.App.after(start_timeout_ms, s, onStartTimeout);
    }

    /// Stop, from the button or the tray.
    pub fn stop(s: *State) void {
        const session = s.session orelse return;
        if (s.phase == .stopping) return;
        s.phase = .stopping;
        session.stop(false);
        myzig.App.after(stop_grace_ms, s, onStopTimeout);
    }

    fn fail(s: *State, why: []const u8) void {
        s.setText(&s.message, why);
        s.phase = .failed;
        s.redraw();
    }

    pub fn copyUrl(s: *State) void {
        if (s.public_url.items.len == 0) return;
        myzig.clipboard.writeText(s.public_url.items);
        _ = s.toasts.success("Copied the public URL");
        s.redraw();
    }

    pub fn openUrl(s: *State) void {
        if (s.public_url.items.len == 0) return;
        _ = myzig.shell.openUrl(s.public_url.items);
    }

    /// The app quits: cloudflared must not outlive it.
    pub fn shutdown(s: *State) void {
        const session = s.session orelse return;
        session.detach();
        session.stop(true);
        session.deinit();
        s.session = null;
    }

    // Events of the session, on the main thread

    fn onEvent(ctx: *anyopaque, session: *Session, e: session_mod.Event) void {
        const s: *State = @ptrCast(@alignCast(ctx));
        if (s.session != session) return;
        s.apply(e);
        if (e == .finished) {
            s.session = null;
            session.deinit();
        }
        s.redraw();
    }

    /// What an event changes. Separate from the session for tests.
    pub fn apply(s: *State, e: session_mod.Event) void {
        switch (e) {
            .installing => s.phase = .installing,
            .progress => |p| s.progress = if (p.total) |t| if (t > 0) @as(f32, @floatFromInt(p.done)) / @as(f32, @floatFromInt(t)) else -1 else -1,
            .started => if (s.phase != .stopping) {
                s.phase = .starting;
            },
            .log => |line| s.addLog(line),
            .url => |u| {
                s.setText(&s.public_url, u);
                s.makeCode();
                if (s.phase != .stopping) s.phase = .connecting;
            },
            .connected => |c| {
                s.setText(&s.location, c.location);
                s.setText(&s.edge_ip, c.ip);
                if (s.phase != .stopping) s.phase = .online;
            },
            .finished => |f| {
                s.public_url.clearRetainingCapacity();
                s.install_failed = f.install_failed;
                if (f.stopped or f.message.len == 0) {
                    s.phase = .idle;
                } else {
                    s.setText(&s.message, f.message);
                    s.phase = .failed;
                }
            },
        }
    }

    fn addLog(s: *State, line: []const u8) void {
        if (s.logs.items.len >= max_log_lines) {
            s.gpa.free(s.logs.orderedRemove(0));
        }
        const copy = s.gpa.dupe(u8, line) catch return;
        s.logs.append(s.gpa, copy) catch s.gpa.free(copy);
    }

    fn makeCode(s: *State) void {
        if (s.code == null) s.code = s.gpa.create(qr.Qr) catch return;
        qr.encode(s.public_url.items, .{}, s.code.?) catch {
            s.gpa.destroy(s.code.?);
            s.code = null;
        };
    }

    fn onStartTimeout(ctx: ?*anyopaque) callconv(.c) void {
        const s: *State = @ptrCast(@alignCast(ctx));
        _ = s.checkStartTimeout(s.run_id);
    }

    /// Gives up on a tunnel that has no edge connection yet.
    fn checkStartTimeout(s: *State, id: u32) bool {
        if (id != s.run_id) return false;
        switch (s.phase) {
            .starting, .connecting => {
                const session = s.session orelse return false;
                session.stop(true);
                s.setText(&s.message, "Timed out waiting for the tunnel. Check your connection and try again.");
                s.phase = .failed;
                s.redraw();
                return true;
            },
            else => return false,
        }
    }

    fn onStopTimeout(ctx: ?*anyopaque) callconv(.c) void {
        const s: *State = @ptrCast(@alignCast(ctx));
        if (s.phase == .stopping) if (s.session) |session| session.stop(true);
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
            statusBadge(c, s.phase);
        }
        ui.text(c, "Share a local server through a Cloudflare Quick Tunnel.", .{ .size = 13, .color = th.muted, .wrap = true });

        // The local server.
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
                    .disabled = s.phase.running(),
                    .label = "Local server",
                });
                if (field.submitted) s.start();
                if (s.phase.running()) {
                    if (ui.button(c, if (s.phase == .stopping) "Stopping…" else "Stop", .{ .variant = .danger, .disabled = s.phase == .stopping }).clicked) s.stop();
                } else {
                    if (ui.button(c, "Start", .{ .variant = .primary, .disabled = s.phase == .consent }).clicked) s.start();
                }
            }
            if (s.local_url.items.len > 0 and s.phase.running()) {
                ui.textf(c, .{ .size = 12, .color = th.muted }, "Forwarding to {s}", .{s.local_url.items});
                if (s.bin_from_path) ui.textf(c, .{ .size = 12, .color = th.muted, .wrap = true }, "Using {s}", .{s.bin_in_use.items});
            }
        }

        switch (s.phase) {
            .consent => s.consentCard(c),
            .installing => {
                ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 8 });
                defer ui.end(c);
                ui.text(c, "Downloading cloudflared " ++ cloudflared.version ++ "…", .{ .size = 13 });
                if (s.progress >= 0) {
                    ui.progress(c, s.progress, .fill);
                    ui.textf(c, .{ .size = 12, .color = th.muted }, "{d:.0}%", .{s.progress * 100});
                } else ui.spinner(c, .{});
            },
            .failed => if (s.message.items.len > 0) {
                ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 6, .border = th.danger });
                defer ui.end(c);
                ui.text(c, if (s.install_failed) "Could not install cloudflared" else "The tunnel stopped", .{ .size = 13, .weight = .semibold, .color = th.danger });
                ui.text(c, s.message.items, .{ .size = 12, .wrap = true, .mono = true });
                if (s.install_failed) {
                    ui.text(c, "Download cloudflared yourself, then choose the file.", .{ .size = 12, .wrap = true, .color = th.muted });
                    s.manualInstall(c);
                }
            },
            else => {},
        }

        if (s.public_url.items.len > 0) s.urlCard(c) else if (s.phase == .starting) {
            ui.row(c, .{ .gap = 8, .align_items = .center });
            defer ui.end(c);
            ui.spinner(c, .{ .size = 16 });
            ui.text(c, "Starting cloudflared…", .{ .size = 13, .color = th.muted });
        }

        if (s.logs.items.len > 0) s.logsSection(c);

        _ = ui.toasts(c, &s.toasts);
    }

    fn consentCard(s: *State, c: *ui.Context) void {
        const th = c.theme;
        ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 8, .border = th.warning });
        defer ui.end(c);
        ui.text(c, "Install cloudflared", .{ .size = 14, .weight = .semibold });
        ui.text(c, "ctun runs Cloudflare's cloudflared to open the tunnel. Installing it means you accept Cloudflare's license, terms and privacy policy.", .{ .size = 12, .wrap = true, .color = th.muted });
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
        s.manualInstall(c);
    }

    /// Choose cloudflared… and the release page, for a download by hand.
    fn manualInstall(s: *State, c: *ui.Context) void {
        ui.row(c, .{ .gap = 14, .align_items = .center });
        defer ui.end(c);
        if (ui.button(c, "Choose cloudflared…", .{ .size = 13 }).clicked) s.chooseFile();
        if (ui.link(c, "Download page", .{ .size = 12 })) s.openDownloadPage();
    }

    fn urlCard(s: *State, c: *ui.Context) void {
        const th = c.theme;
        ui.card(c, .{ .width = .fill, .padding = .all(14), .gap = 10, .align_items = .center });
        defer ui.end(c);
        {
            ui.column(c, .{ .width = .fill, .gap = 4 });
            defer ui.end(c);
            ui.text(c, "Public URL", .{ .size = 12, .weight = .semibold, .color = th.muted });
            ui.text(c, s.public_url.items, .{ .size = 14, .mono = true, .wrap = true });
        }
        {
            ui.row(c, .{ .width = .fill, .gap = 8 });
            defer ui.end(c);
            if (ui.button(c, "Copy", .{ .variant = .primary }).clicked) s.copyUrl();
            if (ui.button(c, "Open in browser", .{}).clicked) s.openUrl();
        }
        if (s.code) |code| {
            const side: f32 = 200;
            ui.column(c, .{ .padding = .all(10), .background = .hex(0xffffff), .radius = 8 });
            defer ui.end(c);
            _ = ui.canvas(c, .{ .w = side, .h = side }, .{}, code, drawCode);
        }
        if (s.phase == .online) {
            if (s.location.items.len > 0)
                ui.textf(c, .{ .size = 12, .color = th.success }, "Connected · {s} · {s}", .{ s.location.items, s.edge_ip.items })
            else
                ui.text(c, "Connected", .{ .size = 12, .color = th.success });
        } else if (s.phase == .connecting) {
            ui.text(c, "Waiting for Cloudflare's edge…", .{ .size = 12, .color = th.muted });
        }
    }

    fn logsSection(s: *State, c: *ui.Context) void {
        const th = c.theme;
        if (ui.button(c, if (s.show_logs) "Hide logs" else "Show logs", .{ .variant = .ghost, .size = 12 }).clicked) s.show_logs = !s.show_logs;
        if (!s.show_logs) return;
        ui.column(c, .{ .width = .fill, .height = .{ .px = 180 }, .scroll = true, .follow_end = true, .padding = .all(10), .background = th.surface, .border = th.border, .radius = 8, .gap = 2 });
        defer ui.end(c);
        for (s.logs.items) |line| ui.text(c, line, .{ .size = 11, .mono = true, .wrap = true, .color = th.muted });
    }
};

fn statusBadge(c: *ui.Context, phase: Phase) void {
    const th = c.theme;
    const label: []const u8, const color: ui.Color = switch (phase) {
        .idle, .consent => .{ "Idle", th.muted },
        .installing => .{ "Installing", th.accent },
        .starting, .connecting => .{ "Connecting", th.warning },
        .online => .{ "Online", th.success },
        .stopping => .{ "Stopping", th.warning },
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
        t.state.copyUrl();
    }
    fn open(t: *Tray, _: *myzig.menu.Item) void {
        t.state.openUrl();
    }
    fn stop(t: *Tray, _: *myzig.menu.Item) void {
        t.state.stop();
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
    defer state.deinit();
    defer state.shutdown();

    // `ctun 3000`: the target from the command line, started at once.
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var autostart = false;
    for (args[1..]) |a| {
        if (std.mem.startsWith(u8, a, "--")) continue;
        state.target.set(a);
        autostart = true;
        break;
    }

    state.window = try app.newWindow(.{
        .title = "ctun",
        .width = 440,
        .height = 640,
        .content = .{ .view = .init(&state, State.view) },
    });

    var tray_state: Tray = .{ .state = &state };
    _ = app.newTray(.{
        .tooltip = "ctun",
        .symbol = "network",
        .template = true,
        .menu = &.{
            .{ .label = "Show ctun", .click = .of(&tray_state, Tray.show) },
            .{ .label = "Copy Public URL", .click = .of(&tray_state, Tray.copy) },
            .{ .label = "Open in Browser", .click = .of(&tray_state, Tray.open) },
            .{ .label = "Stop Tunnel", .click = .of(&tray_state, Tray.stop) },
            .separator,
            .{ .role = .quit },
        },
        .on_click = .of(&tray_state, Tray.clicked),
    }) catch {}; // a desktop without a tray (GNOME without the extension)

    if (autostart) state.start();
    try app.run();
}

test {
    _ = @import("target.zig");
    _ = @import("logline.zig");
    _ = @import("qr.zig");
    _ = @import("cloudflared.zig");
    _ = @import("tests.zig");
}
