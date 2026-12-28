//! Values already parsed, and trees no reader makes. That a tree and its text
//! come to one verdict over any schema is `evaluate_test`'s and `suite_test`'s.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");

const testing = std.testing;
const Value = strand.json.Value;

/// What `text` makes of `tree`.
fn verdict(text: []const u8, options: Schema.Options, tree: anytype) !bool {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, options);
    defer s.deinit();
    return s.validateValue(testing.io, state.allocator(), tree, .{});
}

test "a tree's failures are its text's, with the values of the tree" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const text = "{\"a\": [1, 2.5, 1], \"b\": {\"c\": null}, \"d\": \"x\"}";
    var s = try Schema.compile(testing.allocator, testing.io, strand.json,
        \\{"properties": {"a": {"uniqueItems": true, "items": {"maximum": 2}}, "b": {"const": {}}, "d": {"minLength": 2}},
        \\ "required": ["e"], "unevaluatedProperties": false}
    , .{});
    defer s.deinit();
    var want: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, text, .{ .errors = &want }));
    inline for (.{ try strand.json.parseLeaky(Value, a, text, .{}), try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) }) |tree| {
        var got: []const Schema.Record = &.{};
        try testing.expect(!try s.validateValue(testing.io, a, tree, .{ .errors = &got }));
        try expect.equal(want.len, got.len);
        for (want, got) |w, g| {
            try testing.expectEqualStrings(w.instance_location, g.instance_location);
            try testing.expectEqualStrings(w.keyword_location, g.keyword_location);
        }
    }
}

test "the standard library's numbers: an integer, a float, and one kept as text" {
    const Json = std.json.Value;
    try testing.expect(try verdict("{\"const\": 3}", .{}, Json{ .float = 3 }));
    try testing.expect(try verdict("{\"const\": -9223372036854775808}", .{}, Json{ .integer = std.math.minInt(i64) }));
    try testing.expect(try verdict("{\"multipleOf\": 0.1}", .{}, Json{ .float = 0.3 }));
    try testing.expect(!try verdict("{\"maximum\": 18446744073709551616}", .{}, Json{ .number_string = "18446744073709551617" }));
    try testing.expect(try verdict("{\"type\": \"integer\"}", .{}, Json{ .float = 1e300 }));
    // One that is no number of JSON's.
    try expect.failure(error.UnsupportedValue, verdict("{\"minimum\": 0}", .{}, Json{ .float = std.math.nan(f64) }));
    try expect.failure(error.UnsupportedValue, verdict("{\"enum\": [0]}", .{}, Json{ .float = std.math.inf(f64) }));
    try expect.failure(error.SyntaxError, verdict("{\"minimum\": 0}", .{}, Json{ .number_string = "one" }));
}

test "a string or a name that is not UTF-8 is refused, where no schema reads it too" {
    const bad: Value = .{ .string = "\xff" };
    const named: Value = .{ .object = &.{.{ .key = "\xc0\x80", .value = .null_value }} };
    for ([_]Value{ bad, named }) |leaf| {
        try expect.failure(error.InvalidUtf8, verdict("{\"minLength\": 1}", .{}, leaf));
        try expect.failure(error.InvalidUtf8, verdict("{\"const\": 1}", .{}, leaf));
        // An array whose items no schema applies to.
        try expect.failure(error.InvalidUtf8, verdict("{\"minItems\": 1}", .{}, Value{ .array = &.{leaf} }));
        try expect.failure(error.InvalidUtf8, verdict("{\"uniqueItems\": true}", .{}, Value{ .array = &.{leaf} }));
    }
}

test "a tree nested past Limits.depth is refused, read or passed over, where its text is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    for ([_][]const u8{ "{\"minItems\": 0}", "{\"$ref\": \"#/$defs/n\", \"$defs\": {\"n\": {\"items\": {\"$ref\": \"#/$defs/n\"}}}}" }) |text| {
        var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, .{ .limits = .{ .depth = 4 } });
        defer s.deinit();
        try testing.expect(try s.validateValue(testing.io, a, try strand.json.parseLeaky(Value, a, "[[[[]]]]", .{}), .{}));
        try expect.failure(error.DepthLimit, s.validateValue(testing.io, a, try strand.json.parseLeaky(Value, a, "[[[[[]]]]]", .{}), .{}));
        try testing.expect(try s.validate(testing.io, a, strand.json, "[[[[]]]]", .{}));
        try expect.failure(error.DepthLimit, s.validate(testing.io, a, strand.json, "[[[[[]]]]]", .{}));
    }
}

test "what is copied to be compared is bounded by Limits.allocation, and strand's own value is not copied" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const text = "[[1, 2, 3, 4], [5, 6, 7, 8]]";
    const options: Schema.Options = .{ .limits = .{ .allocation = .fromRaw(64) } };
    try testing.expect(try verdict("{\"uniqueItems\": true}", options, try strand.json.parseLeaky(Value, a, text, .{})));
    const standard = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    try expect.failure(error.AllocationLimit, verdict("{\"uniqueItems\": true}", options, standard));
    try testing.expect(try verdict("{\"uniqueItems\": true}", .{}, standard));
}

test "memory running out reading a tree is that error and nothing is lost" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn one(gpa: std.mem.Allocator) !void {
            var state: std.heap.ArenaAllocator = .init(gpa);
            defer state.deinit();
            const a = state.allocator();
            var s = try Schema.compile(gpa, testing.io, strand.json, "{\"uniqueItems\": true, \"items\": {\"enum\": [[1], [2.5]]}}", .{});
            defer s.deinit();
            const tree = try std.json.parseFromSliceLeaky(std.json.Value, a, "[[1], [2.5]]", .{});
            try testing.expect(try s.validateValue(testing.io, a, tree, .{}));
        }
    }.one, .{});
}
