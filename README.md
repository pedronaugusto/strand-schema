# strand_schema

JSON Schema validation for JSON, YAML, TOML and the other structured formats
[strand](https://github.com/pedronaugusto/strand) reads.

`strand_schema` validates JSON, JSONC, JSON5, ZON, YAML, TOML, XML, CBOR and MessagePack against
a JSON Schema: draft 2020-12 with every vocabulary, 2019-09, 07, 06 and 04 by `$schema` or
`Options.dialect`, and OpenAPI 3.0's schema object, `nullable` and `discriminator` with it, by
`Options.dialect`. A schema is read from any of these formats too. It reads through strand's core, and through
uplink's codecs for URIs, spectra for ECMAScript patterns and almanac for RFC 3339 dates and
times. `Schema.compile` reads a schema once into a program; `Schema.validate` streams an
instance through it with no tree in memory, every branch of `anyOf`, `oneOf` and their kin read
in the same pass. Numbers compare as exact decimals, so `1.0` equals `1` and `multipleOf` is
never rounded, and a number is its value in every spelling its format allows (`0x10`, `.5`,
`1_000`); a NaN or an infinity is refused. A value no schema applies to, such as a member no
keyword reaches, is passed over: its syntax is checked, and not whether a number in it is a NaN
or past a limit. An invalid instance is `false`, never an error; asked for its `.errors`, a
validation gives each failing keyword with its instance location, its keyword location and its
absolute location, a sentence, and its `cause`: the values it turned on, in typed fields.

References resolve by RFC 3986 against `$id`, anchors and JSON Pointers, the official
meta-schemas built in, remote documents only through a `Loader` the caller supplies.
`$dynamicRef`, `$recursiveRef`, `unevaluatedProperties` and `unevaluatedItems` follow the
specification. A schema that can apply itself again at the same place in an instance is
refused when it is compiled, so validation always finishes. Formats are annotations
unless `.formats = .assert`, and then each is a strict recognizer of its RFC's grammar;
`idn-hostname` and `idn-email` check IDNA2008 validity as written, and a caller who wants
UTS #46 mapping applies xenoglyph's `idna.toAscii` first. A pattern spectra cannot run
in linear time is refused, or with `.unsupported_pattern = .downgrade` left unchecked: then
`false` is given only for an instance invalid whatever the pattern would say, in `not` and
`oneOf` too, and `.downgraded` names the keywords a `true` rests on. Every bound is
a `strand_schema.Limits` field: frames (65,536 by default), per container state (16 MiB),
patterns' caches (16 MiB), errors kept (100), a number's exponent (4096), depth (128), the values
strand reads of an instance (1,048,576), what it allocates for them (32 MiB) and its work on them
(134,217,728), which a longer instance raises; the schema's size (4 MiB), its subschemas (65,536)
and reference chains (256).
[examples/validate.zig](examples/validate.zig) checks a tool's result.

<!-- BEGIN GENERATED zig build docs -- validate -->
```zig
const strand = @import("strand");
const strand_schema = @import("strand_schema");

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
```
<!-- END GENERATED -->

A failure's `cause` is a union with a field for each kind of failure: the names that are missing,
the limit and the number found, both as they were written, the member no schema allows.

<!-- BEGIN GENERATED zig build docs -- causes -->
```zig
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
```
<!-- END GENERATED -->

A format of the caller's own, a string's or a number's, is asserted wherever a schema names it.

<!-- BEGIN GENERATED zig build docs -- format -->
```zig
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
```
<!-- END GENERATED -->

So is a keyword of the caller's own, with a value each schema gives it and the instance's value whole.

<!-- BEGIN GENERATED zig build docs -- keyword -->
```zig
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
```
<!-- END GENERATED -->

OpenAPI 3.0's schemas name no draft, so `.dialect` chooses it. A `discriminator` chooses the branch
of a `oneOf` or an `anyOf`, and a failure is that branch's own.

<!-- BEGIN GENERATED zig build docs -- openapi -->
```zig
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
```
<!-- END GENERATED -->

Many schemas compile into one, each by a reference: the definitions of one document, or the documents
of a `Loader.Table`, which holds them by URI and fetches nothing.

<!-- BEGIN GENERATED zig build docs -- entries -->
```zig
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
```
<!-- END GENERATED -->

A value already parsed, strand's or the standard library's, is checked as its text is.

<!-- BEGIN GENERATED zig build docs -- parsed -->
```zig
var schema = try strand_schema.Schema.compile(gpa, io, strand.json, "{\"required\": [\"city\"]}", .{});
defer schema.deinit();
const place = try std.json.parseFromSliceLeaky(std.json.Value, scratch, "{\"city\": \"Porto\"}", .{});
std.debug.assert(try schema.validateValue(io, scratch, place, .{}));
```
<!-- END GENERATED -->

A string that holds a document is checked as one where `.content = .assert` asks for it: its
`contentEncoding`, its `contentMediaType` where that is JSON's, and its `contentSchema`.

<!-- BEGIN GENERATED zig build docs -- content -->
```zig
var schema = try strand_schema.Schema.compile(gpa, io, strand.json,
    \\{"contentEncoding": "base64", "contentMediaType": "application/json", "contentSchema": {"required": ["sub"]}}
, .{ .content = .assert });
defer schema.deinit();
// {"sub":"a"} and {} in base64.
std.debug.assert(try schema.validate(io, scratch, strand.json, "\"eyJzdWIiOiJhIn0=\"", .{}));
std.debug.assert(!try schema.validate(io, scratch, strand.json, "\"e30=\"", .{}));
```
<!-- END GENERATED -->

What a schema says of a value without asserting it, a title or a default, is an annotation. A
validation gives them where asked, and `output.write` writes them, or the errors, in the
specification's own form.

<!-- BEGIN GENERATED zig build docs -- annotations -->
```zig
var schema = try strand_schema.Schema.compile(gpa, io, strand.json, "{\"items\": {\"title\": \"A city\"}}", .{});
defer schema.deinit();
var said: []const strand_schema.Schema.Annotation = &.{};
std.debug.assert(try schema.validate(io, scratch, strand.json, "[\"Porto\"]", .{ .annotations = &said }));
std.debug.assert(std.mem.eql(u8, said[0].instance_location, "/0"));
std.debug.assert(std.mem.eql(u8, said[0].value.string, "A city"));

var written: std.Io.Writer.Allocating = .init(scratch);
try strand_schema.output.write(&written.writer, gpa, .basic, .{ .valid = true, .annotations = said });
```
<!-- END GENERATED -->

`bundle.bundle` puts a schema and the documents it refers to in one document, and
`bundle.dereference` writes each schema where a reference to it was, for a reader that follows none.

<!-- BEGIN GENERATED zig build docs -- bundle -->
```zig
var table: strand_schema.Loader.Table = .{ .documents = &.{
    .{ .uri = "https://example.com/city", .bytes = "{\"type\": \"string\"}" },
} };
const root = try strand.json.parseLeaky(strand.json.Value, arena, "{\"items\": {\"$ref\": \"https://example.com/city\"}}", .{});
const one = try strand_schema.bundle.bundle(arena, io, &root, .{ .loader = &table.loader });
std.debug.assert(std.mem.eql(u8, one.object[1].key, "$defs"));
const flat = try strand_schema.bundle.dereference(arena, io, &root, "#", .{ .loader = &table.loader });
std.debug.assert(flat.object[0].value.object.len == 1);
std.debug.assert(std.mem.eql(u8, flat.object[0].value.object[0].value.string, "string"));
```
<!-- END GENERATED -->

An unknown keyword is an annotation too, and most are a misspelling. `.unknown_keywords = .report` lists
them.

<!-- BEGIN GENERATED zig build docs -- unknown -->
```zig
var schema = try strand_schema.Schema.compile(gpa, io, strand.json,
    \\{"properties": {"name": {"type": "string", "maxLenght": 40}}}
, .{ .unknown_keywords = .report });
defer schema.deinit();
std.debug.assert(schema.unknown().len == 1);
std.debug.assert(std.mem.eql(u8, schema.unknown()[0].location, "urn:strand:schema#/properties/name/maxLenght"));
```
<!-- END GENERATED -->

## Install

Requires Zig 0.17.1. Fetch with
`zig fetch --save "git+https://github.com/pedronaugusto/strand-schema#v0.4.0"`, and strand beside it
at the version strand_schema's `build.zig.zon` pins, so that a program builds one strand.

## Using it

```zig
// build.zig, with strand_schema and strand in build.zig.zon.
const strand_schema = b.dependency("strand_schema", .{ .target = target, .optimize = optimize });
const strand = b.dependency("strand", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("strand_schema", strand_schema.module("strand_schema"));
exe.root_module.addImport("strand", strand.module("strand"));
```

strand_schema takes strand, uplink, spectra, almanac, aegis and xenoglyph with their
default options: options are the application's to set. A program that reaches strand through another package as well builds
one strand, and nothing of uplink, spectra or almanac compiles unless validation reaches it.

## Stability

strand_schema is 0.x and tracks Zig 0.17.x. A breaking change comes only in a minor release,
with a CHANGELOG entry saying what changed and what to write instead.

## License

MIT; the meta-schemas under `src/strand_schema/metaschemas` are the JSON Schema organization's,
under their own licence (`src/strand_schema/metaschemas/LICENSE`).
