//! What each failing keyword reports of itself, by JSON Schema Validation
//! 2020-12's reading of the keyword: the limit is the schema's, what was found
//! the instance's.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");

const testing = std.testing;
const Cause = Schema.Cause;
const Value = strand.json.Value;

/// The records of `instance`, which `schema` refuses.
fn refused(a: std.mem.Allocator, schema: []const u8, comptime Format: type, instance: []const u8, limits: @FieldType(Schema.Options, "limits")) ![]const Schema.Record {
    // The causes point into the schema, which `a`, the test's arena, frees.
    const s = try Schema.compile(a, testing.io, strand.json, schema, .{ .limits = limits, .formats = .assert });
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, Format, instance, .{ .errors = &errors }));
    return errors;
}

/// The one failure's cause.
fn cause(a: std.mem.Allocator, schema: []const u8, instance: []const u8) !Cause {
    const errors = try refused(a, schema, strand.json, instance, .{});
    try expect.equal(1, errors.len);
    return errors[0].cause;
}

fn expectNames(want: []const []const u8, got: []const []const u8) !void {
    try expect.equal(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

fn expectBound(limit: []const u8, found: []const u8, got: Cause.Bound) !void {
    try testing.expectEqualStrings(limit, got.limit);
    try testing.expectEqualStrings(found, got.found);
}

test "a scalar's failures give the schema's limit and the value found, both as written" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try expectBound("1.50", "1e0", (try cause(a, "{\"minimum\": 1.50}", "1e0")).minimum);
    try expectBound("2", "2.0", (try cause(a, "{\"exclusiveMinimum\": 2}", "2.0")).exclusive_minimum);
    try expectBound("9007199254740992", "9007199254740993", (try cause(a, "{\"maximum\": 9007199254740992}", "9007199254740993")).maximum);
    try expectBound("2", "2", (try cause(a, "{\"exclusiveMaximum\": 2}", "2")).exclusive_maximum);
    try expectBound("0.1", "0.25", (try cause(a, "{\"multipleOf\": 0.1}", "0.25")).multiple_of);
    // Lengths are in characters, not bytes (Validation §6.3.1).
    try expect.equal(Cause.Count{ .limit = 3, .found = 2 }, (try cause(a, "{\"minLength\": 3}", "\"éé\"")).min_length);
    try expect.equal(Cause.Count{ .limit = 1, .found = 2 }, (try cause(a, "{\"maxLength\": 1}", "\"éé\"")).max_length);
    try testing.expectEqualStrings("^a", (try cause(a, "{\"pattern\": \"^a\"}", "\"b\"")).pattern);
    try testing.expectEqualStrings("date", (try cause(a, "{\"format\": \"date\"}", "\"b\"")).format);
}

test "a type's failure names the types allowed and the value's own, an integer apart from a number" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const several = (try cause(a, "{\"type\": [\"string\", \"null\"]}", "7.0")).type;
    try testing.expect(several.expected.eql(.initMany(&.{ .string, .null })));
    try expect.equal(.integer, several.found);
    try expect.equal(.number, (try cause(a, "{\"type\": \"integer\"}", "7.5")).type.found);
    try expect.equal(.array, (try cause(a, "{\"type\": \"integer\"}", "[]")).type.found);
    try expect.equal(.object, (try cause(a, "{\"type\": \"integer\"}", "{}")).type.found);
    try testing.expectEqualStrings("a", (try cause(a, "{\"const\": \"a\"}", "1")).@"const".string);
    try expect.equal(2, (try cause(a, "{\"enum\": [1, null]}", "2")).@"enum".len);
}

test "an object's failures name every member missing, and the one no schema allows" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try expectNames(&.{ "b", "d" }, (try cause(a, "{\"required\": [\"a\", \"b\", \"c\", \"d\"]}", "{\"a\": 1, \"c\": 1}")).required);
    const dependents = (try cause(a, "{\"dependentRequired\": {\"a\": [\"b\", \"c\"], \"x\": [\"y\"]}}", "{\"a\": 1, \"c\": 1}")).dependent_required;
    try expect.equal(1, dependents.len);
    try testing.expectEqualStrings("a", dependents[0].member);
    try testing.expectEqualStrings("b", dependents[0].missing);
    try expect.equal(Cause.Count{ .limit = 2, .found = 1 }, (try cause(a, "{\"minProperties\": 2}", "{\"a\": 1}")).min_properties);
    try expect.equal(Cause.Count{ .limit = 0, .found = 1 }, (try cause(a, "{\"maxProperties\": 0}", "{\"a\": 1}")).max_properties);
    try testing.expectEqualStrings("long", (try cause(a, "{\"propertyNames\": {\"maxLength\": 2}}", "{\"long\": 1}")).property_names);
    // Each keyword over members that leads to a `false` schema.
    for ([_][]const u8{
        "{\"additionalProperties\": false}",
        "{\"properties\": {\"n\": false}}",
        "{\"patternProperties\": {\"n\": false}}",
    }) |schema| try testing.expectEqualStrings("n", (try cause(a, schema, "{\"n\": 1}")).unexpected_member);
    try expectNames(&.{ "b", "c" }, (try cause(a, "{\"properties\": {\"a\": true}, \"unevaluatedProperties\": false}", "{\"b\": 1, \"a\": 1, \"c\": 1}")).unevaluated_properties);
    try expect.equal(.false_schema, std.meta.activeTag(try cause(a, "false", "{\"n\": 1}")));
    try expect.equal(.false_schema, std.meta.activeTag(try cause(a, "{\"allOf\": [false]}", "{\"n\": 1}")));
}

test "an array's failures give positions and counts" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try expect.equal(Cause.Count{ .limit = 2, .found = 1 }, (try cause(a, "{\"minItems\": 2}", "[1]")).min_items);
    try expect.equal(Cause.Count{ .limit = 0, .found = 1 }, (try cause(a, "{\"maxItems\": 0}", "[1]")).max_items);
    // The first item equal to an earlier one, and that one.
    try expect.equal(Cause.Pair{ .first = 1, .second = 3 }, (try cause(a, "{\"uniqueItems\": true}", "[1, 2, 3, 2.0, 1]")).unique_items);
    try expect.equal(Cause.Contained{ .min = 2, .max = 3, .found = 1 }, (try cause(a, "{\"contains\": {\"type\": \"null\"}, \"minContains\": 2, \"maxContains\": 3}", "[1, null]")).contains);
    try expect.equal(2, (try cause(a, "{\"prefixItems\": [true, true], \"items\": false}", "[1, 1, 1]")).unexpected_item);
    const items = (try cause(a, "{\"prefixItems\": [true], \"unevaluatedItems\": false}", "[1, 1, 1]")).unevaluated_items;
    try testing.expectEqualSlices(u64, &.{ 1, 2 }, items);
}

test "a combination's failure says which branches were valid" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try testing.expectEqualSlices(u64, &.{ 0, 2 }, (try cause(a, "{\"oneOf\": [true, false, true]}", "1")).one_of);
    const none = try refused(a, "{\"oneOf\": [false, {\"type\": \"null\"}]}", strand.json, "1", .{});
    try expect.equal(3, none.len);
    try expect.equal(0, none[0].cause.one_of.len);
    try expect.equal(.not, std.meta.activeTag(try cause(a, "{\"not\": {}}", "1")));
}

test "a cause outlives the value it was found in: a number a binary format holds, deep in others" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    // [[-1, 1.5], [7]] in CBOR (RFC 8949): what is read after -1 and 1.5
    // takes the memory they were spelled in.
    const errors = try refused(a, "{\"items\": {\"items\": {\"minimum\": 5}}}", strand.cbor, "\x82\x82\x20\xf9\x3e\x00\x81\x07", .{});
    try expect.equal(2, errors.len);
    try expectBound("5", "-1", errors[0].cause.minimum);
    try testing.expectEqual(@as(f64, 1.5), try std.fmt.parseFloat(f64, errors[1].cause.minimum.found));
}

test "the lists a cause holds are bounded: at most Limits.errors named, and charged to Limits.state" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const some = try refused(a, "{\"unevaluatedItems\": false}", strand.json, "[1, 2, 3, 4]", .{ .errors = 2 });
    try testing.expectEqualSlices(u64, &.{ 0, 1 }, some[0].cause.unevaluated_items);
    const none = try refused(a, "{\"unevaluatedItems\": false}", strand.json, "[1, 2, 3, 4]", .{ .errors = 0 });
    try expect.equal(0, none.len);
    // 200 names missing at 16 bytes each are more than 2 KiB.
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "{\"required\": [\"n\"");
    for (0..199) |i| try text.print(a, ", \"n{d}\"", .{i});
    try text.appendSlice(a, "]}");
    var s = try Schema.compile(a, testing.io, strand.json, text.items, .{ .limits = .{ .state = .fromRaw(2048) } });
    defer s.deinit();
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, "{}", .{}));
    try expect.failure(error.TooLarge, s.validate(testing.io, a, strand.json, "{}", .{ .errors = &errors }));
}

test "a message is the cause in a sentence" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const errors = try refused(state.allocator(), "{\"minimum\": 2}", strand.json, "1", .{});
    try testing.expectEqualStrings("1 is below the minimum 2", errors[0].message);
}
