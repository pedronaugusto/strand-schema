//! A string that holds a document: RFC 4648's encodings, read strictly, and
//! which media types are JSON. What a string is decoded to is read as a
//! document by the evaluator.
const std = @import("std");

/// The encodings `contentEncoding` names that are decoded here. Any other is an
/// annotation, and what is under it is not read unless it `isPlain`.
pub const Encoding = enum {
    base64,
    base64url,
    base32,
    base32hex,
    base16,

    /// The encoding of that name, in either case (RFC 2045 §6.1), or null.
    pub fn fromName(name: []const u8) ?Encoding {
        for (std.enums.values(Encoding)) |e| if (std.ascii.eqlIgnoreCase(name, @tagName(e))) return e;
        return null;
    }

    /// The bits a character stands for.
    fn bits(e: Encoding) u4 {
        return switch (e) {
            .base64, .base64url => 6,
            .base32, .base32hex => 5,
            .base16 => 4,
        };
    }

    /// The characters a padded text comes in groups of.
    fn group(e: Encoding) usize {
        return switch (e) {
            .base64, .base64url => 4,
            .base32, .base32hex => 8,
            .base16 => 2,
        };
    }

    /// What `c` stands for in its alphabet, or null. Hexadecimal is of either
    /// case (RFC 4648 §8); the others are not.
    fn digit(e: Encoding, c: u8) ?u8 {
        return switch (e) {
            .base64, .base64url => switch (c) {
                'A'...'Z' => c - 'A',
                'a'...'z' => c - 'a' + 26,
                '0'...'9' => c - '0' + 52,
                '+' => if (e == .base64) 62 else null,
                '/' => if (e == .base64) 63 else null,
                '-' => if (e == .base64url) 62 else null,
                '_' => if (e == .base64url) 63 else null,
                else => null,
            },
            .base32 => switch (c) {
                'A'...'Z' => c - 'A',
                '2'...'7' => c - '2' + 26,
                else => null,
            },
            .base32hex => switch (c) {
                '0'...'9' => c - '0',
                'A'...'V' => c - 'A' + 10,
                else => null,
            },
            .base16 => switch (c) {
                '0'...'9' => c - '0',
                'A'...'F' => c - 'A' + 10,
                'a'...'f' => c - 'a' + 10,
                else => null,
            },
        };
    }

    /// The bytes `text` stands for, on `gpa`, or null where it is not in the
    /// encoding: a character of no other meaning, padding missing or too much
    /// of it (base64url may leave it out, RFC 4648 §3.2 and §5), or bits left
    /// over that are not zero (§3.5).
    pub fn decode(e: Encoding, gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!?[]u8 {
        const digits = std.mem.trimEnd(u8, text, "=");
        const padding = text.len - digits.len;
        if (padding >= e.group()) return null;
        if (text.len % e.group() != 0 and (padding > 0 or e != .base64url)) return null;
        const width: usize = e.bits();
        // Eight characters are `width` bytes.
        const rest = (digits.len % 8) * width;
        // A character that adds no byte says nothing.
        if (rest % 8 >= width) return null;
        const out = try gpa.alloc(u8, (digits.len / 8) * width + rest / 8);
        var held: u32 = 0;
        var have: u5 = 0;
        var n: usize = 0;
        for (digits) |c| {
            const value = e.digit(c) orelse {
                gpa.free(out);
                return null;
            };
            held = (held << e.bits()) | value;
            have += e.bits();
            if (have < 8) continue;
            have -= 8;
            out[n] = @truncate(held >> have);
            n += 1;
            held &= (@as(u32, 1) << have) - 1;
        }
        if (held != 0) {
            gpa.free(out);
            return null;
        }
        return out;
    }
};

/// Whether `contentEncoding` of that name leaves a string as it is: RFC 2045
/// §6.2's `7bit`, `8bit` and `binary`, in either case.
pub fn isPlain(name: []const u8) bool {
    for ([_][]const u8{ "7bit", "8bit", "binary" }) |plain| if (std.ascii.eqlIgnoreCase(name, plain)) return true;
    return false;
}

/// Whether a document of the media type `text` is JSON: `application/json`, or
/// a type with the `+json` suffix (RFC 6839 §3.1), whatever its parameters.
pub fn isJson(text: []const u8) bool {
    const end = std.mem.findScalar(u8, text, ';') orelse text.len;
    const name = std.mem.trim(u8, text[0..end], " \t");
    if (std.ascii.eqlIgnoreCase(name, "application/json")) return true;
    const slash = std.mem.findScalar(u8, name, '/') orelse return false;
    return slash > 0 and std.ascii.endsWithIgnoreCase(name[slash + 1 ..], "+json");
}

const testing = std.testing;
const expect = @import("shakedown").expect;

fn expectDecoded(e: Encoding, text: []const u8, want: ?[]const u8) !void {
    errdefer std.debug.print("{s} {s}\n", .{ @tagName(e), text });
    const got = try e.decode(testing.allocator, text) orelse return testing.expect(want == null);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want orelse return error.TestUnexpectedResult, got);
}

test "RFC 4648 §10's vectors" {
    const plain = [_][]const u8{ "", "f", "fo", "foo", "foob", "fooba", "foobar" };
    const vectors = [_]struct { Encoding, [7][]const u8 }{
        .{ .base64, .{ "", "Zg==", "Zm8=", "Zm9v", "Zm9vYg==", "Zm9vYmE=", "Zm9vYmFy" } },
        .{ .base32, .{ "", "MY======", "MZXQ====", "MZXW6===", "MZXW6YQ=", "MZXW6YTB", "MZXW6YTBOI======" } },
        .{ .base32hex, .{ "", "CO======", "CPNG====", "CPNMU===", "CPNMUOG=", "CPNMUOJ1", "CPNMUOJ1E8======" } },
        .{ .base16, .{ "", "66", "666F", "666F6F", "666F6F62", "666F6F6261", "666F6F626172" } },
    };
    for (vectors) |v| for (v[1], plain) |text, want| try expectDecoded(v[0], text, want);
}

test "a text not in its encoding: another alphabet's character, wrong padding, bits left over" {
    const cases = [_]struct { Encoding, []const u8, ?[]const u8 }{
        .{ .base64, "Zg", null },       .{ .base64, "Zg=", null },               .{ .base64, "Zg===", null },
        .{ .base64, "====", null },     .{ .base64, "Zm9v====", null },          .{ .base64, "Z===", null },
        .{ .base64, "Zh==", null },     .{ .base64, "Zm9=", null },              .{ .base64, "Zg==Zg==", null },
        .{ .base64, "Zm9v\n", null },   .{ .base64, "-_-_", null },              .{ .base64, "+/+/", "\xfb\xff\xbf" },
        .{ .base64url, "+/+/", null },  .{ .base64url, "-_-_", "\xfb\xff\xbf" }, .{ .base64url, "Zg", "f" },
        .{ .base64url, "Zg==", "f" },   .{ .base64url, "Zg=", null },            .{ .base64url, "Z", null },
        .{ .base32, "my======", null }, .{ .base32, "MZX=====", null },          .{ .base32, "MY", null },
        .{ .base32, "M1======", null }, .{ .base32hex, "CW======", null },       .{ .base16, "666f", "fo" },
        .{ .base16, "6", null },        .{ .base16, "6G", null },                .{ .base16, "66==", null },
    };
    for (cases) |c| try expectDecoded(c[0], c[1], c[2]);
}

test "encodings and JSON's media types by name" {
    try expect.equal(.base64, Encoding.fromName("BASE64").?);
    for ([_][]const u8{ "", "7bit", "binary", "quoted-printable", "base63" }) |name| try testing.expect(Encoding.fromName(name) == null);
    for ([_][]const u8{ "7bit", "8BIT", "binary" }) |name| try testing.expect(isPlain(name));
    for ([_][]const u8{ "", "base64", "quoted-printable", "gzip" }) |name| try testing.expect(!isPlain(name));
    for ([_][]const u8{ "application/json", "Application/JSON; charset=utf-8", "application/problem+json", "application/vnd.api+json ; a=b" }) |name| try testing.expect(isJson(name));
    for ([_][]const u8{ "", "json", "+json", "/json", "text/html", "application/jsonp", "application/json-seq", "text/html; a=application/json" }) |name| try testing.expect(!isJson(name));
}
