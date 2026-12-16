//! The window's view and its state, without a window or cloudflared: input
//! is simulated in a `ui.Tester`, and the sessions' events are applied by
//! hand. `test/e2e.sh` runs the app itself against a fake cloudflared.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const main = @import("main.zig");
const State = main.State;
const Tunnel = main.Tunnel;
const t = std.testing;

var empty_env: std.process.Environ.Map = undefined;

fn newState() State {
    empty_env = .init(t.allocator);
    return .{
        .gpa = t.allocator,
        .io = t.io,
        .env = &empty_env,
        // Nothing there: starting asks to install cloudflared first.
        .bin_path = "/nonexistent/ctun-test/cloudflared",
    };
}

fn freeState(s: *State) void {
    s.deinit();
    empty_env.deinit();
}

/// A tunnel in the list as `start` makes one, without its cloudflared.
fn addTunnel(s: *State, url: []const u8) !*Tunnel {
    const tun = try t.allocator.create(Tunnel);
    tun.* = .{ .state = s, .id = s.next_id };
    s.next_id += 1;
    try s.tunnels.append(t.allocator, tun);
    try tun.local_url.appendSlice(t.allocator, url);
    return tun;
}

fn tester(s: *State, tst: *ui.Tester) !void {
    try tst.init(t.allocator, .init(s, State.view), .{ .width = 460, .height = 900 });
}

test "starting without cloudflared asks to accept Cloudflare's terms" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    try t.expect(tst.hasText("Idle"));
    try tst.clickText("Start");
    try t.expect(s.consent);
    try t.expectEqualStrings("http://localhost:3000", s.pending.items);
    try t.expect(tst.hasText("Accept and install"));
    try t.expect(tst.hasText("Choose cloudflared…"));
    try t.expect(tst.hasText("Download page"));

    try tst.clickText("Cancel");
    try t.expect(!s.consent);
    try t.expect(!tst.hasText("Accept and install"));
    try t.expectEqual(@as(usize, 0), s.tunnels.items.len);
}

test "a bad target is explained under the field" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    s.target.set("99999");
    try tst.clickText("Start");
    try t.expectEqual(@as(usize, 0), s.tunnels.items.len);
    try t.expect(tst.containsText("between 1 and 65535"));
}

test "online only once connected and the URL resolves" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    const tun = try addTunnel(&s, "http://localhost:5173");
    tun.apply(.started);
    tun.apply(.{ .log = "INF Requesting new quick Tunnel on trycloudflare.com..." });
    tun.apply(.{ .url = "https://ripe-otter-fancy-lamp.trycloudflare.com" });
    try t.expectEqual(main.Phase.connecting, tun.phase);
    try t.expectEqual(@as(u8, 33), tun.code.?.size);
    try t.expect(tun.show_qr); // the only tunnel shows its QR code

    tun.apply(.{ .connected = .{ .id = "8f1c", .ip = "198.41.200.13", .location = "sin01" } });
    tst.frame();
    // Connected, but a browser would not find the hostname yet.
    try t.expectEqual(main.Phase.connecting, tun.phase);
    try t.expect(tst.hasText("Waiting for the URL's DNS…"));
    try t.expect(!tun.ready());

    tun.apply(.{ .dns = .{ .ok = true } });
    tst.frame();
    try t.expectEqual(main.Phase.online, tun.phase);
    try t.expect(tst.hasText("1 online"));
    try t.expect(tst.hasText("Connected · sin01 · 198.41.200.13"));
    try t.expect(tst.containsText("ripe-otter-fancy"));
    try t.expect(tst.hasText("http://localhost:5173"));

    try tst.clickText("Show logs");
    try t.expect(tst.containsText("Requesting new quick Tunnel"));

    tun.phase = .stopping;
    tun.apply(.{ .finished = .{ .stopped = true } });
    tst.frame();
    try t.expectEqual(main.Phase.stopped, tun.phase);
    try t.expect(tst.hasText("Stopped"));
    try t.expect(tst.hasText("Restart"));
    try t.expect(tst.hasText("Idle"));
}

test "DNS that cannot be checked still goes online, with a hint" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    const tun = try addTunnel(&s, "http://localhost:3000");
    tun.apply(.{ .url = "https://ripe-otter-fancy-lamp.trycloudflare.com" });
    tun.apply(.{ .dns = .{ .ok = false } });
    tun.apply(.{ .connected = .{ .id = "x" } });
    tst.frame();
    try t.expectEqual(main.Phase.online, tun.phase);
    try t.expect(tst.containsText("Could not confirm the URL's DNS"));
}

test "several tunnels at once, each with its own state" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    const a = try addTunnel(&s, "http://localhost:3000");
    const b = try addTunnel(&s, "http://localhost:5173");
    a.apply(.{ .url = "https://one-two-three.trycloudflare.com" });
    b.apply(.{ .url = "https://four-five-six.trycloudflare.com" });
    // The second one keeps the list short: no QR code until asked.
    try t.expect(!b.show_qr);
    for ([_]*Tunnel{ a, b }) |tun| {
        tun.apply(.{ .connected = .{ .id = "x", .location = "hkg09" } });
        tun.apply(.{ .dns = .{ .ok = true } });
    }
    b.apply(.{ .finished = .{ .code = 1, .message = "ERR something broke" } });
    tst.frame();

    try t.expectEqual(main.Phase.online, a.phase);
    try t.expectEqual(main.Phase.failed, b.phase);
    try t.expect(tst.hasText("1 online"));
    try t.expect(tst.containsText("one-two-three"));
    try t.expect(tst.hasText("http://localhost:5173"));
    try t.expect(tst.containsText("ERR something broke"));

    // The failed one goes from the list; the running one stays.
    try tst.clickText("Remove");
    try t.expectEqual(@as(usize, 1), s.tunnels.items.len);
    try t.expect(s.tunnels.items[0] == a);
    try t.expect(!tst.hasText("Remove"));
}

test "the same server is not tunnelled twice" {
    var s = newState();
    defer freeState(&s);
    const tun = try addTunnel(&s, "http://localhost:3000");
    tun.phase = .online;
    s.target.set("3000");
    s.start();
    try t.expectEqual(@as(usize, 1), s.tunnels.items.len);
    try t.expect(std.mem.indexOf(u8, s.form_error.items, "already running") != null);
}

test "a failed download offers to choose cloudflared" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    const tun = try addTunnel(&s, "http://localhost:3000");
    tun.apply(.installing);
    tun.apply(.{ .progress = .{ .done = 25, .total = 100 } });
    tst.frame();
    try t.expect(tst.hasText("Installing"));
    try t.expect(tst.hasText("25%"));

    tun.apply(.{ .finished = .{ .message = "Network error while downloading cloudflared", .install_failed = true } });
    tst.frame();
    try t.expectEqual(main.Phase.failed, tun.phase);
    try t.expect(tst.hasText("Could not install cloudflared"));
    try t.expect(tst.hasText("Choose cloudflared…"));

    // A failure of cloudflared itself does not.
    tun.apply(.{ .finished = .{ .code = 1, .message = "ERR something" } });
    tst.frame();
    try t.expect(!tst.hasText("Choose cloudflared…"));
}

test "choosing a file that is not cloudflared is refused" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var s = newState();
    defer freeState(&s);
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "notes.txt", .data = "hello" });
    const dir = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(dir);
    const file = try std.fs.path.join(t.allocator, &.{ dir, "notes.txt" });
    defer t.allocator.free(file);
    const bin = try std.fs.path.join(t.allocator, &.{ dir, "cache", "cloudflared" });
    defer t.allocator.free(bin);
    s.bin_path = bin;

    s.useFile(file, null);
    try t.expectEqualStrings("That file is not cloudflared", s.form_error.items);
    try t.expectEqual(@as(usize, 0), s.tunnels.items.len);
}

test "the log keeps the last lines" {
    var s = newState();
    defer freeState(&s);
    const tun = try addTunnel(&s, "http://localhost:3000");
    for (0..400) |i| {
        var buf: [32]u8 = undefined;
        tun.apply(.{ .log = std.fmt.bufPrint(&buf, "line {d}", .{i}) catch unreachable });
    }
    try t.expectEqual(@as(usize, 300), tun.logs.items.len);
    try t.expectEqualStrings("line 100", tun.logs.items[0]);
    try t.expectEqualStrings("line 399", tun.logs.items[299]);
}

test "a timeout stays an error once its session reports stopped" {
    var s = newState();
    defer freeState(&s);
    var tst: ui.Tester = undefined;
    try tester(&s, &tst);
    defer tst.deinit();

    const tun = try addTunnel(&s, "http://192.168.7.228/");
    tun.apply(.started);
    tun.apply(.{ .log = "INF precheck complete hard_fail=false suggested_protocol=quic" });
    // What startTimedOut leaves, before the session's last event.
    tun.timed_out = true;
    tun.set(&tun.message, "Cloudflare gave no quick tunnel within 90 seconds.");
    tun.phase = .failed;
    tun.apply(.{ .finished = .{ .stopped = true } });
    tst.frame();
    try t.expectEqual(main.Phase.failed, tun.phase);
    try t.expect(tst.hasText("Error"));
    try t.expect(tst.containsText("gave no quick tunnel"));
    try t.expect(!tst.hasText("Stopped"));
}

test "a tunnel waiting only for its DNS is not timed out" {
    var s = newState();
    defer freeState(&s);
    const tun = try addTunnel(&s, "http://localhost:3000");
    tun.apply(.{ .url = "https://one-two-three.trycloudflare.com" });
    tun.apply(.{ .connected = .{ .id = "x" } });
    try t.expectEqual(main.Phase.connecting, tun.phase);
    tun.startTimedOut();
    try t.expectEqual(main.Phase.connecting, tun.phase);
    try t.expect(!tun.timed_out);
}
