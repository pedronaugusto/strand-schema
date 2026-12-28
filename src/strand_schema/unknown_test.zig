//! What a schema says that nothing reads, listed where it is asked for.
const std = @import("std");
const expect = @import("shakedown").expect;
const strand = @import("strand");
const Schema = @import("Schema.zig");
const Dialect = @import("dialect.zig").Dialect;
const custom = @import("custom.zig");

const testing = std.testing;

/// The locations listed for `text`, after `urn:strand:schema#`.
fn expectUnknown(options: Schema.Options, text: []const u8, want: []const []const u8) !void {
    var asked = options;
    asked.unknown_keywords = .report;
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, asked);
    defer s.deinit();
    errdefer for (s.unknown()) |u| std.debug.print("{s}\n", .{u.location});
    try expect.equal(want.len, s.unknown().len);
    for (want, s.unknown()) |w, u| try testing.expectEqualStrings(w, u.location["urn:strand:schema#".len..]);
}

test "each unknown member of a schema compiled, by location, and no member of a value" {
    try expectUnknown(.{},
        \\{"propertes": {}, "properties": {"minimun": {"minimun": 1, "a/b~": 2}}, "enum": [{"typ": 1}],
        \\ "$defs": {"unreached": {"typ": 1}}, "default": {"typ": 1}, "definitions": {}, "dependencies": {}}
    , &.{ "/dependencies", "/propertes", "/properties/minimun/a~1b~0", "/properties/minimun/minimun" });
    // Not asked for, none is kept.
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, "{\"typ\": 1}", .{});
    defer s.deinit();
    try expect.equal(0, s.unknown().len);
}

test "unknown is of the draft: a later draft's keyword, an earlier one's, an extension of OpenAPI's" {
    const text = "{\"$id\": \"urn:strand:schema\", \"const\": 1, \"if\": {}, \"nullable\": true, \"x-own\": 1}";
    for ([_]struct { Dialect, []const []const u8 }{
        .{ .draft4, &.{ "/$id", "/const", "/if", "/nullable", "/x-own" } },
        .{ .draft6, &.{ "/if", "/nullable", "/x-own" } },
        .{ .draft2020_12, &.{ "/nullable", "/x-own" } },
        .{ .openapi3_0, &.{ "/$id", "/const", "/if" } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{@tagName(case[0])});
        try expectUnknown(.{ .dialect = case[0] }, text, case[1]);
    }
}

fn any(_: *const custom.Format, _: std.mem.Allocator, _: []const u8) error{OutOfMemory}!bool {
    return true;
}

test "a format with no recognizer is listed by its name, asserted or not, and one of the caller's is known" {
    const text = "{\"items\": {\"format\": \"date-tme\"}, \"format\": \"date\"}";
    const own: custom.Format = .{ .name = "date-tme", .vtable = &.{ .check = any } };
    try expectUnknown(.{}, text, &.{"/items/format"});
    try expectUnknown(.{ .formats = .assert }, text, &.{"/items/format"});
    try expectUnknown(.{ .own_formats = &.{&own} }, text, &.{});
    var s = try Schema.compile(testing.allocator, testing.io, strand.json, text, .{ .unknown_keywords = .report });
    defer s.deinit();
    try expect.equal(.format, s.unknown()[0].kind);
    try testing.expectEqualStrings("date-tme", s.unknown()[0].name);
}

test "the locations listed are bounded by Limits.schema_bytes" {
    const a = testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    // A name of 8 KiB over 200 unknown members: 1.6 MiB of locations.
    try text.appendSlice(a, "{\"properties\": {\"");
    try text.appendNTimes(a, 'n', 8 * 1024);
    try text.appendSlice(a, "\": {\"title\": \"\"");
    for (0..200) |i| try text.print(a, ", \"u{d}\": 1", .{i});
    try text.appendSlice(a, "}}}");
    try expect.failure(error.TooLarge, Schema.compile(a, testing.io, strand.json, text.items, .{ .unknown_keywords = .report, .limits = .{ .schema_bytes = .literal("1MiB") } }));
    var s = try Schema.compile(a, testing.io, strand.json, text.items, .{ .unknown_keywords = .report });
    s.deinit();
}
