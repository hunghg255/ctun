//! A QR Code encoder: bytes in byte mode, error correction level M, the
//! smallest version that holds them, and the mask with the lowest penalty.
//! Follows Project Nayuki's QR Code generator (MIT).
const std = @import("std");

pub const max_version = 40;
pub const max_size = max_version * 4 + 17;

pub const Error = error{DataTooLong};

pub const Options = struct {
    /// A mask of its own (0-7) instead of the best one, for tests.
    mask: ?u3 = null,
    min_version: u8 = 1,
};

pub const Qr = struct {
    version: u8,
    size: u8,
    mask: u3,
    modules: [max_size][max_size]bool,
    function: [max_size][max_size]bool,

    /// Whether the module in `row`, `col` is dark.
    pub fn get(q: *const Qr, row: usize, col: usize) bool {
        return q.modules[row][col];
    }

    fn set(q: *Qr, x: usize, y: usize, dark: bool) void {
        q.modules[y][x] = dark;
        q.function[y][x] = true;
    }
};

// Indexed by version (0 unused). Level M.
const ecc_per_block = [_]u8{ 0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28 };
const num_blocks = [_]u8{ 0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49 };
/// Level M's two format bits.
const ecl_bits: u32 = 0;

fn rawDataModules(ver: u32) u32 {
    var result = (16 * ver + 128) * ver + 64;
    if (ver >= 2) {
        const n = ver / 7 + 2;
        result -= (25 * n - 10) * n - 55;
        if (ver >= 7) result -= 36;
    }
    return result;
}

fn dataCodewords(ver: u32) u32 {
    return rawDataModules(ver) / 8 - @as(u32, ecc_per_block[ver]) * num_blocks[ver];
}

fn countBits(ver: u32) u5 {
    return if (ver <= 9) 8 else 16;
}

/// Encodes `data`; the result is large (about 60 KiB), keep it somewhere.
pub fn encode(data: []const u8, opts: Options, out: *Qr) Error!void {
    var ver: u32 = @max(1, opts.min_version);
    while (true) : (ver += 1) {
        if (ver > max_version) return error.DataTooLong;
        const capacity_bits = dataCodewords(ver) * 8;
        const used = 4 + @as(u32, countBits(ver)) + @as(u32, @intCast(data.len)) * 8;
        if (data.len < (@as(u32, 1) << countBits(ver)) and used <= capacity_bits) break;
    }

    // The data codewords.
    var cw: [3706]u8 = undefined;
    const n_data = dataCodewords(ver);
    var bits: BitBuffer = .{ .buf = cw[0..n_data] };
    @memset(bits.buf, 0);
    bits.append(0b0100, 4);
    bits.append(@intCast(data.len), countBits(ver));
    for (data) |b| bits.append(b, 8);
    const capacity = n_data * 8;
    bits.append(0, @intCast(@min(4, capacity - bits.len)));
    bits.append(0, @intCast((8 - bits.len % 8) % 8));
    var pad: u8 = 0xEC;
    while (bits.len < capacity) : (pad ^= 0xEC ^ 0x11) bits.append(pad, 8);

    var all: [3706]u8 = undefined;
    const raw = interleave(ver, cw[0..n_data], &all);

    out.version = @intCast(ver);
    out.size = @intCast(ver * 4 + 17);
    for (&out.modules) |*r| @memset(r, false);
    for (&out.function) |*r| @memset(r, false);
    drawFunctionPatterns(out);
    drawCodewords(out, raw);

    if (opts.mask) |m| {
        out.mask = m;
    } else {
        var best: u3 = 0;
        var best_penalty: u32 = std.math.maxInt(u32);
        var m: u4 = 0;
        while (m < 8) : (m += 1) {
            const mm: u3 = @intCast(m);
            applyMask(out, mm);
            drawFormatBits(out, mm);
            const p = penalty(out);
            if (p < best_penalty) {
                best = mm;
                best_penalty = p;
            }
            applyMask(out, mm); // XOR undoes it
        }
        out.mask = best;
    }
    applyMask(out, out.mask);
    drawFormatBits(out, out.mask);
}

const BitBuffer = struct {
    buf: []u8,
    len: u32 = 0,

    fn append(b: *BitBuffer, value: u32, count: u5) void {
        var i: u5 = count;
        while (i > 0) {
            i -= 1;
            if ((value >> i) & 1 != 0) b.buf[b.len >> 3] |= @as(u8, 0x80) >> @intCast(b.len & 7);
            b.len += 1;
        }
    }
};

/// Splits the data into blocks, adds each one's error correction, and
/// interleaves them. Returns the raw codewords, in `out`.
fn interleave(ver: u32, data: []const u8, out: []u8) []const u8 {
    const blocks: u32 = num_blocks[ver];
    const ecc_len: u32 = ecc_per_block[ver];
    const raw_cw = rawDataModules(ver) / 8;
    const short_blocks = blocks - raw_cw % blocks;
    const short_len = raw_cw / blocks;

    var divisor_buf: [30]u8 = undefined;
    const divisor = rsDivisor(ecc_len, &divisor_buf);

    // Every block is short_len + 1 bytes: its data, a placeholder byte in a
    // short block, then its error correction.
    var block_buf: [49][80]u8 = undefined;
    var k: u32 = 0;
    for (0..blocks) |i| {
        const short = i < short_blocks;
        const dlen = short_len - ecc_len + @intFromBool(!short);
        const blk = &block_buf[i];
        @memcpy(blk[0..dlen], data[k .. k + dlen]);
        k += dlen;
        if (short) blk[dlen] = 0;
        const ecc_at = short_len + 1 - ecc_len;
        rsRemainder(blk[0..dlen], divisor, blk[ecc_at .. ecc_at + ecc_len]);
    }

    var n: usize = 0;
    for (0..short_len + 1) |i| {
        for (0..blocks) |j| {
            // The placeholder of a short block is not sent.
            if (i == short_len - ecc_len and j < short_blocks) continue;
            out[n] = block_buf[j][i];
            n += 1;
        }
    }
    std.debug.assert(n == raw_cw);
    return out[0..n];
}

fn gfMul(x: u8, y: u8) u8 {
    var z: u16 = 0;
    var i: u4 = 8;
    while (i > 0) {
        i -= 1;
        z = (z << 1) ^ ((z >> 7) * 0x11D);
        z ^= ((@as(u16, y) >> i) & 1) * x;
    }
    return @intCast(z & 0xFF);
}

fn rsDivisor(degree: u32, buf: []u8) []u8 {
    const r = buf[0..degree];
    @memset(r, 0);
    r[degree - 1] = 1;
    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |j| {
            r[j] = gfMul(r[j], root);
            if (j + 1 < degree) r[j] ^= r[j + 1];
        }
        root = gfMul(root, 0x02);
    }
    return r;
}

fn rsRemainder(data: []const u8, divisor: []const u8, out: []u8) void {
    @memset(out, 0);
    for (data) |b| {
        const factor = b ^ out[0];
        std.mem.copyForwards(u8, out[0 .. out.len - 1], out[1..]);
        out[out.len - 1] = 0;
        for (divisor, 0..) |d, i| out[i] ^= gfMul(d, factor);
    }
}

fn drawFunctionPatterns(q: *Qr) void {
    const size: usize = q.size;
    // Timing patterns.
    for (0..size) |i| {
        q.set(6, i, i % 2 == 0);
        q.set(i, 6, i % 2 == 0);
    }
    // Finder patterns, with their separators.
    drawFinder(q, 3, 3);
    drawFinder(q, size - 4, 3);
    drawFinder(q, 3, size - 4);
    // Alignment patterns.
    var pos_buf: [7]u8 = undefined;
    const pos = alignmentPositions(q.version, &pos_buf);
    for (pos, 0..) |a, i| for (pos, 0..) |b, j| {
        const corner = (i == 0 and j == 0) or (i == 0 and j == pos.len - 1) or (i == pos.len - 1 and j == 0);
        if (!corner) drawAlignment(q, a, b);
    };
    // Dummy format bits, so the codewords skip them; the version.
    drawFormatBits(q, 0);
    drawVersion(q);
}

fn drawFinder(q: *Qr, x: usize, y: usize) void {
    const size: isize = q.size;
    var dy: isize = -4;
    while (dy <= 4) : (dy += 1) {
        var dx: isize = -4;
        while (dx <= 4) : (dx += 1) {
            const xx = @as(isize, @intCast(x)) + dx;
            const yy = @as(isize, @intCast(y)) + dy;
            if (xx < 0 or xx >= size or yy < 0 or yy >= size) continue;
            const dist = @max(@abs(dx), @abs(dy));
            q.set(@intCast(xx), @intCast(yy), dist != 2 and dist != 4);
        }
    }
}

fn drawAlignment(q: *Qr, x: usize, y: usize) void {
    var dy: isize = -2;
    while (dy <= 2) : (dy += 1) {
        var dx: isize = -2;
        while (dx <= 2) : (dx += 1) {
            const dist = @max(@abs(dx), @abs(dy));
            q.set(@intCast(@as(isize, @intCast(x)) + dx), @intCast(@as(isize, @intCast(y)) + dy), dist != 1);
        }
    }
}

fn alignmentPositions(ver: u8, buf: []u8) []const u8 {
    if (ver == 1) return buf[0..0];
    const n: u32 = ver / 7 + 2;
    const step: u32 = (@as(u32, ver) * 8 + n * 3 + 5) / (n * 4 - 4) * 2;
    buf[0] = 6;
    var p: u32 = @as(u32, ver) * 4 + 17 - 7;
    var i: u32 = n - 1;
    while (i >= 1) : (i -= 1) {
        buf[i] = @intCast(p);
        p -= step;
    }
    return buf[0..n];
}

fn bit(v: u32, i: u5) bool {
    return (v >> i) & 1 != 0;
}

fn drawFormatBits(q: *Qr, mask: u3) void {
    const data: u32 = ecl_bits << 3 | mask;
    var rem = data;
    for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    const bits = (data << 10 | rem) ^ 0x5412;
    const size: usize = q.size;

    for (0..6) |i| q.set(8, i, bit(bits, @intCast(i)));
    q.set(8, 7, bit(bits, 6));
    q.set(8, 8, bit(bits, 7));
    q.set(7, 8, bit(bits, 8));
    for (9..15) |i| q.set(14 - i, 8, bit(bits, @intCast(i)));

    for (0..8) |i| q.set(size - 1 - i, 8, bit(bits, @intCast(i)));
    for (8..15) |i| q.set(8, size - 15 + i, bit(bits, @intCast(i)));
    q.set(8, size - 8, true); // always dark
}

fn drawVersion(q: *Qr) void {
    if (q.version < 7) return;
    var rem: u32 = q.version;
    for (0..12) |_| rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
    const bits = @as(u32, q.version) << 12 | rem;
    const size: usize = q.size;
    for (0..18) |i| {
        const b = bit(bits, @intCast(i));
        const a = size - 11 + i % 3;
        const c = i / 3;
        q.set(a, c, b);
        q.set(c, a, b);
    }
}

fn drawCodewords(q: *Qr, data: []const u8) void {
    const size: usize = q.size;
    var i: usize = 0;
    var right: isize = @as(isize, @intCast(size)) - 1;
    while (right >= 1) : (right -= 2) {
        if (right == 6) right = 5;
        for (0..size) |vert| {
            for (0..2) |j| {
                const x: usize = @intCast(right - @as(isize, @intCast(j)));
                const upward = (@as(usize, @intCast(right)) + 1) & 2 == 0;
                const y = if (upward) size - 1 - vert else vert;
                if (!q.function[y][x] and i < data.len * 8) {
                    q.modules[y][x] = (data[i >> 3] >> @intCast(7 - (i & 7))) & 1 != 0;
                    i += 1;
                }
            }
        }
    }
}

fn applyMask(q: *Qr, mask: u3) void {
    const size: usize = q.size;
    for (0..size) |y| for (0..size) |x| {
        if (q.function[y][x]) continue;
        const invert = switch (mask) {
            0 => (x + y) % 2 == 0,
            1 => y % 2 == 0,
            2 => x % 3 == 0,
            3 => (x + y) % 3 == 0,
            4 => (x / 3 + y / 2) % 2 == 0,
            5 => x * y % 2 + x * y % 3 == 0,
            6 => (x * y % 2 + x * y % 3) % 2 == 0,
            7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
        };
        q.modules[y][x] = q.modules[y][x] != invert;
    };
}

/// The standard's penalty score (ISO/IEC 18004, 7.8.3): lower is easier
/// to scan.
fn penalty(q: *const Qr) u32 {
    const size: usize = q.size;
    var result: u32 = 0;

    // N1 runs of five or more of one color, and N3 finder-like patterns,
    // in rows then columns.
    for (0..2) |pass| {
        for (0..size) |a| {
            var run: u32 = 0;
            var prev = false;
            for (0..size) |b| {
                const m = if (pass == 0) q.modules[a][b] else q.modules[b][a];
                if (b > 0 and m == prev) {
                    run += 1;
                } else {
                    if (run >= 5) result += 3 + run - 5;
                    run = 1;
                    prev = m;
                }
            }
            if (run >= 5) result += 3 + run - 5;

            // 1:1:3:1:1 with four light modules on one side.
            var b: usize = 0;
            while (b + 11 <= size) : (b += 1) {
                var v: u11 = 0;
                for (0..11) |k| {
                    const m = if (pass == 0) q.modules[a][b + k] else q.modules[b + k][a];
                    v = (v << 1) | @intFromBool(m);
                }
                if (v == 0b10111010000 or v == 0b00001011101) result += 40;
            }
        }
    }

    // N2 two by two blocks of one color.
    for (0..size - 1) |y| for (0..size - 1) |x| {
        const c = q.modules[y][x];
        if (c == q.modules[y][x + 1] and c == q.modules[y + 1][x] and c == q.modules[y + 1][x + 1]) result += 3;
    };

    // N4 the balance of dark and light.
    var dark: u32 = 0;
    for (0..size) |y| for (0..size) |x| {
        dark += @intFromBool(q.modules[y][x]);
    };
    const total: u32 = @intCast(size * size);
    const percent20 = dark * 20; // dark / total in steps of 5%
    const diff = if (percent20 >= total * 10) percent20 - total * 10 else total * 10 - percent20;
    result += diff / total * 10;
    return result;
}

const t = std.testing;

test "a tunnel URL fits version 4" {
    const q = try t.allocator.create(Qr);
    defer t.allocator.destroy(q);
    try encode("https://ripe-otter-fancy-lamp.trycloudflare.com", .{}, q);
    try t.expectEqual(@as(u8, 4), q.version);
    try t.expectEqual(@as(u8, 33), q.size);
    // Finder pattern corners and the always dark module.
    try t.expect(q.get(0, 0) and q.get(6, 6) and !q.get(7, 7));
    try t.expect(q.get(0, 32) and q.get(32, 0));
    try t.expect(q.get(q.size - 8, 8));
}

test "too long" {
    const q = try t.allocator.create(Qr);
    defer t.allocator.destroy(q);
    const long: [3000]u8 = @splat('a');
    try t.expectError(error.DataTooLong, encode(&long, .{}, q));
}

test gfMul {
    try t.expectEqual(@as(u8, 0), gfMul(0, 7));
    try t.expectEqual(@as(u8, 7), gfMul(1, 7));
    try t.expectEqual(@as(u8, 0x1D), gfMul(0x80, 2));
}
