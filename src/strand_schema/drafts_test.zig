//! What each draft says of a schema that another does not, by the text of its
//! specification: drafts 04 and 06, and OpenAPI 3.0's schema object. The
//! JSON-Schema-Test-Suite holds the drafts to the rest (`suite_test.zig`); it
//! has nothing of OpenAPI's.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const Dialect = @import("dialect.zig").Dialect;

const testing = std.testing;

fn compiled(d: Dialect, text: []const u8) Schema.CompileError!Schema {
    return Schema.compile(testing.allocator, testing.io, strand.json, text, .{ .dialect = d, .formats = .assert });
}

/// Each instance and whether it is valid against `text` in `d`.
fn verdicts(d: Dialect, text: []const u8, instances: []const struct { []const u8, bool }) !void {
    var s = try compiled(d, text);
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    for (instances) |i| {
        errdefer std.debug.print("{s} {s}: {s}\n", .{ @tagName(d), text, i[0] });
        try expect.equal(i[1], try s.validate(testing.io, state.allocator(), strand.json, i[0], .{}));
    }
}

test "draft-04 §5.1: exclusiveMinimum and exclusiveMaximum are flags of the limit beside them" {
    try verdicts(.draft4, "{\"minimum\": 1.1, \"exclusiveMinimum\": true, \"maximum\": 3, \"exclusiveMaximum\": true}", &.{ .{ "1.1", false }, .{ "1.10001", true }, .{ "3.0", false }, .{ "2", true } });
    try verdicts(.draft4, "{\"minimum\": 1.1, \"exclusiveMinimum\": false}", &.{ .{ "1.1", true }, .{ "1", false } });
    // The flag alone says nothing.
    try verdicts(.draft4, "{\"exclusiveMinimum\": true}", &.{.{ "0", true }});
    try expect.failure(error.Invalid, compiled(.draft4, "{\"minimum\": 1, \"exclusiveMinimum\": 2}"));
    try expect.failure(error.Invalid, compiled(.draft6, "{\"minimum\": 1, \"exclusiveMinimum\": true}"));
    // The failure is of `minimum`, and says that its value is not allowed.
    var s = try compiled(.draft4, "{\"minimum\": 1.10, \"exclusiveMinimum\": true}");
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "1.1", .{ .errors = &errors }));
    try testing.expectEqualStrings("/minimum", errors[0].keyword_location);
    try testing.expectEqualStrings("1.10", errors[0].cause.exclusive_minimum.limit);
}

test "draft-04 §3.5: an integer is written with no fraction and no exponent; in draft-06 it is a whole number" {
    const text = "{\"type\": \"integer\"}";
    try verdicts(.draft4, text, &.{ .{ "1", true }, .{ "-10", true }, .{ "1.0", false }, .{ "1e2", false }, .{ "1.5", false }, .{ "\"1\"", false } });
    try verdicts(.draft6, text, &.{ .{ "1.0", true }, .{ "1e2", true }, .{ "1.5", false } });
    try verdicts(.draft4, "{\"type\": [\"integer\", \"number\"]}", &.{ .{ "1.0", true }, .{ "1.5", true } });
    var s = try compiled(.draft4, text);
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, "1.0", .{ .errors = &errors }));
    try expect.equal(.number, errors[0].cause.type.found);
    // The spellings other formats have: an `E` that is a digit, a hexadecimal
    // float's exponent.
    try testing.expect(try s.validate(testing.io, a, strand.yaml, "0x1E", .{}));
    try testing.expect(!try s.validate(testing.io, a, strand.zon, "0x1p4", .{}));
}

test "draft-04 §5.4.4 and §5.3.1: true and false are schemas as additionalProperties and additionalItems alone" {
    try verdicts(.draft4, "{\"properties\": {\"a\": {}}, \"additionalProperties\": false}", &.{ .{ "{\"a\": 1}", true }, .{ "{\"b\": 1}", false } });
    try verdicts(.draft4, "{\"items\": [{}], \"additionalItems\": false}", &.{ .{ "[1]", true }, .{ "[1, 2]", false } });
    for ([_][]const u8{ "true", "{\"properties\": {\"a\": true}}", "{\"not\": false}", "{\"items\": true}", "{\"allOf\": [true]}", "{\"definitions\": {\"a\": true}, \"properties\": {\"b\": {\"$ref\": \"#/definitions/a\"}}}" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try expect.failure(error.Invalid, compiled(.draft4, text));
        var s = try compiled(.draft6, text);
        s.deinit();
    }
}

test "a keyword a draft does not have says nothing in it" {
    // draft-06 brought these.
    try verdicts(.draft4, "{\"const\": 1, \"contains\": {\"type\": \"null\"}, \"propertyNames\": {\"maxLength\": 0}}", &.{ .{ "2", true }, .{ "[1]", true }, .{ "{\"a\": 1}", true } });
    // draft-07 brought these.
    try verdicts(.draft6, "{\"if\": {}, \"then\": {\"type\": \"null\"}}", &.{.{ "1", true }});
    try verdicts(.draft7, "{\"if\": {}, \"then\": {\"type\": \"null\"}}", &.{.{ "1", false }});
    // OpenAPI 3.0.3's Schema Object lists what it takes from JSON Schema.
    try verdicts(.openapi3_0, "{\"const\": 1, \"patternProperties\": {\"a\": {\"type\": \"string\"}}, \"x-own\": 1}", &.{ .{ "2", true }, .{ "{\"a\": 1}", true } });
}

test "hostname before draft-07 is RFC 1123's, with nothing of IDNA" {
    const text = "{\"format\": \"hostname\"}";
    try verdicts(.draft4, text, &.{ .{ "\"ab--cd.example\"", true }, .{ "\"xn--X\"", true }, .{ "\"a_b\"", false } });
    try verdicts(.draft7, text, &.{ .{ "\"ab--cd.example\"", false }, .{ "\"xn--X\"", false } });
}

test "one document of two drafts: each schema by its own" {
    var s = try Schema.compile(testing.allocator, testing.io, strand.json,
        \\{"$defs": {"four": {"$schema": "http://json-schema.org/draft-04/schema#", "id": "http://example.com/four", "type": "integer"}},
        \\ "properties": {"old": {"$ref": "http://example.com/four"}, "new": {"type": "integer"}}}
    , .{});
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try testing.expect(try s.validate(testing.io, a, strand.json, "{\"old\": 1, \"new\": 1.0}", .{}));
    try testing.expect(!try s.validate(testing.io, a, strand.json, "{\"old\": 1.0}", .{}));
}

test "OpenAPI 3.0.3 nullable: null beside the type of the same schema, and nothing without one" {
    try verdicts(.openapi3_0, "{\"type\": \"string\", \"nullable\": true}", &.{ .{ "null", true }, .{ "\"a\"", true }, .{ "1", false } });
    try verdicts(.openapi3_0, "{\"type\": \"string\", \"nullable\": false}", &.{.{ "null", false }});
    try verdicts(.openapi3_0, "{\"nullable\": false}", &.{.{ "null", true }});
    // An `enum` lists null itself, and a schema applied beside it is not
    // changed.
    try verdicts(.openapi3_0, "{\"type\": \"string\", \"nullable\": true, \"enum\": [\"a\"]}", &.{ .{ "null", false }, .{ "\"a\"", true } });
    try verdicts(.openapi3_0, "{\"type\": \"object\", \"nullable\": true, \"allOf\": [{\"type\": \"object\"}]}", &.{.{ "null", false }});
    for ([_][]const u8{ "{\"type\": \"null\"}", "{\"type\": [\"string\"]}", "{\"type\": \"string\", \"nullable\": 1}", "{\"items\": [{}]}", "{\"properties\": {\"a\": true}}" }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try expect.failure(error.Invalid, compiled(.openapi3_0, text));
    }
}

/// OpenAPI 3.0.3's own example of a `discriminator`, with a mapping.
const pets =
    \\{"oneOf": [{"$ref": "#/components/schemas/Cat"}, {"$ref": "#/components/schemas/Dog"}, {"required": ["inline"]}],
    \\ "discriminator": {"propertyName": "petType", "mapping": {"dog": "#/components/schemas/Dog", "kitty": "Cat"}},
    \\ "components": {"schemas": {
    \\   "Cat": {"type": "object", "properties": {"name": {"type": "string"}}},
    \\   "Dog": {"type": "object", "properties": {"bark": {"type": "string"}}, "required": ["bark"]}}}}
;

test "OpenAPI 3.0.3 discriminator: the branch named decides alone, by its name or its mapping" {
    try verdicts(.openapi3_0, pets, &.{
        // Valid against both by a plain `oneOf`, which would refuse it.
        .{ "{\"petType\": \"Cat\", \"bark\": \"soft\"}", true },
        .{ "{\"petType\": \"kitty\", \"name\": \"Misty\"}", true },
        .{ "{\"bark\": \"loud\", \"petType\": \"dog\"}", true },
        .{ "{\"petType\": \"Dog\", \"bark\": \"loud\"}", true },
        .{ "{\"petType\": \"dog\"}", false },
        .{ "{\"petType\": \"Cow\"}", false },
        .{ "{\"inline\": 1}", false },
        .{ "{\"petType\": {\"dog\": 1}}", false },
        // No object, so read by `oneOf` alone: the inline schema, which asks
        // something of objects only, is the one that allows it.
        .{ "1", true },
    });
}

test "OpenAPI 3.0.3 discriminator: a failure says which it was" {
    var s = try compiled(.openapi3_0, pets);
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var errors: []const Schema.Record = &.{};
    for ([_]struct { []const u8, std.meta.Tag(Schema.Cause.Tag) }{ .{ "{\"petType\": \"Cow\"}", .text }, .{ "{}", .missing }, .{ "{\"petType\": [1]}", .other } }) |case| {
        try testing.expect(!try s.validate(testing.io, a, strand.json, case[0], .{ .errors = &errors }));
        try expect.equal(1, errors.len);
        try testing.expectEqualStrings("/discriminator", errors[0].keyword_location);
        try testing.expectEqualStrings("petType", errors[0].cause.discriminator.property);
        try expect.equal(case[1], std.meta.activeTag(errors[0].cause.discriminator.found));
    }
    // Of the branch named, its own failures and no other's.
    try testing.expect(!try s.validate(testing.io, a, strand.json, "{\"petType\": \"dog\", \"name\": 1}", .{ .errors = &errors }));
    try expect.equal(1, errors.len);
    try testing.expectEqualStrings("/oneOf/1/$ref/required", errors[0].keyword_location);
    try testing.expectEqualStrings("bark", errors[0].cause.required[0]);
}

test "a discriminator that is no such object, or maps to no branch, is refused" {
    const branches = "\"components\": {\"schemas\": {\"A\": {}, \"B\": {}}}, \"anyOf\": [{\"$ref\": \"#/components/schemas/A\"}]";
    for ([_][]const u8{ "1", "{}", "{\"propertyName\": 1}", "{\"propertyName\": \"p\", \"mapping\": 1}", "{\"propertyName\": \"p\", \"mapping\": {\"b\": \"#/components/schemas/B\"}}", "{\"propertyName\": \"p\", \"mapping\": {\"b\": 2}}" }) |discriminator| {
        errdefer std.debug.print("{s}\n", .{discriminator});
        const text = try testing.allocator.print("{{{s}, \"discriminator\": {s}}}", .{ branches, discriminator });
        defer testing.allocator.free(text);
        try expect.failure(error.Invalid, compiled(.openapi3_0, text));
    }
    // Beside neither `oneOf` nor `anyOf` it is an annotation.
    try verdicts(.openapi3_0, "{\"discriminator\": {\"propertyName\": \"p\"}}", &.{.{ "{}", true }});
}
