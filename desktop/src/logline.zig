//! What a line of cloudflared's log says: the tunnel's public URL, an
//! edge connection registered, or an error. The same rules as the `ctun`
//! CLI's regular expressions, without a regex engine.
const std = @import("std");

pub const Connection = struct {
    id: []const u8,
    ip: []const u8 = "",
    location: []const u8 = "",
};

pub const Line = union(enum) {
    /// `https://<words>.trycloudflare.com`, the tunnel's public URL.
    url: []const u8,
    /// The first edge connection: the URL now reaches the local server.
    connected: Connection,
    /// An error cloudflared logged; the last one explains an exit.
    err: []const u8,
    other,
};

/// Slices of `line`, which the result borrows.
pub fn parse(line: []const u8) Line {
    if (errorMessage(line)) |m| return .{ .err = m };
    if (findUrl(line)) |u| return .{ .url = u };
    if (containsIgnoreCase(line, "registered tunnel connection")) {
        if (field(line, "connection=")) |id| if (field(line, "connIndex=") != null) {
            return .{ .connected = .{
                .id = id,
                .ip = field(line, "ip=") orelse "",
                .location = field(line, "location=") orelse "",
            } };
        };
    }
    return .other;
}

/// `ERR <message>`, or a line with the word fail, failed or failure.
fn errorMessage(line: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (indexOfWord(line, i, "ERR")) |at| : (i = at + 3) {
        const rest = std.mem.trim(u8, line[at + 3 ..], " \t");
        if (at + 3 == line.len or line[at + 3] == ' ' or line[at + 3] == '\t') return rest;
    }
    for ([_][]const u8{ "failed", "failure", "fail" }) |w| {
        if (indexOfWordIgnoreCase(line, w) != null) return std.mem.trim(u8, line, " \t\r");
    }
    return null;
}

fn findUrl(line: []const u8) ?[]const u8 {
    const suffix = ".trycloudflare.com";
    var from: usize = 0;
    while (std.ascii.findIgnoreCasePos(line, from, "https://")) |start| {
        from = start + 1;
        const host_start = start + "https://".len;
        var end = host_start;
        while (end < line.len and (std.ascii.isAlphanumeric(line[end]) or line[end] == '-' or line[end] == '.')) end += 1;
        const host = line[host_start..end];
        if (!std.ascii.endsWithIgnoreCase(host, suffix)) continue;
        const label = host[0 .. host.len - suffix.len];
        // Quick tunnels are words joined by dashes; `api.trycloudflare.com`
        // is the service cloudflared asks for one.
        if (label.len == 0 or std.mem.indexOfScalar(u8, label, '.') != null) continue;
        if (std.mem.indexOfScalar(u8, label, '-') == null) continue;
        if (label[0] == '-' or label[label.len - 1] == '-') continue;
        return line[start..end];
    }
    return null;
}

/// The value after `key` (`ip=1.2.3.4`), up to a space.
fn field(line: []const u8, key: []const u8) ?[]const u8 {
    var from: usize = 0;
    while (std.ascii.findIgnoreCasePos(line, from, key)) |at| {
        from = at + 1;
        // A whole key: `connection=`, not `xconnection=`.
        if (at > 0 and (std.ascii.isAlphanumeric(line[at - 1]) or line[at - 1] == '_')) continue;
        const v = at + key.len;
        var end = v;
        while (end < line.len and line[end] != ' ' and line[end] != '\t' and line[end] != '\r') end += 1;
        if (end > v) return line[v..end];
    }
    return null;
}

fn isWordChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
}

fn indexOfWord(line: []const u8, from: usize, word: []const u8) ?usize {
    var i = from;
    while (std.mem.indexOfPos(u8, line, i, word)) |at| : (i = at + 1) {
        const before = at == 0 or !isWordChar(line[at - 1]);
        const after = at + word.len == line.len or !isWordChar(line[at + word.len]);
        if (before and after) return at;
    }
    return null;
}

fn indexOfWordIgnoreCase(line: []const u8, word: []const u8) ?usize {
    var i: usize = 0;
    while (std.ascii.findIgnoreCasePos(line, i, word)) |at| : (i = at + 1) {
        const before = at == 0 or !isWordChar(line[at - 1]);
        const after = at + word.len == line.len or !isWordChar(line[at + word.len]);
        if (before and after) return at;
    }
    return null;
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    return std.ascii.findIgnoreCase(haystack, needle) != null;
}

const t = std.testing;

test "the public URL" {
    const line = "2026-12-16T03:00:00Z INF |  https://ripe-otter-fancy-lamp.trycloudflare.com                    |";
    try t.expectEqualStrings("https://ripe-otter-fancy-lamp.trycloudflare.com", parse(line).url);
    // The API cloudflared asks is not the tunnel's URL.
    try t.expect(parse("INF Requesting new quick Tunnel on https://api.trycloudflare.com...") == .other);
    try t.expect(parse("see https://trycloudflare.com for details") == .other);
}

test "an edge connection" {
    const line = "2026-12-16T03:00:02Z INF Registered tunnel connection connIndex=0 connection=8f1c2d3e-aaaa-bbbb-cccc-0123456789ab event=0 ip=198.41.200.13 location=sin01 protocol=quic";
    const c = parse(line).connected;
    try t.expectEqualStrings("8f1c2d3e-aaaa-bbbb-cccc-0123456789ab", c.id);
    try t.expectEqualStrings("198.41.200.13", c.ip);
    try t.expectEqualStrings("sin01", c.location);
}

test "errors" {
    try t.expectEqualStrings(
        "Failed to create new quick Tunnel error=\"429 Too Many Requests\"",
        parse("2026-12-16T03:00:00Z ERR Failed to create new quick Tunnel error=\"429 Too Many Requests\"").err,
    );
    try t.expect(parse("2026-12-16T03:00:00Z WRN failure to reach origin") == .err);
    try t.expect(parse("2026-12-16T03:00:00Z INF Version 2026.12.0") == .other);
    // Words that only contain "fail" or "ERR" are not errors.
    try t.expect(parse("INF failover=enabled ERRORS=0") == .other);
}
