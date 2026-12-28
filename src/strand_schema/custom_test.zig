//! What a caller adds, as a schema that names it uses it.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const custom = @import("custom.zig");

const testing = std.testing;

/// Strings of a length the caller chose when it made the format.
const OfLength = struct {
    format: custom.Format,
    length: usize,

    fn named(name: []const u8, length: usize) OfLength {
        return .{ .format = .{ .name = name, .vtable = &.{ .check = check } }, .length = length };
    }

    fn check(format: *const custom.Format, _: std.mem.Allocator, text: []const u8) error{OutOfMemory}!bool {
        const self: *const OfLength = @fieldParentPtr("format", format);
        return text.len == self.length;
    }
};

/// OpenAPI's `int32`: a whole number a signed 32-bit integer holds.
const int32: custom.Format = .{ .name = "int32", .of = .number, .vtable = &.{ .check = isInt32 } };

fn isInt32(_: *const custom.Format, _: std.mem.Allocator, text: []const u8) error{OutOfMemory}!bool {
    return if (std.fmt.parseInt(i32, text, 10)) |_| true else |_| false;
}

test "a format of the caller's is asserted wherever a schema names it, whatever Options.formats says" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const two: OfLength = .named("two", 2);
    const text = "{\"items\": {\"anyOf\": [{\"format\": \"two\"}, {\"format\": \"date\", \"maxLength\": 0}]}}";
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, .{ .own_formats = &.{&two.format} });
    defer s.deinit();
    try testing.expect(try s.validate(testing.io, a, strand.json, "[\"ab\", \"\", 7]", .{}));
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, "[\"abc\"]", .{ .errors = &errors }));
    try testing.expectEqualStrings("two", errors[1].cause.format);
    try testing.expectEqualStrings("/items/anyOf/0/format", errors[1].keyword_location);
    // Not given, the name is one no recognizer has.
    var bare = try Schema.compile(testing.allocator, testing.io, strand.json, text, .{ .formats = .assert });
    defer bare.deinit();
    try testing.expect(try bare.validate(testing.io, a, strand.json, "[\"abc\"]", .{}));
}

test "one named as a built-in format stands in its place, and the first of two with one name is the one" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const first: OfLength = .named("date", 1);
    const second: OfLength = .named("date", 2);
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"format\": \"date\"}", .{ .own_formats = &.{ &first.format, &second.format }, .formats = .assert });
    defer s.deinit();
    try testing.expect(try s.validate(testing.io, a, strand.json, "\"x\"", .{}));
    try testing.expect(!try s.validate(testing.io, a, strand.json, "\"2020-02-29\"", .{}));
}

test "a format of numbers is given a number's text and passes a string" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"format\": \"int32\"}", .{ .own_formats = &.{&int32} });
    defer s.deinit();
    for ([_]struct { []const u8, bool }{ .{ "2147483647", true }, .{ "2147483648", false }, .{ "\"2147483648\"", true }, .{ "null", true } }) |case|
        try expect.equal(case[1], try s.validate(testing.io, a, strand.json, case[0], .{}));
    // MessagePack's own integer: 2^31 as a uint32 (0xce).
    try testing.expect(!try s.validate(testing.io, a, strand.msgpack, "\xce\x80\x00\x00\x00", .{}));
}
