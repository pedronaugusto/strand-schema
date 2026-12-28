//! A compiled schema: every subschema a node, every keyword an instruction
//! with its operands resolved: a reference to the node it names, `enum` and
//! `const` to canonical encodings, numbers to exact decimals. A node's
//! instructions run cheapest first, so a failing check is met before the
//! work beneath it.
const Program = @This();
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Decimal = @import("Decimal.zig");
const Location = @import("Location.zig");
const dialect = @import("dialect.zig");
const spectra = @import("spectra");
const formats = @import("formats.zig");
const custom = @import("custom.zig");
const content = @import("content.zig");

/// A node of one program: positions only, branded so they are no other
/// integer.
pub const Node = aegis.handle.Index(Program, u32);

nodes: []const NodeInfo,
instructions: []const Instruction,
/// The node a validation starts at where it names none.
root: Node,
/// The starts asked for (`Options.entries`), in their order; `root` is the
/// first of them.
entries: []const Entry = &.{},
/// Each `$dynamicAnchor` (2020-12), by the resource it is in and its name:
/// where a searching `$dynamicRef` may land.
dynamic_anchors: []const DynamicAnchor = &.{},
/// Each resource root marked `$recursiveAnchor: true` (2019-09).
recursive_roots: []const RecursiveRoot = &.{},

/// Keywords left unchecked because spectra cannot run their pattern in
/// linear time (`unsupported_pattern = .downgrade`).
downgrades: []const Downgrade = &.{},
/// What a compiled schema says that nothing reads (`Options.unknown_keywords
/// = .report`), in the order of their locations.
unknown: []const Unknown = &.{},

/// A keyword left unchecked: its absolute location, and the construct
/// spectra named.
pub const Downgrade = struct { location: []const u8, construct: []const u8 };

/// A member of a schema that is no keyword of its draft, nor of the
/// vocabularies its meta-schema turns on, or a `format` with no recognizer.
pub const Unknown = struct {
    /// Its absolute location.
    location: []const u8,
    /// The member's name, or the format's.
    name: []const u8,
    kind: enum { keyword, format },
};

/// A start, by the reference it was asked for with.
pub const Entry = struct { reference: []const u8, node: Node };

pub const DynamicAnchor = struct { base: []const u8, name: []const u8, node: Node };
pub const RecursiveRoot = struct { base: []const u8, node: Node };

pub const NodeInfo = struct {
    /// `true` and `false` decide alone; a schema object runs its
    /// instructions.
    verdict: enum { any, none, keywords },
    /// Its instructions: `instructions[first..][0..count]`.
    first: u32 = 0,
    count: u32 = 0,
    /// The schema it was compiled from, in the program's own documents.
    source: *const strand.json.Value,
    /// Where it sits in its resource: with `base`, its absolute location.
    place: *const Location.Place,
    /// The base URI of the resource it is in: entering it adds the resource
    /// to the dynamic scope a `$dynamicRef` searches.
    base: []const u8,
    /// The member names its keywords mention.
    names: Names = .empty,
    /// How many of them `seen` numbers.
    seen: u32 = 0,
    /// The members that annotate a value it is valid against as they stand,
    /// unknown ones among them, in the schema's order.
    annotations: []const Annotation = &.{},
};

/// A keyword whose value is an annotation.
pub const Annotation = struct {
    /// Its name as a JSON Pointer's token.
    keyword: []const u8,
    value: *const strand.json.Value,
    /// It annotates strings only.
    of_strings: bool = false,
};

/// A node's member names, each once, by hash: a member is looked up in time
/// that does not depend on how many there are.
pub const Names = std.StringHashMapUnmanaged(Name);
pub const Name = struct {
    /// Its number among those an object is searched for (`required`'s,
    /// `dependentRequired`'s keys and lists, `dependentSchemas`' keys).
    seen: ?u32 = null,
    /// Its schema in `properties`.
    property: ?Node = null,
};

pub const Instruction = struct {
    /// The keyword it was compiled from; null for one of the caller's.
    keyword: ?dialect.Keyword,
    /// The keyword's value in the schema, what a failure reports of it.
    value: *const strand.json.Value,
    op: Op,

    /// The keyword's name, as a keyword location has it.
    pub fn name(i: Instruction) []const u8 {
        return if (i.keyword) |k| k.name() else i.op.own_keyword.token;
    }
};

/// A keyword of the caller's in a schema, and its name as a JSON Pointer's
/// token.
pub const OwnKeyword = struct { of: *const custom.Keyword, token: []const u8 };

/// JSON's types as `type` names them; `integer` is a number with no
/// fractional part, or in draft 04 and OpenAPI 3.0 one written with none.
pub const Type = enum { null, boolean, object, array, number, string, integer };
pub const Types = std.EnumSet(Type);

pub const Property = struct { name: []const u8, node: Node };
/// A `patternProperties` entry: its pattern as written, compiled, and its
/// subschema.
pub const PatternProperty = struct { source: []const u8, pattern: *const spectra.Regex, node: Node };
pub const Dependency = struct { name: []const u8, required: []const []const u8 };

/// `oneOf` or `anyOf` beside OpenAPI's `discriminator`: an object is what the
/// branch that `property`'s value names makes of it, and any other value what
/// the branches together do.
pub const Discriminated = struct {
    of: enum { any, one },
    nodes: []const Node,
    property: []const u8,
    /// Each value that names a branch, and the branch's position.
    choices: std.StringHashMapUnmanaged(u32),
};

/// What a string is held to as a document (`Options.content = .assert`), in
/// the order it is asked: that it is in the encoding, that what that decodes to
/// is JSON, and that the document is valid.
pub const Content = struct {
    encoding: ?struct { of: content.Encoding, name: []const u8 },
    /// `contentMediaType`, where it is one JSON has.
    media_type: ?[]const u8,
    /// `contentSchema`, only beside a `media_type`.
    schema: ?Node,
};

pub const Op = union(enum) {
    type: Types,
    /// `type` where `integer` is a number written with no fraction and no
    /// exponent, whatever its value (draft 04, OpenAPI 3.0).
    written_type: Types,
    /// The canonical encoding the value must have.
    @"const": []const u8,
    /// The canonical encodings, one of which the value must have.
    @"enum": []const []const u8,
    minimum: Decimal,
    exclusive_minimum: Decimal,
    maximum: Decimal,
    exclusive_maximum: Decimal,
    /// Positive.
    multiple_of: Decimal,
    /// Lengths in code points; a bound past `u64` saturates, since no
    /// instance reaches it.
    min_length: u64,
    max_length: u64,
    /// An ECMAScript pattern, found anywhere in the string.
    pattern: *const spectra.Regex,
    /// A `pattern` left unchecked, by its index in `downgrades`: whether a
    /// string matches it is undecided.
    unchecked_pattern: u32,
    /// A format asserted: by `Options.formats = .assert`, or a meta-schema
    /// turning on 2020-12's format-assertion vocabulary.
    format: formats.Kind,
    /// A format of the caller's, always asserted.
    own_format: *const custom.Format,
    content: Content,
    /// A keyword of the caller's, asked with the value read whole.
    own_keyword: OwnKeyword,
    min_items: u64,
    max_items: u64,
    unique_items,
    /// Items by position: 2020-12's `prefixItems`, the earlier drafts'
    /// array `items`.
    prefix_items: []const Node,
    /// Every item from position `from` on: 2020-12's `items` (from the
    /// length of `prefixItems`), an earlier draft's schema `items` (from 0)
    /// or `additionalItems` (from the length of `items`).
    items: struct { from: u64, node: Node },
    /// At least `min` and at most `max` items valid against `node`;
    /// `evaluates` where the items it matches count as evaluated for
    /// `unevaluatedItems` (2020-12).
    contains: struct { node: Node, min: u64, max: ?u64, evaluates: bool = false },
    min_properties: u64,
    max_properties: u64,
    required: []const []const u8,
    properties: []const Property,
    pattern_properties: []const PatternProperty,
    /// A `patternProperties` left unchecked, or an `additionalProperties`
    /// beside one, by its index in `downgrades`: which members it applies to
    /// is not known, so an object with any is undecided and each of them may
    /// have been evaluated.
    unchecked_members: u32,
    /// Every member neither its sibling `properties` names (`NodeInfo.names`)
    /// nor `patterns`, its sibling `patternProperties`', match.
    additional_properties: struct { node: Node, patterns: []const *const spectra.Regex },
    property_names: Node,
    dependent_required: []const Dependency,
    dependent_schemas: []const Property,
    all_of: []const Node,
    any_of: []const Node,
    one_of: []const Node,
    discriminated: Discriminated,
    not: Node,
    /// `if`, and `then` or `else` by its outcome; `if` alone is still
    /// evaluated for what it annotates.
    conditional: struct { @"if": Node, then: ?Node, @"else": ?Node },
    ref: Node,
    /// 2020-12: the anchor's name the dynamic scope is searched for, and the
    /// node the reference names statically, used when the search finds
    /// none or the static target is no dynamic anchor.
    dynamic_ref: struct { node: Node, anchor: ?[]const u8 },
    /// 2019-09: the node `$recursiveRef` names statically; the dynamic
    /// scope's outermost `$recursiveAnchor` replaces it when that node has
    /// one.
    recursive_ref: struct { node: Node, anchored: bool },
    unevaluated_items: Node,
    unevaluated_properties: Node,

    /// The order a node runs its instructions in: what decides from the
    /// value alone first, then what counts, then what descends, and last
    /// what depends on what its siblings evaluated.
    pub fn cost(op: Op) u8 {
        return switch (op) {
            .type, .written_type => 0,
            .minimum, .exclusive_minimum, .maximum, .exclusive_maximum, .min_length, .max_length => 1,
            .min_items, .max_items, .min_properties, .max_properties, .required, .dependent_required => 1,
            .@"const", .@"enum", .multiple_of => 2,
            .format, .own_format, .pattern, .unchecked_pattern => 3,
            .unique_items => 4,
            .prefix_items, .items, .contains, .properties, .pattern_properties, .unchecked_members, .additional_properties, .property_names => 5,
            .ref, .dynamic_ref, .recursive_ref => 6,
            .all_of, .any_of, .one_of, .discriminated, .not, .conditional, .dependent_schemas => 7,
            .content, .own_keyword => 8,
            .unevaluated_items, .unevaluated_properties => 9,
        };
    }

    /// The nodes it applies at the same instance location as its own, which
    /// a reference cycle runs through without reading any of the instance.
    pub fn inPlace(op: Op, out: *std.ArrayList(Node), gpa: std.mem.Allocator) error{OutOfMemory}!void {
        switch (op) {
            .ref => |n| try out.append(gpa, n),
            .dynamic_ref => |d| try out.append(gpa, d.node),
            .recursive_ref => |r| try out.append(gpa, r.node),
            .all_of, .any_of, .one_of => |nodes| try out.appendSlice(gpa, nodes),
            .discriminated => |d| try out.appendSlice(gpa, d.nodes),
            .not => |n| try out.append(gpa, n),
            .conditional => |c| {
                try out.append(gpa, c.@"if");
                if (c.then) |n| try out.append(gpa, n);
                if (c.@"else") |n| try out.append(gpa, n);
            },
            .dependent_schemas => |list| for (list) |p| try out.append(gpa, p.node),
            else => {},
        }
    }
};

/// `n`'s record.
pub fn node(p: *const Program, n: Node) *const NodeInfo {
    return n.get(p.nodes) catch aegis.assert.never("a node is the program's own");
}

/// `n`'s instructions, in the order they run.
pub fn instructionsOf(p: *const Program, n: Node) []const Instruction {
    const info = p.node(n);
    return p.instructions[info.first..][0..info.count];
}

test "an op's cost puts what depends on its siblings last" {
    const n: Node = @fromBackingInt(0);
    try std.testing.expect(Op.cost(.{ .type = .empty }) < Op.cost(.{ .properties = &.{} }));
    try std.testing.expect(Op.cost(.{ .all_of = &.{} }) < Op.cost(.{ .unevaluated_properties = n }));
    try std.testing.expect(Op.cost(.{ .required = &.{} }) < Op.cost(.{ .ref = n }));
}
