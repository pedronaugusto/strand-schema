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

const Value = strand.json.Value;

/// An array or a string of a whole number of parts, each as long as the
/// schema says.
const Parts = struct {
    keyword: custom.Keyword,

    fn of(vocabulary: ?[]const u8) Parts {
        return .{ .keyword = .{ .name = "x/parts", .vocabulary = vocabulary, .vtable = &.{ .accept = accept, .check = check } } };
    }

    fn accept(_: *const custom.Keyword, argument: *const Value) bool {
        const text = if (argument.* == .number) argument.number else return false;
        return (std.fmt.parseInt(usize, text, 10) catch return false) > 0;
    }

    fn check(_: *const custom.Keyword, scratch: std.mem.Allocator, argument: *const Value, value: *const Value) error{OutOfMemory}!?[]const u8 {
        const length = switch (value.*) {
            .array => |items| items.len,
            .string => |text| text.len,
            else => return null,
        };
        const part = std.fmt.parseInt(usize, argument.number, 10) catch return "no length";
        if (length % part == 0) return null;
        return try scratch.print("{d} is no multiple of {d}", .{ length, part });
    }
};

test "a keyword of the caller's is asked of every value its schema applies to, and says why" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const parts: Parts = .of(null);
    var s = try Schema.compile(testing.allocator, testing.io, strand.json,
        \\{"x/parts": 2, "items": {"x/parts": 3, "maxLength": 4}, "propertyNames": {"x/parts": 2},
        \\ "properties": {"list": {"uniqueItems": true, "items": {"x/parts": 1}}}}
    , .{ .own_keywords = &.{&parts.keyword} });
    defer s.deinit();
    for ([_]struct { []const u8, bool }{
        .{ "[\"abc\", 7]", true },
        .{ "[\"abc\"]", false },
        .{ "[\"ab\", \"abc\"]", false },
        .{ "[[1, 2, 3], []]", true },
        .{ "[[1, 2], []]", false },
        .{ "{\"ab\": 1}", true },
        .{ "{\"abc\": 1}", false },
        .{ "{\"list\": [[1], [2]]}", true },
        .{ "{\"list\": [[1], [1.0]]}", false },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try expect.equal(case[1], try s.validate(testing.io, a, strand.json, case[0], .{}));
        try expect.equal(case[1], try s.validateValue(testing.io, a, try std.json.parseFromSliceLeaky(std.json.Value, a, case[0], .{}), .{}));
    }
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, "[\"abcde\", 1]", .{ .errors = &errors }));
    // Beside the item's other failure.
    try expect.equal(2, errors.len);
    try testing.expectEqualStrings("x/parts", errors[1].cause.own_keyword.name);
    try testing.expectEqualStrings("5 is no multiple of 3", errors[1].cause.own_keyword.reason);
    try testing.expectEqualStrings("/items/x~1parts", errors[1].keyword_location);
    try testing.expectEqualStrings("urn:strand:schema#/items/x~1parts", errors[1].absolute_keyword_location);
    try testing.expectEqualStrings("/0", errors[1].instance_location);
}

test "a value the keyword does not take is no schema, and the diagnostic names the keyword" {
    const parts: Parts = .of(null);
    var d: Schema.Diagnostics = .{};
    const options: Schema.Options = .{ .own_keywords = &.{&parts.keyword}, .diagnostics = &d };
    try expect.failure(error.Invalid, Schema.compile(testing.allocator, testing.io, strand.json, "{\"not\": {\"x/parts\": 0}}", options));
    try testing.expectEqualStrings("urn:strand:schema#/not/x~1parts", d.location());
    // Before 2019-09 `$ref` hides what is beside it.
    var hidden = options;
    hidden.dialect = .draft7;
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"$ref\": \"#/definitions/a\", \"x/parts\": 0, \"definitions\": {\"a\": {}}}", hidden);
    s.deinit();
}

test "a keyword of a vocabulary is read where the meta-schema has it, which may then require it" {
    const Loader = @import("Loader.zig");
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const parts: Parts = .of("http://e.com/vocab/parts");
    var table: Loader.Table = .{ .documents = &.{.{ .uri = "http://e.com/meta", .bytes =
        \\{"$id": "http://e.com/meta", "$schema": "https://json-schema.org/draft/2020-12/schema", "$vocabulary": {
        \\ "https://json-schema.org/draft/2020-12/vocab/core": true, "http://e.com/vocab/parts": true}}
    }} };
    const with = "{\"$schema\": \"http://e.com/meta\", \"x/parts\": 2, \"maxItems\": 0}";
    const options: Schema.Options = .{ .loader = &table.loader, .own_keywords = &.{&parts.keyword} };
    var on = try Schema.compile(testing.allocator, testing.io, strand.json, with, options);
    defer on.deinit();
    try testing.expect(!try on.validate(testing.io, a, strand.json, "[1]", .{}));
    // The meta-schema leaves `maxItems` out.
    try testing.expect(try on.validate(testing.io, a, strand.json, "[1, 2]", .{}));
    // A schema of the draft's own meta-schema has it as a member that is no
    // keyword.
    var reporting = options;
    reporting.unknown_keywords = .report;
    var off = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"x/parts\": 2}", reporting);
    defer off.deinit();
    try testing.expect(try off.validate(testing.io, a, strand.json, "[1]", .{}));
    try expect.equal(1, off.unknown().len);
    // Without the keyword nobody has the vocabulary.
    try expect.failure(error.UnsupportedVocabulary, Schema.compile(testing.allocator, testing.io, strand.json, with, .{ .loader = &table.loader }));
}

test "a keyword a draft has is the draft's, and one it lacks may be the caller's" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var own: Parts = .of(null);
    own.keyword.name = "const";
    for ([_]struct { @import("dialect.zig").Dialect, bool }{ .{ .draft4, false }, .{ .draft2020_12, true } }) |case| {
        var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"items\": {\"const\": 2}}", .{ .dialect = case[0], .own_keywords = &.{&own.keyword} });
        defer s.deinit();
        try expect.equal(case[1], try s.validate(testing.io, a, strand.json, "[2]", .{}) and !try s.validate(testing.io, a, strand.json, "[\"ab\"]", .{}));
    }
}

test "memory running out with a keyword of the caller's is that error and nothing is lost" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn one(gpa: std.mem.Allocator) !void {
            var state: std.heap.ArenaAllocator = .init(gpa);
            defer state.deinit();
            const parts: Parts = .of(null);
            var s = try Schema.compile(gpa, testing.io, strand.json, "{\"items\": {\"x/parts\": 2}}", .{ .own_keywords = &.{&parts.keyword} });
            defer s.deinit();
            var errors: []const Schema.Record = &.{};
            try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "[[1, 2], [1]]", .{ .errors = &errors }));
        }
    }.one, .{});
}
