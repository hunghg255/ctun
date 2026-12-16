//! The window's view and its state, without a window or cloudflared: input
//! is simulated in a `ui.Tester`, and the session's events are applied by
//! hand. `test/e2e.sh` runs the app itself against a fake cloudflared.
const std = @import("std");
const myzig = @import("myzig");
const ui = myzig.ui;
const main = @import("main.zig");
const State = main.State;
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

test "starting without cloudflared asks to accept Cloudflare's terms" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 640 });
    defer tester.deinit();

    try t.expect(tester.hasText("Idle"));
    try tester.clickText("Start");
    try t.expectEqual(main.Phase.consent, s.phase);
    try t.expectEqualStrings("http://localhost:3000", s.local_url.items);
    try t.expect(tester.hasText("Accept and install"));

    try tester.clickText("Cancel");
    try t.expectEqual(main.Phase.idle, s.phase);
    try t.expect(!tester.hasText("Accept and install"));
}

test "a bad target is explained" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 640 });
    defer tester.deinit();

    s.target.set("99999");
    try tester.clickText("Start");
    try t.expectEqual(main.Phase.failed, s.phase);
    try t.expect(tester.hasText("Error"));
    try t.expect(tester.containsText("between 1 and 65535"));
}

test "a tunnel's events: URL, QR code, connection, then stopped" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 640 });
    defer tester.deinit();

    s.setLocalForTest("http://localhost:5173");
    s.phase = .starting;
    s.apply(.started);
    s.apply(.{ .log = "INF Requesting new quick Tunnel on trycloudflare.com..." });
    s.apply(.{ .url = "https://ripe-otter-fancy-lamp.trycloudflare.com" });
    try t.expectEqual(main.Phase.connecting, s.phase);
    try t.expect(s.code != null);
    try t.expectEqual(@as(u8, 33), s.code.?.size);

    s.apply(.{ .connected = .{ .id = "8f1c", .ip = "198.41.200.13", .location = "sin01" } });
    try t.expectEqual(main.Phase.online, s.phase);
    tester.frame();
    try t.expect(tester.hasText("Online"));
    try t.expect(tester.containsText("ripe-otter-fancy"));
    try t.expect(tester.hasText("Connected · sin01 · 198.41.200.13"));
    try t.expect(tester.hasText("Stop"));
    try t.expect(tester.containsText("Forwarding to http://localhost:5173"));

    try tester.clickText("Show logs");
    try t.expect(tester.containsText("Requesting new quick Tunnel"));

    s.phase = .stopping;
    s.apply(.{ .finished = .{ .stopped = true } });
    tester.frame();
    try t.expectEqual(main.Phase.idle, s.phase);
    try t.expectEqual(@as(usize, 0), s.public_url.items.len);
    try t.expect(tester.hasText("Start"));
}

test "cloudflared exiting by itself shows its last error" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 640 });
    defer tester.deinit();

    s.phase = .starting;
    s.apply(.{ .finished = .{ .code = 1, .message = "Failed to create new quick Tunnel error=\"429 Too Many Requests\"" } });
    tester.frame();
    try t.expectEqual(main.Phase.failed, s.phase);
    try t.expect(tester.hasText("The tunnel stopped"));
    try t.expect(tester.containsText("429 Too Many Requests"));
}

test "downloading cloudflared shows its progress" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 640 });
    defer tester.deinit();

    s.apply(.installing);
    s.apply(.{ .progress = .{ .done = 25, .total = 100 } });
    tester.frame();
    try t.expectEqual(main.Phase.installing, s.phase);
    try t.expect(tester.hasText("Installing"));
    try t.expect(tester.hasText("25%"));
}

test "the log keeps the last lines" {
    var s = newState();
    defer freeState(&s);
    for (0..400) |i| {
        var buf: [32]u8 = undefined;
        s.apply(.{ .log = std.fmt.bufPrint(&buf, "line {d}", .{i}) catch unreachable });
    }
    try t.expectEqual(@as(usize, 300), s.logs.items.len);
    try t.expectEqualStrings("line 100", s.logs.items[0]);
    try t.expectEqualStrings("line 399", s.logs.items[299]);
}

test "the consent card offers a cloudflared downloaded by hand" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 800 });
    defer tester.deinit();

    try tester.clickText("Start");
    try t.expect(tester.hasText("Choose cloudflared…"));
    try t.expect(tester.hasText("Download page"));
}

test "a failed download offers to choose cloudflared" {
    var s = newState();
    defer freeState(&s);
    var tester: ui.Tester = undefined;
    try tester.init(t.allocator, .init(&s, State.view), .{ .width = 440, .height = 640 });
    defer tester.deinit();

    s.apply(.installing);
    s.apply(.{ .finished = .{ .message = "Network error while downloading cloudflared", .install_failed = true } });
    tester.frame();
    try t.expectEqual(main.Phase.failed, s.phase);
    try t.expect(tester.containsText("Network error"));
    try t.expect(tester.hasText("Choose cloudflared…"));

    // A failure of cloudflared itself does not.
    s.apply(.{ .finished = .{ .code = 1, .message = "ERR something" } });
    tester.frame();
    try t.expect(!tester.hasText("Choose cloudflared…"));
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

    s.useFile(file);
    try t.expectEqual(main.Phase.failed, s.phase);
    try t.expect(s.install_failed);
    try t.expectEqualStrings("That file is not cloudflared", s.message.items);
    try t.expect(s.session == null);
}
