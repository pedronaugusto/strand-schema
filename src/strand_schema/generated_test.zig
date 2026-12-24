//! The schemas strand generates (`json.schema.of`) against strand_schema:
//! every value strand writes for a type is valid against the schema of what
//! it writes and of what it reads, and on documents mutated from those, the
//! schema of what it reads accepts exactly what `json.parseLeaky` reads, but
//! for one thing a schema does not say: a number where a float is read is any
//! `number` to it, and strand refuses one past what the float holds (`1E554`
//! for an `f64`). Such a document is valid exactly where strand reads it with
//! those numbers in range. An integer past its field's range both refuse.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const Schema = @import("Schema.zig");
const Decimal = @import("Decimal.zig");
const Limits = @import("Limits.zig");

const json = strand.json;
const testing = std.testing;
const expect = @import("shakedown").expect;

const Search = struct {
    query: []const u8,
    limit: u8 = 10,
    language: ?enum { zig, rust, go } = null,
    tags: []const []const u8 = &.{},
};
const Shape = union(enum) { circle: struct { r: f64 }, square: struct { side: u32 }, none };
const Tree = struct { name: []const u8, children: []const Tree = &.{} };
const Mixed = struct { flag: bool, n: ?i32, pair: [2]f64, small: i8 };

/// `v` with 0 for each number past what the float holds that `T` reads there;
/// `past` is set where there is one.
fn inRange(comptime T: type, a: std.mem.Allocator, v: json.Value, past: *bool) error{OutOfMemory}!json.Value {
    switch (@typeInfo(T)) {
        .float => {
            if (v != .number) return v;
            const float = std.fmt.parseFloat(T, v.number) catch return v;
            if (std.math.isFinite(float)) return v;
            past.* = true;
            return .{ .number = "0" };
        },
        .optional => |i| return inRange(i.child, a, v, past),
        inline .array, .pointer => |i| {
            if (v != .array) return v;
            const items = try a.dupe(json.Value, v.array);
            for (items) |*item| item.* = try inRange(i.child, a, item.*, past);
            return .{ .array = items };
        },
        // A union is an object of its arm's one member.
        inline .@"struct", .@"union" => |i| {
            if (v != .object) return v;
            const members = try a.dupe(strand.core.Pair([]const u8, json.Value), v.object);
            for (members) |*m| inline for (i.field_names, i.field_types) |name, F| {
                if (std.mem.eql(u8, m.key, name)) m.value = try inRange(F, a, m.value, past);
            };
            return .{ .object = members };
        },
        else => return v,
    }
}

/// Whether `v` holds a number past the validator's `Limits.exponent`.
fn pastExponent(a: std.mem.Allocator, v: json.Value) error{OutOfMemory}!bool {
    const most = (Limits{}).exponent;
    switch (v) {
        .number => |text| {
            _ = Decimal.parse(text, try a.alloc(u8, Decimal.room(text, most)), most) catch |err| return err == error.TooLarge;
            return false;
        },
        .array => |items| for (items) |item| {
            if (try pastExponent(a, item)) return true;
        },
        .object => |members| for (members) |m| {
            if (try pastExponent(a, m.value)) return true;
        },
        else => {},
    }
    return false;
}

fn reads(comptime T: type, a: std.mem.Allocator, document: []const u8) bool {
    return if (json.parseLeaky(T, a, document, .{})) |_| true else |_| false;
}

fn property(comptime T: type) fn (void, *shakedown.Case) anyerror!void {
    return struct {
        fn body(_: void, c: *shakedown.Case) anyerror!void {
            var state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer state.deinit();
            const a = state.allocator();
            var encode = try Schema.compile(testing.allocator, testing.io, json, comptime json.schema.of(T, .{ .direction = .encode }), .{});
            defer encode.deinit();
            var decode = try Schema.compile(testing.allocator, testing.io, json, comptime json.schema.of(T, .{ .direction = .decode }), .{});
            defer decode.deinit();
            const value = try shakedown.gen.any(c.source, T, a);
            var out: std.Io.Writer.Allocating = .init(a);
            json.write(&out.writer, value, .{}) catch |err| switch (err) {
                // Values JSON cannot hold: bytes that are not UTF-8, NaN.
                error.InvalidUtf8, error.UnsupportedValue, error.NumberOutOfRange => return,
                else => return err,
            };
            const written = out.written();
            for ([_]*const Schema{ &encode, &decode }) |s| {
                const valid = try s.validate(testing.io, a, json, written, .{});
                if (!valid) c.note("refused what strand wrote: {s}", .{written});
                try testing.expect(valid);
            }
            // A document mutated from it: the schema of what strand reads
            // takes exactly what strand reads, floats in range.
            var buffer: [256]u8 = undefined;
            const mutated = shakedown.gen.mutated(c.source, &buffer, &.{written});
            const document = json.parseLeaky(json.Value, a, mutated, .{}) catch return;
            var past = false;
            const ranged = try inRange(T, a, document, &past);
            var read = reads(T, a, mutated);
            if (past) {
                if (read) c.note("{s}: strand reads a float past its range", .{mutated});
                try testing.expect(!read);
                var again: std.Io.Writer.Allocating = .init(a);
                try json.write(&again.writer, ranged, .{});
                read = reads(T, a, again.written());
            }
            const valid = decode.validate(testing.io, a, json, mutated, .{}) catch |err| switch (err) {
                // No verdict on a number past `Limits.exponent`, never
                // approximated; strand reads a float too small as 0.
                error.TooLarge => return testing.expect(try pastExponent(a, document)),
                else => return err,
            };
            if (valid != read) c.note("{s}: strand reads it, floats in range, {}, the schema says {}", .{ mutated, read, valid });
            try expect.equal(read, valid);
        }
    }.body;
}

test "the schema strand generates for a type takes what strand writes, and exactly what it reads, floats in range" {
    inline for (.{ Search, Shape, Tree, Mixed }) |T| {
        // Mixed's: a pair member mutated to 1E4097, past the validator's exponent limit, and one to
        // 10000025534414E540, valid and past what an f64 holds.
        const regressions: []const []const u8 = if (T == Mixed) &.{ "0:1:0:32d41:0:0:0:0:0:1:0:1d:45", "0:0:12309ce5471a:0:11572bbc6f67495e:3:0:0:1:0:3d:45" } else &.{};
        try shakedown.check(testing.allocator, {}, property(T), .{ .cases = 1000, .seed = 0x9e7, .regressions = regressions });
    }
}
