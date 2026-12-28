//! The drafts a schema may be written in, and everything two of them differ
//! in: the keywords each reads, the vocabularies they belong to, which of them
//! hold subschemas, and `Rules` for the rest. The registry and the compiler ask
//! here and name no draft of their own; the evaluator knows none.
const std = @import("std");

/// The drafts a schema may be written in, and OpenAPI 3.0's schema object,
/// which is a draft of its own.
pub const Dialect = enum {
    draft4,
    draft6,
    draft7,
    draft2019_09,
    draft2020_12,
    /// The Schema Object of OpenAPI 3.0.0 to 3.0.4. No `$schema` names it: a
    /// caller chooses it. OpenAPI 3.1's schemas are 2020-12's.
    openapi3_0,

    /// The dialect a `$schema` names, with or without its empty fragment.
    pub fn fromUri(text: []const u8) ?Dialect {
        const name = if (std.mem.endsWith(u8, text, "#")) text[0 .. text.len - 1] else text;
        for (std.enums.values(Dialect)) |d| {
            const own = d.uri() orelse continue;
            if (std.mem.eql(u8, name, own)) return d;
        }
        return null;
    }

    /// Its meta-schema's URI, with no fragment; null for OpenAPI 3.0, whose
    /// schemas name none.
    pub fn uri(d: Dialect) ?[]const u8 {
        return switch (d) {
            .draft4 => "http://json-schema.org/draft-04/schema",
            .draft6 => "http://json-schema.org/draft-06/schema",
            .draft7 => "http://json-schema.org/draft-07/schema",
            .draft2019_09 => "https://json-schema.org/draft/2019-09/schema",
            .draft2020_12 => "https://json-schema.org/draft/2020-12/schema",
            .openapi3_0 => null,
        };
    }
};

/// What a draft says of a schema past which keywords it has.
pub const Rules = struct {
    /// The member that gives a schema its URI; null where nothing does.
    identifier: ?[]const u8 = "$id",
    /// An identifier may be a fragment alone, `#name`, which is an anchor, or
    /// end in one.
    fragment_identifiers: bool = false,
    /// `$ref` is read alone: its siblings, an identifier among them, are not.
    ref_alone: bool = false,
    /// How `$anchor` spells a name; null where there is none.
    anchors: ?Anchors = null,
    /// How a reference may be resolved by the way a validation came.
    searching: enum { none, recursive_anchor, dynamic_anchor } = .none,
    /// Its meta-schema's `$vocabulary` says which keywords are read.
    vocabularies: bool = false,
    /// `true` and `false` are schemas wherever a schema is; else only as
    /// `additionalProperties` and `additionalItems`.
    boolean_schemas: bool = true,
    /// What `items` holds: a schema for every item, that or a list by
    /// position, or a schema for those past `prefixItems`.
    items: enum { every, every_or_list, past_prefix } = .every_or_list,
    /// `exclusiveMinimum` and `exclusiveMaximum` are booleans, which say
    /// how `minimum` and `maximum` are read; else limits of their own.
    exclusive_flags: bool = false,
    /// `integer` is a number written with no fraction and no exponent; else
    /// any whose value is whole, `1.0` too.
    integers_by_spelling: bool = false,
    /// `type` may list several.
    type_lists: bool = true,
    /// `nullable: true` adds `null` to the `type` beside it.
    nullable: bool = false,
    /// `discriminator` chooses among the branches of a `oneOf` or an `anyOf`.
    discriminator: bool = false,
    /// An item `contains` finds valid counts as evaluated.
    contains_evaluates: bool = false,
    /// `hostname` holds a label beginning `xn--` to IDNA, and allows no other
    /// with `--` in its third and fourth places.
    hostname_a_labels: bool = true,

    pub const Anchors = enum {
        /// `[A-Za-z][-A-Za-z0-9.:_]*`
        colons,
        /// `[A-Za-z_][-A-Za-z0-9._]*`
        underscores,
    };
};

/// What `d` says of a schema.
pub fn rules(d: Dialect) Rules {
    return switch (d) {
        .draft4 => .{
            .identifier = "id",
            .fragment_identifiers = true,
            .ref_alone = true,
            .boolean_schemas = false,
            .exclusive_flags = true,
            .integers_by_spelling = true,
            .hostname_a_labels = false,
        },
        .draft6 => .{ .fragment_identifiers = true, .ref_alone = true, .hostname_a_labels = false },
        .draft7 => .{ .fragment_identifiers = true, .ref_alone = true },
        .draft2019_09 => .{ .anchors = .colons, .searching = .recursive_anchor, .vocabularies = true },
        .draft2020_12 => .{
            .anchors = .underscores,
            .searching = .dynamic_anchor,
            .vocabularies = true,
            .items = .past_prefix,
            .contains_evaluates = true,
        },
        .openapi3_0 => .{
            .identifier = null,
            .ref_alone = true,
            .boolean_schemas = false,
            .items = .every,
            .exclusive_flags = true,
            .integers_by_spelling = true,
            .type_lists = false,
            .nullable = true,
            .discriminator = true,
            .hostname_a_labels = false,
        },
    };
}

/// A vocabulary: a set of keywords a meta-schema's `$vocabulary` turns on.
/// A draft before 2019-09 has none; every one of its keywords is always read.
pub const Vocabulary = enum {
    core,
    applicator,
    /// 2020-12's own; 2019-09 keeps its two keywords in the applicator.
    unevaluated,
    validation,
    meta_data,
    /// 2020-12: `format` an annotation.
    format_annotation,
    /// 2020-12: `format` an assertion.
    format_assertion,
    /// 2019-09: `format`, an annotation unless asked.
    format,
    content,
};

pub const Vocabularies = std.EnumSet(Vocabulary);

/// The vocabulary `text` names in `d`, or null for one strand does not know.
pub fn vocabularyFromUri(d: Dialect, text: []const u8) ?Vocabulary {
    const prefix = switch (d) {
        .draft2019_09 => "https://json-schema.org/draft/2019-09/vocab/",
        .draft2020_12 => "https://json-schema.org/draft/2020-12/vocab/",
        .draft4, .draft6, .draft7, .openapi3_0 => return null,
    };
    if (!std.mem.startsWith(u8, text, prefix)) return null;
    const name = text[prefix.len..];
    const names: std.StaticStringMap(Vocabulary) = .initComptime(.{
        .{ "core", .core },                         .{ "applicator", .applicator },
        .{ "unevaluated", .unevaluated },           .{ "validation", .validation },
        .{ "meta-data", .meta_data },               .{ "format-annotation", .format_annotation },
        .{ "format-assertion", .format_assertion }, .{ "format", .format },
        .{ "content", .content },
    });
    const v = names.get(name) orelse return null;
    return if (inDialect(d, v)) v else null;
}

/// Whether `v` is one of `d`'s vocabularies.
fn inDialect(d: Dialect, v: Vocabulary) bool {
    return switch (v) {
        .core, .applicator, .validation, .meta_data, .content => rules(d).vocabularies,
        .unevaluated, .format_annotation, .format_assertion => d == .draft2020_12,
        .format => d == .draft2019_09,
    };
}

/// What `d`'s own meta-schema turns on: every vocabulary but 2020-12's
/// format assertion, and all but that for a draft that has none.
pub fn defaults(d: Dialect) Vocabularies {
    var set: Vocabularies = .empty;
    for (std.enums.values(Vocabulary)) |v| {
        if (v != .format_assertion and (!rules(d).vocabularies or inDialect(d, v))) set.insert(v);
    }
    return set;
}

/// Every keyword of the drafts, and OpenAPI 3.0's own.
pub const Keyword = enum {
    id,
    schema,
    ref,
    anchor,
    dynamic_ref,
    dynamic_anchor,
    recursive_ref,
    recursive_anchor,
    vocabulary,
    comment,
    defs,
    definitions,
    prefix_items,
    items,
    additional_items,
    contains,
    additional_properties,
    properties,
    pattern_properties,
    dependent_schemas,
    property_names,
    @"if",
    then,
    @"else",
    all_of,
    any_of,
    one_of,
    not,
    dependencies,
    unevaluated_items,
    unevaluated_properties,
    type,
    @"const",
    @"enum",
    multiple_of,
    maximum,
    exclusive_maximum,
    minimum,
    exclusive_minimum,
    max_length,
    min_length,
    pattern,
    max_items,
    min_items,
    unique_items,
    max_contains,
    min_contains,
    max_properties,
    min_properties,
    required,
    dependent_required,
    title,
    description,
    default,
    deprecated,
    read_only,
    write_only,
    examples,
    format,
    content_encoding,
    content_media_type,
    content_schema,
    /// OpenAPI 3.0's, with the four after it.
    nullable,
    discriminator,
    xml,
    external_docs,
    example,

    /// Its name in a schema; draft 04 spells `$id` `id`.
    pub fn name(k: Keyword) []const u8 {
        return names[@backingInt(k)];
    }

    const names = blk: {
        const fields = std.enums.values(Keyword);
        var out: [fields.len][]const u8 = undefined;
        for (spellings) |s| out[@backingInt(s[1])] = s[0];
        break :blk out;
    };
};

const spellings = [_]struct { []const u8, Keyword }{
    .{ "$id", .id },                                       .{ "$schema", .schema },
    .{ "$ref", .ref },                                     .{ "$anchor", .anchor },
    .{ "$dynamicRef", .dynamic_ref },                      .{ "$dynamicAnchor", .dynamic_anchor },
    .{ "$recursiveRef", .recursive_ref },                  .{ "$recursiveAnchor", .recursive_anchor },
    .{ "$vocabulary", .vocabulary },                       .{ "$comment", .comment },
    .{ "$defs", .defs },                                   .{ "definitions", .definitions },
    .{ "prefixItems", .prefix_items },                     .{ "items", .items },
    .{ "additionalItems", .additional_items },             .{ "contains", .contains },
    .{ "additionalProperties", .additional_properties },   .{ "properties", .properties },
    .{ "patternProperties", .pattern_properties },         .{ "dependentSchemas", .dependent_schemas },
    .{ "propertyNames", .property_names },                 .{ "if", .@"if" },
    .{ "then", .then },                                    .{ "else", .@"else" },
    .{ "allOf", .all_of },                                 .{ "anyOf", .any_of },
    .{ "oneOf", .one_of },                                 .{ "not", .not },
    .{ "dependencies", .dependencies },                    .{ "unevaluatedItems", .unevaluated_items },
    .{ "unevaluatedProperties", .unevaluated_properties }, .{ "type", .type },
    .{ "const", .@"const" },                               .{ "enum", .@"enum" },
    .{ "multipleOf", .multiple_of },                       .{ "maximum", .maximum },
    .{ "exclusiveMaximum", .exclusive_maximum },           .{ "minimum", .minimum },
    .{ "exclusiveMinimum", .exclusive_minimum },           .{ "maxLength", .max_length },
    .{ "minLength", .min_length },                         .{ "pattern", .pattern },
    .{ "maxItems", .max_items },                           .{ "minItems", .min_items },
    .{ "uniqueItems", .unique_items },                     .{ "maxContains", .max_contains },
    .{ "minContains", .min_contains },                     .{ "maxProperties", .max_properties },
    .{ "minProperties", .min_properties },                 .{ "required", .required },
    .{ "dependentRequired", .dependent_required },         .{ "title", .title },
    .{ "description", .description },                      .{ "default", .default },
    .{ "deprecated", .deprecated },                        .{ "readOnly", .read_only },
    .{ "writeOnly", .write_only },                         .{ "examples", .examples },
    .{ "format", .format },                                .{ "contentEncoding", .content_encoding },
    .{ "contentMediaType", .content_media_type },          .{ "contentSchema", .content_schema },
    .{ "nullable", .nullable },                            .{ "discriminator", .discriminator },
    .{ "xml", .xml },                                      .{ "externalDocs", .external_docs },
    .{ "example", .example },
};

const by_name: std.StaticStringMap(Keyword) = .initComptime(spellings);

/// The keyword `text` spells in `d` and the vocabulary it belongs to, or
/// null where `d` has no such keyword: an unknown keyword, an annotation.
pub fn keyword(d: Dialect, text: []const u8) ?struct { Keyword, Vocabulary } {
    const k = spelled(d, text) orelse return null;
    if (!has(d, k)) return null;
    return .{ k, vocabularyOf(d, k) };
}

/// Whether `text`, no keyword of `d`, has a place in its schemas all the same:
/// an extension of OpenAPI's, `x-` and a name, or `definitions` where `$defs`
/// replaced it, which the later meta-schemas still list.
pub fn hasPlace(d: Dialect, text: []const u8) bool {
    if (d == .openapi3_0) return std.mem.startsWith(u8, text, "x-");
    const k = by_name.get(text) orelse return false;
    return k == .definitions and rules(d).vocabularies;
}

/// The keyword `text` spells, in `d` where the drafts spell one differently:
/// the identifier.
fn spelled(d: Dialect, text: []const u8) ?Keyword {
    if (rules(d).identifier) |identifier| if (std.mem.eql(u8, text, identifier)) return .id;
    const k = by_name.get(text) orelse return null;
    return if (k == .id) null else k;
}

/// Whether `d` has `k`: from the draft that brought it to the last with it.
fn has(d: Dialect, k: Keyword) bool {
    if (d == .openapi3_0) return inOpenApi(k);
    const first: Dialect, const last: Dialect = switch (k) {
        .nullable, .discriminator, .xml, .external_docs, .example => return false,
        .id, .schema, .ref, .additional_properties, .properties, .pattern_properties, .items => .{ .draft4, .draft2020_12 },
        .all_of, .any_of, .one_of, .not, .type, .@"enum", .title, .description, .default, .format => .{ .draft4, .draft2020_12 },
        .multiple_of, .maximum, .exclusive_maximum, .minimum, .exclusive_minimum => .{ .draft4, .draft2020_12 },
        .max_length, .min_length, .pattern, .max_items, .min_items, .unique_items => .{ .draft4, .draft2020_12 },
        .max_properties, .min_properties, .required => .{ .draft4, .draft2020_12 },
        .additional_items => .{ .draft4, .draft2019_09 },
        .definitions, .dependencies => .{ .draft4, .draft7 },
        .contains, .property_names, .@"const", .examples => .{ .draft6, .draft2020_12 },
        .comment, .@"if", .then, .@"else", .read_only, .write_only => .{ .draft7, .draft2020_12 },
        .content_encoding, .content_media_type => .{ .draft7, .draft2020_12 },
        .anchor, .vocabulary, .defs, .dependent_schemas, .dependent_required => .{ .draft2019_09, .draft2020_12 },
        .unevaluated_items, .unevaluated_properties, .max_contains, .min_contains => .{ .draft2019_09, .draft2020_12 },
        .deprecated, .content_schema => .{ .draft2019_09, .draft2020_12 },
        .recursive_ref, .recursive_anchor => .{ .draft2019_09, .draft2019_09 },
        .dynamic_ref, .dynamic_anchor, .prefix_items => .{ .draft2020_12, .draft2020_12 },
    };
    return @backingInt(first) <= @backingInt(d) and @backingInt(d) <= @backingInt(last);
}

/// The keywords of OpenAPI 3.0.3's Schema Object.
fn inOpenApi(k: Keyword) bool {
    return switch (k) {
        .ref, .title, .multiple_of, .maximum, .exclusive_maximum, .minimum, .exclusive_minimum => true,
        .max_length, .min_length, .pattern, .max_items, .min_items, .unique_items => true,
        .max_properties, .min_properties, .required, .@"enum", .type => true,
        .all_of, .one_of, .any_of, .not, .items, .properties, .additional_properties => true,
        .description, .format, .default => true,
        .nullable, .discriminator, .read_only, .write_only, .xml, .external_docs, .example, .deprecated => true,
        else => false,
    };
}

/// The vocabulary `k` belongs to in `d`, which has it. A keyword of a draft
/// with none is given the 2019-09 vocabulary it moved to.
fn vocabularyOf(d: Dialect, k: Keyword) Vocabulary {
    return switch (k) {
        .id, .schema, .ref, .comment, .defs, .vocabulary, .anchor, .definitions => .core,
        .dynamic_ref, .dynamic_anchor, .recursive_ref, .recursive_anchor => .core,
        .prefix_items, .items, .additional_items, .contains => .applicator,
        .additional_properties, .properties, .pattern_properties, .property_names => .applicator,
        .dependencies, .dependent_schemas, .discriminator => .applicator,
        .@"if", .then, .@"else", .all_of, .any_of, .one_of, .not => .applicator,
        .unevaluated_items, .unevaluated_properties => if (d == .draft2020_12) .unevaluated else .applicator,
        .max_contains, .min_contains, .dependent_required, .nullable => .validation,
        .type, .@"const", .@"enum", .multiple_of, .maximum, .exclusive_maximum, .minimum, .exclusive_minimum => .validation,
        .max_length, .min_length, .pattern, .max_items, .min_items, .unique_items => .validation,
        .max_properties, .min_properties, .required => .validation,
        .title, .description, .default, .deprecated, .read_only, .write_only, .examples => .meta_data,
        .xml, .external_docs, .example => .meta_data,
        .format => if (d == .draft2020_12) .format_annotation else .format,
        .content_schema, .content_encoding, .content_media_type => .content,
    };
}

/// The instances `k`'s value annotates as it stands; null where it annotates
/// none. What an applicator annotates is the evaluator's to find.
pub fn annotates(k: Keyword) ?enum { any, strings } {
    return switch (k) {
        .title, .description, .default, .deprecated, .read_only, .write_only, .examples => .any,
        .format, .xml, .external_docs, .example, .discriminator => .any,
        .content_encoding, .content_media_type, .content_schema => .strings,
        else => null,
    };
}

/// How a keyword holds subschemas: the places a schema's identifiers may be.
pub const Shape = enum { one, list, map, one_or_list };

/// Where `keyword` holds subschemas in `d`, null where it holds none: an
/// `$id` inside `enum`, `const` or an unknown keyword's value identifies
/// nothing. `definitions` and `dependencies` stay schema places in the later
/// drafts, whose meta-schemas still read their values as schemas.
pub fn shape(d: Dialect, text: []const u8) ?Shape {
    const k = spelled(d, text) orelse return null;
    const kept = rules(d).vocabularies and (k == .definitions or k == .dependencies);
    if (!kept and !has(d, k)) return null;
    return switch (k) {
        .definitions, .dependencies, .properties, .pattern_properties, .defs, .dependent_schemas => .map,
        .additional_properties, .not, .@"if", .then, .@"else", .contains, .property_names => .one,
        .additional_items, .unevaluated_items, .unevaluated_properties, .content_schema => .one,
        .all_of, .any_of, .one_of, .prefix_items => .list,
        .items => if (rules(d).items == .every_or_list) .one_or_list else .one,
        else => null,
    };
}

const testing = std.testing;
const expect = @import("shakedown").expect;

test "a dialect is named by its meta-schema's URI, with or without the empty fragment" {
    try expect.equal(Dialect.draft7, Dialect.fromUri("http://json-schema.org/draft-07/schema#").?);
    try expect.equal(Dialect.draft7, Dialect.fromUri("http://json-schema.org/draft-07/schema").?);
    try expect.equal(Dialect.draft2020_12, Dialect.fromUri("https://json-schema.org/draft/2020-12/schema").?);
    try expect.equal(Dialect.draft2019_09, Dialect.fromUri("https://json-schema.org/draft/2019-09/schema#").?);
    try expect.equal(Dialect.draft4, Dialect.fromUri("http://json-schema.org/draft-04/schema#").?);
    try expect.equal(Dialect.draft6, Dialect.fromUri("http://json-schema.org/draft-06/schema").?);
    try testing.expect(Dialect.fromUri("http://json-schema.org/draft-03/schema#") == null);
    try testing.expect(Dialect.openapi3_0.uri() == null);
}

test "each draft's keywords, and the vocabularies they belong to" {
    try testing.expect(keyword(.draft7, "$defs") == null);
    try expect.equal(Keyword.definitions, keyword(.draft7, "definitions").?[0]);
    try testing.expect(keyword(.draft2020_12, "definitions") == null);
    try testing.expect(keyword(.draft2020_12, "additionalItems") == null);
    try expect.equal(Vocabulary.unevaluated, keyword(.draft2020_12, "unevaluatedItems").?[1]);
    try expect.equal(Vocabulary.applicator, keyword(.draft2019_09, "unevaluatedItems").?[1]);
    try testing.expect(keyword(.draft2019_09, "$dynamicRef") == null);
    try testing.expect(keyword(.draft2020_12, "$recursiveRef") == null);
    try expect.equal(Vocabulary.format_annotation, keyword(.draft2020_12, "format").?[1]);
    try testing.expect(keyword(.draft2020_12, "x-unknown") == null);
    // Every keyword spelled once, and named back as spelled.
    for (spellings) |s| try testing.expectEqualStrings(s[0], s[1].name());
    try expect.equal(std.enums.values(Keyword).len, spellings.len);
}

test "each earlier draft's keywords, as its specification lists them" {
    // draft-06's release notes: what it added to draft-04.
    for ([_][]const u8{ "const", "contains", "propertyNames", "examples", "$id" }) |added| {
        try testing.expect(keyword(.draft4, added) == null);
        try testing.expect(keyword(.draft6, added) != null);
    }
    // draft-07's: what it added to draft-06.
    for ([_][]const u8{ "if", "then", "else", "$comment", "readOnly", "writeOnly", "contentEncoding", "contentMediaType" }) |added| {
        try testing.expect(keyword(.draft6, added) == null);
        try testing.expect(keyword(.draft7, added) != null);
    }
    try expect.equal(Keyword.id, keyword(.draft4, "id").?[0]);
    try testing.expect(keyword(.draft7, "id") == null);
    try testing.expect(shape(.draft4, "contains") == null and shape(.draft4, "definitions").? == .map);
    // OpenAPI 3.0.3's Schema Object: what it takes from JSON Schema and what
    // it adds.
    for ([_][]const u8{ "nullable", "discriminator", "xml", "externalDocs", "example", "deprecated", "readOnly", "items" }) |own|
        try testing.expect(keyword(.openapi3_0, own) != null);
    for ([_][]const u8{ "patternProperties", "const", "$id", "id", "definitions", "additionalItems", "examples", "dependencies" }) |lacking| {
        try testing.expect(keyword(.openapi3_0, lacking) == null);
        try testing.expect(shape(.openapi3_0, lacking) == null);
    }
    try testing.expect(keyword(.draft2020_12, "nullable") == null);
}

test "vocabularies: each draft's URIs, and what its own meta-schema turns on" {
    try expect.equal(Vocabulary.validation, vocabularyFromUri(.draft2020_12, "https://json-schema.org/draft/2020-12/vocab/validation").?);
    try expect.equal(Vocabulary.format, vocabularyFromUri(.draft2019_09, "https://json-schema.org/draft/2019-09/vocab/format").?);
    try testing.expect(vocabularyFromUri(.draft2019_09, "https://json-schema.org/draft/2019-09/vocab/unevaluated") == null);
    try testing.expect(vocabularyFromUri(.draft2020_12, "https://json-schema.org/draft/2020-12/vocab/format") == null);
    try testing.expect(vocabularyFromUri(.draft2020_12, "http://example.com/vocab/custom") == null);
    try testing.expect(!defaults(.draft2020_12).contains(.format_assertion));
    try testing.expect(defaults(.draft2020_12).contains(.unevaluated));
    try testing.expect(!defaults(.draft2019_09).contains(.unevaluated));
}
