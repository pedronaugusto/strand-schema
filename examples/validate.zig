//! A tool's result checked against its output schema, as an MCP client does:
//! the schema compiled once, each result validated by streaming it, a failure
//! read as a result and the reasons with it.
//!
//! `zig build examples` builds AND runs this; `zig build docs -- validate`
//! extracts the region between the validate markers into README.md.

const std = @import("std");
const strand = @import("strand");
const strand_schema = @import("strand_schema");

pub fn main(init: std.process.Init) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const io = init.io;

    // --- README:validate ---

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json,
        \\{"type": "object", "required": ["city", "celsius"],
        \\ "properties": {"city": {"type": "string", "minLength": 1},
        \\   "celsius": {"type": "number", "minimum": -273.15},
        \\   "observed": {"type": "string", "format": "date-time"}},
        \\ "additionalProperties": false}
    , .{ .formats = .assert });
    defer schema.deinit();

    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const good = "{\"city\": \"Lisbon\", \"celsius\": 21.5, \"observed\": \"2026-10-14T09:30:00Z\"}";
    std.debug.assert(try schema.validate(io, scratch.allocator(), strand.json, good, .{}));

    // An invalid result is `false`, never an error; `errors` says where and why.
    var errors: []const strand_schema.Schema.Record = &.{};
    const bad = "{\"city\": \"\", \"celsius\": -300, \"observed\": \"yesterday\"}";
    std.debug.assert(!try schema.validate(io, scratch.allocator(), strand.json, bad, .{ .errors = &errors }));
    std.debug.assert(errors.len == 3);
    std.debug.assert(std.mem.eql(u8, errors[0].instance_location, "/city"));

    // The same schema reads the same result from YAML.
    const yaml = "city: Porto\ncelsius: 18\n";
    std.debug.assert(try schema.validate(io, scratch.allocator(), strand.yaml, yaml, .{}));

    // --- README:validate ---

    try causes(io, scratch.allocator(), &schema);
    try ownFormat(gpa, io, scratch.allocator());
    try openapi(gpa, io, scratch.allocator());
    try entries(gpa, io, scratch.allocator());
    try content(gpa, io, scratch.allocator());
    try annotations(gpa, io, scratch.allocator());
    try bundled(io, scratch.allocator());
    try unknown(gpa, io);
    try keyword(gpa, io, scratch.allocator());
    try parsed(gpa, io, scratch.allocator());
}

/// What a program does with a failure's values: here, a line for each a
/// person can act on.
fn causes(io: std.Io, scratch: std.mem.Allocator, schema: *const strand_schema.Schema) !void {
    // --- README:causes ---

    var errors: []const strand_schema.Schema.Record = &.{};
    _ = try schema.validate(io, scratch, strand.json, "{\"celsius\": -300, \"sky\": \"clear\"}", .{ .errors = &errors });
    for (errors) |e| switch (e.cause) {
        .required => |names| std.debug.assert(std.mem.eql(u8, names[0], "city")),
        .minimum => |b| {
            std.debug.assert(std.mem.eql(u8, b.limit, "-273.15"));
            std.debug.assert(std.mem.eql(u8, b.found, "-300"));
        },
        .unexpected_member => |name| std.debug.assert(std.mem.eql(u8, name, "sky")),
        else => unreachable,
    };

    // --- README:causes ---
}

/// A format the specification does not have.
fn ownFormat(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:format ---

    const Callsign = struct {
        fn check(_: *const strand_schema.custom.Format, _: std.mem.Allocator, text: []const u8) error{OutOfMemory}!bool {
            if (text.len < 4 or text.len > 6) return false;
            for (text) |c| if (!std.ascii.isUpper(c) and !std.ascii.isDigit(c)) return false;
            return true;
        }
    };
    const callsign: strand_schema.custom.Format = .{ .name = "callsign", .vtable = &.{ .check = Callsign.check } };
    var schema = try strand_schema.Schema.compile(gpa, io, strand.json, "{\"format\": \"callsign\"}", .{ .own_formats = &.{&callsign} });
    defer schema.deinit();
    std.debug.assert(try schema.validate(io, scratch, strand.json, "\"CT1ABC\"", .{}));
    std.debug.assert(!try schema.validate(io, scratch, strand.json, "\"nobody\"", .{}));

    // --- README:format ---
}

/// A schema of an OpenAPI 3.0 document.
fn openapi(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:openapi ---

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json,
        \\{"oneOf": [{"$ref": "#/components/schemas/Cat"}, {"$ref": "#/components/schemas/Dog"}],
        \\ "discriminator": {"propertyName": "kind", "mapping": {"hound": "Dog"}},
        \\ "components": {"schemas": {
        \\   "Cat": {"type": "object", "properties": {"lives": {"type": "integer", "nullable": true}}},
        \\   "Dog": {"type": "object", "required": ["barks"]}}}}
    , .{ .dialect = .openapi3_0 });
    defer schema.deinit();
    std.debug.assert(try schema.validate(io, scratch, strand.json, "{\"kind\": \"Cat\", \"lives\": null}", .{}));

    var errors: []const strand_schema.Schema.Record = &.{};
    std.debug.assert(!try schema.validate(io, scratch, strand.json, "{\"kind\": \"hound\"}", .{ .errors = &errors }));
    std.debug.assert(errors.len == 1);
    std.debug.assert(std.mem.eql(u8, errors[0].cause.required[0], "barks"));

    // --- README:openapi ---
}

/// Several schemas of several documents, compiled together.
fn entries(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:entries ---

    var table: strand_schema.Loader.Table = .{ .documents = &.{
        .{ .uri = "https://example.com/place", .bytes = "{\"type\": \"object\", \"required\": [\"city\"]}" },
        .{ .uri = "https://example.com/tools", .bytes = "{\"$defs\": {\"route\": {\"items\": {\"$ref\": \"place\"}, \"minItems\": 2}}}" },
    } };
    const place = "https://example.com/place";
    const route = "https://example.com/tools#/$defs/route";
    var schemas = try strand_schema.Schema.load(gpa, io, .{ .loader = &table.loader, .entries = &.{ place, route } });
    defer schemas.deinit();
    std.debug.assert(try schemas.validate(io, scratch, strand.json, "{\"city\": \"Porto\"}", .{ .entry = schemas.entry(place).? }));
    std.debug.assert(!try schemas.validate(io, scratch, strand.json, "[{\"city\": \"Porto\"}, {}]", .{ .entry = schemas.entry(route).? }));

    // --- README:entries ---
}

/// A document inside a string of another.
fn content(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:content ---

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json,
        \\{"contentEncoding": "base64", "contentMediaType": "application/json", "contentSchema": {"required": ["sub"]}}
    , .{ .content = .assert });
    defer schema.deinit();
    // {"sub":"a"} and {} in base64.
    std.debug.assert(try schema.validate(io, scratch, strand.json, "\"eyJzdWIiOiJhIn0=\"", .{}));
    std.debug.assert(!try schema.validate(io, scratch, strand.json, "\"e30=\"", .{}));

    // --- README:content ---
}

/// A schema looked over for what nothing in it reads.
fn unknown(gpa: std.mem.Allocator, io: std.Io) !void {
    // --- README:unknown ---

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json,
        \\{"properties": {"name": {"type": "string", "maxLenght": 40}}}
    , .{ .unknown_keywords = .report });
    defer schema.deinit();
    std.debug.assert(schema.unknown().len == 1);
    std.debug.assert(std.mem.eql(u8, schema.unknown()[0].location, "urn:strand:schema#/properties/name/maxLenght"));

    // --- README:unknown ---
}

/// A value a program has parsed for itself.
fn parsed(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:parsed ---

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json, "{\"required\": [\"city\"]}", .{});
    defer schema.deinit();
    const place = try std.json.parseFromSliceLeaky(std.json.Value, scratch, "{\"city\": \"Porto\"}", .{});
    std.debug.assert(try schema.validateValue(io, scratch, place, .{}));

    // --- README:parsed ---
}

/// A keyword of the program's own: an object's members at most one of which may
/// be there.
fn keyword(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:keyword ---

    const Value = strand.json.Value;
    const AtMostOne = struct {
        fn accept(_: *const strand_schema.custom.Keyword, argument: *const Value) bool {
            return argument.* == .array;
        }
        fn check(_: *const strand_schema.custom.Keyword, _: std.mem.Allocator, argument: *const Value, value: *const Value) error{OutOfMemory}!?[]const u8 {
            if (value.* != .object) return null;
            var found: usize = 0;
            for (argument.array) |name| for (value.object) |member| {
                if (name == .string and std.mem.eql(u8, name.string, member.key)) found += 1;
            };
            return if (found > 1) "only one of these may be there" else null;
        }
    };
    const at_most_one: strand_schema.custom.Keyword = .{ .name = "atMostOne", .vtable = &.{ .accept = AtMostOne.accept, .check = AtMostOne.check } };

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json, "{\"atMostOne\": [\"file\", \"url\"]}", .{ .own_keywords = &.{&at_most_one} });
    defer schema.deinit();
    std.debug.assert(try schema.validate(io, scratch, strand.json, "{\"file\": \"a\"}", .{}));
    std.debug.assert(!try schema.validate(io, scratch, strand.json, "{\"file\": \"a\", \"url\": \"b\"}", .{}));

    // --- README:keyword ---
}

/// What a schema says of an instance that is valid against it.
fn annotations(gpa: std.mem.Allocator, io: std.Io, scratch: std.mem.Allocator) !void {
    // --- README:annotations ---

    var schema = try strand_schema.Schema.compile(gpa, io, strand.json, "{\"items\": {\"title\": \"A city\"}}", .{});
    defer schema.deinit();
    var said: []const strand_schema.Schema.Annotation = &.{};
    std.debug.assert(try schema.validate(io, scratch, strand.json, "[\"Porto\"]", .{ .annotations = &said }));
    std.debug.assert(std.mem.eql(u8, said[0].instance_location, "/0"));
    std.debug.assert(std.mem.eql(u8, said[0].value.string, "A city"));

    var written: std.Io.Writer.Allocating = .init(scratch);
    try strand_schema.output.write(&written.writer, gpa, .basic, .{ .valid = true, .annotations = said });

    // --- README:annotations ---
}

/// A schema with the document it refers to inside it, and with no reference.
fn bundled(io: std.Io, arena: std.mem.Allocator) !void {
    // --- README:bundle ---

    var table: strand_schema.Loader.Table = .{ .documents = &.{
        .{ .uri = "https://example.com/city", .bytes = "{\"type\": \"string\"}" },
    } };
    const root = try strand.json.parseLeaky(strand.json.Value, arena, "{\"items\": {\"$ref\": \"https://example.com/city\"}}", .{});
    const one = try strand_schema.bundle.bundle(arena, io, &root, .{ .loader = &table.loader });
    std.debug.assert(std.mem.eql(u8, one.object[1].key, "$defs"));
    const flat = try strand_schema.bundle.dereference(arena, io, &root, "#", .{ .loader = &table.loader });
    std.debug.assert(flat.object[0].value.object.len == 1);
    std.debug.assert(std.mem.eql(u8, flat.object[0].value.object[0].value.string, "string"));

    // --- README:bundle ---
}
