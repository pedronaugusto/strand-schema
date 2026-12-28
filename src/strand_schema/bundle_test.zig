//! A schema written with what it refers to: what is embedded and where, what
//! each reference becomes, and what has no such form. That either means what
//! the schema did is `suite_test`'s, over the suite's own cases.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const Loader = @import("Loader.zig");
const bundle = @import("bundle.zig");

const testing = std.testing;
const Value = strand.json.Value;

/// `schema` bundled, or dereferenced from `entry`, is `want`, member for member
/// in order.
fn expectMade(want: []const u8, schema: []const u8, entry: ?[]const u8, options: bundle.Options) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const root = try strand.json.parseLeaky(Value, a, schema, .{});
    const made = if (entry) |e| try bundle.dereference(a, testing.io, &root, e, options) else try bundle.bundle(a, testing.io, &root, options);
    var written: [2]std.Io.Writer.Allocating = .{ .init(a), .init(a) };
    for ([_]Value{ try strand.json.parseLeaky(Value, a, want, .{}), made }, &written) |v, *w| try strand.json.write(&w.writer, v, .{ .gpa = a });
    try testing.expectEqualStrings(written[0].written(), written[1].written());
}

/// `schema` is refused with `want`, and `location` says where.
fn expectRefused(want: bundle.Error, location: []const u8, schema: []const u8, entry: ?[]const u8, given: bundle.Options) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    errdefer std.debug.print("{s}\n", .{schema});
    var diagnostics: Schema.Diagnostics = .{};
    var options = given;
    options.diagnostics = &diagnostics;
    const root = try strand.json.parseLeaky(Value, a, schema, .{});
    if (entry) |e| {
        try expect.failure(want, bundle.dereference(a, testing.io, &root, e, options));
    } else try expect.failure(want, bundle.bundle(a, testing.io, &root, options));
    try testing.expectEqualStrings(location, diagnostics.location());
    try testing.expect(diagnostics.what.len > 0);
}

test "each document referred to is embedded by its URI, and those it refers to, every reference as it was" {
    var table: Loader.Table = .{ .documents = &.{
        .{ .uri = "https://example.com/address", .bytes = "{\"properties\": {\"country\": {\"$ref\": \"country#/$defs/code\"}}}" },
        .{ .uri = "https://example.com/country", .bytes = "{\"$defs\": {\"code\": {\"minLength\": 2}}}" },
        .{ .uri = "https://example.com/unused", .bytes = "{}" },
    } };
    const bundled =
        \\{"$id": "https://example.com/order", "properties": {"to": {"$ref": "address"}, "n": {"$ref": "#/$defs/n"}},
        \\ "$defs": {"n": {"type": "integer"},
        \\  "https://example.com/address": {"$id": "https://example.com/address", "properties": {"country": {"$ref": "country#/$defs/code"}}},
        \\  "https://example.com/country": {"$id": "https://example.com/country", "$defs": {"code": {"minLength": 2}}}}}
    ;
    try expectMade(bundled,
        \\{"$id": "https://example.com/order", "properties": {"to": {"$ref": "address"}, "n": {"$ref": "#/$defs/n"}}, "$defs": {"n": {"type": "integer"}}}
    , null, .{ .loader = &table.loader });
    // With all of it inside, there is nothing to load and nothing to add.
    try expectMade(bundled, bundled, null, .{});
    // One read from a URI is given it, for the documents that refer to it.
    try expectMade(
        \\{"$id": "https://example.com/order", "$ref": "country", "$defs": {
        \\ "https://example.com/country": {"$id": "https://example.com/country", "$defs": {"code": {"minLength": 2}}}}}
    , "{\"$ref\": \"country\"}", null, .{ .loader = &table.loader, .retrieval = "https://example.com/order" });
}

test "a reference by the URI a document was read from is by its own, and one from a schema with no URI is absolute" {
    var table: Loader.Table = .{ .documents = &.{
        .{ .uri = "http://example.com/a", .bytes = "{\"$id\": \"http://example.com/b\", \"not\": {\"$ref\": \"http://example.com/a#/$defs/y\"}, \"$defs\": {\"y\": false}}" },
    } };
    try expectMade(
        \\{"items": {"$ref": "http://example.com/b"}, "contains": {"$ref": "#/$defs/x"}, "$defs": {"x": true,
        \\ "http://example.com/b": {"$id": "http://example.com/b", "not": {"$ref": "#/$defs/y"}, "$defs": {"y": false}}}}
    , "{\"items\": {\"$ref\": \"http://example.com/a\"}, \"contains\": {\"$ref\": \"#/$defs/x\"}, \"$defs\": {\"x\": true}}", null, .{ .loader = &table.loader });
    // A definition that has the name already keeps it.
    try expectMade(
        \\{"$ref": "http://example.com/b", "$defs": {"http://example.com/b": true,
        \\ "http://example.com/b_": {"$id": "http://example.com/b", "not": {"$ref": "#/$defs/y"}, "$defs": {"y": false}}}}
    , "{\"$ref\": \"http://example.com/a\", \"$defs\": {\"http://example.com/b\": true}}", null, .{ .loader = &table.loader });
}

test "in draft-07 a document that is a `$ref` is one step in, one of another draft says so, and `false` is a schema with an identifier" {
    var table: Loader.Table = .{ .documents = &.{
        .{ .uri = "http://example.com/a", .bytes = "{\"$ref\": \"#/definitions/n\", \"$id\": \"hidden\", \"definitions\": {\"n\": {\"type\": \"null\"}}}" },
        .{ .uri = "http://example.com/c", .bytes = "{\"$schema\": \"https://json-schema.org/draft/2020-12/schema\", \"const\": 1}" },
        .{ .uri = "http://example.com/d", .bytes = "false" },
    } };
    try expectMade(
        \\{"$schema": "http://json-schema.org/draft-07/schema#", "$id": "http://example.com/root",
        \\ "items": {"$ref": "http://example.com/a#/allOf/0/definitions/n"}, "not": {"$ref": "c"}, "additionalProperties": {"$ref": "d"},
        \\ "definitions": {
        \\  "http://example.com/a": {"$id": "http://example.com/a", "allOf": [{"$ref": "#/allOf/0/definitions/n", "definitions": {"n": {"type": "null"}}}]},
        \\  "http://example.com/c": {"$schema": "https://json-schema.org/draft/2020-12/schema", "$id": "http://example.com/c", "const": 1},
        \\  "http://example.com/d": {"$id": "http://example.com/d", "not": {}}}}
    ,
        \\{"$schema": "http://json-schema.org/draft-07/schema#", "$id": "http://example.com/root",
        \\ "items": {"$ref": "a#/definitions/n"}, "not": {"$ref": "c"}, "additionalProperties": {"$ref": "d"}}
    , null, .{ .loader = &table.loader });
    // Draft-04 spells an identifier `id`.
    try expectMade(
        \\{"id": "http://example.com/root", "items": {"$ref": "a"}, "definitions": {
        \\ "http://example.com/a": {"id": "http://example.com/a", "allOf": [{"$ref": "#/allOf/0/definitions/n", "$id": "hidden", "definitions": {"n": {"type": "null"}}}]}}}
    , "{\"id\": \"http://example.com/root\", \"items\": {\"$ref\": \"a\"}}", null, .{ .loader = &table.loader, .dialect = .draft4 });
}

test "an official meta-schema stays a reference, and what cannot be bundled is refused with its place" {
    const meta = "{\"items\": {\"$ref\": \"https://json-schema.org/draft/2020-12/schema\"}}";
    try expectMade(meta, meta, null, .{});
    var table: Loader.Table = .{ .documents = &.{.{ .uri = "http://example.com/a", .bytes = "{}" }} };
    try expectRefused(error.NoIdentifier, "urn:strand:schema#", "{\"items\": {\"$ref\": \"http://example.com/a\"}}", null, .{ .loader = &table.loader, .dialect = .openapi3_0 });
    try expectRefused(error.NotFound, "http://example.com/b", "{\"$ref\": \"http://example.com/b\"}", null, .{ .loader = &table.loader });
    try expectRefused(error.UnresolvedReference, "http://example.com/a", "{\"$ref\": \"http://example.com/a\"}", null, .{});
    try expectRefused(error.UnresolvedReference, "http://example.com/a#/$defs/x", "{\"$ref\": \"http://example.com/a#/$defs/x\"}", null, .{ .loader = &table.loader });
}

test "each reference is its schema, one of an `allOf` beside other keywords, and what only references use is gone" {
    try expectMade("{\"properties\": {\"a\": {\"title\": \"T\", \"allOf\": [{\"type\": \"null\"}]}, \"b\": {\"type\": \"null\"}}}",
        \\{"$id": "http://example.com/r", "properties": {"a": {"$ref": "#/$defs/n", "title": "T"}, "b": {"$ref": "#n"}},
        \\ "$defs": {"n": {"$anchor": "n", "type": "null"}}}
    , "#", .{});
    try expectMade("{\"allOf\": [{\"type\": \"null\"}, {\"minimum\": 1}]}", "{\"allOf\": [{\"type\": \"null\"}], \"$ref\": \"#/$defs/x\", \"$defs\": {\"x\": {\"minimum\": 1}}}", "#", .{});
    // A `$dynamicRef` to a plain anchor is a `$ref`, by 2020-12's §8.2.3.2; a
    // value that looks like a reference is a value.
    try expectMade("{\"items\": {\"type\": \"null\"}, \"const\": {\"$ref\": \"#n\"}}", "{\"items\": {\"$dynamicRef\": \"#n\"}, \"const\": {\"$ref\": \"#n\"}, \"$defs\": {\"n\": {\"$anchor\": \"n\", \"type\": \"null\"}}}", "#", .{});
    // Before 2019-09 what is beside a `$ref` is not read.
    try expectMade(
        \\{"$schema": "http://json-schema.org/draft-07/schema#", "items": {"dependencies": {"a": ["b"], "c": {"type": "null"}}}}
    ,
        \\{"$schema": "http://json-schema.org/draft-07/schema#", "items": {"$ref": "#/definitions/n", "title": "hidden"},
        \\ "definitions": {"n": {"dependencies": {"a": ["b"], "c": {"$ref": "#/definitions/null"}}}, "null": {"type": "null"}}}
    , "#", .{});
}

test "one definition is written out from its own pointer, in the draft its document says" {
    try expectMade("{\"type\": \"object\", \"properties\": {\"id\": {\"type\": \"integer\", \"minimum\": 1}}}",
        \\{"openapi": "3.0.3", "components": {"schemas": {"Id": {"type": "integer", "minimum": 1},
        \\ "Pet": {"type": "object", "properties": {"id": {"$ref": "#/components/schemas/Id"}}}}}}
    , "#/components/schemas/Pet", .{ .dialect = .openapi3_0 });
    var table: Loader.Table = .{ .documents = &.{.{ .uri = "http://example.com/a", .bytes = "{\"definitions\": {\"n\": {\"minLength\": 1}}}" }} };
    const seven = "{\"$schema\": \"http://json-schema.org/draft-07/schema#\"}";
    try expectMade("{\"$schema\": \"http://json-schema.org/draft-07/schema\", \"minLength\": 1}", seven, "http://example.com/a#/definitions/n", .{ .loader = &table.loader });
}

test "what no schema without references says is refused: a cycle, a search, another draft, a branch told by its name" {
    try expectRefused(error.ReferenceCycle, "urn:strand:schema#", "{\"items\": {\"$ref\": \"#\"}}", "#", .{});
    try expectRefused(error.ReferenceCycle, "urn:strand:schema#/$defs/a", "{\"$ref\": \"#/$defs/a\", \"$defs\": {\"a\": {\"$ref\": \"#/$defs/b\"}, \"b\": {\"not\": {\"$ref\": \"#/$defs/a\"}}}}", "#", .{});
    try expectRefused(error.Irreplaceable, "urn:strand:schema#/items", "{\"$dynamicAnchor\": \"n\", \"items\": {\"$dynamicRef\": \"#n\"}}", "#", .{});
    try expectRefused(error.Irreplaceable, "urn:strand:schema#/items", "{\"$recursiveAnchor\": true, \"items\": {\"$recursiveRef\": \"#\"}}", "#", .{ .dialect = .draft2019_09 });
    try expectRefused(error.DialectMismatch, "http://json-schema.org/draft-07/schema#/definitions/nonNegativeInteger", "{\"$ref\": \"http://json-schema.org/draft-07/schema#/definitions/nonNegativeInteger\"}", "#", .{});
    try expectRefused(error.Irreplaceable, "urn:strand:schema#",
        \\{"oneOf": [{"$ref": "#/components/schemas/Cat"}], "discriminator": {"propertyName": "kind"}, "components": {"schemas": {"Cat": {}}}}
    , "#", .{ .dialect = .openapi3_0 });
}

test "what is written doubles at each schema referred to twice, and is bounded; so is how deep either goes" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "{\"$ref\": \"#/$defs/0\", \"$defs\": {");
    for (0..10) |i| try text.print(a, "\"{d}\": {{\"allOf\": [{{\"$ref\": \"#/$defs/{d}\"}}, {{\"$ref\": \"#/$defs/{d}\"}}]}}, ", .{ i, i + 1, i + 1 });
    try text.appendSlice(a, "\"10\": true}}");
    const root = try strand.json.parseLeaky(Value, a, text.items, .{});
    _ = try bundle.dereference(a, testing.io, &root, "#", .{});
    try expect.failure(error.TooLarge, bundle.dereference(a, testing.io, &root, "#", .{ .limits = .{ .subschemas = 1000 } }));
    try expect.failure(error.TooLarge, bundle.dereference(a, testing.io, &root, "#", .{ .limits = .{ .reference_chain = 8 } }));
    // A value no reader of text has held to a depth.
    var deep: Value = .{ .boolean = true };
    for (0..1000) |_| {
        const items = try a.alloc(Value, 1);
        items[0] = deep;
        deep = .{ .array = items };
    }
    try expect.failure(error.TooLarge, bundle.dereference(a, testing.io, &deep, "#", .{}));
    var diagnostics: Schema.Diagnostics = .{};
    try expect.failure(error.TooLarge, bundle.bundle(a, testing.io, &deep, .{ .retrieval = "http://example.com/deep", .diagnostics = &diagnostics }));
    try testing.expectEqualStrings("http://example.com/deep", diagnostics.location());
}

test "memory running out as a schema is bundled or dereferenced is that error and nothing is lost" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn one(gpa: std.mem.Allocator) !void {
            var state: std.heap.ArenaAllocator = .init(gpa);
            defer state.deinit();
            const a = state.allocator();
            var table: Loader.Table = .{ .documents = &.{.{ .uri = "http://example.com/a", .bytes = "{\"$defs\": {\"n\": {\"type\": \"null\"}}, \"not\": {\"$ref\": \"#/$defs/n\"}}" }} };
            const root = try strand.json.parseLeaky(Value, a, "{\"title\": \"T\", \"$ref\": \"http://example.com/a\"}", .{});
            var diagnostics: Schema.Diagnostics = .{};
            const options: bundle.Options = .{ .loader = &table.loader, .diagnostics = &diagnostics };
            _ = try bundle.bundle(a, testing.io, &root, options);
            _ = try bundle.dereference(a, testing.io, &root, "#", options);
        }
    }.one, .{});
}
