//! What a validation says of a valid instance, and what it says written as
//! 2020-12's §12 has it. That each keyword of the suite's annotates as it
//! asserts is `suite_test`'s.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const custom = @import("custom.zig");
const output = @import("output.zig");

const testing = std.testing;
const Value = strand.json.Value;

/// Each annotation `text` gives `instance`, valid against it, as "keyword
/// location at instance location: value", in any order.
fn expectSaid(options: Schema.Options, text: []const u8, instance: []const u8, want: []const []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, options);
    defer s.deinit();
    var said: []const Schema.Annotation = &.{};
    try testing.expect(try s.validate(testing.io, a, strand.json, instance, .{ .annotations = &said }));
    errdefer std.debug.print("{s} of {s}\n", .{ text, instance });
    for (said) |n| {
        var line: std.Io.Writer.Allocating = .init(a);
        try line.writer.print("{s} at {s}: ", .{ n.keyword_location, n.instance_location });
        try strand.json.write(&line.writer, n.value, .{});
        for (want) |w| {
            if (std.mem.eql(u8, w, line.written())) break;
        } else {
            std.debug.print("not expected: {s}\n", .{line.written()});
            return error.TestUnexpectedResult;
        }
    }
    try expect.equal(want.len, said.len);
}

test "what the keywords over members and items annotate, as 2020-12's §10.3 and §11 have each" {
    // §10.3.2.1 to §10.3.2.3 and §11.3: the names each applied to.
    try expectSaid(.{},
        \\{"properties": {"a": true, "z": true}, "patternProperties": {"^b": true, "1$": true}, "additionalProperties": {"title": "T"}}
    , "{\"a\": 1, \"b1\": 2, \"c\": 3}", &.{ "/properties at : [\"a\"]", "/patternProperties at : [\"b1\"]", "/additionalProperties at : [\"c\"]", "/additionalProperties/title at /c: \"T\"" });
    try expectSaid(.{}, "{\"properties\": {\"a\": true}, \"unevaluatedProperties\": true}", "{\"a\": 1, \"b\": 2}", &.{ "/properties at : [\"a\"]", "/unevaluatedProperties at : [\"b\"]" });
    // §10.3.1.1: the last position reached, or true for the whole array.
    try expectSaid(.{}, "{\"prefixItems\": [true, true]}", "[1, 2, 3]", &.{"/prefixItems at : 1"});
    try expectSaid(.{}, "{\"prefixItems\": [true, true]}", "[1]", &.{"/prefixItems at : true"});
    try expectSaid(.{}, "{\"prefixItems\": [true, true]}", "[]", &.{});
    // §10.3.1.2: true where it applied to any; §10.3.1.3: the positions.
    try expectSaid(.{}, "{\"prefixItems\": [true], \"items\": true}", "[1]", &.{"/prefixItems at : true"});
    try expectSaid(.{}, "{\"items\": true, \"contains\": {\"type\": \"null\"}}", "[1, null, null]", &.{ "/items at : true", "/contains at : [1,2]" });
    // §11.2.
    try expectSaid(.{}, "{\"prefixItems\": [true], \"unevaluatedItems\": true}", "[1, 2]", &.{ "/prefixItems at : 0", "/unevaluatedItems at : true" });
    try expectSaid(.{}, "{\"items\": true, \"unevaluatedItems\": true}", "[1, 2]", &.{"/items at : true"});
    // 2019-09 has `contains` annotate nothing.
    try expectSaid(.{ .dialect = .draft2019_09 }, "{\"contains\": true}", "[1]", &.{});
}

test "a schema that is not valid says nothing, nor what is below it" {
    const branches = "{\"anyOf\": [{\"properties\": {\"a\": {\"title\": \"in\"}}, \"required\": [\"b\"]}, {\"title\": \"other\"}], \"not\": {\"title\": \"not\", \"required\": [\"b\"]}}";
    try expectSaid(.{}, branches, "{\"a\": 1}", &.{"/anyOf/1/title at : \"other\""});
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"title\": \"T\", \"type\": \"null\"}", .{});
    defer s.deinit();
    var said: []const Schema.Annotation = &.{};
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "1", .{ .annotations = &said, .errors = &errors }));
    try expect.equal(0, said.len);
    try expect.equal(1, errors.len);
    try testing.expect(try s.validateValue(testing.io, state.allocator(), Value{ .null_value = {} }, .{ .annotations = &said, .errors = &errors }));
    try expect.equal(1, said.len);
    try expect.equal(0, errors.len);
}

/// Accepts any argument, and takes any value.
const Anything = struct {
    fn accept(_: *const custom.Keyword, _: *const Value) bool {
        return true;
    }

    fn check(_: *const custom.Keyword, _: std.mem.Allocator, _: *const Value, _: *const Value) error{OutOfMemory}!?[]const u8 {
        return null;
    }
};

test "a keyword no draft has annotates, and so does one of the caller's; `$comment`, `$defs` and an assertion do not" {
    const own: custom.Keyword = .{ .name = "mine", .vtable = &.{ .accept = Anything.accept, .check = Anything.check } };
    const text = "{\"a/b\": [1], \"mine\": 2, \"$comment\": \"c\", \"$defs\": {}, \"definitions\": {}, \"maximum\": 9}";
    try expectSaid(.{ .own_keywords = &.{&own} }, text, "1", &.{ "/a~1b at : [1]", "/mine at : 2" });
    // OpenAPI 3.0's own, and an extension of it.
    try expectSaid(.{ .dialect = .openapi3_0 }, "{\"example\": 1, \"nullable\": true, \"x-order\": 2}", "1", &.{ "/example at : 1", "/x-order at : 2" });
    // A `discriminator` with no `oneOf` or `anyOf` to choose from.
    try expectSaid(.{ .dialect = .openapi3_0 }, "{\"discriminator\": {\"propertyName\": \"k\"}}", "1", &.{"/discriminator at : {\"propertyName\":\"k\"}"});
    try expectSaid(.{ .dialect = .openapi3_0 }, "{\"discriminator\": {\"propertyName\": \"k\"}, \"anyOf\": [{}]}", "1", &.{});
    // Before 2019-09 `$ref` hides what is beside it.
    try expectSaid(.{ .dialect = .draft7 }, "{\"$ref\": \"#/definitions/d\", \"title\": \"hidden\", \"definitions\": {\"d\": {\"title\": \"D\"}}}", "1", &.{"/$ref/title at : \"D\""});
}

test "annotations are bounded together by Limits.state" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var instance: std.ArrayList(u8) = .empty;
    try instance.append(a, '[');
    for (0..4000) |i| try instance.appendSlice(a, if (i == 0) "1" else ",1");
    try instance.append(a, ']');
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"items\": {\"title\": \"T\"}}", .{ .limits = .{ .state = .literal("256KiB") } });
    defer s.deinit();
    var said: []const Schema.Annotation = &.{};
    try expect.failure(error.TooLarge, s.validate(testing.io, a, strand.json, instance.items, .{ .annotations = &said }));
    try expect.equal(0, said.len);
    // Not asked for, they take nothing.
    try testing.expect(try s.validate(testing.io, a, strand.json, instance.items, .{}));
}

/// `text`'s errors or annotations of `instance`, written in `format`.
fn expectWritten(want: []const u8, format: output.Format, text: []const u8, instance: []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, .{});
    defer s.deinit();
    var errors: []const Schema.Record = &.{};
    var said: []const Schema.Annotation = &.{};
    const valid = try s.validate(testing.io, a, strand.json, instance, .{ .errors = &errors, .annotations = &said });
    var written: std.Io.Writer.Allocating = .init(a);
    try output.write(&written.writer, testing.allocator, format, .{ .valid = valid, .errors = errors, .annotations = said });
    // Both read and written again, so that the space between is one.
    var again: [2]std.Io.Writer.Allocating = .{ .init(a), .init(a) };
    for ([_][]const u8{ want, written.written() }, &again) |one, *w| try strand.json.write(&w.writer, try strand.json.parseLeaky(Value, a, one, .{}), .{});
    try testing.expectEqualStrings(again[0].written(), again[1].written());
}

/// The schema and the instance of 2020-12's §12.4, whose errors it shows.
const polygon =
    \\{"$id": "https://example.com/polygon", "$schema": "https://json-schema.org/draft/2020-12/schema",
    \\ "$defs": {"point": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}},
    \\                     "additionalProperties": false, "required": ["x", "y"]}},
    \\ "type": "array", "items": {"$ref": "#/$defs/point"}, "minItems": 3}
;
const points = "[{\"x\": 2.5, \"y\": 1.3}, {\"x\": 1, \"z\": 6.7}]";

test "the specification's example in each form: its locations and its hierarchy" {
    try expectWritten("{\"valid\": false}", .flag, polygon, points);
    try expectWritten(
        \\{"valid": false, "errors": [
        \\ {"valid": false, "keywordLocation": "/items/$ref/additionalProperties",
        \\  "absoluteKeywordLocation": "https://example.com/polygon#/$defs/point/additionalProperties",
        \\  "instanceLocation": "/1/z", "error": "the member \"z\" is not allowed"},
        \\ {"valid": false, "keywordLocation": "/items/$ref/required",
        \\  "absoluteKeywordLocation": "https://example.com/polygon#/$defs/point/required",
        \\  "instanceLocation": "/1", "error": "the object lacks \"y\""},
        \\ {"valid": false, "keywordLocation": "/minItems",
        \\  "absoluteKeywordLocation": "https://example.com/polygon#/minItems",
        \\  "instanceLocation": "", "error": "the array has 2 items, fewer than 3"}]}
    , .basic, polygon, points);
    // `items` has one schema below it and is that one (§12.4.3).
    try expectWritten(
        \\{"valid": false, "keywordLocation": "", "absoluteKeywordLocation": "https://example.com/polygon#", "instanceLocation": "", "errors": [
        \\ {"valid": false, "keywordLocation": "/items/$ref",
        \\  "absoluteKeywordLocation": "https://example.com/polygon#/$defs/point", "instanceLocation": "/1", "errors": [
        \\  {"valid": false, "keywordLocation": "/items/$ref/additionalProperties",
        \\   "absoluteKeywordLocation": "https://example.com/polygon#/$defs/point/additionalProperties",
        \\   "instanceLocation": "/1/z", "error": "the member \"z\" is not allowed"},
        \\  {"valid": false, "keywordLocation": "/items/$ref/required",
        \\   "absoluteKeywordLocation": "https://example.com/polygon#/$defs/point/required",
        \\   "instanceLocation": "/1", "error": "the object lacks \"y\""}]},
        \\ {"valid": false, "keywordLocation": "/minItems",
        \\  "absoluteKeywordLocation": "https://example.com/polygon#/minItems",
        \\  "instanceLocation": "", "error": "the array has 2 items, fewer than 3"}]}
    , .detailed, polygon, points);
}

test "one schema at two values is two units, a keyword with an error of its own keeps those below it, and a pointer is a URI's fragment" {
    try expectWritten(
        \\{"valid": false, "keywordLocation": "", "absoluteKeywordLocation": "urn:strand:schema#", "instanceLocation": "", "errors": [
        \\ {"valid": false, "keywordLocation": "/patternProperties", "absoluteKeywordLocation": "urn:strand:schema#/patternProperties",
        \\  "instanceLocation": "", "errors": [
        \\  {"valid": false, "keywordLocation": "/patternProperties/^a", "absoluteKeywordLocation": "urn:strand:schema#/patternProperties/%5Ea",
        \\   "instanceLocation": "/a1", "errors": [
        \\   {"valid": false, "keywordLocation": "/patternProperties/^a/type", "absoluteKeywordLocation": "urn:strand:schema#/patternProperties/%5Ea/type",
        \\    "instanceLocation": "/a1", "error": "the value is of type string, not null"},
        \\   {"valid": false, "keywordLocation": "/patternProperties/^a/maxLength", "absoluteKeywordLocation": "urn:strand:schema#/patternProperties/%5Ea/maxLength",
        \\    "instanceLocation": "/a1", "error": "the string is 1 characters long, longer than 0"}]},
        \\  {"valid": false, "keywordLocation": "/patternProperties/^a/type", "absoluteKeywordLocation": "urn:strand:schema#/patternProperties/%5Ea/type",
        \\   "instanceLocation": "/a2", "error": "the value is of type integer, not null"}]}]}
    , .detailed, "{\"patternProperties\": {\"^a\": {\"type\": \"null\", \"maxLength\": 0}}}", "{\"a1\": \"x\", \"a2\": 1}");
    try expectWritten(
        \\{"valid": false, "keywordLocation": "", "absoluteKeywordLocation": "urn:strand:schema#", "instanceLocation": "", "errors": [
        \\ {"valid": false, "keywordLocation": "/anyOf", "absoluteKeywordLocation": "urn:strand:schema#/anyOf", "instanceLocation": "",
        \\  "error": "the value is valid against no schema of anyOf", "errors": [
        \\  {"valid": false, "keywordLocation": "/anyOf/0/minimum", "absoluteKeywordLocation": "urn:strand:schema#/anyOf/0/minimum", "instanceLocation": "", "error": "1 is below the minimum 2"},
        \\  {"valid": false, "keywordLocation": "/anyOf/1", "absoluteKeywordLocation": "urn:strand:schema#/anyOf/1", "instanceLocation": "", "error": "no value is allowed here"}]}]}
    , .detailed, "{\"anyOf\": [{\"minimum\": 2}, false]}", "1");
}

test "annotations are written as errors are, and a valid instance with none has no list" {
    try expectWritten("{\"valid\": true}", .basic, "{}", "1");
    try expectWritten("{\"valid\": true, \"keywordLocation\": \"\", \"instanceLocation\": \"\"}", .detailed, "{}", "1");
    try expectWritten(
        \\{"valid": true, "annotations": [
        \\ {"valid": true, "keywordLocation": "/items/default", "absoluteKeywordLocation": "urn:strand:schema#/items/default",
        \\  "instanceLocation": "/0", "annotation": {"a": [1.50, null, true]}},
        \\ {"valid": true, "keywordLocation": "/items", "absoluteKeywordLocation": "urn:strand:schema#/items",
        \\  "instanceLocation": "", "annotation": true}]}
    , .basic, "{\"items\": {\"default\": {\"a\": [1.50, null, true]}}}", "[1]");
}

test "an annotation's number in a spelling JSON lacks is written by its value" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var s = try Schema.compile(testing.allocator, testing.io, strand.json.json5, "{examples: [0x10, .5, -5., +1, 1e2]}", .{});
    defer s.deinit();
    var said: []const Schema.Annotation = &.{};
    try testing.expect(try s.validate(testing.io, a, strand.json, "1", .{ .annotations = &said }));
    var written: std.Io.Writer.Allocating = .init(a);
    try output.write(&written.writer, testing.allocator, .basic, .{ .valid = true, .annotations = said });
    try testing.expect(std.mem.find(u8, written.written(), "\"annotation\":[16,5e-1,-5,1,1e2]") != null);
}

test "memory running out with annotations asked for and written is that error and nothing is lost" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn one(gpa: std.mem.Allocator) !void {
            var state: std.heap.ArenaAllocator = .init(gpa);
            defer state.deinit();
            const a = state.allocator();
            var s = try Schema.compile(gpa, testing.io, strand.json, "{\"properties\": {\"a\": {\"title\": \"T\"}}, \"unevaluatedProperties\": {\"default\": 1}}", .{});
            defer s.deinit();
            var said: []const Schema.Annotation = &.{};
            try testing.expect(try s.validate(testing.io, a, strand.json, "{\"a\": 1, \"b\": [2]}", .{ .annotations = &said }));
            // A writer's own memory running out is `WriteFailed`.
            var buffer: [4096]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buffer);
            try output.write(&w, gpa, .detailed, .{ .valid = true, .annotations = said });
        }
    }.one, .{});
}
