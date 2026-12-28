//! Fuzz targets: compiling any bytes, and validating any instance against
//! any schema. Each reads to a value or a named error and nothing else:
//! no panic, no leak, and a validation gives back every slot and byte of
//! state it charged (`Schema.validate` asserts the recount). `zig build
//! test` runs them over seeded cases; `--fuzz` steers them by coverage.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const Schema = @import("Schema.zig");
const Dialect = @import("dialect.zig").Dialect;
const output = @import("output.zig");
const bundle = @import("bundle.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const gen = shakedown.gen;

/// Schemas the mutations start from: every keyword family, references,
/// dynamic anchors, patterns and formats.
const schemas = [_][]const u8{
    "{\"type\": \"object\", \"properties\": {\"a\": {\"type\": \"integer\", \"minimum\": 1}}, \"required\": [\"a\"], \"additionalProperties\": false}",
    "{\"$defs\": {\"n\": {\"items\": {\"$ref\": \"#/$defs/n\"}, \"maxItems\": 3}}, \"$ref\": \"#/$defs/n\"}",
    "{\"anyOf\": [{\"type\": \"string\", \"pattern\": \"^a+$\"}, {\"multipleOf\": 0.5}], \"not\": {\"const\": 1}}",
    "{\"if\": {\"minProperties\": 1}, \"then\": {\"unevaluatedProperties\": false, \"properties\": {\"x\": true}}, \"else\": {\"enum\": [[1, 2], null]}}",
    "{\"prefixItems\": [{\"format\": \"date\"}], \"items\": {\"uniqueItems\": true}, \"contains\": {\"type\": \"array\"}, \"minContains\": 0, \"unevaluatedItems\": false}",
    "{\"$id\": \"http://e.com/t\", \"$dynamicAnchor\": \"node\", \"properties\": {\"c\": {\"$dynamicRef\": \"#node\"}}, \"dependentSchemas\": {\"c\": {\"required\": [\"d\"]}}}",
    "{\"patternProperties\": {\"^x-\": {\"format\": \"ipv6\"}}, \"propertyNames\": {\"maxLength\": 4}, \"dependentRequired\": {\"a\": [\"b\"]}}",
    "{\"$schema\": \"http://json-schema.org/draft-07/schema#\", \"items\": [true, {\"type\": \"null\"}], \"additionalItems\": false, \"dependencies\": {\"a\": [\"b\"]}}",
    "{\"$schema\": \"https://json-schema.org/draft/2019-09/schema\", \"$recursiveAnchor\": true, \"properties\": {\"r\": {\"$recursiveRef\": \"#\"}}}",
    "{\"$schema\": \"http://json-schema.org/draft-04/schema#\", \"id\": \"http://e.com/4\", \"type\": \"integer\", \"minimum\": 1, \"exclusiveMinimum\": true}",
    "{\"oneOf\": [{\"$ref\": \"#/components/schemas/A\"}, {\"nullable\": true, \"type\": \"string\"}], \"discriminator\": {\"propertyName\": \"c\", \"mapping\": {\"d\": \"A\"}}, \"components\": {\"schemas\": {\"A\": {\"required\": [\"a\"]}}}}",
    "{\"$id\": \"http://e.com/c\", \"items\": {\"contentEncoding\": \"base64\", \"contentMediaType\": \"application/json\", \"contentSchema\": {\"$ref\": \"c\"}}}",
    "true",
};

const instances = [_][]const u8{
    "{\"a\": 1}",                    "[[1], [2, [3]], []]",          "\"aaa\"",
    "{\"x\": 1, \"y\": [1, 1.0]}",   "[\"2020-02-29\", [1, 2]]",     "{\"c\": {\"c\": 1}, \"d\": null}",
    "{\"x-1\": \"::1\", \"ab\": 2}", "[null, null, 1]",              "1e400",
    "{\"r\": {\"r\": {\"r\": {}}}}", "[\"WyJXekZkIl0=\", \"WzFd\"]",
};

test "fuzz: compiling any bytes makes a schema or a named error" {
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const s = case.source;
            var buffer: [512]u8 = undefined;
            const bytes = gen.mutated(s, &buffer, &schemas);
            const dialect = gen.enumValue(s, Dialect);
            var compiled = Schema.compile(testing.allocator, testing.io, strand.json, bytes, .{
                .dialect = dialect,
                .unknown_keywords = if (gen.boolean(s)) .report else .ignore,
                .entries = if (gen.boolean(s)) &.{} else &.{ "#/$defs/n", "#" },
                .formats = if (gen.boolean(s)) .assert else .annotate,
                .unsupported_pattern = if (gen.boolean(s)) .downgrade else .refuse,
                .limits = .{ .subschemas = gen.intRange(s, usize, 1, 64), .reference_chain = gen.intRange(s, usize, 1, 16) },
            }) catch return;
            compiled.deinit();
        }
    }.one, .{ .cases = 5000, .seed = 0xf022 });
}

test "fuzz: validating any instance against any schema gives a verdict or a named error, and gives back its state" {
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const s = case.source;
            var schema_buffer: [512]u8 = undefined;
            const schema_bytes = if (gen.boolean(s)) schemas[gen.intRange(s, usize, 0, schemas.len - 1)] else gen.mutated(s, &schema_buffer, &schemas);
            var compiled = Schema.compile(testing.allocator, testing.io, strand.json, schema_bytes, .{
                .formats = if (gen.boolean(s)) .assert else .annotate,
                .content = if (gen.boolean(s)) .assert else .annotate,
                .unsupported_pattern = .downgrade,
                .limits = .{ .frames = gen.intRange(s, usize, 1, 256), .state = .fromRaw(gen.intRange(s, usize, 0, 4096)), .errors = gen.intRange(s, usize, 0, 8), .depth = gen.intRange(s, usize, 1, 16) },
            }) catch return;
            defer compiled.deinit();
            var buffer: [512]u8 = undefined;
            const instance = gen.mutated(s, &buffer, &instances);
            var state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer state.deinit();
            const verdict = compiled.validate(testing.io, state.allocator(), strand.json, instance, .{}) catch return;
            // Parsed already, it is the same instance.
            const tree = strand.json.parseLeaky(strand.json.Value, state.allocator(), instance, .{ .limits = compiled.limits.instance(instance.len) }) catch return;
            try expect.equal(verdict, try compiled.validateValue(testing.io, state.allocator(), tree, .{}));
            // Asked for its annotations, it gives the same verdict, or meets a
            // limit, and what it gives is written.
            var annotations: []const Schema.Annotation = &.{};
            if (compiled.validate(testing.io, state.allocator(), strand.json, instance, .{ .annotations = &annotations })) |annotated| {
                try expect.equal(verdict, annotated);
                if (!annotated) try expect.equal(0, annotations.len);
                var written: std.Io.Writer.Allocating = .init(state.allocator());
                try output.write(&written.writer, testing.allocator, gen.enumValue(s, output.Format), .{ .valid = annotated, .annotations = annotations });
                // Units are nested as deep as the references they came through.
                var reading: strand.core.Limits = .sized(written.written().len);
                reading.depth = 1024;
                _ = try strand.json.parseLeaky(strand.json.Value, state.allocator(), written.written(), .{ .limits = reading });
            } else |err| switch (err) {
                error.TooLarge, error.TooManyFrames, error.TooDeep => {},
                else => return err,
            }
            // Asked for its errors, it gives the same verdict, or meets a limit.
            var errors: []const Schema.Record = &.{};
            const explained = compiled.validate(testing.io, state.allocator(), strand.json, instance, .{ .errors = &errors }) catch |err| switch (err) {
                error.TooLarge, error.TooManyFrames, error.TooDeep => return,
                else => return err,
            };
            try expect.equal(verdict, explained);
            // An invalid verdict says why, unless no record is allowed; a valid
            // one has none.
            if (compiled.limits.errors == 0) {
                try expect.equal(0, errors.len);
            } else {
                try expect.equal(explained, errors.len == 0);
            }
            try testing.expect(errors.len <= compiled.limits.errors);
        }
    }.one, .{ .cases = 5000, .seed = 0xf023 });
}

test "fuzz: any schema bundled or written with no reference is refused with a named error, or gives the verdicts it gives itself" {
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const s = case.source;
            var state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer state.deinit();
            const a = state.allocator();
            var schema_buffer: [512]u8 = undefined;
            const schema_bytes = gen.mutated(s, &schema_buffer, &schemas);
            var compiled = Schema.compile(testing.allocator, testing.io, strand.json, schema_bytes, .{ .unsupported_pattern = .downgrade }) catch return;
            defer compiled.deinit();
            const root = try strand.json.parseLeaky(strand.json.Value, a, schema_bytes, .{});
            const made = (if (gen.boolean(s)) bundle.bundle(a, testing.io, &root, .{}) else bundle.dereference(a, testing.io, &root, "#", .{})) catch return;
            var written: std.Io.Writer.Allocating = .init(a);
            try strand.json.write(&written.writer, made, .{ .gpa = a });
            var again = try Schema.compile(testing.allocator, testing.io, strand.json, written.written(), .{ .unsupported_pattern = .downgrade });
            defer again.deinit();
            var buffer: [512]u8 = undefined;
            const instance = gen.mutated(s, &buffer, &instances);
            const verdict = compiled.validate(testing.io, a, strand.json, instance, .{}) catch return;
            try expect.equal(verdict, try again.validate(testing.io, a, strand.json, instance, .{}));
        }
    }.one, .{ .cases = 5000, .seed = 0xb0d1e });
}
