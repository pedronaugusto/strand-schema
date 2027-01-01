//! A schema compiled once, to validate any number of instances. It owns the
//! documents it was compiled from and its program, in one arena.
const Schema = @This();
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const compiler = @import("compile.zig");
const evaluate = @import("evaluate.zig");
const Limits = @import("Limits.zig");
const output = @import("output.zig");
const parsed = @import("parsed.zig");
const Program = @import("Program.zig");
const registry = @import("registry.zig");

pub const Options = compiler.Options;
pub const Record = output.Record;
pub const Cause = output.Cause;
pub const Annotation = output.Annotation;

pub const Downgrade = Program.Downgrade;
pub const Unknown = Program.Unknown;

/// What a validation gives beside its verdict. Each list asked for is empty
/// once the call begins and stays so where the validation fails; otherwise it
/// is in the validation's `scratch`, valid until the caller resets it, and
/// what it names may be the schema's, valid until its `deinit`.
pub const ValidateOptions = struct {
    /// Why an invalid instance is invalid: each failing keyword on the path
    /// to the verdict, with the values it turned on, up to `Limits.errors`. Null keeps no records, which is
    /// faster.
    errors: ?*[]const Record = null,
    /// What the keywords of the schemas a valid instance is valid against say
    /// of it and of the values in it, but `$comment`: those that assert nothing
    /// (`title`, `default`, `format`, one no draft has), and which members and
    /// items those that apply schemas did apply one to. Empty for an invalid
    /// instance. Together they are within `Limits.state`.
    annotations: ?*[]const Annotation = null,
    /// The keywords left unchecked (`unsupported_pattern = .downgrade`) that
    /// applied to a value of this instance, in the order `downgrades` has them.
    /// Beside `true` they are what the verdict rests on: the list is empty where
    /// the instance is valid whatever they say. `false` holds whatever they say,
    /// and `errors` cannot tell their failures.
    downgraded: ?*[]const Downgrade = null,
    /// The schema the instance is held to, from this one's own `entry`: the
    /// first of `Options.entries`, or the document, when null.
    entry: ?Program.Node = null,
};

/// The keywords left unchecked under `.downgrade`, with their locations and
/// the construct spectra refused.
pub fn downgrades(s: *const Schema) []const Downgrade {
    return s.program.downgrades;
}
/// What the schemas compiled say that nothing reads, under `Options.unknown_keywords
/// = .report`; empty otherwise.
pub fn unknown(s: *const Schema) []const Unknown {
    return s.program.unknown;
}
pub const Diagnostics = compiler.Diagnostics;
pub const CompileError = compiler.Error;

/// Everything validating an instance written in `Format` can fail with: the
/// validation's own errors, and what reading the instance can.
pub fn ValidateError(comptime Format: type) type {
    return evaluate.Error || Format.ParseError(strand.core.Seeded(evaluate.Read)) || Format.ParseError(strand.json.Value);
}

/// Everything validating a value already parsed can fail with.
pub const ValueError = evaluate.Error || parsed.TreeError;

arena: *std.heap.ArenaAllocator,
program: Program,
limits: Limits,

/// The schema `document` holds, written in any format strand reads
/// (`strand.json`, `strand.json.jsonc`, `strand.json.json5`, a
/// `strand.json.Reading`, `strand.yaml`, `strand.toml`, ...), compiled. The
/// schema owns what it compiled until `deinit`, a copy of `document` with it:
/// the caller may free `document` once this returns. `io` is the loader's,
/// for a remote document. A keyword's number is read by its value in every
/// spelling its format allows (`0x10`, `.5`, `1_000`); a NaN or an infinity
/// there is `error.UnsupportedValue`.
pub fn compile(gpa: std.mem.Allocator, io: std.Io, comptime Format: type, document: []const u8, options: Options) CompileError!Schema {
    if (aegis.units.Bytes(usize).fromRaw(document.len).compare(options.limits.schema_bytes) == .gt) return compiler.refuse(options, error.TooLarge);
    const arena = try newArena(gpa);
    errdefer free(arena);
    const a = arena.allocator();
    const root = try a.create(strand.json.Value);
    // The parse borrows what it reads, so it reads the schema's own copy.
    const owned = try a.dupe(u8, document);
    root.* = Format.parseLeaky(strand.json.Value, a, owned, .{ .limits = options.limits.document(owned.len) }) catch |err|
        return compiler.refuse(options, switch (err) {
            // A `strand.json.Value` takes every value JSON has, so a type it
            // does not expect is one JSON has none of.
            error.UnsupportedValue, error.UnexpectedType => error.UnsupportedValue,
            else => registry.unparsed(err),
        });
    return .{ .arena = arena, .program = try compiler.compile(a, io, root, options), .limits = options.limits };
}

/// The schemas `options.entries` names, compiled into one with no document of
/// its own: each is in a document that `options.loader` has or strand does. A
/// reference that is not absolute is resolved against `options.retrieval`.
/// With no entry there is no schema: `error.UnresolvedReference`.
pub fn load(gpa: std.mem.Allocator, io: std.Io, options: Options) CompileError!Schema {
    if (options.entries.len == 0) return compiler.refuse(options, error.UnresolvedReference);
    const arena = try newArena(gpa);
    errdefer free(arena);
    return .{ .arena = arena, .program = try compiler.compile(arena.allocator(), io, null, options), .limits = options.limits };
}

/// Where a validation starts for `reference`, one of the `Options.entries` this
/// was compiled with, spelled as it was there; null for any other.
/// `ValidateOptions.entry` takes it.
pub fn entry(s: *const Schema, reference: []const u8) ?Program.Node {
    for (s.program.entries) |e| if (std.mem.eql(u8, e.reference, reference)) return e.node;
    return null;
}

fn newArena(gpa: std.mem.Allocator) error{OutOfMemory}!*std.heap.ArenaAllocator {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    arena.* = .init(gpa);
    return arena;
}

fn free(arena: *std.heap.ArenaAllocator) void {
    const gpa = arena.child_allocator;
    arena.deinit();
    gpa.destroy(arena);
}

/// Whether `instance`, in `Format`, is valid: streamed through the program
/// with no tree, its slots and state from `scratch` (an arena per
/// validation is the expected use), within `limits`: what the values open at
/// once need, however many are read. The text strand decodes (a string with
/// escapes) and the values `const`, `enum` and `uniqueItems` compare stay there
/// too, within `Limits.allocation`, and so do the patterns' search caches,
/// within `Limits.patterns`. `io` keys `uniqueItems`' hashes from its random
/// source, and is checked for cancellation once per MiB of instance read, a
/// search cache made counted as its bytes. An invalid instance is `false`; one
/// whose validity rests on a keyword left unchecked is `true`, and
/// `options.downgraded` names the keyword; an error is a malformed instance, a
/// limit, or memory.
///
/// `Format` is a strand format whose values can be read a second time, which
/// `const`, `enum` and `uniqueItems` ask for: `strand.json`,
/// `strand.json.jsonc`, `strand.json.json5` or a `strand.json.Reading`, `zon`,
/// `yaml`, `toml`, `xml`, `cbor` or `msgpack`. The flat text formats (`csv`,
/// `ini`, `dotenv`, `urlencoded`) cannot, and do not compile here.
///
/// A number is read by its value in every spelling its format allows (`0x10`,
/// `.5`, `1_000`); a NaN or an infinity is `error.UnsupportedValue`, and bytes
/// or a value under a tag, which JSON has none of, `error.UnexpectedType`. All hold
/// where a schema applies to the value, or it is compared: of any other the
/// syntax alone is checked.
pub fn validate(s: *const Schema, io: std.Io, scratch: std.mem.Allocator, comptime Format: type, instance: []const u8, options: ValidateOptions) ValidateError(Format)!bool {
    var text: Text(Format) = .{ .bytes = instance, .scratch = scratch, .parsing = .{ .limits = s.limits.instance(instance.len) } };
    return s.judge(io, scratch, &text, options);
}

/// The same of a value already parsed, a `strand.json.Value` or a
/// `std.json.Value`, by the same evaluator: the verdict is its text's. A
/// number is what the value holds of it, so a `std.json.Value`'s float is the
/// double it was rounded to. A string that is not UTF-8 is
/// `error.InvalidUtf8`, one nested past `Limits.depth` `error.DepthLimit`, and
/// what `const`, `enum` and `uniqueItems` compare of a `std.json.Value` is
/// copied, within `Limits.allocation`. An object is taken to have each name
/// once, as a reader leaves it. What `options` asks for may point into the
/// value.
pub fn validateValue(s: *const Schema, io: std.Io, scratch: std.mem.Allocator, value: anytype, options: ValidateOptions) ValueError!bool {
    var tree: parsed.Source(@TypeOf(value)) = .init(&value, scratch, s.limits);
    return s.judge(io, scratch, &tree, options);
}

/// An instance in a format strand reads, as `judge` takes one.
fn Text(comptime Format: type) type {
    return struct {
        bytes: []const u8,
        scratch: std.mem.Allocator,
        parsing: Format.ParseOptions,

        const Error = ValidateError(Format);

        fn whole(t: *@This()) Error!strand.json.Value {
            return Format.parseLeaky(strand.json.Value, t.scratch, t.bytes, t.parsing);
        }

        fn read(t: *@This(), seed: evaluate.Read) Error!void {
            return Format.parseLeakySeeded(seed, t.scratch, t.bytes, t.parsing);
        }
    };
}

/// The one validation: `source` is read `whole` where the root is compared, and
/// by the evaluator's seed.
fn judge(s: *const Schema, io: std.Io, scratch: std.mem.Allocator, source: anytype, options: ValidateOptions) (evaluate.Error || @TypeOf(source.*).Error)!bool {
    if (options.errors) |out| out.* = &.{};
    if (options.downgraded) |out| out.* = &.{};
    if (options.annotations) |out| out.* = &.{};
    const start = options.entry orelse s.program.root;
    var e: evaluate.Evaluator = .{ .program = &s.program, .root = start, .annotate = options.annotations != null, .scratch = scratch, .limits = s.limits, .hash_key = undefined, .collect = options.errors != null, .io = io };
    io.random(&e.hash_key);
    const at = try e.begin();
    // Every slot and byte of state charged is given back, whatever ended
    // the validation: the recount.
    defer {
        e.close(at);
        aegis.assert.invariant(e.depth == 0 and e.frames == 0 and e.state == 0, "a validation gives back every slot and byte of state it charged");
    }
    try e.open(at, &.{.{ .node = start, .scope = null }});
    // The root's own `const` or `enum`, or keyword of the caller's: the
    // instance read whole once.
    const wants = at.wants(&s.program);
    if (wants.any()) try evaluate.readWhole(&e, at, wants, try source.whole());
    try source.read(evaluate.Read{ .e = &e, .at = at });
    const outcome = at.outcome(0);
    const valid = outcome != .invalid;
    // Every list is made before one is given, so running out of memory for
    // the last leaves the others empty too.
    const records: []const Record = if (options.errors != null and !valid) try s.failures(&e, at) else &.{};
    const passed: []const Downgrade = if (options.downgraded != null and outcome != .valid) try s.downgradesOf(&e) else &.{};
    const annotations: []const Annotation = if (options.annotations != null and valid) try annotationsOf(&e, at) else &.{};
    if (options.errors) |out| out.* = records;
    if (options.annotations) |out| out.* = annotations;
    if (options.downgraded) |out| out.* = passed;
    return valid;
}

/// The records of why the instance read at `at` is invalid, up to
/// `Limits.errors`, on the validation's scratch.
fn failures(s: *const Schema, e: *const evaluate.Evaluator, at: *const evaluate.Location) error{OutOfMemory}![]const Record {
    const indices = at.slots.items[at.roots.items[0]].errors.items;
    aegis.assert.invariant(indices.len > 0 or s.limits.errors == 0, "a slot that failed keeps why");
    const records = try e.scratch.alloc(Record, indices.len);
    for (indices, records) |i, *r| r.* = try e.record(at.failures.items[i]);
    return records;
}

/// What the instance read at `at` is annotated with, on the validation's
/// scratch.
fn annotationsOf(e: *evaluate.Evaluator, at: *const evaluate.Location) evaluate.Error![]const Annotation {
    const gathered = at.slots.items[at.roots.items[0]].gathered orelse return &.{}; // `true` annotates nothing
    const annotations = try e.scratch.alloc(Annotation, gathered.notes.items.len);
    for (gathered.notes.items, annotations) |i, *a| a.* = try e.annotation(at.notes.items[i]);
    return annotations;
}

/// The keywords left unchecked that the validation passed, on its scratch.
fn downgradesOf(s: *const Schema, e: *const evaluate.Evaluator) error{OutOfMemory}![]const Downgrade {
    const passed = try e.scratch.alloc(Downgrade, e.passed.count());
    var n: usize = 0;
    for (s.program.downgrades, 0..) |d, i| if (e.passed.contains(@intCast(i))) {
        passed[n] = d;
        n += 1;
    };
    return passed;
}

pub fn deinit(s: *Schema) void {
    free(s.arena);
    s.* = undefined;
}

const testing = std.testing;
const expect = @import("shakedown").expect;

test "a schema compiles from any format strand reads, and owns what it compiled" {
    var json = try compile(testing.allocator, testing.io, strand.json, "{\"type\": \"object\", \"properties\": {\"a\": {\"minimum\": 1}}}", .{});
    defer json.deinit();
    var yaml = try compile(testing.allocator, testing.io, strand.yaml,
        \\type: object
        \\properties:
        \\  a:
        \\    minimum: 1
    , .{});
    defer yaml.deinit();
    try expect.equal(json.program.nodes.len, yaml.program.nodes.len);
    try expect.equal(json.program.instructions.len, yaml.program.instructions.len);
    try expect.failure(error.Invalid, compile(testing.allocator, testing.io, strand.json, "{\"type\": ", .{}));
    try expect.failure(error.TooLarge, compile(testing.allocator, testing.io, strand.json, "{\"type\": \"object\"}", .{ .limits = .{ .schema_bytes = .fromRaw(8) } }));
    var d: Diagnostics = .{};
    try expect.failure(error.ReferenceCycle, compile(testing.allocator, testing.io, strand.json, "{\"$ref\": \"#\"}", .{ .diagnostics = &d }));
    try testing.expectEqualStrings("urn:strand:schema#", d.location());
}

test "a schema is read within Limits.schema_bytes and Limits.depth, and past them is too large, not invalid" {
    const a = testing.allocator;
    // 17 MiB of descriptions.
    const spaces = try a.alloc(u8, 1 << 20);
    defer a.free(spaces);
    @memset(spaces, ' ');
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try text.appendSlice(a, "{\"$defs\": {\"d\": true");
    for (0..17) |i| try text.print(a, ", \"d{d}\": {{\"description\": \"{s}\"}}", .{ i, spaces });
    try text.appendSlice(a, "}}");
    var long = try compile(a, testing.io, strand.json, text.items, .{ .limits = .{ .schema_bytes = .literal("64MiB") } });
    long.deinit();
    var d: Diagnostics = .{};
    try expect.failure(error.TooLarge, compile(a, testing.io, strand.json, text.items, .{ .diagnostics = &d }));
    try testing.expectEqualStrings("urn:strand:schema", d.location());
    // 200 schemas, each in the one before.
    text.clearRetainingCapacity();
    for (0..200) |_| try text.appendSlice(a, "{\"not\": ");
    try text.appendSlice(a, "true");
    try text.appendNTimes(a, '}', 200);
    d = .{};
    try expect.failure(error.TooLarge, compile(a, testing.io, strand.json, text.items, .{ .diagnostics = &d, .retrieval = "http://e.com/s.json" }));
    try testing.expectEqualStrings("http://e.com/s.json", d.location());
    try testing.expectEqualStrings("past a limit", d.what);
    var deep = try compile(a, testing.io, strand.json, text.items, .{ .limits = .{ .depth = 201 } });
    deep.deinit();
    // What its format does not read is invalid.
    try expect.failure(error.Invalid, compile(a, testing.io, strand.json, "{\"type\": ", .{ .diagnostics = &d }));
    try testing.expectEqualStrings("not a document its format reads", d.what);
}

test "compiling takes memory in proportion to the schema, however long the name or the base its subschemas share" {
    const a = testing.allocator;
    const room = try a.alloc(u8, 16 << 20);
    defer a.free(room);
    // 32 KiB shared by 1000 subschemas: written out for each, their locations or
    // what their references resolve to would take 32 MiB.
    for ([_][4][]const u8{
        .{ "{\"properties\": {\"", "\": {\"allOf\": [", "{}", "]}}}" },
        .{ "{\"$defs\": {\"a\": true}, \"$id\": \"http://e.com/", "\", \"prefixItems\": [", "{\"$ref\": \"#/$defs/a\"}", "]}" },
    }) |case| {
        errdefer std.debug.print("each {s}\n", .{case[2]});
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(a);
        try text.appendSlice(a, case[0]);
        try text.appendNTimes(a, 'n', 32 * 1024);
        try text.appendSlice(a, case[1]);
        for (0..1000) |i| {
            if (i > 0) try text.append(a, ',');
            try text.appendSlice(a, case[2]);
        }
        try text.appendSlice(a, case[3]);
        var fixed: std.heap.FixedBufferAllocator = .init(room);
        var s = try compile(fixed.allocator(), testing.io, strand.json, text.items, .{});
        s.deinit();
    }
}

test "the base URIs and the locations of downgraded keywords a schema holds are bounded by Limits.schema_bytes" {
    const a = testing.allocator;
    // 32 KiB shared by 200 subschemas, and held for each: 6.4 MiB of base URIs
    // resolved from an `$id`, or of a downgraded `pattern`'s locations.
    inline for (.{
        .{ "{\"$id\": \"http://e.com/", "/\", \"$defs\": {", "\"$id\": \"i{d}\"", "}}" },
        .{ "{\"properties\": {\"", "\": {\"properties\": {", "\"pattern\": \"(a{d})\\\\1\"", "}}}}" },
    }) |case| {
        errdefer std.debug.print("each {s}\n", .{case[2]});
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(a);
        try text.appendSlice(a, case[0]);
        try text.appendNTimes(a, 'n', 32 * 1024);
        try text.appendSlice(a, case[1]);
        for (0..200) |i| try text.print(a, "{s}\"d{d}\": {{" ++ case[2] ++ "}}", .{ if (i > 0) ", " else "", i, i });
        try text.appendSlice(a, case[3]);
        try expect.failure(error.TooLarge, compile(a, testing.io, strand.json, text.items, .{ .unsupported_pattern = .downgrade }));
        var s = try compile(a, testing.io, strand.json, text.items, .{ .unsupported_pattern = .downgrade, .limits = .{ .schema_bytes = .literal("16MiB") } });
        s.deinit();
    }
}

test "searching references are checked for cycles in memory in proportion to the schema" {
    const a = testing.allocator;
    const room = try a.alloc(u8, 32 << 20);
    defer a.free(room);
    // 4000 references that search for one name, and 4000 resources they could
    // land on: written out, a pair for each would take 64 MiB.
    const count = 4000;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try text.appendSlice(a, "{\"$id\": \"http://e.com/\", \"$dynamicAnchor\": \"m\", \"prefixItems\": [true");
    for (0..count) |_| try text.appendSlice(a, ", {\"$dynamicRef\": \"#m\"}");
    try text.appendSlice(a, "], \"$defs\": {\"d\": true");
    for (0..count) |i| try text.print(a, ", \"d{d}\": {{\"$id\": \"{d}\", \"$dynamicAnchor\": \"m\"}}", .{ i, i });
    try text.appendSlice(a, "}}");
    var fixed: std.heap.FixedBufferAllocator = .init(room);
    var s = try compile(fixed.allocator(), testing.io, strand.json, text.items, .{});
    s.deinit();
}

test "a schema outlives the document it was compiled from" {
    const text = "{\"properties\": {\"city\": {\"type\": \"string\"}}, \"required\": [\"city\"], \"additionalProperties\": false}";
    var s = made: {
        const document = try testing.allocator.dupe(u8, text);
        defer testing.allocator.free(document);
        const compiled = try compile(testing.allocator, testing.io, strand.json, document, .{});
        @memset(document, 'x');
        break :made compiled;
    };
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try testing.expect(try s.validate(testing.io, state.allocator(), strand.json, "{\"city\": \"Porto\"}", .{}));
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "{\"city\": 1}", .{}));
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "{\"town\": \"Porto\"}", .{}));
}

test "an instance streams through the schema: valid, invalid, and every branch at once" {
    var s = try compile(testing.allocator, testing.io, strand.json,
        \\{"type": "object", "required": ["a"], "properties": {"a": {"type": "integer", "minimum": 1},
        \\ "b": {"anyOf": [{"type": "string", "maxLength": 3}, {"type": "null"}]}},
        \\ "additionalProperties": false, "enum": [{"a": 1}, {"a": 2, "b": null}, {"a": 2, "b": "xyz"}, {"a": 5, "c": 1}]}
    , .{});
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const cases = [_]struct { []const u8, bool }{
        .{ "{\"a\": 1}", true },
        .{ "{\"a\": 1.0}", true },
        .{ "{\"a\": 2, \"b\": null}", true },
        .{ "{\"b\": \"xyz\", \"a\": 2}", true },
        .{ "{\"a\": 0}", false },
        .{ "{\"a\": 2, \"b\": \"wxyz\"}", false },
        .{ "{\"a\": 5, \"c\": 1}", false },
        .{ "{}", false },
        .{ "[]", false },
        .{ "{\"a\": 3}", false },
    };
    for (cases) |case| {
        const valid = try s.validate(testing.io, state.allocator(), strand.json, case[0], .{});
        expect.equal(case[1], valid) catch |err| {
            std.debug.print("instance {s}\n", .{case[0]});
            return err;
        };
    }
}

test "every strand format validates one instance alike" {
    const text =
        \\{"type": "object", "required": ["report"], "properties": {"report":
        \\ {"type": "object", "required": ["city", "sky"], "additionalProperties": false,
        \\  "properties": {"city": {"type": "string", "minLength": 2}, "sky": {"enum": ["clear", "cloudy"]}}}}}
    ;
    const Lenient = strand.json.Reading(.{ .duplicates = .by_type });
    var s = try compile(testing.allocator, testing.io, strand.json, text, .{});
    defer s.deinit();
    // One report, its values text, which is all XML spells.
    inline for (.{
        .{ strand.json, "{\"report\": {\"city\": \"Porto\", \"sky\": \"clear\"}}" },
        .{ strand.json.jsonc, "{\"report\": {\"city\": \"Porto\", \"sky\": \"clear\",},} // today's" },
        .{ strand.json.json5, "{report: {city: 'Porto', sky: 'clear',},} // today's" },
        .{ Lenient, "{\"report\": {\"city\": \"Porto\", \"sky\": \"clear\"}}" },
        .{ strand.zon, ".{ .report = .{ .city = \"Porto\", .sky = \"clear\" } }" },
        .{ strand.yaml, "report:\n  city: Porto\n  sky: clear\n" },
        .{ strand.toml, "[report]\ncity = \"Porto\"\nsky = \"clear\"\n" },
        .{ strand.xml, "<report><city>Porto</city><sky>clear</sky></report>" },
        .{ strand.cbor, "\xa1\x66report\xa2\x64city\x65Porto\x63sky\x65clear" },
        .{ strand.msgpack, "\x81\xa6report\x82\xa4city\xa5Porto\xa3sky\xa5clear" },
    }) |case| {
        const Format = case[0];
        errdefer std.debug.print("format {s}\n", .{@typeName(Format)});
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        const a = state.allocator();
        var errors: []const Record = &.{};
        try testing.expect(try s.validate(testing.io, a, Format, case[1], .{ .errors = &errors }));
        try expect.equal(0, errors.len);
        const invalid = try std.mem.replaceOwned(u8, a, case[1], "clear", "green");
        try testing.expect(!try s.validate(testing.io, a, Format, invalid, .{ .errors = &errors }));
        try expect.equal(1, errors.len);
        try testing.expectEqualStrings("/report/sky", errors[0].instance_location);
        try testing.expectEqualStrings("/properties/report/properties/sky/enum", errors[0].keyword_location);
    }
    // A reading of numbers, valid and then with each of its values wrong, in
    // every format but XML, whose values are text.
    const weather =
        \\{"type": "object", "additionalProperties": false, "properties": {"celsius": {"const": 21.5}, "wind": {"enum": [-3, 12]},
        \\ "samples": {"uniqueItems": true, "items": {"type": "integer", "minimum": 5, "multipleOf": 5}}}}
    ;
    var numbers = try compile(testing.allocator, testing.io, strand.json, weather, .{});
    defer numbers.deinit();
    inline for (.{
        .{ strand.json, "{\"celsius\": 21.5, \"wind\": -3, \"samples\": [5, 10, 300]}", "{\"celsius\": 22.5, \"wind\": -4, \"samples\": [5, 10, 10]}" },
        .{ strand.json.jsonc, "{\"celsius\": 21.5, \"wind\": -3, \"samples\": [5, 10, 300,],}", "{\"celsius\": 22.5, \"wind\": -4, \"samples\": [5, 10, 10,],}" },
        .{ strand.json.json5, "{celsius: 21.5, wind: -3, samples: [5, 10, 300]}", "{celsius: 22.5, wind: -4, samples: [5, 10, 10]}" },
        .{ Lenient, "{\"celsius\": 21.5, \"wind\": -3, \"samples\": [5, 10, 300]}", "{\"celsius\": 22.5, \"wind\": -4, \"samples\": [5, 10, 10]}" },
        .{ strand.zon, ".{ .celsius = 21.5, .wind = -3, .samples = .{ 5, 10, 300 } }", ".{ .celsius = 22.5, .wind = -4, .samples = .{ 5, 10, 10 } }" },
        .{ strand.yaml, "celsius: 21.5\nwind: -3\nsamples: [5, 10, 300]\n", "celsius: 22.5\nwind: -4\nsamples: [5, 10, 10]\n" },
        .{ strand.toml, "celsius = 21.5\nwind = -3\nsamples = [5, 10, 300]\n", "celsius = 22.5\nwind = -4\nsamples = [5, 10, 10]\n" },
        .{ strand.cbor, "\xa3\x67celsius\xf9\x4d\x60\x64wind\x22\x67samples\x83\x05\x0a\x19\x01\x2c", "\xa3\x67celsius\xf9\x4d\xa0\x64wind\x23\x67samples\x83\x05\x0a\x0a" },
        .{ strand.msgpack, "\x83\xa7celsius\xca\x41\xac\x00\x00\xa4wind\xfd\xa7samples\x93\x05\x0a\xcd\x01\x2c", "\x83\xa7celsius\xca\x41\xb4\x00\x00\xa4wind\xfc\xa7samples\x93\x05\x0a\x0a" },
    }) |case| {
        const Format = case[0];
        errdefer std.debug.print("format {s}\n", .{@typeName(Format)});
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        const a = state.allocator();
        var errors: []const Record = &.{};
        try testing.expect(try numbers.validate(testing.io, a, Format, case[1], .{ .errors = &errors }));
        try testing.expect(!try numbers.validate(testing.io, a, Format, case[2], .{ .errors = &errors }));
        try expect.equal(3, errors.len);
        for ([_][]const u8{ "/properties/celsius/const", "/properties/wind/enum", "/properties/samples/uniqueItems" }, errors) |keyword, record|
            try testing.expectEqualStrings(keyword, record.keyword_location);
    }
    // A schema's own numbers, where the format holds them in binary.
    inline for (.{
        .{ strand.cbor, "\xa2\x67minimum\xf9\x3e\x00\x64enum\x83\x01\x02\xf9\x41\x00" },
        .{ strand.msgpack, "\x82\xa7minimum\xca\x3f\xc0\x00\x00\xa4enum\x93\x01\x02\xca\x40\x20\x00\x00" },
    }) |case| {
        // {"minimum": 1.5, "enum": [1, 2, 2.5]}
        var other = try compile(testing.allocator, testing.io, case[0], case[1], .{});
        defer other.deinit();
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        for ([_]struct { []const u8, bool }{ .{ "2", true }, .{ "2.5", true }, .{ "1", false }, .{ "3", false } }) |instance|
            try expect.equal(instance[1], try other.validate(testing.io, state.allocator(), strand.json, instance[0], .{}));
    }
    // The schema itself in each of JSON's readings: the same program.
    inline for (.{
        .{ strand.json.jsonc, text ++ " // a report's" },
        .{ strand.json.json5, text ++ " // a report's" },
        .{ Lenient, text },
    }) |case| {
        var other = try compile(testing.allocator, testing.io, case[0], case[1], .{});
        defer other.deinit();
        try expect.equal(s.program.nodes.len, other.program.nodes.len);
        try expect.equal(s.program.instructions.len, other.program.instructions.len);
    }
}

test "a number is its value in every spelling its format allows, in an instance and in a schema" {
    const Case = struct { []const u8, bool };
    // One schema in JSON's spelling, over instances in each format's own.
    var s = try compile(testing.allocator, testing.io, strand.json,
        \\{"properties": {"a": {"enum": [16, 0.5, 5, 1, -26, 1000, 18446744073709551616]}, "b": {"uniqueItems": true, "items": {"minimum": 0.5}}, "c": {"type": "integer", "multipleOf": 8}}}
    , .{});
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    inline for (.{
        .{ strand.json.json5, &[_]Case{
            .{ "{a: 0x10}", true },                 .{ "{a: .5}", true },                 .{ "{a: 5.}", true },           .{ "{a: +1}", true },
            .{ "{a: -0X1a}", true },                .{ "{a: +0x3E8}", true },             .{ "{a: 0x11}", false },        .{ "{a: 0x10000000000000000}", true },
            .{ "{a: 0x10000000000000001}", false }, .{ "{b: [0x10, 17, .5, 5.]}", true }, .{ "{b: [0x10, 16.]}", false }, .{ "{b: [+.25]}", false },
            .{ "{c: 0x18}", true },                 .{ "{c: 0x1c}", false },
        } },
        .{ strand.yaml, &[_]Case{
            .{ "a: 0x10", true },                .{ "a: 0o20", true },             .{ "a: .5", true },            .{ "a: 5.", true },
            .{ "a: +1", true },                  .{ "a: 0005", true },             .{ "a: +1e03", true },         .{ "a: 0o21", false },
            .{ "a: 0x10000000000000000", true }, .{ "b: [0o20, 0x11, .5]", true }, .{ "b: [0o20, 0x10]", false }, .{ "b: [+.25]", false },
            .{ "c: 0o30", true },                .{ "c: 0o31", false },
        } },
        .{ strand.toml, &[_]Case{
            .{ "a = 0x10", true },     .{ "a = 0o20", true },              .{ "a = 0b1_0000", true }, .{ "a = +1_000", true },
            .{ "a = 0b10001", false }, .{ "b = [0x10, 0b1_0000]", false }, .{ "c = 0b11000", true },  .{ "c = 0b11001", false },
        } },
        .{ strand.zon, &[_]Case{
            .{ ".{ .a = 0x10 }", true },  .{ ".{ .a = 1_000 }", true },   .{ ".{ .a = 0x0.8 }", true },                .{ ".{ .a = 0x1p64 }", true },
            .{ ".{ .a = -0x1a }", true }, .{ ".{ .a = 0x1p65 }", false }, .{ ".{ .b = .{ 0b10000, 0x1p4 } }", false }, .{ ".{ .c = 0x3p3 }", true },
        } },
    }) |row| {
        for (row[1]) |case| {
            errdefer std.debug.print("{s}: {s}\n", .{ @typeName(row[0]), case[0] });
            try expect.equal(case[1], try s.validate(testing.io, a, row[0], case[0], .{}));
        }
    }
    // One schema in each format's spellings: the same verdicts.
    inline for (.{
        .{ strand.json.json5, "{minimum: +.5, multipleOf: .5e0, maxLength: 0x10, enum: [0x10, 8., 'x']}" },
        .{ strand.yaml, "minimum: +.5\nmultipleOf: .5e0\nmaxLength: 0o20\nenum: [0x10, 8., x]\n" },
        .{ strand.toml, "minimum = 0.5\nmultipleOf = +0.5\nmaxLength = 0b1_0000\nenum = [0x10, 0o10, \"x\"]\n" },
        .{ strand.zon, ".{ .minimum = 0x1p-1, .multipleOf = 0.5, .maxLength = 0x10, .@\"enum\" = .{ 1_6, 0b1000, \"x\" } }" },
    }) |row| {
        errdefer std.debug.print("{s}: {s}\n", .{ @typeName(row[0]), row[1] });
        var other = try compile(testing.allocator, testing.io, row[0], row[1], .{});
        defer other.deinit();
        for ([_]Case{ .{ "16", true }, .{ "8.0", true }, .{ "\"x\"", true }, .{ "16.5", false }, .{ "0", false } }) |case|
            try expect.equal(case[1], try other.validate(testing.io, a, strand.json, case[0], .{}));
    }
}

test "a NaN, an infinity and a value of a kind JSON has none of are refused by name, in an instance and in a schema" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    // Read once as it streams, and whole for `const`.
    for ([_][]const u8{ "{\"minimum\": 1}", "{\"const\": 1}" }) |text| {
        var s = try compile(testing.allocator, testing.io, strand.json, text, .{});
        defer s.deinit();
        inline for (.{
            .{ strand.json.json5, "NaN" },               .{ strand.json.json5, "-Infinity" }, .{ strand.yaml, ".nan" },         .{ strand.yaml, "-.inf" },
            .{ strand.zon, "nan" },                      .{ strand.zon, "-inf" },             .{ strand.cbor, "\xf9\x7e\x00" }, .{ strand.cbor, "\xf9\x7c\x00" },
            .{ strand.msgpack, "\xca\x7f\xc0\x00\x00" },
        }) |case| {
            errdefer std.debug.print("{s}: {s}\n", .{ @typeName(case[0]), text });
            try expect.failure(error.UnsupportedValue, s.validate(testing.io, a, case[0], case[1], .{}));
        }
        // A value of a kind JSON has none of is no number either.
        inline for (.{ .{ strand.yaml, "!celsius 21" }, .{ strand.cbor, "\xc1\x00" }, .{ strand.cbor, "\x41\x00" } }) |case| {
            errdefer std.debug.print("{s}: {s}\n", .{ @typeName(case[0]), text });
            try expect.failure(error.UnexpectedType, s.validate(testing.io, a, case[0], case[1], .{}));
        }
        // A literal of ZON's that is no number is malformed, not too large.
        try expect.failure(error.SyntaxError, s.validate(testing.io, a, strand.zon, "12ab", .{}));
    }
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"properties\": {\"a\": {\"enum\": [1]}}}", .{});
    defer s.deinit();
    try expect.failure(error.UnsupportedValue, s.validate(testing.io, a, strand.toml, "a = nan", .{}));
    try expect.failure(error.UnsupportedValue, s.validate(testing.io, a, strand.toml, "a = -inf", .{}));
    // No schema applies to `b`, and what it says decides nothing.
    try testing.expect(try s.validate(testing.io, a, strand.json.json5, "{a: 1, b: NaN}", .{}));
    try testing.expect(try s.validate(testing.io, a, strand.json, "{\"b\": 1e5000}", .{}));
    const unsupported = "a value JSON has none of: a NaN or an infinity, bytes, a key that is no text, or a value under a tag";
    inline for (.{
        .{ strand.json.json5, "{minimum: Infinity}", "minimum" },
        .{ strand.json.json5, "{enum: [1, NaN]}", "enum" },
        .{ strand.yaml, "maximum: .inf", "maximum" },
        .{ strand.toml, "const = nan", "const" },
    }) |case| {
        errdefer std.debug.print("{s}: {s}\n", .{ @typeName(case[0]), case[1] });
        var d: Diagnostics = .{};
        try expect.failure(error.UnsupportedValue, compile(testing.allocator, testing.io, case[0], case[1], .{ .diagnostics = &d }));
        try testing.expectEqualStrings("urn:strand:schema#/" ++ case[2], d.location());
        try testing.expectEqualStrings(unsupported, d.what);
    }
    // Nor has JSON a value under a tag, bytes, or a key that is no text, and the same words name them.
    inline for (.{
        .{ strand.yaml, "const: !celsius 21" },
        .{ strand.yaml, "title: !city Porto\ntype: string" },
        .{ strand.cbor, "\xa1\x65const\xc1\x00" },
        .{ strand.cbor, "\xa1\x65const\x41\x00" },
        .{ strand.cbor, "\xa1\x01\x02" },
    }) |case| {
        errdefer std.debug.print("{s}: {s}\n", .{ @typeName(case[0]), case[1] });
        var d: Diagnostics = .{};
        try expect.failure(error.UnsupportedValue, compile(testing.allocator, testing.io, case[0], case[1], .{ .diagnostics = &d }));
        try testing.expectEqualStrings(unsupported, d.what);
    }
    // What its format does not read is malformed.
    try expect.failure(error.Invalid, compile(testing.allocator, testing.io, strand.yaml, "const: [21", .{}));
    // Where the format's own number has no JSON spelling, before any keyword is read.
    try expect.failure(error.UnsupportedValue, compile(testing.allocator, testing.io, strand.cbor, "\xa1\x67minimum\xf9\x7c\x00", .{}));
}

test "the errors say where an instance failed: the instance location, the keyword's, and its absolute location" {
    var s = try compile(testing.allocator, testing.io, strand.json,
        \\{"$id": "http://example.com/s.json", "type": "object",
        \\ "properties": {"a": {"$ref": "#/$defs/positive"}, "b": {"anyOf": [{"type": "string"}, {"type": "null"}]}},
        \\ "required": ["c"], "$defs": {"positive": {"minimum": 1}}}
    , .{});
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var errors: []const Record = &.{};
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "{\"a\": 0, \"b\": 5}", .{ .errors = &errors }));
    const expected = [_][3][]const u8{
        .{ "", "/required", "http://example.com/s.json#/required" },
        .{ "/a", "/properties/a/$ref/minimum", "http://example.com/s.json#/$defs/positive/minimum" },
        .{ "/b", "/properties/b/anyOf", "http://example.com/s.json#/properties/b/anyOf" },
        .{ "/b", "/properties/b/anyOf/0/type", "http://example.com/s.json#/properties/b/anyOf/0/type" },
        .{ "/b", "/properties/b/anyOf/1/type", "http://example.com/s.json#/properties/b/anyOf/1/type" },
    };
    var found: usize = 0;
    for (expected) |want| for (errors) |r| {
        if (std.mem.eql(u8, r.instance_location, want[0]) and std.mem.eql(u8, r.keyword_location, want[1]) and std.mem.eql(u8, r.absolute_keyword_location, want[2])) found += 1;
    };
    expect.equal(expected.len, found) catch |err| {
        for (errors) |r| std.debug.print("{s} | {s} | {s} | {s}\n", .{ r.instance_location, r.keyword_location, r.absolute_keyword_location, r.message });
        return err;
    };
    try expect.equal(expected.len, errors.len);
    // A valid instance has none.
    try testing.expect(try s.validate(testing.io, state.allocator(), strand.json, "{\"a\": 2, \"c\": 1}", .{ .errors = &errors }));
    try expect.equal(0, errors.len);
}

test "a failure in a branch that passes takes nothing from the errors given, nor writes its locations" {
    const a = testing.allocator;
    var state: std.heap.ArenaAllocator = .init(a);
    defer state.deinit();
    var s = try compile(a, testing.io, strand.json, "{\"items\": {\"anyOf\": [{\"type\": \"string\"}, {\"type\": \"integer\"}]}}", .{});
    defer s.deinit();
    // The string branch fails for each of the 800 integers.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try text.append(a, '[');
    for (0..800) |_| try text.appendSlice(a, "1, ");
    try text.appendSlice(a, "true]");
    var errors: []const Record = &.{};
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, text.items, .{ .errors = &errors }));
    try expect.equal(3, errors.len);
    for ([_][]const u8{ "/items/anyOf", "/items/anyOf/0/type", "/items/anyOf/1/type" }, errors) |keyword, record| {
        try testing.expectEqualStrings("/800", record.instance_location);
        try testing.expectEqualStrings(keyword, record.keyword_location);
    }
    // 1000 failing branches under a name of 32 KiB, which `not` makes pass:
    // three locations of each written out would take 96 MiB.
    text.clearRetainingCapacity();
    try text.appendSlice(a, "{\"properties\": {\"");
    try text.appendNTimes(a, 'n', 32 * 1024);
    try text.appendSlice(a, "\": {\"not\": {\"anyOf\": [false");
    for (1..1000) |_| try text.appendSlice(a, ", false");
    try text.appendSlice(a, "]}}}}");
    var named = try compile(a, testing.io, strand.json, text.items, .{});
    defer named.deinit();
    text.clearRetainingCapacity();
    try text.appendSlice(a, "{\"");
    try text.appendNTimes(a, 'n', 32 * 1024);
    try text.appendSlice(a, "\": 1}");
    const room = try a.alloc(u8, 4 << 20);
    defer a.free(room);
    var fixed: std.heap.FixedBufferAllocator = .init(room);
    try testing.expect(try named.validate(testing.io, fixed.allocator(), strand.json, text.items, .{ .errors = &errors }));
    try expect.equal(0, errors.len);
}

test "an instance with more failures than Limits.errors gives the first of them, each with its locations" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"items\": {\"properties\": {\"a/b\": {\"type\": \"string\"}}, \"required\": [\"c\"]}}", .{ .limits = .{ .errors = 3 } });
    defer s.deinit();
    var errors: []const Record = &.{};
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "[{\"c\": 1}, {\"a/b\": 1}, {\"a/b\": 1}]", .{ .errors = &errors }));
    try expect.equal(3, errors.len);
    for ([_][2][]const u8{
        .{ "/1/a~1b", "/items/properties/a~1b/type" },
        .{ "/1", "/items/required" },
        .{ "/2/a~1b", "/items/properties/a~1b/type" },
    }, errors) |want, record| {
        try testing.expectEqualStrings(want[0], record.instance_location);
        try testing.expectEqualStrings(want[1], record.keyword_location);
    }
}

test "a schema only a pointer reaches sits where it is, and its identifiers name nothing" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var s = try compile(testing.allocator, testing.io, strand.json,
        \\{"properties": {"id": {"$ref": "#/components/schemas/Id"}, "owner": {"$ref": "#/components/schemas/a~1b"}},
        \\ "components": {"schemas": {"Id": {"type": "integer", "pattern": "(a)\\1"}, "a/b": {"properties": {"name": {"type": "string"}}}}}}
    , .{ .unsupported_pattern = .downgrade });
    defer s.deinit();
    try expect.equal(1, s.downgrades().len);
    try testing.expectEqualStrings("urn:strand:schema#/components/schemas/Id/pattern", s.downgrades()[0].location);
    var errors: []const Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, "{\"id\": \"x\", \"owner\": {\"name\": 1}}", .{ .errors = &errors }));
    try expect.equal(2, errors.len);
    try testing.expectEqualStrings("urn:strand:schema#/components/schemas/Id/type", errors[0].absolute_keyword_location);
    try testing.expectEqualStrings("urn:strand:schema#/components/schemas/a~1b/properties/name/type", errors[1].absolute_keyword_location);
    // An anchor there, or on a schema that begins no resource, is not where a
    // searching reference lands.
    for ([_][]const u8{
        \\{"$schema": "https://json-schema.org/draft/2019-09/schema", "$recursiveAnchor": true, "x": {"y": {"type": "integer"}},
        \\ "properties": {"child": {"$recursiveRef": "#"}, "n": {"$ref": "#/x/y"}}}
        ,
        \\{"$schema": "https://json-schema.org/draft/2019-09/schema", "$recursiveAnchor": true,
        \\ "properties": {"child": {"$recursiveRef": "#"}, "n": {"$recursiveAnchor": true, "type": "integer"}}}
        ,
        \\{"$dynamicAnchor": "m", "x": {"y": {"$dynamicAnchor": "m", "type": "integer"}},
        \\ "properties": {"child": {"$dynamicRef": "#m"}, "n": {"$ref": "#/x/y"}}}
        ,
    }) |text| {
        errdefer std.debug.print("schema {s}\n", .{text});
        var searching = try compile(testing.allocator, testing.io, strand.json, text, .{});
        defer searching.deinit();
        try testing.expect(try searching.validate(testing.io, a, strand.json, "{\"child\": {}}", .{}));
        try testing.expect(!try searching.validate(testing.io, a, strand.json, "{\"child\": {\"n\": \"x\"}}", .{}));
    }
}

test "a validation holds what the values open at once need, however many it reads" {
    const a = testing.allocator;
    const room = try a.alloc(u8, 1 << 20);
    defer a.free(room);
    // 100,000 of each: a hundred bytes kept for each would take ten times the
    // room there is.
    for ([_][2][]const u8{
        .{ "{\"items\": {\"type\": \"integer\", \"minimum\": 0, \"multipleOf\": 0.5}}", "7" },
        .{ "{\"items\": {\"anyOf\": [{\"type\": \"null\"}, {\"$ref\": \"#/$defs/p\"}]}, \"$defs\": {\"p\": {\"properties\": {\"a\": {\"type\": \"integer\"}}, \"required\": [\"a\"], \"propertyNames\": {\"maxLength\": 1}}}}", "{\"a\":1}" },
    }) |case| {
        errdefer std.debug.print("schema {s}\n", .{case[0]});
        var s = try compile(a, testing.io, strand.json, case[0], .{});
        defer s.deinit();
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(a);
        for (0..100_000) |i| {
            try text.append(a, if (i == 0) '[' else ',');
            try text.appendSlice(a, case[1]);
        }
        try text.append(a, ']');
        var fixed: std.heap.FixedBufferAllocator = .init(room);
        try testing.expect(try s.validate(testing.io, fixed.allocator(), strand.json, text.items, .{}));
    }
}

test "the patterns a validation runs share the room Limits.patterns gives their caches" {
    const a = testing.allocator;
    const room = try a.alloc(u8, 64 << 20);
    defer a.free(room);
    // 200 patterns: a cache of some megabytes for each would take ten times
    // the room there is.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try text.appendSlice(a, "{\"patternProperties\": {\"^a\": false");
    for (0..200) |i| try text.print(a, ", \"^[a-z]{{{d}}}x$\": {{\"type\": \"integer\"}}", .{i});
    try text.appendSlice(a, "}}");
    // Room for all their caches or for a few of them, the verdicts are the same.
    for ([_]Limits{ .{}, .{ .patterns = .literal("1MiB") } }) |limits| {
        var s = try compile(a, testing.io, strand.json, text.items, .{ .limits = limits });
        defer s.deinit();
        for ([_]struct { []const u8, bool }{
            .{ "{\"x\": 1}", true },
            .{ "{\"x\": 1, \"bcx\": 2, \"b1x\": \"\"}", true },
            .{ "{\"x\": 1, \"bcx\": \"\"}", false },
            .{ "{\"bcx\": 1, \"a\": 1}", false },
        }) |case| {
            errdefer std.debug.print("instance {s}\n", .{case[0]});
            var fixed: std.heap.FixedBufferAllocator = .init(room);
            try expect.equal(case[1], try s.validate(testing.io, fixed.allocator(), strand.json, case[0], .{}));
        }
    }
    // A pattern whose cache alone is past it.
    try expect.failure(error.TooLarge, compile(a, testing.io, strand.json, "{\"pattern\": \"^a\"}", .{ .limits = .{ .patterns = .literal("1KiB") } }));
}

test "a search cache made counts as read, so a validation that makes many is checked for cancellation" {
    const shakedown = @import("shakedown");
    // 200 patterns run on one name, with room for a few of their caches: some
    // tens of megabytes of them made for eight bytes of instance.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "{\"patternProperties\": {\"^a\": false");
    for (0..200) |i| try text.print(testing.allocator, ", \"^[a-z]{{{d}}}x$\": true", .{i});
    try text.appendSlice(testing.allocator, "}}");
    var s = try compile(testing.allocator, testing.io, strand.json, text.items, .{ .limits = .{ .patterns = .literal("1MiB") } });
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const fio = try shakedown.FaultIo.init(testing.allocator, testing.io, .{ .plan = &.{
        .{ .at = .{ .nth = .{ .call = .checkCancel, .n = 1 } }, .fault = .cancel },
    } });
    defer fio.deinit();
    try expect.failure(error.Canceled, s.validate(fio.io(), state.allocator(), strand.json, "{\"x\": 1}", .{}));
}

test "an instance is read whatever its length, and strand's bounds on reading it are Limits'" {
    const a = testing.allocator;
    var state: std.heap.ArenaAllocator = .init(a);
    defer state.deinit();
    // Strings of 1 MiB, 17 MiB together; one string of 9 MiB; a number of
    // 1100 digits.
    const long = try a.alloc(u8, 9 << 20);
    defer a.free(long);
    @memset(long, '1');
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var strings = try compile(a, testing.io, strand.json, "{\"type\": \"array\", \"items\": {\"type\": \"string\"}}", .{});
    defer strings.deinit();
    for (0..17) |i| try text.print(a, "{s}\"{s}\"", .{ if (i == 0) "[" else ",", long[0 .. 1 << 20] });
    try text.append(a, ']');
    try testing.expect(try strings.validate(testing.io, state.allocator(), strand.json, text.items, .{}));
    text.clearRetainingCapacity();
    try text.print(a, "[\"{s}\"]", .{long});
    try testing.expect(try strings.validate(testing.io, state.allocator(), strand.json, text.items, .{}));
    var integer = try compile(a, testing.io, strand.json, "{\"type\": \"integer\"}", .{});
    defer integer.deinit();
    try testing.expect(try integer.validate(testing.io, state.allocator(), strand.json, long[0..1100], .{}));

    // 100 values in 77 bytes, by nine uses of one list, each read whole.
    const yaml = "- &a [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]\n- *a\n- *a\n- *a\n- *a\n- *a\n- *a\n- *a\n- *a\n";
    for ([_]struct { limits: Limits, refused: anyerror }{
        .{ .limits = .{ .items = 16 }, .refused = error.ItemLimit },
        .{ .limits = .{ .allocation = .fromRaw(16) }, .refused = error.AllocationLimit },
    }) |case| {
        errdefer std.debug.print("refused {t}\n", .{case.refused});
        for ([_]Limits{ case.limits, .{} }, [_]bool{ true, false }) |limits, refused| {
            var s = try compile(a, testing.io, strand.json, "{\"items\": {\"const\": [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]}}", .{ .limits = limits });
            defer s.deinit();
            const verdict = s.validate(testing.io, state.allocator(), strand.yaml, yaml, .{});
            if (refused) try testing.expectError(case.refused, verdict) else try testing.expect(try verdict);
        }
    }
}

test "tracking which items were evaluated takes memory in proportion to the array" {
    const a = testing.allocator;
    var s = try compile(a, testing.io, strand.json, "{\"unevaluatedItems\": true}", .{});
    defer s.deinit();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    for (0..200_000) |i| try text.appendSlice(a, if (i == 0) "[1" else ",1");
    try text.append(a, ']');
    // Two bits an item are 50 KB; copied for every 64th item, 78 MB.
    const room = try a.alloc(u8, 1 << 20);
    defer a.free(room);
    var fixed: std.heap.FixedBufferAllocator = .init(room);
    try testing.expect(try s.validate(testing.io, fixed.allocator(), strand.json, text.items, .{}));
    // Charged as it grows: 16 bytes for each 64 items.
    var small = try compile(a, testing.io, strand.json, "{\"unevaluatedItems\": true}", .{ .limits = .{ .state = .fromRaw(1024) } });
    defer small.deinit();
    fixed.reset();
    try testing.expect(try small.validate(testing.io, fixed.allocator(), strand.json, "[1, 2, 3]", .{}));
    try expect.failure(error.TooLarge, small.validate(testing.io, fixed.allocator(), strand.json, text.items, .{}));
}

test "uniqueItems takes time in proportion to the array" {
    const shakedown = @import("shakedown");
    const Distinct = struct {
        schema: *const Schema,
        text: std.ArrayList(u8) = .empty,

        pub fn setUp(d: *@This(), gpa: std.mem.Allocator, n: usize) !void {
            errdefer d.tearDown(gpa);
            for (0..n) |i| try d.text.print(gpa, "{s}{d}", .{ if (i == 0) "[" else ",", i });
            try d.text.append(gpa, ']');
        }

        pub fn run(d: *@This(), gpa: std.mem.Allocator) !void {
            var state: std.heap.ArenaAllocator = .init(gpa);
            defer state.deinit();
            try testing.expect(try d.schema.validate(testing.io, state.allocator(), strand.json, d.text.items, .{}));
        }

        pub fn tearDown(d: *@This(), gpa: std.mem.Allocator) void {
            d.text.deinit(gpa);
            d.text = .empty;
        }
    };
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"uniqueItems\": true}", .{});
    defer s.deinit();
    var distinct: Distinct = .{ .schema = &s };
    _ = try shakedown.expectGrowth(testing.allocator, testing.io, &distinct, .{ .n = 4096, .samples = 3 });
}

test "an object is read in time in proportion to its members and the names its schema mentions" {
    const shakedown = @import("shakedown");
    // Every member is named by `properties`, and searched for by `required`.
    const Named = struct {
        schema: ?Schema = null,
        text: std.ArrayList(u8) = .empty,

        pub fn setUp(o: *@This(), gpa: std.mem.Allocator, n: usize) !void {
            errdefer o.tearDown(gpa);
            var schema: std.ArrayList(u8) = .empty;
            defer schema.deinit(gpa);
            try schema.appendSlice(gpa, "{\"additionalProperties\": false, \"properties\": {");
            for (0..n) |i| try schema.print(gpa, "{s}\"{d}\": true", .{ if (i == 0) "" else ",", i });
            try schema.appendSlice(gpa, "}, \"required\": [");
            for (0..n) |i| try schema.print(gpa, "{s}\"{d}\"", .{ if (i == 0) "" else ",", i });
            try schema.appendSlice(gpa, "]}");
            o.schema = try compile(gpa, testing.io, strand.json, schema.items, .{ .limits = .{ .schema_bytes = .literal("64MiB"), .subschemas = 1 << 24 } });
            for (0..n) |i| try o.text.print(gpa, "{s}\"{d}\":0", .{ if (i == 0) "{" else ",", i });
            try o.text.append(gpa, '}');
        }

        pub fn run(o: *@This(), gpa: std.mem.Allocator) !void {
            var state: std.heap.ArenaAllocator = .init(gpa);
            defer state.deinit();
            try testing.expect(try o.schema.?.validate(testing.io, state.allocator(), strand.json, o.text.items, .{}));
        }

        pub fn tearDown(o: *@This(), gpa: std.mem.Allocator) void {
            if (o.schema) |*s| s.deinit();
            o.schema = null;
            o.text.deinit(gpa);
            o.text = .empty;
        }
    };
    var named: Named = .{};
    _ = try shakedown.expectGrowth(testing.allocator, testing.io, &named, .{ .n = 2048, .samples = 3 });
}

test "per-container state is charged to Limits.state, and past it the validation stops" {
    // Room for a few items' hashes, and not for ten.
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"uniqueItems\": true}", .{ .limits = .{ .state = .fromRaw(300) } });
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    try testing.expect(try s.validate(testing.io, state.allocator(), strand.json, "[1, 2]", .{}));
    try testing.expect(!try s.validate(testing.io, state.allocator(), strand.json, "[1, 1.0]", .{}));
    try expect.failure(error.TooLarge, s.validate(testing.io, state.allocator(), strand.json, "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]", .{}));
}

test "a pattern spectra cannot run in linear time: refused, or downgraded and named by a validation through it" {
    var d: Diagnostics = .{};
    const text = "{\"properties\": {\"a\": {\"pattern\": \"(a)\\\\1\"}}}";
    try expect.failure(error.UnsupportedPattern, compile(testing.allocator, testing.io, strand.json, text, .{ .diagnostics = &d }));
    try testing.expectEqualStrings("urn:strand:schema#/properties/a/pattern", d.location());
    var s = try compile(testing.allocator, testing.io, strand.json, text, .{ .unsupported_pattern = .downgrade });
    defer s.deinit();
    try expect.equal(1, s.downgrades().len);
    try testing.expectEqualStrings("urn:strand:schema#/properties/a/pattern", s.downgrades()[0].location);
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    var passed: []const Downgrade = &.{};
    // Through the downgraded keyword: valid, and saying what it did not check.
    try testing.expect(try s.validate(testing.io, state.allocator(), strand.json, "{\"a\": \"xyz\"}", .{ .downgraded = &passed }));
    try expect.equal(1, passed.len);
    // Not through it: nothing to say.
    try testing.expect(try s.validate(testing.io, state.allocator(), strand.json, "{\"b\": 1}", .{ .downgraded = &passed }));
    try expect.equal(0, passed.len);
}

test "a keyword left unchecked decides nothing: an instance is refused only where it is invalid whatever it says" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const unchecked = "\"^(a)\\\\1$\"";
    const Want = evaluate.Outcome;
    // `@` is a schema with the pattern alone, `#` the pattern.
    const cases = [_]struct { []const u8, []const u8, Want }{
        .{ "@", "\"x\"", .undecided },
        .{ "@", "1", .valid },
        .{ "{\"not\": @}", "\"x\"", .undecided },
        .{ "{\"not\": @}", "1", .invalid },
        .{ "{\"not\": {\"not\": @}}", "\"x\"", .undecided },
        .{ "{\"allOf\": [@, {\"type\": \"string\"}]}", "\"x\"", .undecided },
        .{ "{\"allOf\": [@, {\"type\": \"integer\"}]}", "\"x\"", .invalid },
        .{ "{\"$ref\": \"#/$defs/p\", \"$defs\": {\"p\": @}}", "\"x\"", .undecided },
        .{ "{\"anyOf\": [@, {\"type\": \"string\"}]}", "\"x\"", .valid },
        .{ "{\"anyOf\": [@, {\"type\": \"integer\"}]}", "\"x\"", .undecided },
        .{ "{\"oneOf\": [@, {\"type\": \"string\"}]}", "\"x\"", .undecided },
        .{ "{\"oneOf\": [@, {\"type\": \"integer\"}]}", "\"x\"", .undecided },
        .{ "{\"oneOf\": [@, {\"type\": \"string\"}, true]}", "\"x\"", .invalid },
        .{ "{\"if\": @, \"then\": false}", "\"x\"", .undecided },
        .{ "{\"if\": @, \"else\": false}", "\"x\"", .undecided },
        .{ "{\"if\": @, \"then\": false, \"else\": {\"maxLength\": 0}}", "\"x\"", .invalid },
        .{ "{\"if\": @, \"then\": true, \"else\": {\"maxLength\": 1}}", "\"x\"", .valid },
        .{ "{\"if\": {\"type\": \"string\"}, \"then\": @}", "\"x\"", .undecided },
        .{ "{\"if\": {\"type\": \"string\"}, \"else\": @}", "\"x\"", .valid },
        .{ "{\"contains\": @}", "[\"x\"]", .undecided },
        .{ "{\"contains\": @}", "[\"x\", 1]", .valid },
        .{ "{\"contains\": @}", "[]", .invalid },
        .{ "{\"contains\": @, \"minContains\": 2}", "[\"x\"]", .invalid },
        .{ "{\"contains\": @, \"minContains\": 2}", "[\"x\", 1]", .undecided },
        .{ "{\"contains\": @, \"maxContains\": 1}", "[\"x\", 1]", .undecided },
        .{ "{\"contains\": @, \"maxContains\": 1}", "[\"x\", 1, 2]", .invalid },
        .{ "{\"properties\": {\"a\": @}}", "{\"a\": \"x\"}", .undecided },
        .{ "{\"properties\": {\"a\": @}}", "{\"b\": \"x\"}", .valid },
        .{ "{\"propertyNames\": @}", "{\"x\": 1}", .undecided },
        .{ "{\"propertyNames\": {\"not\": @}}", "{\"x\": 1}", .undecided },
        .{ "{\"propertyNames\": @}", "{}", .valid },
        .{ "{\"items\": @}", "[1, \"x\"]", .undecided },
        .{ "{\"prefixItems\": [@]}", "[1, \"x\"]", .valid },
        .{ "{\"dependentSchemas\": {\"a\": {\"properties\": {\"b\": @}}}}", "{\"a\": 1, \"b\": \"x\"}", .undecided },
        .{ "{\"dependentSchemas\": {\"a\": {\"properties\": {\"b\": @}}}}", "{\"b\": \"x\"}", .valid },
        .{ "{\"patternProperties\": {#: false}}", "{\"x\": 1}", .undecided },
        .{ "{\"patternProperties\": {#: false}}", "{}", .valid },
        .{ "{\"patternProperties\": {#: false}}", "1", .valid },
        .{ "{\"not\": {\"patternProperties\": {#: false}}}", "{\"x\": 1}", .undecided },
        .{ "{\"not\": {\"patternProperties\": {#: false}}}", "{}", .invalid },
        .{ "{\"not\": {\"patternProperties\": {#: true}, \"additionalProperties\": false}}", "{\"x\": 1}", .undecided },
        .{ "{\"not\": {\"patternProperties\": {#: true}, \"unevaluatedProperties\": false}}", "{\"x\": 1}", .undecided },
        // What an undecided branch evaluated may have been evaluated.
        .{ "{\"anyOf\": [true, {\"properties\": {\"a\": @}}], \"unevaluatedProperties\": false}", "{\"a\": \"x\"}", .undecided },
        .{ "{\"anyOf\": [true, {\"properties\": {\"a\": @}}], \"unevaluatedProperties\": false}", "{\"a\": 1}", .valid },
        .{ "{\"anyOf\": [true, {\"properties\": {\"a\": @}}], \"unevaluatedProperties\": false}", "{\"a\": \"x\", \"b\": 1}", .invalid },
        .{ "{\"if\": {\"properties\": {\"a\": @}}, \"unevaluatedProperties\": false}", "{\"a\": \"x\"}", .undecided },
        .{ "{\"unevaluatedProperties\": @}", "{\"a\": \"x\"}", .undecided },
        .{ "{\"prefixItems\": [true], \"contains\": @, \"unevaluatedItems\": false}", "[1, \"x\"]", .undecided },
        .{ "{\"prefixItems\": [true], \"contains\": {\"type\": \"integer\"}, \"unevaluatedItems\": @}", "[1, \"x\"]", .undecided },
    };
    for (cases) |case| {
        const template, const instance, const want = case;
        errdefer std.debug.print("schema {s}\ninstance {s}\n", .{ template, instance });
        const patterned = try std.mem.replaceOwned(u8, a, template, "@", "{\"pattern\": " ++ unchecked ++ "}");
        const text = try std.mem.replaceOwned(u8, a, patterned, "#:", unchecked ++ ":");
        var s = try compile(testing.allocator, testing.io, strand.json, text, .{ .unsupported_pattern = .downgrade });
        defer s.deinit();
        var passed: []const Downgrade = &.{};
        try expect.equal(want != .invalid, try s.validate(testing.io, a, strand.json, instance, .{ .downgraded = &passed }));
        // A `true` that rests on the keyword names it, and one that does not
        // names nothing.
        if (want != .invalid) try expect.equal(want == .undecided, passed.len > 0);
        // Asked for its errors, it says the same, and only an invalid instance
        // has any.
        var errors: []const Record = &.{};
        var beside: []const Downgrade = &.{};
        try expect.equal(want != .invalid, try s.validate(testing.io, a, strand.json, instance, .{ .errors = &errors, .downgraded = &beside }));
        try expect.equal(want == .invalid, errors.len > 0);
        try expect.equal(passed.len, beside.len);
    }
}

test "a downgraded patternProperties leaves unevaluatedProperties no member to refuse" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    // Beside it, and over a branch or a reference that holds it.
    for ([_][]const u8{
        "{\"patternProperties\": {\"^(a)\\\\1$\": {\"type\": \"integer\"}}, \"unevaluatedProperties\": false}",
        "{\"allOf\": [{\"patternProperties\": {\"^(a)\\\\1$\": {\"type\": \"integer\"}}}], \"unevaluatedProperties\": false}",
        "{\"$ref\": \"#/$defs/p\", \"unevaluatedProperties\": false, \"$defs\": {\"p\": {\"patternProperties\": {\"^(a)\\\\1$\": {\"type\": \"integer\"}}, \"additionalProperties\": false}}}",
    }) |text| {
        errdefer std.debug.print("schema {s}\n", .{text});
        var s = try compile(testing.allocator, testing.io, strand.json, text, .{ .unsupported_pattern = .downgrade });
        defer s.deinit();
        var passed: []const Downgrade = &.{};
        try testing.expect(try s.validate(testing.io, a, strand.json, "{\"aa\": 1}", .{ .downgraded = &passed }));
        try testing.expect(passed.len > 0);
        try testing.expectEqualStrings("patternProperties", passed[0].location[passed[0].location.len - "patternProperties".len ..]);
    }
}

test "errors and downgraded are given together" {
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"properties\": {\"a\": {\"pattern\": \"(a)\\\\1\"}, \"b\": {\"type\": \"string\"}}}", .{ .unsupported_pattern = .downgrade });
    defer s.deinit();
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const invalid = "{\"a\": \"xyz\", \"b\": 1}";
    var errors: []const Record = &.{};
    var passed: []const Downgrade = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, invalid, .{ .errors = &errors, .downgraded = &passed }));
    try expect.equal(1, errors.len);
    try testing.expectEqualStrings("/b", errors[0].instance_location);
    try expect.equal(1, passed.len);
    try testing.expectEqualStrings("urn:strand:schema#/properties/a/pattern", passed[0].location);
    // Each alone gives what it gives beside the other.
    var alone: []const Record = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, invalid, .{ .errors = &alone }));
    try expect.equal(1, alone.len);
    try testing.expectEqualStrings("/b", alone[0].instance_location);
    var through: []const Downgrade = &.{};
    try testing.expect(!try s.validate(testing.io, a, strand.json, invalid, .{ .downgraded = &through }));
    try expect.equal(1, through.len);
    // A valid instance has no errors, and still says what it did not check.
    try testing.expect(try s.validate(testing.io, a, strand.json, "{\"a\": \"xyz\", \"b\": \"c\"}", .{ .errors = &errors, .downgraded = &passed }));
    try expect.equal(0, errors.len);
    try expect.equal(1, passed.len);
}

test "a validation that fails leaves both lists empty" {
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"properties\": {\"a\": {\"pattern\": \"(a)\\\\1\"}, \"b\": {\"type\": \"string\"}}}", .{ .unsupported_pattern = .downgrade });
    defer s.deinit();
    // What the lists held before the call: another validation's.
    const earlier_records = [_]Record{.{ .instance_location = "", .keyword_location = "/type", .absolute_keyword_location = "urn:strand:schema#/type", .cause = .not, .message = "" }};
    const earlier_downgrades = [_]Downgrade{s.downgrades()[0]};
    var errors: []const Record = &earlier_records;
    var passed: []const Downgrade = &earlier_downgrades;
    {
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        // A malformed instance.
        try expect.failure(error.SyntaxError, s.validate(testing.io, state.allocator(), strand.json, "{\"a\": \"xyz\", \"b\": 1", .{ .errors = &errors, .downgraded = &passed }));
        try expect.equal(0, errors.len);
        try expect.equal(0, passed.len);
    }
    // Out of memory at each allocation in turn, those of the lists among them.
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        var failing: testing.FailingAllocator = .init(state.allocator(), .{ .fail_index = fail_index });
        errors = &earlier_records;
        passed = &earlier_downgrades;
        const verdict = s.validate(testing.io, failing.allocator(), strand.json, "{\"a\": \"xyz\", \"b\": 1}", .{ .errors = &errors, .downgraded = &passed });
        if (!failing.has_induced_failure) {
            try expect.equal(false, try verdict);
            try expect.equal(1, errors.len);
            try expect.equal(1, passed.len);
            break;
        }
        // The reader may do without an allocation it was refused.
        if (verdict) |_| continue else |_| {
            try expect.equal(0, errors.len);
            try expect.equal(0, passed.len);
        }
    }
}

test "a validation checks for cancellation once per MiB, and a cancel stops it midway" {
    const shakedown = @import("shakedown");
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"items\": {\"type\": \"string\"}}", .{});
    defer s.deinit();
    // 6 MiB of strings, as the validation counts what it reads.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.append(testing.allocator, '[');
    for (0..6 * 1024) |i| {
        if (i > 0) try text.append(testing.allocator, ',');
        try text.append(testing.allocator, '"');
        try text.appendNTimes(testing.allocator, 'x', 1022);
        try text.append(testing.allocator, '"');
    }
    try text.append(testing.allocator, ']');
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const fio = try shakedown.FaultIo.init(testing.allocator, testing.io, .{ .plan = &.{
        .{ .at = .{ .nth = .{ .call = .checkCancel, .n = 3 } }, .fault = .cancel },
    } });
    defer fio.deinit();
    try expect.failure(error.Canceled, s.validate(fio.io(), state.allocator(), strand.json, text.items, .{}));
    try expect.equal(3, fio.count(.checkCancel));
    // Uncanceled, the whole instance is read and checked six times.
    fio.reset();
    try fio.setPlan(&.{});
    try testing.expect(try s.validate(fio.io(), state.allocator(), strand.json, text.items, .{}));
    try expect.equal(6, fio.count(.checkCancel));
}

test "what no schema applies to counts as read, so a validation that passes over it is checked for cancellation" {
    const shakedown = @import("shakedown");
    // 2 MiB of strings, as the instance and as one member of it.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "{\"huge\":");
    const member = text.items.len;
    for (0..2 * 1024) |i| {
        try text.appendSlice(testing.allocator, if (i == 0) "[\"" else ",\"");
        try text.appendNTimes(testing.allocator, 'x', 1022);
        try text.append(testing.allocator, '"');
    }
    try text.appendSlice(testing.allocator, "]}");
    for ([_]struct { []const u8, []const u8 }{
        .{ "{\"type\": \"array\"}", text.items[member .. text.items.len - 1] },
        .{ "{\"properties\": {\"id\": {\"type\": \"integer\"}}}", text.items },
    }) |case| {
        errdefer std.debug.print("schema {s}\n", .{case[0]});
        var s = try compile(testing.allocator, testing.io, strand.json, case[0], .{});
        defer s.deinit();
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        const fio = try shakedown.FaultIo.init(testing.allocator, testing.io, .{ .plan = &.{
            .{ .at = .{ .nth = .{ .call = .checkCancel, .n = 1 } }, .fault = .cancel },
        } });
        defer fio.deinit();
        try expect.failure(error.Canceled, s.validate(fio.io(), state.allocator(), strand.json, case[1], .{}));
    }
}

test "integers in binary count as read, so a validation of many is checked for cancellation" {
    const shakedown = @import("shakedown");
    var s = try compile(testing.allocator, testing.io, strand.json, "{\"items\": {\"type\": \"integer\"}}", .{});
    defer s.deinit();
    // 60,000 times 2^64 - 1: 20 digits each, over a MiB together.
    const count = 60_000;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try bytes.appendSlice(testing.allocator, &.{ 0x99, count >> 8, count & 0xff });
    for (0..count) |_| try bytes.appendSlice(testing.allocator, "\x1b\xff\xff\xff\xff\xff\xff\xff\xff");
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const fio = try shakedown.FaultIo.init(testing.allocator, testing.io, .{ .plan = &.{
        .{ .at = .{ .nth = .{ .call = .checkCancel, .n = 1 } }, .fault = .cancel },
    } });
    defer fio.deinit();
    try expect.failure(error.Canceled, s.validate(fio.io(), state.allocator(), strand.cbor, bytes.items, .{}));
}

test "the digits of a power of two count as read, so a validation of many is checked for cancellation" {
    const shakedown = @import("shakedown");
    // 300 numbers of 3914 digits or more, over a MiB together, in under 4 KiB of
    // text, each its own.
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, ".{ ");
    for (0..300) |i| try text.print(testing.allocator, "0x1p{d}, ", .{13000 + i});
    try text.append(testing.allocator, '}');
    // Each streamed, and each read whole for its encoding alone.
    for ([_][]const u8{ "{\"items\": {\"type\": \"number\"}}", "{\"uniqueItems\": true}" }) |schema| {
        errdefer std.debug.print("schema {s}\n", .{schema});
        var s = try compile(testing.allocator, testing.io, strand.json, schema, .{});
        defer s.deinit();
        var state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer state.deinit();
        const fio = try shakedown.FaultIo.init(testing.allocator, testing.io, .{ .plan = &.{
            .{ .at = .{ .nth = .{ .call = .checkCancel, .n = 1 } }, .fault = .cancel },
        } });
        defer fio.deinit();
        try expect.failure(error.Canceled, s.validate(fio.io(), state.allocator(), strand.zon, text.items, .{}));
    }
}

test "the digits powers of two have past their spelling are bounded where they are held, in an instance and in a schema" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    // Three numbers of over 3900 digits each.
    const instance = ".{ 0x1p13000, 0x1p13001, 0x1p13002 }";
    for ([_][]const u8{ "{\"uniqueItems\": true}", "{\"items\": {\"not\": {\"const\": 0}}}" }) |schema| {
        errdefer std.debug.print("schema {s}\n", .{schema});
        var s = try compile(testing.allocator, testing.io, strand.json, schema, .{});
        defer s.deinit();
        try testing.expect(try s.validate(testing.io, a, strand.zon, instance, .{}));
        var small = try compile(testing.allocator, testing.io, strand.json, schema, .{ .limits = .{ .state = .fromRaw(8 * 1024) } });
        defer small.deinit();
        try testing.expect(try small.validate(testing.io, a, strand.zon, ".{ 1, 2, 3 }", .{}));
        try expect.failure(error.TooLarge, small.validate(testing.io, a, strand.zon, instance, .{}));
    }
    for ([_][]const u8{
        ".{ .@\"enum\" = .{ 0x1p13000, 0x1p13001, 0x1p13002 } }",
        ".{ .minimum = 0x1p13000, .maximum = 0x1p13002, .exclusiveMaximum = 0x1p13003 }",
    }) |schema| {
        errdefer std.debug.print("schema {s}\n", .{schema});
        var s = try compile(testing.allocator, testing.io, strand.zon, schema, .{});
        defer s.deinit();
        try testing.expect(try s.validate(testing.io, a, strand.zon, "0x1p13001", .{}));
        try expect.failure(error.TooLarge, compile(testing.allocator, testing.io, strand.zon, schema, .{ .limits = .{ .schema_bytes = .fromRaw(8 * 1024) } }));
    }
}

test "numbers by their value, past a double's precision, and patterns as ECMAScript reads them" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const Case = struct { schema: []const u8, instance: []const u8, valid: bool };
    const cases = [_]Case{
        // Numbers by value, never as doubles: 2^53 + 1 is odd, and exactly
        // 1.5 × 6004799503160662; 0.3 is exactly 3 × 0.1.
        .{ .schema = "{\"multipleOf\": 2}", .instance = "9007199254740993", .valid = false },
        .{ .schema = "{\"multipleOf\": 1.5}", .instance = "9007199254740993", .valid = true },
        .{ .schema = "{\"multipleOf\": 0.1}", .instance = "0.3", .valid = true },
        // A pattern as ECMAScript reads it, whatever its author meant by it:
        // this IPv6 pattern has no IPv4 tail.
        .{ .schema = "{\"pattern\": \"^(([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}|([0-9a-fA-F]{1,4}:){1,7}:|([0-9a-fA-F]{1,4}:){1,6}:[0-9a-fA-F]{1,4}|([0-9a-fA-F]{1,4}:){1,5}(:[0-9a-fA-F]{1,4}){1,2}|([0-9a-fA-F]{1,4}:){1,4}(:[0-9a-fA-F]{1,4}){1,3}|([0-9a-fA-F]{1,4}:){1,3}(:[0-9a-fA-F]{1,4}){1,4}|([0-9a-fA-F]{1,4}:){1,2}(:[0-9a-fA-F]{1,4}){1,5}|[0-9a-fA-F]{1,4}:((:[0-9a-fA-F]{1,4}){1,6})|:((:[0-9a-fA-F]{1,4}){1,7}|:))$\"}", .instance = "\"::ffff:192.168.0.1\"", .valid = false },
        .{ .schema = "{\"pattern\": \"^[A-Za-z0-9_-]*$\"}", .instance = "\"a\"", .valid = true },
    };
    for (cases) |c| {
        var s = try compile(testing.allocator, testing.io, strand.json, c.schema, .{});
        defer s.deinit();
        try expect.equal(c.valid, try s.validate(testing.io, a, strand.json, c.instance, .{}));
    }
    // `(?i)` is Rust's syntax, not ECMA-262's: the schema is not valid.
    try expect.failure(error.Invalid, compile(testing.allocator, testing.io, strand.json, "{\"pattern\": \"(?i)a\"}", .{}));
}
