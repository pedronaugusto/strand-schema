//! An exact decimal, `digits × 10^exponent`: how a schema's and an
//! instance's numbers compare, never as `f64`. `1.0` and `1` are equal, as
//! JSON Schema says, and `multipleOf` is decided without building either
//! number. A number in any spelling a format gives it, in base 16 among them,
//! is read to the same digits. The exponent is bounded by `Limits.exponent`;
//! past it a number is refused, never approximated.
const Decimal = @This();
const std = @import("std");
const aegis = @import("aegis");

negative: bool = false,
/// The significand's digits, ASCII, with no leading or trailing zero; empty
/// for zero.
digits: []const u8 = "",
/// The power of ten of the last digit.
exponent: i32 = 0,

pub const zero: Decimal = .{};

pub const ParseError = error{
    /// Not a number in any spelling `parse` reads.
    Invalid,
    /// A NaN or an infinity, which JSON has no number for.
    UnsupportedValue,
    /// An exponent past the bound.
    TooLarge,
};

/// The number `text` spells, in the spellings of every format strand reads:
/// JSON's (RFC 8259 §6), and beyond it a `+`, leading zeros, a point with
/// digits on one side alone (`.5`, `5.`), hexadecimal (`0x1F`), octal
/// (`0o17`), binary (`0b11`), Zig's hexadecimal with a point or a power of
/// two (`0x1.8p3`), and `_` between two digits. Which of them its format
/// allows is for the format's reader to say. The digits are written into
/// `buffer`, at least `room` bytes. Both the last digit's exponent and the
/// first's must lie within `max_exponent` either way.
pub fn parse(text: []const u8, buffer: []u8, max_exponent: u32) ParseError!Decimal {
    if (try Binary.scan(text)) |n| return n.decimal(buffer, max_exponent);
    aegis.assert.invariant(buffer.len >= text.len, "the digits fit the buffer the caller sized with room");
    const start = signLength(text);
    var i = start;
    var n: usize = 0;
    var fraction: i64 = 0;
    var point = false;
    while (i < text.len) : (i += 1) switch (text[i]) {
        '0'...'9' => |c| {
            buffer[n] = c;
            n += 1;
            if (point) fraction += 1;
        },
        '.' => {
            if (point) return error.Invalid;
            point = true;
        },
        '_' => if (!joins(text, i, 10)) return error.Invalid,
        'e', 'E' => break,
        else => return if (isNotFinite(text[start..])) error.UnsupportedValue else error.Invalid,
    };
    if (n == 0) return error.Invalid;
    const written = if (i < text.len) try exponentIn(text[i + 1 ..]) else 0;
    return settled(text[0] == '-', buffer[0..n], written - fraction, max_exponent);
}

/// How many bytes `parse` needs of its buffer for `text`: a decimal
/// spelling's own length, and for another base the digits of its value,
/// which `max_exponent` bounds.
pub fn room(text: []const u8, max_exponent: u32) usize {
    const scanned = Binary.scan(text) catch null;
    const n = scanned orelse return text.len;
    // What is refused is refused before the buffer is written.
    return n.room(max_exponent) catch 0;
}

/// `digits × 10^exponent` with its leading and trailing zeros out, within
/// `max_exponent`.
fn settled(negative: bool, spelled: []const u8, power: i64, max_exponent: u32) error{TooLarge}!Decimal {
    var digits = spelled;
    while (digits.len > 0 and digits[0] == '0') digits = digits[1..];
    var exponent = power;
    while (digits.len > 0 and digits[digits.len - 1] == '0') {
        digits = digits[0 .. digits.len - 1];
        exponent += 1;
    }
    if (digits.len == 0) return .zero;
    const bound: i64 = max_exponent;
    const first = exponent + @as(i64, @intCast(digits.len)) - 1;
    if (exponent < -bound or exponent > bound or first < -bound or first > bound) return error.TooLarge;
    return .{ .negative = negative, .digits = digits, .exponent = @intCast(exponent) };
}

/// 1 where `text` begins with a sign, else 0.
fn signLength(text: []const u8) usize {
    return @intFromBool(text.len > 0 and (text[0] == '-' or text[0] == '+'));
}

fn isDigit(c: u8, radix: u8) bool {
    return if (std.fmt.charToDigit(c, radix)) |_| true else |_| false;
}

/// Whether what is at `i` stands between two digits of `radix`.
fn joins(text: []const u8, i: usize, radix: u8) bool {
    return i > 0 and i + 1 < text.len and isDigit(text[i - 1], radix) and isDigit(text[i + 1], radix);
}

/// Whether `unsigned` is a NaN or an infinity as JSON5, YAML, TOML or ZON
/// spells one.
fn isNotFinite(unsigned: []const u8) bool {
    for ([_][]const u8{ "Infinity", "NaN", ".inf", ".Inf", ".INF", ".nan", ".NaN", ".NAN", "inf", "nan" }) |name| {
        if (std.mem.eql(u8, unsigned, name)) return true;
    }
    return false;
}

/// The exponent written after an `e` or a `p`: decimal digits, a sign before
/// them or none.
fn exponentIn(text: []const u8) error{Invalid}!i64 {
    const start = signLength(text);
    if (start == text.len) return error.Invalid;
    var written: i64 = 0;
    for (text[start..], start..) |c, i| switch (c) {
        // Saturate: a written exponent this far out is refused by its bound.
        '0'...'9' => if (written < 1 << 40) {
            written = written * 10 + (c - '0');
        },
        '_' => if (!joins(text, i, 10)) return error.Invalid,
        else => return error.Invalid,
    };
    return if (text[0] == '-') -written else written;
}

/// A number spelled in base 16, 8 or 2: a whole significand times a power of
/// two. The significand is odd, its low zeros in the power, or is zero.
const Binary = struct {
    negative: bool,
    /// The bits a digit holds: 4, 3 or 1.
    width: u3,
    /// The spelling from the significand's first digit that is not zero to
    /// its last; empty for zero.
    digits: []const u8 = "",
    /// The low bits of the last digit that are zero.
    low: u3 = 0,
    /// The significand's length in bits, zero for zero.
    bits: i64 = 0,
    power: i64 = 0,

    /// `text` taken apart, null where it is not spelled in one of the bases.
    fn scan(text: []const u8) error{Invalid}!?Binary {
        const body = text[signLength(text)..];
        if (body.len < 2 or body[0] != '0') return null;
        const width: u3 = switch (body[1]) {
            'x', 'X' => 4,
            'o' => 3,
            'b' => 1,
            else => return null,
        };
        if (body.len == 2) return error.Invalid;
        const radix = @as(u8, 1) << width;
        var out: Binary = .{ .negative = text[0] == '-', .width = width };
        var first: ?usize = null;
        // The bits from the first digit that is not zero on.
        var bits: i64 = 0;
        // The bits past the point.
        var fraction: i64 = 0;
        var point = false;
        var i: usize = 2;
        while (i < body.len) : (i += 1) switch (body[i]) {
            '_' => if (!joins(body, i, radix)) return error.Invalid,
            '.' => {
                if (width != 4 or point or !joins(body, i, radix)) return error.Invalid;
                point = true;
            },
            'p', 'P' => {
                if (width != 4 or !isDigit(body[i - 1], radix)) return error.Invalid;
                break;
            },
            else => |c| {
                const digit = std.fmt.charToDigit(c, radix) catch return error.Invalid;
                if (point) fraction += width;
                if (first != null) bits += width;
                if (digit == 0) continue;
                if (first == null) {
                    first = i;
                    bits = 8 - @as(i64, @clz(digit));
                }
                out.digits = body[first.? .. i + 1];
                out.low = @intCast(@ctz(digit));
                out.bits = bits - out.low;
            },
        };
        const written = if (i < body.len) try exponentIn(body[i + 1 ..]) else 0;
        out.power = written - fraction + (bits - out.bits);
        return out;
    }

    /// The bytes its decimal digits take, whole limbs of them.
    fn room(n: Binary, max_exponent: u32) error{TooLarge}!usize {
        const bound: i64 = max_exponent;
        // An odd number over 2^k is that number times 5^k, which ends in no
        // zero, over 10^k.
        if (n.power < -bound) return error.TooLarge;
        // At least 2^(bits + power - 1): 16^(bound + 1), and so past
        // 10^(bound + 1).
        if (n.bits + n.power - 1 >= 4 * (bound + 1)) return error.TooLarge;
        // log10(2) is under 1/3, and log10(5) under 3/4.
        const twos: i64 = n.bits + @max(n.power, 0);
        const fives: i64 = @max(-n.power, 0);
        const most: usize = @intCast(@divFloor(twos, 3) + @divFloor(fives * 3, 4) + 2);
        return std.mem.alignForward(usize, most, Whole.limb_digits);
    }

    fn decimal(n: Binary, buffer: []u8, max_exponent: u32) ParseError!Decimal {
        if (n.bits == 0) return .zero;
        aegis.assert.invariant(buffer.len >= try n.room(max_exponent), "the digits fit the buffer the caller sized with room");
        var whole: Whole = .{ .buffer = buffer, .start = buffer.len };
        // The significand, up to 32 bits at a time.
        var chunk: u64 = 0;
        var held: u6 = 0;
        for (n.digits, 1..) |c, end| {
            if (c == '_' or c == '.') continue;
            const digit = std.fmt.charToDigit(c, 16) catch aegis.assert.never("scan read every digit");
            const low: u3 = if (end == n.digits.len) n.low else 0;
            chunk = (chunk << (n.width - low)) | (digit >> low);
            held += n.width - low;
            if (held > 28) {
                whole.scale(@as(u64, 1) << held, chunk);
                chunk = 0;
                held = 0;
            }
        }
        if (held > 0) whole.scale(@as(u64, 1) << held, chunk);
        // Then its power: of two, or below zero of five, the tens below.
        var left = @abs(n.power);
        const base: u64 = if (n.power > 0) 2 else 5;
        // 2^32 and 5^13 are the most `scale` takes.
        const most: u64 = if (n.power > 0) 32 else 13;
        while (left > 0) {
            const step = @min(left, most);
            var factor: u64 = 1;
            for (0..@intCast(step)) |_| factor *= base;
            whole.scale(factor, 0);
            left -= step;
        }
        return settled(n.negative, whole.spell(), @min(n.power, 0), max_exponent);
    }
};

/// A whole number being built where its decimal digits will stand: limbs of
/// eight digits, each in eight bytes, the lowest at the buffer's end.
const Whole = struct {
    buffer: []u8,
    /// Where the highest limb begins.
    start: usize,

    const limb_digits = 8;
    const limb = 100_000_000;

    /// The number times `factor` plus `addend`, each at most 2^32.
    fn scale(w: *Whole, factor: u64, addend: u64) void {
        var carry = addend;
        var at = w.buffer.len;
        while (at > w.start) {
            at -= limb_digits;
            const bytes = w.buffer[at..][0..limb_digits];
            const product = std.mem.readInt(u64, bytes, .little) * factor + carry;
            std.mem.writeInt(u64, bytes, product % limb, .little);
            carry = product / limb;
        }
        while (carry > 0) : (carry /= limb) {
            aegis.assert.invariant(w.start >= limb_digits, "room counts every limb the number takes");
            w.start -= limb_digits;
            std.mem.writeInt(u64, w.buffer[w.start..][0..limb_digits], carry % limb, .little);
        }
    }

    /// The number's digits, each limb spelled where it stands.
    fn spell(w: *Whole) []const u8 {
        var at = w.start;
        while (at < w.buffer.len) : (at += limb_digits) {
            const bytes = w.buffer[at..][0..limb_digits];
            var rest = std.mem.readInt(u64, bytes, .little);
            var i: usize = limb_digits;
            while (i > 0) : (rest /= 10) {
                i -= 1;
                bytes[i] = '0' + @as(u8, @intCast(rest % 10));
            }
        }
        return w.buffer[w.start..];
    }
};

pub fn isZero(d: Decimal) bool {
    return d.digits.len == 0;
}

/// Whether it is a whole number.
pub fn isInteger(d: Decimal) bool {
    return d.digits.len == 0 or d.exponent >= 0;
}

pub fn order(a: Decimal, b: Decimal) std.math.Order {
    if (a.isZero() and b.isZero()) return .eq;
    const sa: i2 = if (a.isZero()) 0 else if (a.negative) -1 else 1;
    const sb: i2 = if (b.isZero()) 0 else if (b.negative) -1 else 1;
    if (sa != sb) return std.math.order(sa, sb);
    const magnitude = orderMagnitude(a, b);
    return if (sa < 0) magnitude.invert() else magnitude;
}

pub fn eql(a: Decimal, b: Decimal) bool {
    return a.order(b) == .eq;
}

/// |a| against |b|, both nonzero.
fn orderMagnitude(a: Decimal, b: Decimal) std.math.Order {
    // The power of ten just above the first digit decides first.
    const top_a = @as(i64, a.exponent) + @as(i64, @intCast(a.digits.len));
    const top_b = @as(i64, b.exponent) + @as(i64, @intCast(b.digits.len));
    if (top_a != top_b) return std.math.order(top_a, top_b);
    // Aligned at the first digit: the digits in order, and with no trailing
    // zeros, the longer is larger past the common part.
    const common = @min(a.digits.len, b.digits.len);
    switch (std.mem.order(u8, a.digits[0..common], b.digits[0..common])) {
        .eq => return std.math.order(a.digits.len, b.digits.len),
        else => |o| return o,
    }
}

/// Whether `a` is an integer multiple of `b`, which is positive. With `a`
/// as `A × 10^p` and `b` as `B × 10^q`, neither significand holding a
/// trailing zero: when `p ≥ q`, exactly when `A × 10^(p−q) ≡ 0 (mod B)`,
/// `10^(p−q) mod B` by square and multiply; when `p < q`, never (for `a`
/// not zero), since `A` would need `q−p` trailing zeros. A divisor of up to
/// 38 digits is worked in 256-bit integers; a longer one in `gpa`.
pub fn multipleOf(a: Decimal, b: Decimal, gpa: std.mem.Allocator) error{OutOfMemory}!bool {
    aegis.assert.invariant(!b.isZero() and !b.negative, "multipleOf's divisor is positive, as the schema checks");
    if (a.isZero()) return true;
    if (a.exponent < b.exponent) return false;
    const k: u64 = @intCast(@as(i64, a.exponent) - b.exponent);
    if (b.digits.len <= 38) return smallMultiple(a.digits, b.digits, k);
    return bigMultiple(gpa, a.digits, b.digits, k);
}

fn smallMultiple(a_digits: []const u8, b_digits: []const u8, k: u64) bool {
    const m: u256 = std.fmt.parseInt(u128, b_digits, 10) catch aegis.assert.never("38 digits fit a u128");
    var r: u256 = 0;
    for (a_digits) |c| r = (r * 10 + (c - '0')) % m;
    if (r == 0) return true;
    // 10^k mod m: every operand below m < 2^127, every product below 2^254.
    var power: u256 = 1 % m;
    var base: u256 = 10 % m;
    var e = k;
    while (e > 0) : (e >>= 1) {
        if (e & 1 == 1) power = (power * base) % m;
        base = (base * base) % m;
    }
    return (r * power) % m == 0;
}

fn bigMultiple(gpa: std.mem.Allocator, a_digits: []const u8, b_digits: []const u8, k: u64) error{OutOfMemory}!bool {
    const Managed = std.math.big.int.Managed;
    var m = try Managed.init(gpa);
    defer m.deinit();
    m.setString(10, b_digits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidCharacter, error.InvalidBase => aegis.assert.never("the digits are decimal ASCII"),
    };
    var a = try Managed.init(gpa);
    defer a.deinit();
    a.setString(10, a_digits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidCharacter, error.InvalidBase => aegis.assert.never("the digits are decimal ASCII"),
    };
    var q = try Managed.init(gpa);
    defer q.deinit();
    var r = try Managed.init(gpa);
    defer r.deinit();
    try q.divTrunc(&r, &a, &m);
    if (r.eqlZero()) return true;
    var power = try Managed.initSet(gpa, 1);
    defer power.deinit();
    var base = try Managed.initSet(gpa, 10);
    defer base.deinit();
    var t = try Managed.init(gpa);
    defer t.deinit();
    var e = k;
    while (e > 0) : (e >>= 1) {
        if (e & 1 == 1) {
            try t.mul(&power, &base);
            try q.divTrunc(&power, &t, &m);
        }
        try t.mul(&base, &base);
        try q.divTrunc(&base, &t, &m);
    }
    try t.mul(&r, &power);
    try q.divTrunc(&r, &t, &m);
    return r.eqlZero();
}

const testing = std.testing;
const expect = @import("shakedown").expect;

fn parsed(text: []const u8, buffer: []u8) !Decimal {
    return parse(text, buffer, 4096);
}

test "a number reads to its digits and exponent, zeros out" {
    var buf: [64]u8 = undefined;
    const d = try parsed("-120.4500e3", &buf);
    try testing.expect(d.negative);
    try testing.expectEqualStrings("12045", d.digits);
    try expect.equal(@as(i32, 1), d.exponent);
    try testing.expect((try parsed("-0.0e10", &buf)).isZero());
    try testing.expect((try parsed("1.0", &buf)).isInteger());
    try testing.expect(!(try parsed("1.5", &buf)).isInteger());
    try testing.expect((try parsed("1e400", &buf)).isInteger());
    for ([_][]const u8{ "", "-", "+", "+-1", ".", "-.", ".e1", "1e", "1e+", "1.5.5", "1e1.5", "1 ", " 1", "1a", "Inf", "infinity", "NaN1", "0x", "-0x", "0xg", "0x1.", "0x.8", "0x1.8.1", "0x1p", "0xp1", "0o8", "0o1.5", "0b2", "0b1p1", "0B1", "_1", "1_", "1__0", "1_.5", "1._5", "1_e5", "1e_5", "0x_1", "0x1_", "0x1_p1" }) |bad| {
        expect.failure(error.Invalid, parsed(bad, &buf)) catch |err| {
            std.debug.print("spelled {s}\n", .{bad});
            return err;
        };
    }
    for ([_][]const u8{ "NaN", "+NaN", "Infinity", "-Infinity", ".nan", ".NaN", ".NAN", ".inf", "-.Inf", "+.INF", "nan", "inf", "-inf" }) |none| try expect.failure(error.UnsupportedValue, parsed(none, &buf));
    try expect.failure(error.TooLarge, parsed("1e4097", &buf));
    try expect.failure(error.TooLarge, parsed("1e-4097", &buf));
    try expect.failure(error.TooLarge, parsed("1e99999999999999999999", &buf));
    try expect.failure(error.TooLarge, parsed("12e4096", &buf));
}

test "a number is its value in every spelling, in a buffer of the size room gives" {
    const gpa = testing.allocator;
    // Each number, and JSON's spelling of it.
    const cases = [_][2][]const u8{
        .{ "+1", "1" },                                                    .{ ".5", "0.5" },
        .{ "-.5e-3", "-0.0005" },                                          .{ "5.", "5" },
        .{ "5.e3", "5000" },                                               .{ "007", "7" },
        .{ "+12e03", "12000" },                                            .{ "1_000.000_1", "1000.0001" },
        .{ "1e1_0", "1e10" },                                              .{ "0x10", "16" },
        .{ "0X1f", "31" },                                                 .{ "-0xAb", "-171" },
        .{ "+0x0A", "10" },                                                .{ "0x64", "1e2" },
        .{ "-0x00", "0" },                                                 .{ "0x0p999999999999999", "0" },
        .{ "0o17", "15" },                                                 .{ "0o1_0", "8" },
        .{ "0b1010", "10" },                                               .{ "0xffff_ffff", "4294967295" },
        .{ "0x5f5e100", "100000000" },                                     .{ "0x5F5E0FF", "99999999" },
        .{ "0x100000000000000000", "295147905179352825856" },              .{ "0xffffffffffffffffffffffff", "79228162514264337593543950335" },
        .{ "0x1p3", "8" },                                                 .{ "0x1.8p1", "3" },
        .{ "0x1.8", "1.5" },                                               .{ "0x0.01P+4", "0.0625" },
        .{ "-0x1p-3", "-0.125" },                                          .{ "0x2p-1", "1" },
        .{ "0x1p-60", "8.67361737988403547205962240695953369140625e-19" }, .{ "0x1p100", "1267650600228229401496703205376" },
        .{ "0x3p-2_0", "0.00000286102294921875" },
    };
    for (cases) |c| {
        errdefer std.debug.print("spelled {s}\n", .{c[0]});
        const exact = try gpa.alloc(u8, room(c[0], 4096));
        defer gpa.free(exact);
        const plain = try gpa.alloc(u8, room(c[1], 4096));
        defer gpa.free(plain);
        const got = try parsed(c[0], exact);
        const want = try parsed(c[1], plain);
        try testing.expectEqualStrings(want.digits, got.digits);
        try expect.equal(want.exponent, got.exponent);
        try expect.equal(want.negative, got.negative);
    }
}

test "the exponent's bound holds in base 16, and bounds the buffer before a digit is written" {
    var none: [0]u8 = .{};
    // Refused in no buffer at all.
    for ([_][]const u8{ "0x1p99999999999999999999", "0x1p-99999999999999999999", "0x1p-4097", "0x1.8p-4096", "0x1p20000", &("0x".* ++ @as([5000]u8, @splat('f'))) }) |far| {
        try expect.equal(0, room(far, 4096));
        try expect.failure(error.TooLarge, parsed(far, &none));
    }
    // 2^13609 has 4097 digits, its first at 10^4096, and 2^13610 one more.
    const gpa = testing.allocator;
    const past = try gpa.alloc(u8, room("0x1p13610", 4096));
    defer gpa.free(past);
    try expect.failure(error.TooLarge, parsed("0x1p13610", past));
    const largest = try gpa.alloc(u8, room("0x1p13609", 4096));
    defer gpa.free(largest);
    try testing.expect(largest.len < 8 * 1024);
    try expect.equal(4097, (try parsed("0x1p13609", largest)).digits.len);
    // 2^-4096 ends at the bound.
    const smallest = try gpa.alloc(u8, room("0x1p-4096", 4096));
    defer gpa.free(smallest);
    try expect.equal(-4096, (try parsed("0x1p-4096", smallest)).exponent);
}

test "numbers order exactly, 1.0 equal to 1" {
    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    const cases = [_]struct { []const u8, []const u8, std.math.Order }{
        .{ "1.0", "1", .eq },             .{ "0", "-0", .eq },                                                          .{ "1e2", "100", .eq },
        .{ "0.1", "0.10000000001", .lt }, .{ "-2", "-1", .lt },                                                         .{ "-1", "0", .lt },
        .{ "99", "1e2", .lt },            .{ "1.25", "1.2", .gt },                                                      .{ "1e-400", "0", .gt },
        .{ "-1e-400", "0", .lt },         .{ "123456789012345678901234567890", "123456789012345678901234567891", .lt },
    };
    for (cases) |c| try expect.equal(c[2], (try parsed(c[0], &b1)).order(try parsed(c[1], &b2)));
}

test "multipleOf at the exponents' ends and past 38 digits" {
    var b1: [128]u8 = undefined;
    var b2: [128]u8 = undefined;
    const cases = [_]struct { []const u8, []const u8, bool }{
        .{ "1e400", "1e-400", true },                                                                                             .{ "1e-400", "1e400", false },
        .{ "7e100", "7", true },                                                                                                  .{ "0", "3", true },
        .{ "4.5", "1.5", true },                                                                                                  .{ "4.6", "1.5", false },
        .{ "19.99", "0.01", true },                                                                                               .{ "0.075", "0.0001", true },
        .{ "1e4000", "3", false },                                                                                                .{ "3e4000", "3", true },
        .{ "123456789012345678901234567890123456789012345678900", "123456789012345678901234567890123456789012345678900", true },  .{ "246913578024691357802469135780246913578024691357800", "123456789012345678901234567890123456789012345678900", true },
        .{ "246913578024691357802469135780246913578024691357801", "123456789012345678901234567890123456789012345678900", false }, .{ "1e300", "1234567890123456789012345678901234567891", false },
    };
    for (cases) |c| {
        const got = try (try parsed(c[0], &b1)).multipleOf(try parsed(c[1], &b2), testing.allocator);
        expect.equal(c[2], got) catch |err| {
            std.debug.print("{s} multipleOf {s}\n", .{ c[0], c[1] });
            return err;
        };
    }
}

test "property: a number in base 16, 8 or 2 is the one big-integer arithmetic makes of it" {
    const shakedown = @import("shakedown");
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const gen = shakedown.gen;
            const s = case.source;
            const gpa = testing.allocator;
            const Base = struct { prefix: []const u8, radix: u8 };
            const base = ([_]Base{ .{ .prefix = "0x", .radix = 16 }, .{ .prefix = "0o", .radix = 8 }, .{ .prefix = "0b", .radix = 2 } })[gen.intRange(s, usize, 0, 2)];
            var digits: [160]u8 = undefined;
            const len = gen.intRange(s, usize, 1, digits.len);
            for (digits[0..len]) |*c| c.* = std.fmt.digitToChar(gen.intRange(s, u8, 0, base.radix - 1), .lower);
            // Zeros at its end often, so the significand's low bits are driven.
            if (gen.boolean(s)) @memset(digits[gen.intRange(s, usize, 0, len - 1)..len], '0');
            // Zig's power of two, which hexadecimal alone has.
            const power = if (base.radix == 16) gen.intRange(s, i32, -80, 80) else 0;
            var text: [256]u8 = undefined;
            const spelled = if (base.radix == 16)
                try std.mem.print(&text, "{s}{s}p{d}", .{ base.prefix, digits[0..len], power })
            else
                try std.mem.print(&text, "{s}{s}", .{ base.prefix, digits[0..len] });
            // The digits times 2^power, or times 5^-power and 10^power.
            const Managed = std.math.big.int.Managed;
            var x = try Managed.init(gpa);
            defer x.deinit();
            try x.setString(base.radix, digits[0..len]);
            var factor = try Managed.initSet(gpa, @as(u8, if (power < 0) 5 else 2));
            defer factor.deinit();
            for (0..@abs(power)) |_| try x.mul(&x, &factor);
            const whole = try x.toString(gpa, 10, .lower);
            defer gpa.free(whole);
            const decimal = try gpa.print("{s}e{d}", .{ whole, @min(power, 0) });
            defer gpa.free(decimal);
            const expected_buffer = try gpa.alloc(u8, room(decimal, 4096));
            defer gpa.free(expected_buffer);
            const buffer = try gpa.alloc(u8, room(spelled, 4096));
            defer gpa.free(buffer);
            const expected = try parse(decimal, expected_buffer, 4096);
            const got = try parse(spelled, buffer, 4096);
            try testing.expectEqualStrings(expected.digits, got.digits);
            try expect.equal(expected.exponent, got.exponent);
        }
    }.one, .{ .cases = 3000, .seed = 0xba5e });
}

test "property: multipleOf and order agree with exact big-integer arithmetic" {
    const shakedown = @import("shakedown");
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const gen = shakedown.gen;
            const s = case.source;
            var a_text: [96]u8 = undefined;
            var b_text: [96]u8 = undefined;
            const a_len = digitsInto(s, &a_text, 30);
            const b_len = digitsInto(s, &b_text, 60);
            const p = gen.intRange(s, i32, -40, 40);
            const q = gen.intRange(s, i32, -40, 40);
            var a_full: [128]u8 = undefined;
            var b_full: [128]u8 = undefined;
            const a_spelled = try std.mem.print(&a_full, "{s}e{d}", .{ a_text[0..a_len], p });
            const b_spelled = try std.mem.print(&b_full, "{s}e{d}", .{ b_text[0..b_len], q });
            var ab: [128]u8 = undefined;
            var bb: [128]u8 = undefined;
            const a = try parse(a_spelled, &ab, 4096);
            const b = try parse(b_spelled, &bb, 4096);
            // Exact: both scaled by 10^-min(p, q) to integers.
            const gpa = testing.allocator;
            const Managed = std.math.big.int.Managed;
            const low = @min(p, q);
            var ai = try scaled(gpa, a_text[0..a_len], p - low);
            defer ai.deinit();
            var bi = try scaled(gpa, b_text[0..b_len], q - low);
            defer bi.deinit();
            try expect.equal(ai.order(bi), a.order(b));
            if (b.isZero()) return;
            var quotient = try Managed.init(gpa);
            defer quotient.deinit();
            var r = try Managed.init(gpa);
            defer r.deinit();
            try quotient.divTrunc(&r, &ai, &bi);
            try expect.equal(r.eqlZero(), try a.multipleOf(b, gpa));
        }

        fn digitsInto(s: *shakedown.Source, out: []u8, most: usize) usize {
            const gen = shakedown.gen;
            const len = gen.intRange(s, usize, 1, most);
            for (out[0..len]) |*c| c.* = '0' + gen.intRange(s, u8, 0, 9);
            // Trailing zeros often, so normalization is driven.
            if (gen.boolean(s)) for (out[len / 2 .. len]) |*c| {
                c.* = '0';
            };
            if (out[0] == '0') out[0] = '1';
            return len;
        }

        fn scaled(gpa: std.mem.Allocator, digits: []const u8, shift: i32) !std.math.big.int.Managed {
            var x = try std.math.big.int.Managed.init(gpa);
            errdefer x.deinit();
            try x.setString(10, digits);
            var ten = try std.math.big.int.Managed.initSet(gpa, 10);
            defer ten.deinit();
            var power = try std.math.big.int.Managed.init(gpa);
            defer power.deinit();
            try power.pow(&ten, @intCast(shift));
            try x.mul(&x, &power);
            return x;
        }
    }.one, .{ .cases = 3000, .seed = 0x6e5 });
}
