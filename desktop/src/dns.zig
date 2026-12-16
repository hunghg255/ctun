//! Whether a tunnel's hostname resolves yet, asked over DNS over HTTPS.
//!
//! A quick tunnel's hostname takes a few seconds to resolve after
//! cloudflared registers it. A browser opened before then gets "not found",
//! and the system remembers it: Windows keeps a failed lookup up to 15
//! minutes, so the tunnel looks broken long after it works. Asking
//! Cloudflare's resolver over HTTPS leaves the system's cache alone.
const std = @import("std");
const Io = std.Io;

pub const default_url = "https://cloudflare-dns.com/dns-query";

/// `https://foo-bar.trycloudflare.com/x` -> `foo-bar.trycloudflare.com`.
pub fn hostOf(url: []const u8) []const u8 {
    var rest = url;
    if (std.mem.indexOf(u8, rest, "://")) |i| rest = rest[i + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/:?#") orelse rest.len;
    return rest[0..end];
}

/// Whether `host` has an A or AAAA record, per the DNS-over-HTTPS JSON API
/// at `CTUN_DOH_URL` (Cloudflare's by default). An error means the resolver
/// could not be asked.
pub fn resolves(gpa: std.mem.Allocator, io: Io, env: *const std.process.Environ.Map, host: []const u8) !bool {
    const base = env.get("CTUN_DOH_URL") orelse default_url;
    const url = try std.fmt.allocPrint(gpa, "{s}?name={s}&type=A", .{ base, host });
    defer gpa.free(url);

    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    client.initDefaultProxies(arena.allocator(), env) catch {};

    var body: Io.Writer.Allocating = .init(gpa);
    defer body.deinit();
    const res = try client.fetch(.{
        .location = .{ .url = url },
        .extra_headers = &.{.{ .name = "accept", .value = "application/dns-json" }},
        .response_writer = &body.writer,
    });
    if (res.status != .ok) return error.HttpStatus;
    return answered(arena.allocator(), body.written());
}

/// Whether a DNS-over-HTTPS JSON reply holds an answer: `Status` 0
/// (NOERROR) and an address in `Answer`.
pub fn answered(arena: std.mem.Allocator, json: []const u8) !bool {
    const Reply = struct {
        Status: i64,
        Answer: ?[]const struct { type: i64 = 0, data: []const u8 = "" } = null,
    };
    const r = try std.json.parseFromSliceLeaky(Reply, arena, json, .{ .ignore_unknown_fields = true });
    if (r.Status != 0) return false;
    // A (1) or AAAA (28); a CNAME alone is not yet an address.
    for (r.Answer orelse return false) |a| if (a.type == 1 or a.type == 28) return true;
    return false;
}

const t = std.testing;

test hostOf {
    try t.expectEqualStrings("foo-bar.trycloudflare.com", hostOf("https://foo-bar.trycloudflare.com"));
    try t.expectEqualStrings("foo-bar.trycloudflare.com", hostOf("https://foo-bar.trycloudflare.com/x?y"));
    try t.expectEqualStrings("a.b", hostOf("a.b:443"));
}

test answered {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(try answered(a,
        \\{"Status":0,"TC":false,"Question":[{"name":"x.trycloudflare.com","type":1}],
        \\ "Answer":[{"name":"x.trycloudflare.com","type":1,"TTL":300,"data":"104.16.230.132"}]}
    ));
    // Not there yet: NXDOMAIN.
    try t.expect(!try answered(a,
        \\{"Status":3,"Question":[{"name":"x.trycloudflare.com","type":1}],"Authority":[]}
    ));
    // NOERROR without an address.
    try t.expect(!try answered(a, "{\"Status\":0}"));
    try t.expect(!try answered(a, "{\"Status\":0,\"Answer\":[{\"type\":5,\"data\":\"y.\"}]}"));
}

test "resolves, against a local resolver" {
    const gpa = t.allocator;
    var env: std.process.Environ.Map = .init(gpa);
    defer env.deinit();
    const url = t.environ.getAlloc(gpa, "CTUN_TEST_DOH_URL") catch return error.SkipZigTest;
    defer gpa.free(url);
    try env.put("CTUN_DOH_URL", url);
    try t.expect(try resolves(gpa, t.io, &env, "ready.trycloudflare.com"));
    try t.expect(!try resolves(gpa, t.io, &env, "notyet.trycloudflare.com"));
}
