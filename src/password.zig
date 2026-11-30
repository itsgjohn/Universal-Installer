// password.zig: sha512-crypt ($6$), computed in this process.
//
// Ported from password.go, which explains the reason: running `openssl passwd`
// was a single point of failure on the one screen the user cannot get around,
// so the installer owns the algorithm. It needs only SHA-512 and, for the
// salt, the kernel's random source.
//
// The output is what `chpasswd -e` (backend/lib/chroot.sh) consumes:
// $6$<16-char salt>$<86-char hash> at 5000 rounds, so `rounds=` is absent.
const std = @import("std");
const Sha512 = std.crypto.hash.sha2.Sha512;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// The crypt base64 alphabet, in crypt's own order (not RFC 4648's).
pub const alphabet = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
pub const salt_len = 16;
const rounds = 5000;
/// "$6$" + salt + "$" + 86 characters.
pub const hash_len = 3 + salt_len + 1 + 86;

pub const Hash = [hash_len]u8;

pub const Error = error{NoRandomBytes};

/// A sha512-crypt hash of pw with a fresh salt. Fails only when the kernel
/// gives no random bytes.
pub fn hashPassword(pw: []const u8) Error!Hash {
    var salt: [salt_len]u8 = undefined;
    try cryptSalt(&salt);
    var out: Hash = undefined;
    _ = sha512Crypt(pw, &salt, &out);
    return out;
}

/// Fills salt with random characters from the alphabet. It is exactly 64
/// long, so a random byte modulo 64 is uniform.
pub fn cryptSalt(salt: *[salt_len]u8) Error!void {
    var got: usize = 0;
    while (got < salt.len) {
        const rc = linux.getrandom(salt[got..].ptr, salt.len - got, 0);
        switch (linux.errno(rc)) {
            .SUCCESS => got += rc,
            .INTR => continue,
            else => return error.NoRandomBytes,
        }
    }
    for (salt) |*b| b.* = alphabet[b.* % 64];
}

/// Ulrich Drepper's SHA-crypt, $6$ scheme, step for step in the order of its
/// specification (each step feeds the next; a tidier arrangement silently
/// gives a different hash). Salts over 16 characters are truncated. Writes
/// into out and returns the used part (shorter than hash_len if the salt is).
pub fn sha512Crypt(pw: []const u8, salt_in: []const u8, out: []u8) []u8 {
    const salt = salt_in[0..@min(salt_in.len, salt_len)];

    // Digest B: password, salt, password.
    var b: [64]u8 = undefined;
    {
        var h = Sha512.init(.{});
        h.update(pw);
        h.update(salt);
        h.update(pw);
        h.final(&b);
    }

    // Digest A: password, salt, len(password) bytes of B, then for each bit
    // of len(password), lowest first, B for a 1 or the password for a 0.
    var a: [64]u8 = undefined;
    {
        var h = Sha512.init(.{});
        h.update(pw);
        h.update(salt);
        updateSeq(&h, &b, pw.len);
        var n = pw.len;
        while (n > 0) : (n >>= 1) {
            if (n & 1 != 0) h.update(&b) else h.update(pw);
        }
        h.final(&a);
    }

    // Sequence P: from the digest of the password repeated once per byte.
    var dp: [64]u8 = undefined;
    sumRepeat(pw, pw.len, &dp);
    // Sequence S: from the digest of the salt repeated 16 + A[0] times.
    var ds: [64]u8 = undefined;
    sumRepeat(salt, 16 + @as(usize, a[0]), &ds);

    // 5000 rounds folding the previous digest with P and S.
    var cur = a;
    for (0..rounds) |i| {
        var h = Sha512.init(.{});
        if (i % 2 != 0) updateSeq(&h, &dp, pw.len) else h.update(&cur);
        if (i % 3 != 0) updateSeq(&h, &ds, salt.len);
        if (i % 7 != 0) updateSeq(&h, &dp, pw.len);
        if (i % 2 != 0) h.update(&cur) else updateSeq(&h, &dp, pw.len);
        h.final(&cur);
    }

    var w: usize = 0;
    for ("$6$") |c| {
        out[w] = c;
        w += 1;
    }
    @memcpy(out[w .. w + salt.len], salt);
    w += salt.len;
    out[w] = '$';
    w += 1;
    encode(&cur, out[w..][0..86]);
    return out[0 .. w + 86];
}

/// n bytes of d, repeating d as often as needed (n is a password or salt
/// length).
fn updateSeq(h: *Sha512, d: *const [64]u8, n: usize) void {
    var left = n;
    while (left > 0) {
        const k = @min(left, d.len);
        h.update(d[0..k]);
        left -= k;
    }
}

fn sumRepeat(bytes: []const u8, n: usize, out: *[64]u8) void {
    var h = Sha512.init(.{});
    for (0..n) |_| h.update(bytes);
    h.final(out);
}

/// crypt's base64 of the digest: 21 interleaved byte triples, each emitted
/// six bits at a time from the low end, then the last byte as two characters.
fn encode(d: *const [64]u8, out: *[86]u8) void {
    var o: usize = 0;
    var x: usize = 0;
    var y: usize = 21;
    var z: usize = 42;
    for (0..21) |_| {
        var v: u32 = @as(u32, d[x]) << 16 | @as(u32, d[y]) << 8 | d[z];
        for (0..4) |_| {
            out[o] = alphabet[v & 0x3f];
            o += 1;
            v >>= 6;
        }
        const nx = y + 1;
        const ny = z + 1;
        const nz = x + 1;
        x = nx;
        y = ny;
        z = nz;
    }
    var v: u32 = d[63];
    for (0..2) |_| {
        out[o] = alphabet[v & 0x3f];
        o += 1;
        v >>= 6;
    }
}

// ───────────────────────── tests (from password_test.go) ─────────────────────────

const t = std.testing;

/// s repeated n times, at compile time (Zig 0.17 has no `**` operator).
fn rep(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    const arr = comptime blk: {
        var out: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
        break :blk out;
    };
    return &arr;
}

const Vector = struct { pw: []const u8, salt: []const u8, want: []const u8 };
const vectors = [_]Vector{
    .{ .pw = "Hello world!", .salt = "saltstring", .want = "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1" },
    .{ .pw = "This is just a test", .salt = "toolongsaltstrin", .want = "$6$toolongsaltstrin$lQ8jolhgVRVhY4b5pZKaysCLi0QBxGoNeKQzQ3glMhwllF7oGDZxUhx1yxdYcz/e1JSbq3y6JMxxl8audkUEm0" },
    .{ .pw = "a", .salt = "aaaaaaaaaaaaaaaa", .want = "$6$aaaaaaaaaaaaaaaa$TVozGjGK2xhZv8IwnRTSyLMPFlG2m6gq5zYE7vlRSbKVD9al3JkwS9Idhn7BAkDg1S3b7f6UvU.oQPlbfElx51" },
    .{ .pw = rep("x", 64), .salt = "saltstring", .want = "$6$saltstring$SSoAqlzjEXraQ.dDguxosFViX0Mfw4O.kEQXNqWn2FWfLIsQUWxK3xUguKKWh/yPYlb6YCK5MTl1eAQTuZtVf." },
    .{ .pw = rep("x", 65), .salt = "saltstring", .want = "$6$saltstring$6SQS3GtHC3TPYB.63O/KZyn5uBDlYfe1PvIq4EkYEmAojXOtfokMtH82Tj4wQ/EsRh3FgIyhJUtiFulxq4Yel/" },
    .{ .pw = "", .salt = "saltstring", .want = "$6$saltstring$kyGrqt6gmjAdtFLPrflEFifSYLCWWq1pyx95SvqinLDy2UHmj0sTF0MSLMwxPFZc3tu5kQckI8fks0zOPda3n1" },
};

test "Sha512CryptVectors" {
    var buf: Hash = undefined;
    for (vectors) |v| try t.expectEqualStrings(v.want, sha512Crypt(v.pw, v.salt, &buf));
}

test "Sha512CryptTruncatesLongSalt" {
    var b1: Hash = undefined;
    var b2: Hash = undefined;
    try t.expectEqualStrings(sha512Crypt("Hello world!", "saltstringsaltst", &b2), sha512Crypt("Hello world!", "saltstringsaltstringsaltstring", &b1));
}

test "HashPasswordShape" {
    const h = try hashPassword("void-test-password");
    var parts = std.mem.splitScalar(u8, &h, '$');
    try t.expectEqualStrings("", parts.next().?);
    try t.expectEqualStrings("6", parts.next().?);
    const salt = parts.next().?;
    const digest = parts.next().?;
    try t.expect(parts.next() == null);
    try t.expectEqual(@as(usize, salt_len), salt.len);
    try t.expectEqual(@as(usize, 86), digest.len);
    for (salt) |c| try t.expect(std.mem.indexOfScalar(u8, alphabet, c) != null);
    for (digest) |c| try t.expect(std.mem.indexOfScalar(u8, alphabet, c) != null);
    var again: Hash = undefined;
    try t.expectEqualStrings(&h, sha512Crypt("void-test-password", salt, &again));
    try t.expect(!std.mem.eql(u8, &h, sha512Crypt("void-test-passwore", salt, &again)));
}

test "HashPasswordSaltsPerCall" {
    var seen: [8]Hash = undefined;
    for (&seen, 0..) |*s, i| {
        s.* = try hashPassword("same password");
        for (seen[0..i]) |prev| try t.expect(!std.mem.eql(u8, &prev, s));
    }
}

test "HashPasswordAcceptsAnyInput" {
    const inputs = [_][]const u8{ "", "a", "pässwörd£€", "日本語のパスワード", "a b\tc", "$6$not-a-hash", "a:b", "'\"`\\", rep("long", 200) };
    for (inputs) |pw| {
        const h = try hashPassword(pw);
        try t.expect(std.mem.startsWith(u8, &h, "$6$"));
        try t.expect(std.mem.indexOfAny(u8, &h, ":\n") == null);
    }
}

// Cross-check against the C library's crypt(3) through perl, when there is
// one (skipped otherwise, like the Go test).
test "Sha512CryptMatchesLibcCrypt" {
    const inputs = [_][]const u8{ "Hello world!", "void", "pässwörd", rep("z", 100), "" };
    for (inputs) |pw| {
        var salt: [salt_len]u8 = undefined;
        try cryptSalt(&salt);
        var set_buf: [3 + salt_len]u8 = undefined;
        @memcpy(set_buf[0..3], "$6$");
        @memcpy(set_buf[3..], &salt);
        const res = std.process.run(t.allocator, t.io, .{
            .argv = &.{ "perl", "-e", "print crypt($ARGV[0], $ARGV[1])", pw, &set_buf },
        }) catch return error.SkipZigTest;
        defer t.allocator.free(res.stdout);
        defer t.allocator.free(res.stderr);
        const want = std.mem.trim(u8, res.stdout, " \n");
        if (!std.mem.startsWith(u8, want, "$6$")) return error.SkipZigTest;
        var buf: Hash = undefined;
        try t.expectEqualStrings(want, sha512Crypt(pw, &salt, &buf));
    }
}
