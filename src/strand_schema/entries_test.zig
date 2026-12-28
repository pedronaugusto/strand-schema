//! A schema with more than one start: definitions of one document, and
//! documents of a table.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const Loader = @import("Loader.zig");

const testing = std.testing;

/// An OpenAPI 3.0 document, no schema itself, with two that share a third.
const document =
    \\{"openapi": "3.0.3", "type": 5, "components": {"schemas": {
    \\  "Id": {"type": "integer", "minimum": 1},
    \\  "Pet": {"type": "object", "properties": {"id": {"$ref": "#/components/schemas/Id"}}},
    \\  "Order": {"type": "object", "required": ["pet"], "properties": {"pet": {"$ref": "#/components/schemas/Id"}}}}}}
;

test "definitions of one document by pointer: each its own start, what they share compiled once" {
    const pet = "#/components/schemas/Pet";
    const order = "#/components/schemas/Order";
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, document, .{ .dialect = .openapi3_0, .entries = &.{ pet, order } });
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try testing.expect(s.entry("#") == null and s.entry(pet) != null);
    for ([_]struct { []const u8, []const u8, bool }{
        .{ pet, "{}", true },
        .{ order, "{}", false },
        .{ pet, "{\"id\": 0}", false },
        .{ order, "{\"pet\": 1}", true },
        .{ order, "{\"pet\": 0}", false },
    }) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], case[1] });
        try expect.equal(case[2], try s.validate(testing.io, a, strand.json, case[1], .{ .entry = s.entry(case[0]).? }));
    }
    // The first is the start where none is named.
    try testing.expect(try s.validate(testing.io, a, strand.json, "{}", .{}));
    // Pet, Order, Id, and the two references to it.
    try expect.equal(5, s.program.nodes.len);
    // Named by a location in the document, as any failure is.
    var errors: []const Schema.Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, "{}", .{ .entry = s.entry(order), .errors = &errors }));
    try testing.expectEqualStrings("/required", errors[0].keyword_location);
    try testing.expectEqualStrings("urn:strand:schema#/components/schemas/Order/required", errors[0].absolute_keyword_location);
}

test "the document itself is a schema only where it is asked for" {
    var d: Schema.Diagnostics = .{};
    // Its `type` is no type.
    try expect.failure(error.Invalid, Schema.compile(testing.allocator, testing.io, strand.json, document, .{ .diagnostics = &d }));
    try expect.failure(error.Invalid, Schema.compile(testing.allocator, testing.io, strand.json, document, .{ .entries = &.{ "#/components/schemas/Id", "#" }, .diagnostics = &d }));
    try testing.expectEqualStrings("urn:strand:schema#/type", d.location());
    // An entry that is no schema, or nowhere.
    try expect.failure(error.Invalid, Schema.compile(testing.allocator, testing.io, strand.json, document, .{ .entries = &.{"#/openapi"} }));
    try expect.failure(error.UnresolvedReference, Schema.compile(testing.allocator, testing.io, strand.json, document, .{ .entries = &.{ "#/components/schemas/Id", "#/components/schemas/Cow" }, .diagnostics = &d }));
    try testing.expectEqualStrings("urn:strand:schema#/components/schemas/Cow", d.location());
}

test "documents of a table compile together with no document of their own" {
    var table: Loader.Table = .{ .documents = &.{
        .{ .uri = "http://example.com/tree", .bytes = "{\"$id\": \"http://example.com/tree\", \"properties\": {\"next\": {\"$ref\": \"tree\"}, \"leaf\": {\"$ref\": \"leaf#a\"}}}" },
        .{ .uri = "http://example.com/leaf", .bytes = "{\"$defs\": {\"x\": {\"$anchor\": \"a\", \"type\": \"string\"}}}" },
        .{ .uri = "http://example.com/unread", .bytes = "{" },
    } };
    var s = try Schema.load(testing.allocator, testing.io, .{ .loader = &table.loader, .retrieval = "http://example.com/", .entries = &.{ "tree", "http://example.com/leaf#/$defs/x" } });
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try testing.expect(try s.validate(testing.io, a, strand.json, "{\"next\": {\"leaf\": \"x\"}}", .{ .entry = s.entry("tree") }));
    try testing.expect(!try s.validate(testing.io, a, strand.json, "{\"next\": {\"leaf\": 1}}", .{}));
    try testing.expect(!try s.validate(testing.io, a, strand.json, "1", .{ .entry = s.entry("http://example.com/leaf#/$defs/x") }));

    var d: Schema.Diagnostics = .{};
    try expect.failure(error.UnresolvedReference, Schema.load(testing.allocator, testing.io, .{ .loader = &table.loader, .diagnostics = &d }));
    try expect.failure(error.NotFound, Schema.load(testing.allocator, testing.io, .{ .loader = &table.loader, .entries = &.{"http://example.com/none"}, .diagnostics = &d }));
    try testing.expectEqualStrings("http://example.com/none", d.location());
    try expect.failure(error.Invalid, Schema.load(testing.allocator, testing.io, .{ .loader = &table.loader, .entries = &.{"http://example.com/unread"} }));
    // A meta-schema strand has needs no loader.
    var meta = try Schema.load(testing.allocator, testing.io, .{ .entries = &.{"http://json-schema.org/draft-04/schema"} });
    defer meta.deinit();
    try testing.expect(!try meta.validate(testing.io, a, strand.json, "{\"minimum\": 1, \"exclusiveMinimum\": 2}", .{}));
}

test "loading takes and gives back its memory wherever it runs out" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn one(gpa: std.mem.Allocator) !void {
            var table: Loader.Table = .{ .documents = &.{.{ .uri = "http://example.com/a", .bytes = "{\"$defs\": {\"b\": {\"type\": \"null\"}}, \"items\": {\"$ref\": \"#/$defs/b\"}}" }} };
            var s = try Schema.load(gpa, testing.io, .{ .loader = &table.loader, .entries = &.{ "http://example.com/a", "http://example.com/a#/$defs/b" } });
            s.deinit();
        }
    }.one, .{});
}
