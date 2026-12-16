//! The local server a tunnel points at, from what the user typed: a port
//! (`3000`), a host and port (`localhost:5173`) or a URL
//! (`https://127.0.0.1:8443`). The same rules as the `ctun` CLI.
const std = @import("std");

pub const default_url = "http://localhost:3000";

pub const Error = error{ InvalidPort, InvalidUrl, OutOfMemory };

/// The local server's URL for `input`. Caller frees it.
pub fn resolve(gpa: std.mem.Allocator, input: []const u8) Error![]u8 {
    const t = std.mem.trim(u8, input, " \t\r\n");
    if (t.len == 0) return gpa.dupe(u8, default_url);

    if (allDigits(t)) {
        const port = std.fmt.parseInt(u16, t, 10) catch return error.InvalidPort;
        if (port == 0) return error.InvalidPort;
        return std.fmt.allocPrint(gpa, "http://localhost:{d}", .{port});
    }

    const url = if (hasScheme(t)) try gpa.dupe(u8, t) else try std.fmt.allocPrint(gpa, "http://{s}", .{t});
    errdefer gpa.free(url);
    try validate(url);
    return url;
}

/// Whether `url` is an absolute URL with a host, and a valid port if it has one.
fn validate(url: []const u8) Error!void {
    if (std.mem.indexOfAny(u8, url, " \t")) |_| return error.InvalidUrl;
    const uri = std.Uri.parse(url) catch return error.InvalidUrl;
    const host = uri.host orelse return error.InvalidUrl;
    const h = switch (host) {
        .raw => |r| r,
        .percent_encoded => |p| p,
    };
    if (h.len == 0) return error.InvalidUrl;
    if (uri.port) |p| if (p == 0) return error.InvalidPort;
}

fn allDigits(s: []const u8) bool {
    for (s) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

/// `scheme://`, as the CLI's `/^[a-z][\d+.a-z-]*:\/\//i`.
fn hasScheme(s: []const u8) bool {
    const sep = std.mem.indexOf(u8, s, "://") orelse return false;
    if (sep == 0 or !std.ascii.isAlphabetic(s[0])) return false;
    for (s[1..sep]) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == '+' or ch == '.' or ch == '-')) return false;
    }
    return true;
}

/// The URL is https: cloudflared then needs `--no-tls-verify` for the
/// self-signed certificates local servers use.
pub fn isHttps(url: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(url, "https://");
}

test resolve {
    const gpa = std.testing.allocator;
    const cases = [_][2][]const u8{
        .{ "", "http://localhost:3000" },
        .{ "  8080 ", "http://localhost:8080" },
        .{ "localhost:5173", "http://localhost:5173" },
        .{ "127.0.0.1:4000", "http://127.0.0.1:4000" },
        .{ "https://localhost:8443", "https://localhost:8443" },
        .{ "http://[::1]:3000/app", "http://[::1]:3000/app" },
        .{ "myapp.test", "http://myapp.test" },
    };
    for (cases) |c| {
        const got = try resolve(gpa, c[0]);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(c[1], got);
    }
    try std.testing.expectError(error.InvalidPort, resolve(gpa, "0"));
    try std.testing.expectError(error.InvalidPort, resolve(gpa, "70000"));
    try std.testing.expectError(error.InvalidUrl, resolve(gpa, "http://"));
    try std.testing.expectError(error.InvalidUrl, resolve(gpa, "local host"));
}

test isHttps {
    try std.testing.expect(isHttps("HTTPS://x"));
    try std.testing.expect(!isHttps("http://x"));
}
