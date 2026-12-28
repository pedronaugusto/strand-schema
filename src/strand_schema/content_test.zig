//! The content keywords asserted, by 2020-12's validation §8 and draft-07's
//! §8: a string decoded, read as JSON, and held to `contentSchema`.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const Limits = @import("Limits.zig");

const testing = std.testing;

fn compiled(text: []const u8, limits: Limits) Schema.CompileError!Schema {
    return Schema.compile(testing.allocator, testing.io, strand.json, text, .{ .content = .assert, .limits = limits });
}

test "each keyword fails by itself, in the order they are asked, and says which" {
    var s = try compiled(
        \\{"contentEncoding": "base64", "contentMediaType": "application/json",
        \\ "contentSchema": {"type": "array", "items": {"type": "integer"}, "maxItems": 2}}
    , .{});
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try testing.expect(try s.validate(testing.io, a, strand.json, "\"WzFd\"", .{})); // [1]
    try testing.expect(try s.validate(testing.io, a, strand.json, "[1]", .{})); // no string
    var errors: []const Schema.Record = &.{};
    for ([_]struct { []const u8, []const u8, std.meta.Tag(Schema.Cause) }{
        .{ "\"WzF\"", "/contentEncoding", .content_encoding },
        .{ "\"WyJXekZkIg==\"", "/contentMediaType", .content_media_type }, // ["WzFd"
        .{ "\"WyJhIl0=\"", "/contentSchema", .content_schema }, // ["a"]
        .{ "\"\"", "/contentMediaType", .content_media_type },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expect(!try s.validate(testing.io, a, strand.json, case[0], .{ .errors = &errors }));
        try expect.equal(1, errors.len);
        try testing.expectEqualStrings(case[1], errors[0].keyword_location);
        try testing.expectEqualStrings("", errors[0].instance_location);
        try expect.equal(case[2], std.meta.activeTag(errors[0].cause));
        try testing.expect(!try s.validate(testing.io, a, strand.json, case[0], .{}));
    }
}

test "annotations unless asked for, and where strand does not know the encoding or the media type" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var annotated = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"contentEncoding\": \"base64\", \"contentMediaType\": \"application/json\", \"contentSchema\": false}", .{});
    defer annotated.deinit();
    try testing.expect(try annotated.validate(testing.io, a, strand.json, "\"%\"", .{}));
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "{\"contentEncoding\": \"quoted-printable\"}", "\"=\"", true },
        // What the encoding holds is JSON, and not the text that holds it.
        .{ "{\"contentEncoding\": \"quoted-printable\", \"contentMediaType\": \"application/json\", \"contentSchema\": false}", "\"=\"", true },
        // RFC 2045 §6.2: these three leave the text as it is.
        .{ "{\"contentEncoding\": \"8bit\", \"contentMediaType\": \"application/json\"}", "\"=\"", false },
        .{ "{\"contentEncoding\": \"binary\", \"contentMediaType\": \"application/json\"}", "\"[]\"", true },
        .{ "{\"contentMediaType\": \"text/html\", \"contentSchema\": false}", "\"<\"", true },
        // §8.5: contentSchema is ignored without a contentMediaType.
        .{ "{\"contentSchema\": false}", "\"1\"", true },
        .{ "{\"contentMediaType\": \"application/json\", \"contentSchema\": false}", "\"1\"", false },
        .{ "{\"contentEncoding\": \"base16\"}", "\"6g\"", false },
    }) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], case[1] });
        var s = try compiled(case[0], .{});
        defer s.deinit();
        try expect.equal(case[2], try s.validate(testing.io, a, strand.json, case[1], .{}));
    }
    // draft-07 has no `contentSchema`.
    var seven = try compiled("{\"$schema\": \"http://json-schema.org/draft-07/schema#\", \"contentMediaType\": \"application/json\", \"contentSchema\": false}", .{});
    defer seven.deinit();
    try testing.expect(try seven.validate(testing.io, a, strand.json, "\"1\"", .{}));
    try expect.failure(error.Invalid, compiled("{\"contentEncoding\": 1}", .{}));
    try expect.failure(error.Invalid, compiled("{\"contentMediaType\": \"application/json\", \"contentSchema\": 1}", .{}));
}

test "the document is read by the rules an instance is: compared whole, and undecided where a pattern is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var s = try compiled("{\"contentMediaType\": \"application/json\", \"contentSchema\": {\"enum\": [{\"a\": 1.0}, [1]], \"uniqueItems\": true}}", .{});
    defer s.deinit();
    try testing.expect(try s.validate(testing.io, a, strand.json, "\"{\\\"a\\\":1}\"", .{}));
    try testing.expect(!try s.validate(testing.io, a, strand.json, "\"[1,1]\"", .{}));
    var hard = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"not\": {\"contentMediaType\": \"application/json\", \"contentSchema\": {\"pattern\": \"(a)\\\\1\"}}}", .{ .content = .assert, .unsupported_pattern = .downgrade });
    defer hard.deinit();
    var passed: []const Schema.Downgrade = &.{};
    try testing.expect(try hard.validate(testing.io, a, strand.json, "\"\\\"aa\\\"\"", .{ .downgraded = &passed }));
    try expect.equal(1, passed.len);
}

test "content in content ends at Limits.depth" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const text = "{\"contentEncoding\": \"base16\", \"contentMediaType\": \"application/json\", \"contentSchema\": {\"$ref\": \"#\"}}";
    // null, in hexadecimal in a string, five times over: six values deep.
    var instance: []const u8 = "null";
    for (0..5) |_| {
        const inner = try a.alloc(u8, instance.len * 2 + 2);
        inner[0] = '"';
        for (instance, 0..) |c, i| _ = try std.mem.print(inner[1 + i * 2 ..][0..2], "{x:0>2}", .{c});
        inner[inner.len - 1] = '"';
        instance = inner;
    }
    var s = try compiled(text, .{ .depth = 6 });
    defer s.deinit();
    try testing.expect(try s.validate(testing.io, a, strand.json, instance, .{}));
    var shallow = try compiled(text, .{ .depth = 5 });
    defer shallow.deinit();
    try expect.failure(error.TooLarge, shallow.validate(testing.io, a, strand.json, instance, .{}));
    // The containers of a document count with those it is in.
    var lists = try compiled("{\"items\": {\"contentMediaType\": \"application/json\"}}", .{ .depth = 4 });
    defer lists.deinit();
    try testing.expect(try lists.validate(testing.io, a, strand.json, "[\"[[]]\"]", .{}));
    try expect.failure(error.TooLarge, lists.validate(testing.io, a, strand.json, "[\"[[[]]]\"]", .{}));
}

test "running out of memory anywhere is that error, never a verdict" {
    var s = try compiled("{\"contentEncoding\": \"base64\", \"contentMediaType\": \"application/json\", \"contentSchema\": {\"const\": {\"a\": 1}}}", .{});
    defer s.deinit();
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        var failing: testing.FailingAllocator = .init(state.allocator(), .{ .fail_index = fail_index });
        const verdict = s.validate(testing.io, failing.allocator(), strand.json, "\"eyJhIjoxfQ==\"", .{}); // {"a":1}
        if (verdict) |valid| try testing.expect(valid) else |err| if (err != error.OutOfMemory) return err;
        if (!failing.has_induced_failure) break;
    }
}
