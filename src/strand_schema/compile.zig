//! Compiling a schema into a `Program`. The registry reads every document and
//! gives each subschema its base URI and dialect; the compiler turns each
//! subschema it reaches into a node, by a worklist and never by recursion,
//! each keyword into an instruction as its draft and its meta-schema's
//! vocabularies read it. Then it refuses what evaluation could not finish: a
//! cycle of references that applies a schema again where it already is,
//! reading none of the instance, is `ReferenceCycle`, and a chain of such
//! applications longer than `Limits.reference_chain` is `TooLarge`.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Limits = @import("Limits.zig");
const Decimal = @import("Decimal.zig");
const Loader = @import("Loader.zig");
const Location = @import("Location.zig");
const canonical = @import("canonical.zig");
const dialect = @import("dialect.zig");
const registry = @import("registry.zig");
const Program = @import("Program.zig");
const formats = @import("formats.zig");
const custom = @import("custom.zig");
const content = @import("content.zig");
const spectra = @import("spectra");

const Value = strand.json.Value;
const Member = strand.core.Pair([]const u8, Value);
const Node = Program.Node;
const Op = Program.Op;
const Keyword = dialect.Keyword;
const Dialect = dialect.Dialect;
const Registry = registry.Registry;
const Scope = registry.Scope;

pub const Options = struct {
    /// The draft of a document with no `$schema`: 2020-12 when null. OpenAPI
    /// 3.0's schemas name none, so only this chooses it.
    dialect: ?Dialect = null,
    /// Where remote documents come from; null refuses a reference to one.
    loader: ?*Loader = null,
    /// The URI the document was read from, its base when it has no `$id`.
    retrieval: ?[]const u8 = null,
    /// Where validations may start, as references resolved against the
    /// document's base: `#/components/schemas/Pet`, `#anchor`, a document's
    /// URI, `#` for the document itself. Each is compiled with what it reaches,
    /// and nothing else is: where any is given the document is itself read as a
    /// schema only if `#` is among them. `Schema.entry` finds one again.
    entries: []const []const u8 = &.{},
    limits: Limits = .{},
    /// Where a schema failed to compile, and why.
    diagnostics: ?*Diagnostics = null,
    /// `format` an annotation, as 2019-09 and 2020-12 have it by default, or
    /// asserted, each format by its strict recognizer.
    formats: enum { annotate, assert } = .annotate,
    /// Formats of the caller's own, each asserted wherever it is named,
    /// whatever `formats` says; the first of two with one name is the one.
    /// The schema keeps the pointers.
    own_formats: []const *const custom.Format = &.{},
    /// Keywords of the caller's own, each asserted in the schemas that have it;
    /// the first of two with one name is the one. An instance's value a schema
    /// with one applies to is read whole, as `const` reads it. The schema keeps
    /// the pointers.
    own_keywords: []const *const custom.Keyword = &.{},
    /// `contentEncoding`, `contentMediaType` and `contentSchema` annotations, as
    /// every draft has them, or asserted: a string is decoded from one of RFC
    /// 4648's encodings, is JSON where the media type says so, and the document
    /// it holds is valid against `contentSchema`. An encoding or a media type
    /// strand does not know stays an annotation, and so does a media type under
    /// such an encoding.
    content: enum { annotate, assert } = .annotate,
    /// A member of a schema that means nothing in its draft is an annotation,
    /// as every draft has it, and more often a misspelled keyword: `.report`
    /// lists each in `Program.unknown`, but the caller's own, and each `format`
    /// strand has no recognizer of. A schema nothing reaches is not compiled, nor listed.
    unknown_keywords: enum { ignore, report } = .ignore,
    /// A `pattern` or `patternProperties` spectra cannot run in linear time
    /// (a backreference, a lookbehind, a nested lookaround): refused with
    /// `UnsupportedPattern`, or left unchecked and listed in
    /// `Program.downgrades`. A validation is then `false` only for an instance
    /// that is invalid whatever they say, in `not`, `oneOf`, `if` and
    /// `contains` too, and names those its `true` rests on. Never run slowly.
    unsupported_pattern: enum { refuse, downgrade } = .refuse,
};

pub const Error = error{
    OutOfMemory,
    /// Not a schema its draft allows: a keyword's value of the wrong kind,
    /// a malformed reference or identifier, a document that is not JSON.
    Invalid,
    /// A value JSON has none of. A NaN or an infinity: a keyword's, or any
    /// in a ZON, CBOR or MessagePack document. Anywhere in a document: bytes,
    /// a key that is no text, and a value under a tag, CBOR's or one YAML's
    /// core schema lacks.
    UnsupportedValue,
    /// A `$schema` naming a meta-schema strand neither has nor can load.
    UnknownDialect,
    /// A meta-schema requiring a vocabulary strand does not know.
    UnsupportedVocabulary,
    /// A reference to no schema.
    UnresolvedReference,
    /// References that apply a schema again where it already is.
    ReferenceCycle,
    /// A pattern spectra cannot run in linear time, under `.refuse`.
    UnsupportedPattern,
    /// Past one of `Limits`' bounds on a schema.
    TooLarge,
} || Loader.LoadError;

/// Where compiling stopped: the absolute location of the keyword (its
/// resource's URI and the JSON Pointer to it), or the URI of a document that
/// was not read, cut to fit, and what was wrong there.
pub const Diagnostics = struct {
    what: []const u8 = "",
    buffer: [512]u8 = undefined,
    len: usize = 0,

    pub fn location(d: *const Diagnostics) []const u8 {
        return d.buffer[0..d.len];
    }

    /// Says that `what` is wrong at the location `parts` make, cut to fit.
    pub fn set(d: *Diagnostics, what: []const u8, parts: []const []const u8) void {
        d.what = what;
        d.len = 0;
        for (parts) |part| {
            const n = @min(part.len, d.buffer.len - d.len);
            @memcpy(d.buffer[d.len..][0..n], part[0..n]);
            d.len += n;
        }
    }
};

/// The program compiled from `root`, read from `options.retrieval`, its
/// documents and the program's memory on `arena`. With no `root` there is
/// what `options.entries` names, at least one, from the loader.
pub fn compile(arena: std.mem.Allocator, io: std.Io, root: ?*const Value, options: Options) Error!Program {
    var r: Registry = .init(arena, io, options.loader, options.limits);
    r.own_keywords = options.own_keywords;
    var c: Compiler = .{ .arena = arena, .registry = &r, .limits = options.limits, .options = options };
    return c.run(root, options) catch |err| {
        if (options.diagnostics) |d| c.diagnose(d, err);
        return err;
    };
}

/// `err`, which the document met before a schema in it was read, with
/// `options.diagnostics` naming the document.
pub fn refuse(options: Options, err: Error) Error {
    if (options.diagnostics) |d| d.set(if (err == error.Invalid) "not a document its format reads" else reason(err), &.{options.retrieval orelse registry.default_base});
    return err;
}

/// What `err` says is wrong, in a few words.
pub fn reason(err: Error) []const u8 {
    return switch (err) {
        error.Invalid => "not a schema its draft allows",
        error.UnsupportedValue => "a value JSON has none of: a NaN or an infinity, bytes, a key that is no text, or a value under a tag",
        error.UnknownDialect => "a $schema naming no meta-schema strand has or can load",
        error.UnsupportedVocabulary => "a required vocabulary strand does not know",
        error.UnresolvedReference => "a reference to no schema",
        error.ReferenceCycle => "references that apply a schema again where it already is",
        error.UnsupportedPattern => "a pattern spectra cannot run in linear time",
        error.TooLarge => "past a limit",
        error.OutOfMemory => "out of memory",
        else => "the loader failed",
    };
}

const Compiler = struct {
    arena: std.mem.Allocator,
    registry: *Registry,
    limits: Limits,
    options: Options,
    /// Keywords left unchecked, for `Program.downgrades`.
    downgrades: std.ArrayList(Program.Downgrade) = .empty,
    /// What nothing reads, for `Program.unknown`.
    unknown: std.ArrayList(Program.Unknown) = .empty,
    /// Each pattern compiled, by its text: one written twice is run by one.
    patterns: std.StringHashMapUnmanaged(*const spectra.Regex) = .empty,
    /// The construct spectra refused, for a diagnostic.
    refused: []const u8 = "",
    nodes: std.ArrayList(Program.NodeInfo) = .empty,
    instructions: std.ArrayList(Program.Instruction) = .empty,
    /// Each schema compiled, its node.
    memo: std.AutoHashMapUnmanaged(*const Value, Node) = .empty,
    /// Where each node's schema sits.
    scopes: std.ArrayList(Scope) = .empty,
    /// Nodes whose instructions are still to be compiled.
    queue: std.ArrayList(Node) = .empty,
    /// The anchor names `$dynamicRef`s search for.
    dynamic_names: std.array_hash_map.String(void) = .empty,
    /// Whether a `$recursiveRef` searches.
    recursive: bool = false,
    /// What is being compiled, for a diagnostic.
    at: ?*const Value = null,
    keyword: ?Keyword = null,
    /// The same for a keyword of the caller's.
    own_keyword: ?[]const u8 = null,
    /// What its draft says of it.
    rules: dialect.Rules = .{},
    /// The node a cycle or a chain was found at.
    culprit: ?Node = null,
    /// Bytes the program holds past the documents' own: the digits its
    /// numbers have past their spelling, and the locations it names.
    held: usize = 0,

    fn run(c: *Compiler, root: ?*const Value, options: Options) Error!Program {
        const entries = try c.starts(root, options);
        try c.drain();
        // The schemas a dynamic search may land on, each compiled.
        while (true) {
            const before = c.nodes.items.len;
            try c.dynamicCandidates();
            try c.drain();
            if (c.nodes.items.len == before) break;
        }
        var dynamic: std.ArrayList(Program.DynamicAnchor) = .empty;
        var recursive: std.ArrayList(Program.RecursiveRoot) = .empty;
        var anchors = c.registry.anchors.iterator();
        while (anchors.next()) |entry| {
            if (!entry.value_ptr.dynamic) continue;
            const n = c.memo.get(entry.value_ptr.value) orelse continue;
            try dynamic.append(c.arena, .{ .base = entry.key_ptr.base, .name = entry.key_ptr.name, .node = n });
        }
        for (c.scopes.items, 0..) |scope, i| {
            if (scope.recursive_anchor) try recursive.append(c.arena, .{ .base = scope.base, .node = c.nodeAt(i) });
        }
        try c.checkCycles(dynamic.items, recursive.items);
        std.sort.block(Program.Unknown, c.unknown.items, {}, earlier);
        return .{ .unknown = c.unknown.items, .nodes = c.nodes.items, .instructions = c.instructions.items, .root = entries[0].node, .entries = if (options.entries.len > 0) entries else &.{}, .dynamic_anchors = dynamic.items, .recursive_roots = recursive.items, .downgrades = c.downgrades.items };
    }

    /// The nodes validations may start at, the first where none is chosen:
    /// `root` where the options name no other.
    fn starts(c: *Compiler, root: ?*const Value, options: Options) Error![]const Program.Entry {
        const d = options.dialect orelse .draft2020_12;
        const document: ?registry.Target = if (root) |r| try c.registry.add(options.retrieval, r, d) else null;
        const out = try c.arena.alloc(Program.Entry, @max(1, options.entries.len));
        if (options.entries.len == 0) {
            out[0] = .{ .reference = "", .node = try c.applied(document orelse return error.UnresolvedReference) };
            return out;
        }
        const base = if (document) |t| t.scope.base else options.retrieval orelse registry.default_base;
        const read_as = if (document) |t| t.scope.dialect else d;
        for (options.entries, out) |reference_text, *entry| {
            const target = try c.registry.lookup(base, reference_text, read_as);
            entry.* = .{ .reference = try c.arena.dupe(u8, reference_text), .node = try c.applied(target) };
        }
        return out;
    }

    /// The node at position `i` among those made so far.
    fn nodeAt(c: *const Compiler, i: usize) Node {
        return Node.from(@intCast(i), c.nodes.items.len) catch aegis.assert.never("a position among the nodes made is a node");
    }

    fn drain(c: *Compiler) Error!void {
        while (c.queue.pop()) |n| try c.compileNode(n);
    }

    /// The node for `value`, a schema the registry read, made and queued the
    /// first time.
    fn nodeFor(c: *Compiler, value: *const Value) Error!Node {
        if (c.memo.get(value)) |n| return n;
        if (c.nodes.items.len >= c.limits.subschemas) return error.TooLarge;
        const at = c.nodes.items.len;
        const scope = c.registry.targetOf(value).scope;
        try c.nodes.append(c.arena, .{ .verdict = .keywords, .source = value, .base = scope.base, .place = scope.place });
        const n = c.nodeAt(at);
        try c.scopes.append(c.arena, scope);
        try c.memo.put(c.arena, value, n);
        try c.queue.append(c.arena, n);
        return n;
    }

    fn compileNode(c: *Compiler, n: Node) Error!void {
        const info = &c.nodes.items[n.raw()];
        const scope = c.scopes.items[n.raw()];
        const source = info.source;
        c.at = source;
        c.keyword = null;
        const members = switch (source.*) {
            .boolean => |b| {
                info.verdict = if (b) .any else .none;
                return;
            },
            .object => |m| m,
            else => return error.Invalid,
        };
        var present: std.EnumArray(Keyword, ?*const Value) = .initFill(null);
        c.rules = dialect.rules(scope.dialect);
        const hiding = c.rules.ref_alone and member(members, "$ref") != null;
        var ops: std.ArrayList(Program.Instruction) = .empty;
        var annotations: std.ArrayList(Program.Annotation) = .empty;
        for (members) |*m| {
            const k, const vocabulary = dialect.keyword(scope.dialect, m.key) orelse {
                if (c.ownKeyword(scope, m.key)) |own| {
                    if (!hiding) try c.ownInstruction(&ops, own, &m.value);
                } else if (!dialect.hasPlace(scope.dialect, m.key)) try c.unread(m.key, .keyword);
                // An unknown keyword is an annotation; `definitions` kept by a
                // later draft holds schemas and is none.
                if (!hiding and dialect.shape(scope.dialect, m.key) == null)
                    try annotations.append(c.arena, .{ .keyword = try c.token(m.key), .value = &m.value });
                continue;
            };
            if (hiding and k != .ref) continue;
            // `format` belongs to 2020-12's format-annotation and
            // format-assertion vocabularies both.
            const enabled = scope.vocabularies.contains(vocabulary) or (k == .format and scope.vocabularies.contains(.format_assertion));
            if (vocabulary != .core and !enabled) {
                try c.unread(m.key, .keyword);
                try annotations.append(c.arena, .{ .keyword = k.name(), .value = &m.value });
                continue;
            }
            present.set(k, &m.value);
            const of = dialect.annotates(k) orelse continue;
            // Without a media type there is no document to hold to it.
            if (k == .content_schema and member(members, "contentMediaType") == null) continue;
            // Beside either it chooses the branch, and asserts.
            if (k == .discriminator and (member(members, "oneOf") != null or member(members, "anyOf") != null)) continue;
            try annotations.append(c.arena, .{ .keyword = k.name(), .value = &m.value, .of_strings = of == .strings });
        }
        try c.keywords(&present, scope, &ops);
        std.sort.insertion(Program.Instruction, ops.items, {}, cheaper);
        var names: Program.Names = .empty;
        var seen: u32 = 0;
        for (ops.items) |ins| switch (ins.op) {
            .properties => |list| for (list) |p| {
                (try c.nameIn(&names, p.name)).property = p.node;
            },
            .required => |list| for (list) |name| try c.search(&names, &seen, name),
            .dependent_required => |deps| for (deps) |dep| {
                try c.search(&names, &seen, dep.name);
                for (dep.required) |name| try c.search(&names, &seen, name);
            },
            .dependent_schemas => |deps| for (deps) |dep| try c.search(&names, &seen, dep.name),
            else => {},
        };
        // Compiling the keywords made nodes, which may have moved the list.
        const done = &c.nodes.items[n.raw()];
        done.first = @intCast(c.instructions.items.len);
        done.count = @intCast(ops.items.len);
        done.names = names;
        done.seen = seen;
        done.annotations = annotations.items;
        try c.instructions.appendSlice(c.arena, ops.items);
    }

    /// The keyword of the caller's that `name` is in `scope`.
    fn ownKeyword(c: *const Compiler, scope: Scope, name: []const u8) ?*const custom.Keyword {
        for (c.options.own_keywords) |own| {
            if (!std.mem.eql(u8, own.name, name)) continue;
            const vocabulary = own.vocabulary orelse return own;
            for (scope.own_vocabularies) |on| if (std.mem.eql(u8, on, vocabulary)) return own;
        }
        return null;
    }

    fn ownInstruction(c: *Compiler, ops: *std.ArrayList(Program.Instruction), own: *const custom.Keyword, v: *const Value) Error!void {
        const name = try c.token(own.name);
        if (!own.vtable.accept(own, v)) {
            c.own_keyword = name;
            return error.Invalid;
        }
        try ops.append(c.arena, .{ .keyword = null, .value = v, .op = .{ .own_keyword = .{ .of = own, .token = name } } });
    }

    /// `name` as a JSON Pointer's token.
    fn token(c: *Compiler, name: []const u8) Error![]const u8 {
        if (std.mem.findAny(u8, name, "~/") == null) return name;
        var escaped: std.Io.Writer.Allocating = .init(c.arena);
        Location.writeToken(&escaped.writer, name) catch return error.OutOfMemory;
        try c.hold(escaped.written().len);
        return escaped.written();
    }

    /// `name`'s entry in `names`, made the first time.
    fn nameIn(c: *Compiler, names: *Program.Names, name: []const u8) error{OutOfMemory}!*Program.Name {
        const entry = try names.getOrPut(c.arena, name);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        return entry.value_ptr;
    }

    /// Numbers `name` among those an object is searched for.
    fn search(c: *Compiler, names: *Program.Names, seen: *u32, name: []const u8) error{OutOfMemory}!void {
        const entry = try c.nameIn(names, name);
        if (entry.seen != null) return;
        entry.seen = seen.*;
        seen.* += 1;
    }

    fn cheaper(_: void, a: Program.Instruction, b: Program.Instruction) bool {
        return a.op.cost() < b.op.cost();
    }

    /// The instruction `op` of keyword `k`, whose value is `v`.
    fn emit(c: *Compiler, ops: *std.ArrayList(Program.Instruction), k: Keyword, v: *const Value, op: Op) Error!void {
        try ops.append(c.arena, .{ .keyword = k, .value = v, .op = op });
    }

    /// The instructions of a schema's keywords, `present` holding each one's
    /// value.
    fn keywords(c: *Compiler, present: *std.EnumArray(Keyword, ?*const Value), scope: Scope, ops: *std.ArrayList(Program.Instruction)) Error!void {
        // `patternProperties`' entries, read once for it and for
        // `additionalProperties`.
        var patterned: Patterned = .{ .entries = &.{} };
        if (present.get(.pattern_properties)) |p| {
            c.keyword = .pattern_properties;
            patterned = try c.patternList(p);
        }
        var it = present.iterator();
        while (it.next()) |entry| {
            const v = entry.value.* orelse continue;
            const k = entry.key;
            c.keyword = k;
            switch (k) {
                .type => try c.typeKeyword(ops, v, present.get(.nullable)),
                .@"const" => try c.emit(ops, k, v, .{ .@"const" = try c.encoding(v) }),
                .@"enum" => {
                    const items = try array(v);
                    const out = try c.arena.alloc([]const u8, items.len);
                    for (items, out) |*item, *o| o.* = try c.encoding(item);
                    try c.emit(ops, k, v, .{ .@"enum" = out });
                },
                .minimum => try c.limit(ops, k, v, present.get(.exclusive_minimum)),
                .maximum => try c.limit(ops, k, v, present.get(.exclusive_maximum)),
                .exclusive_minimum, .exclusive_maximum => try c.exclusiveLimit(ops, k, v),
                .multiple_of => {
                    const divisor = try c.decimal(v);
                    if (divisor.isZero() or divisor.negative) return error.Invalid;
                    try c.emit(ops, k, v, .{ .multiple_of = divisor });
                },
                .min_length => try c.emit(ops, k, v, .{ .min_length = try c.count(v) }),
                .max_length => try c.emit(ops, k, v, .{ .max_length = try c.count(v) }),
                .pattern => try c.emit(ops, k, v, switch (try c.regex(try string(v), k)) {
                    .run => |re| .{ .pattern = re },
                    .unchecked => |index| .{ .unchecked_pattern = index },
                }),
                .format => try c.formatKeyword(ops, v, scope),
                .min_items => try c.emit(ops, k, v, .{ .min_items = try c.count(v) }),
                .max_items => try c.emit(ops, k, v, .{ .max_items = try c.count(v) }),
                .unique_items => if (try boolean(v)) try c.emit(ops, k, v, .unique_items),
                .min_properties => try c.emit(ops, k, v, .{ .min_properties = try c.count(v) }),
                .max_properties => try c.emit(ops, k, v, .{ .max_properties = try c.count(v) }),
                .required => try c.emit(ops, k, v, .{ .required = try strings(c.arena, v) }),
                .properties => try c.emit(ops, k, v, .{ .properties = try c.propertyList(v) }),
                .pattern_properties => try c.emit(ops, k, v, switch (patterned) {
                    .entries => |list| .{ .pattern_properties = list },
                    .unchecked => |index| .{ .unchecked_members = index },
                }),
                .additional_properties => try c.additionalProperties(ops, patterned, v),
                .property_names => try c.emit(ops, k, v, .{ .property_names = try c.schema(v) }),
                .dependent_required => {
                    const entries = try object(v);
                    const out = try c.arena.alloc(Program.Dependency, entries.len);
                    for (entries, out) |e, *o| o.* = .{ .name = e.key, .required = try strings(c.arena, &e.value) };
                    try c.emit(ops, k, v, .{ .dependent_required = out });
                },
                .dependent_schemas => try c.emit(ops, k, v, .{ .dependent_schemas = try c.propertyList(v) }),
                .dependencies => try c.dependencies(ops, v),
                .all_of => try c.emit(ops, k, v, .{ .all_of = try c.schemaList(v) }),
                .any_of, .one_of => try c.branches(ops, k, v, present.get(.discriminator), scope),
                .not => try c.emit(ops, k, v, .{ .not = try c.schema(v) }),
                .@"if" => {
                    const then = if (present.get(.then)) |t| try c.schema(t) else null;
                    const otherwise = if (present.get(.@"else")) |e| try c.schema(e) else null;
                    try c.emit(ops, k, v, .{ .conditional = .{ .@"if" = try c.schema(v), .then = then, .@"else" = otherwise } });
                },
                // Read with `if`; alone, they do nothing.
                .then, .@"else" => {},
                .prefix_items => try c.emit(ops, k, v, .{ .prefix_items = try c.schemaList(v) }),
                .items => try c.itemsKeyword(ops, present, v),
                // Only after an array `items`; otherwise it does nothing.
                .additional_items => if (present.get(.items)) |items| if (items.* == .array) {
                    try c.emit(ops, k, v, .{ .items = .{ .from = items.array.len, .node = try c.schemaOrBoolean(v) } });
                },
                .contains => {
                    var min: u64 = 1;
                    var max: ?u64 = null;
                    if (present.get(.min_contains)) |m| min = try c.count(m);
                    if (present.get(.max_contains)) |m| max = try c.count(m);
                    c.keyword = k;
                    try c.emit(ops, k, v, .{ .contains = .{ .node = try c.schema(v), .min = min, .max = max, .evaluates = c.rules.contains_evaluates } });
                },
                // Read with `contains`; alone, they do nothing.
                .min_contains, .max_contains => _ = try c.count(v),
                .ref => try c.emit(ops, k, v, .{ .ref = try c.reference(scope, try string(v)) }),
                .dynamic_ref => try c.dynamicRef(ops, v, scope),
                .recursive_ref => try c.recursiveRef(ops, v, scope),
                .unevaluated_items => try c.emit(ops, k, v, .{ .unevaluated_items = try c.schema(v) }),
                .unevaluated_properties => try c.emit(ops, k, v, .{ .unevaluated_properties = try c.schema(v) }),
                // Read with `type`, and with `oneOf` and `anyOf`.
                .nullable => _ = try boolean(v),
                .discriminator => _ = try discriminating(v),
                // Read by the registry, or annotations.
                .id, .schema, .anchor, .dynamic_anchor, .recursive_anchor, .vocabulary, .comment, .defs, .definitions => {},
                .title, .description, .default, .deprecated, .read_only, .write_only, .examples => {},
                .xml, .external_docs, .example => {},
                .content_encoding, .content_media_type, .content_schema => {},
            }
        }
        if (c.options.content == .assert) try c.contentKeywords(ops, present);
        c.keyword = null;
    }

    /// `contentEncoding`, `contentMediaType` and `contentSchema`, asserted
    /// together by the first of them there. Under an encoding not known here
    /// the document cannot be read, and none is.
    fn contentKeywords(c: *Compiler, ops: *std.ArrayList(Program.Instruction), present: *std.EnumArray(Keyword, ?*const Value)) Error!void {
        var made: Program.Content = .{ .encoding = null, .media_type = null, .schema = null };
        var readable = true;
        if (present.get(.content_encoding)) |v| {
            c.keyword = .content_encoding;
            const name = try string(v);
            if (content.Encoding.fromName(name)) |of| made.encoding = .{ .of = of, .name = name } else readable = content.isPlain(name);
        }
        if (present.get(.content_media_type)) |v| {
            c.keyword = .content_media_type;
            const name = try string(v);
            if (readable and content.isJson(name)) {
                made.media_type = name;
                c.keyword = .content_schema;
                if (present.get(.content_schema)) |inner| made.schema = try c.schema(inner);
            }
        }
        if (made.encoding != null) return c.emit(ops, .content_encoding, present.get(.content_encoding).?, .{ .content = made }); // read above
        if (made.media_type != null) return c.emit(ops, .content_media_type, present.get(.content_media_type).?, .{ .content = made }); // the same
    }

    /// `type`, with the `null` a `nullable` beside it adds.
    fn typeKeyword(c: *Compiler, ops: *std.ArrayList(Program.Instruction), v: *const Value, nullable: ?*const Value) Error!void {
        if (v.* == .array and !c.rules.type_lists) return error.Invalid;
        var set = try types(v);
        if (c.rules.nullable) {
            // It is said by `nullable` alone.
            if (set.contains(.null)) return error.Invalid;
            if (nullable) |on| if (try boolean(on)) set.insert(.null);
        }
        const written = c.rules.integers_by_spelling and set.contains(.integer) and !set.contains(.number);
        try c.emit(ops, .type, v, if (written) .{ .written_type = set } else .{ .type = set });
    }

    /// `minimum` or `maximum`, past which `exclusive`, the flag beside it in
    /// the drafts where that is one, does not let the limit itself be.
    fn limit(c: *Compiler, ops: *std.ArrayList(Program.Instruction), k: Keyword, v: *const Value, exclusive: ?*const Value) Error!void {
        const n = try c.decimal(v);
        const flagged = if (exclusive) |flag| c.rules.exclusive_flags and try boolean(flag) else false;
        try c.emit(ops, k, v, switch (k) {
            .minimum => if (flagged) .{ .exclusive_minimum = n } else .{ .minimum = n },
            .maximum => if (flagged) .{ .exclusive_maximum = n } else .{ .maximum = n },
            else => aegis.assert.never("no other keyword is a limit with a flag beside it"),
        });
    }

    /// `exclusiveMinimum` or `exclusiveMaximum`: a limit, or a flag read with
    /// the one beside it, which alone does nothing.
    fn exclusiveLimit(c: *Compiler, ops: *std.ArrayList(Program.Instruction), k: Keyword, v: *const Value) Error!void {
        if (c.rules.exclusive_flags) {
            _ = try boolean(v);
            return;
        }
        const n = try c.decimal(v);
        try c.emit(ops, k, v, if (k == .exclusive_minimum) .{ .exclusive_minimum = n } else .{ .exclusive_maximum = n });
    }

    /// `anyOf` or `oneOf`, whose branch a `discriminator` beside it chooses.
    fn branches(c: *Compiler, ops: *std.ArrayList(Program.Instruction), k: Keyword, v: *const Value, discriminator: ?*const Value, scope: Scope) Error!void {
        const nodes = try c.schemaList(v);
        const chooser = discriminator orelse return c.emit(ops, k, v, if (k == .any_of) .{ .any_of = nodes } else .{ .one_of = nodes });
        c.keyword = .discriminator;
        const property, const mapping = try discriminating(chooser);
        // What each branch refers to, and the name it has there. An inline
        // schema has no name (OpenAPI 3.0.3, Discriminator Object).
        const items = try array(v);
        const targets = try c.arena.alloc(Node, nodes.len);
        const names = try c.arena.alloc(?[]const u8, nodes.len);
        for (items, nodes, targets, names) |*item, n, *target, *name| {
            const text = if (member(try object(item), "$ref")) |r| try string(r) else null;
            target.* = if (text) |t| try c.reference(scope, t) else n;
            name.* = if (text) |t| componentName(t) else null;
        }
        var choices: std.StringHashMapUnmanaged(u32) = .empty;
        for (mapping) |*entry| {
            const text = try string(&entry.value);
            // A component's name, or a reference.
            const at = for (names, 0..) |name, i| {
                if (name) |own| if (std.mem.eql(u8, own, text)) break i;
            } else at: {
                const target = try c.reference(scope, text);
                break :at std.mem.findScalar(Node, targets, target) orelse return error.Invalid;
            };
            try choices.put(c.arena, entry.key, @intCast(at));
        }
        // A name holds beside the mapping, unless a key of it is that name.
        for (names, 0..) |name, i| if (name) |own| {
            const entry = try choices.getOrPut(c.arena, own);
            if (!entry.found_existing) entry.value_ptr.* = @intCast(i);
        };
        try c.emit(ops, k, v, .{ .discriminated = .{ .of = if (k == .any_of) .any else .one, .nodes = nodes, .property = property, .choices = choices } });
    }

    /// `format`: the caller's own of that name, else the built-in one where
    /// formats are asserted. An unknown format is an annotation.
    fn formatKeyword(c: *Compiler, ops: *std.ArrayList(Program.Instruction), v: *const Value, scope: Scope) Error!void {
        const name = try string(v);
        for (c.options.own_formats) |own| {
            if (std.mem.eql(u8, own.name, name)) return c.emit(ops, .format, v, .{ .own_format = own });
        }
        const kind = formats.Kind.fromName(name) orelse return c.unread(name, .format);
        const asserted = c.options.formats == .assert or scope.vocabularies.contains(.format_assertion);
        if (!asserted) return;
        try c.emit(ops, .format, v, .{ .format = if (kind == .hostname and !c.rules.hostname_a_labels) .hostname_ascii else kind });
    }

    /// `additionalProperties`: its schema over the members neither
    /// `properties` names nor a `patternProperties` pattern matches.
    fn additionalProperties(c: *Compiler, ops: *std.ArrayList(Program.Instruction), patterned: Patterned, v: *const Value) Error!void {
        const k: Keyword = .additional_properties;
        // Which members it leaves alone depends on every pattern: with one
        // left unchecked, so is it.
        const list = switch (patterned) {
            .entries => |list| list,
            .unchecked => return c.emit(ops, k, v, .{ .unchecked_members = try c.downgrade(k, "patternProperties") }),
        };
        const regexes = try c.arena.alloc(*const spectra.Regex, list.len);
        for (list, regexes) |pp, *re| re.* = pp.pattern;
        c.keyword = k;
        try c.emit(ops, k, v, .{ .additional_properties = .{ .node = try c.schemaOrBoolean(v), .patterns = regexes } });
    }

    /// `items`: past `prefixItems`, or a list or one schema, as its draft has
    /// it.
    fn itemsKeyword(c: *Compiler, ops: *std.ArrayList(Program.Instruction), present: *std.EnumArray(Keyword, ?*const Value), v: *const Value) Error!void {
        const k: Keyword = .items;
        switch (c.rules.items) {
            .past_prefix => {
                const from: u64 = if (present.get(.prefix_items)) |p| (try array(p)).len else 0;
                try c.emit(ops, k, v, .{ .items = .{ .from = from, .node = try c.schema(v) } });
            },
            .every => try c.emit(ops, k, v, .{ .items = .{ .from = 0, .node = try c.schema(v) } }),
            .every_or_list => if (v.* == .array) {
                try c.emit(ops, k, v, .{ .prefix_items = try c.schemaList(v) });
            } else {
                try c.emit(ops, k, v, .{ .items = .{ .from = 0, .node = try c.schema(v) } });
            },
        }
    }

    /// `$dynamicRef`: it searches the dynamic scope only when the schema it
    /// names statically is a dynamic anchor of that name.
    fn dynamicRef(c: *Compiler, ops: *std.ArrayList(Program.Instruction), v: *const Value, scope: Scope) Error!void {
        const text = try string(v);
        const target = try c.reference(scope, text);
        const anchor = try c.registry.dynamicAnchorName(scope.base, text);
        if (anchor) |name| try c.dynamic_names.put(c.arena, name, {});
        try c.emit(ops, .dynamic_ref, v, .{ .dynamic_ref = .{ .node = target, .anchor = anchor } });
    }

    /// `$recursiveRef`: dynamic where the schema it names is a recursive
    /// anchor.
    fn recursiveRef(c: *Compiler, ops: *std.ArrayList(Program.Instruction), v: *const Value, scope: Scope) Error!void {
        const target = try c.reference(scope, try string(v));
        const anchored = c.scopes.items[target.raw()].recursive_anchor;
        if (anchored) c.recursive = true;
        try c.emit(ops, .recursive_ref, v, .{ .recursive_ref = .{ .node = target, .anchored = anchored } });
    }

    /// `dependencies`, before 2019-09: names required, or a schema applied, when
    /// a member is present.
    fn dependencies(c: *Compiler, ops: *std.ArrayList(Program.Instruction), v: *const Value) Error!void {
        const entries = try object(v);
        var required: std.ArrayList(Program.Dependency) = .empty;
        var schemas: std.ArrayList(Program.Property) = .empty;
        for (entries) |*e| switch (e.value) {
            .array => try required.append(c.arena, .{ .name = e.key, .required = try strings(c.arena, &e.value) }),
            else => try schemas.append(c.arena, .{ .name = e.key, .node = try c.schema(&e.value) }),
        };
        if (required.items.len > 0) try c.emit(ops, .dependencies, v, .{ .dependent_required = required.items });
        if (schemas.items.len > 0) try c.emit(ops, .dependencies, v, .{ .dependent_schemas = schemas.items });
    }

    /// A subschema in a keyword's value.
    fn schema(c: *Compiler, v: *const Value) Error!Node {
        if (v.* == .boolean and !c.rules.boolean_schemas) return error.Invalid;
        return c.schemaOrBoolean(v);
    }

    /// The same where every draft allows `true` and `false`.
    fn schemaOrBoolean(c: *Compiler, v: *const Value) Error!Node {
        switch (v.*) {
            .object, .boolean => {},
            else => return error.Invalid,
        }
        return c.nodeFor(v);
    }

    /// The node of a schema the registry found, one its own draft allows.
    fn applied(c: *Compiler, target: registry.Target) Error!Node {
        switch (target.value.*) {
            .object => {},
            .boolean => if (!dialect.rules(target.scope.dialect).boolean_schemas) return error.Invalid,
            else => return error.Invalid,
        }
        return c.nodeFor(target.value);
    }

    fn schemaList(c: *Compiler, v: *const Value) Error![]const Node {
        const items = try array(v);
        if (items.len == 0) return error.Invalid;
        const out = try c.arena.alloc(Node, items.len);
        for (items, out) |*item, *o| o.* = try c.schema(item);
        return out;
    }

    fn propertyList(c: *Compiler, v: *const Value) Error![]const Program.Property {
        const entries = try object(v);
        const out = try c.arena.alloc(Program.Property, entries.len);
        for (entries, out) |*e, *o| o.* = .{ .name = e.key, .node = try c.schema(&e.value) };
        return out;
    }

    /// `patternProperties`' entries, or its index in `Program.downgrades`
    /// where one of its patterns leaves it unchecked.
    const Patterned = union(enum) { entries: []const Program.PatternProperty, unchecked: u32 };

    /// A pattern compiled, or the index of its keyword in
    /// `Program.downgrades`.
    const Matcher = union(enum) { run: *const spectra.Regex, unchecked: u32 };

    /// `patternProperties`' entries, each pattern compiled.
    fn patternList(c: *Compiler, v: *const Value) Error!Patterned {
        const entries = try object(v);
        const out = try c.arena.alloc(Program.PatternProperty, entries.len);
        for (entries, out) |*e, *o| {
            const re = switch (try c.regex(e.key, .pattern_properties)) {
                .run => |re| re,
                .unchecked => |index| return .{ .unchecked = index },
            };
            o.* = .{ .source = e.key, .pattern = re, .node = try c.schema(&e.value) };
        }
        return .{ .entries = out };
    }

    /// `pattern` compiled by spectra in ECMAScript's dialect, or keyword `k`
    /// left unchecked where spectra cannot run it in linear time and the
    /// option downgrades it.
    fn regex(c: *Compiler, pattern: []const u8, k: Keyword) Error!Matcher {
        if (c.patterns.get(pattern)) |re| return .{ .run = re };
        var diagnostics: spectra.Regex.Diagnostics = .{};
        // A validation asks only whether a string matches, of as many patterns
        // as the schema has: no engine that finds groups, and a lazy DFA of
        // some hundreds of states, which a pattern of names and codes stays in.
        const limits: spectra.Limits = .{ .cache = c.limits.patterns, .lazy_dfa = .literal("128KiB"), .backtrack = .fromRaw(0), .onepass = .fromRaw(0) };
        const re = try c.arena.create(spectra.Regex);
        re.* = spectra.Regex.compile(c.arena, pattern, .{ .syntax = .{ .dialect = .ecmascript }, .limits = limits, .diagnostics = &diagnostics }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return error.Invalid,
            error.TooLarge => return error.TooLarge,
            error.Unsupported => {
                c.refused = @tagName(diagnostics.reason);
                if (c.options.unsupported_pattern == .refuse) return error.UnsupportedPattern;
                return .{ .unchecked = try c.downgrade(k, c.refused) };
            },
        };
        try c.patterns.put(c.arena, pattern, re);
        return .{ .run = re };
    }

    /// Records keyword `k` of the schema being compiled as left unchecked: its
    /// index in `Program.downgrades`.
    fn downgrade(c: *Compiler, k: Keyword, construct: []const u8) Error!u32 {
        const at = c.memo.get(c.at.?).?.raw(); // what is being compiled is a node
        const info = c.nodes.items[at];
        try c.hold(info.place.absoluteLength(info.base, k.name()));
        try c.downgrades.append(c.arena, .{ .location = try info.place.absolute(c.arena, info.base, k.name()), .construct = construct });
        return @intCast(c.downgrades.items.len - 1);
    }

    /// Lists `name`, a member of the schema being compiled or its `format`,
    /// which nothing reads, where that is asked for.
    fn unread(c: *Compiler, name: []const u8, kind: @FieldType(Program.Unknown, "kind")) Error!void {
        if (c.options.unknown_keywords == .ignore) return;
        const at = c.memo.get(c.at.?).?.raw(); // what is being compiled is a node
        const info = c.nodes.items[at];
        const last = if (kind == .format) Keyword.format.name() else try c.token(name);
        try c.hold(info.place.absoluteLength(info.base, last));
        try c.unknown.append(c.arena, .{ .location = try info.place.absolute(c.arena, info.base, last), .name = name, .kind = kind });
    }

    fn earlier(_: void, a: Program.Unknown, b: Program.Unknown) bool {
        return std.mem.order(u8, a.location, b.location) == .lt;
    }

    /// The node a reference names, resolved against `scope`'s base.
    fn reference(c: *Compiler, scope: Scope, text: []const u8) Error!Node {
        return c.applied(try c.registry.lookup(scope.base, text, scope.dialect));
    }

    /// Compiles every schema a dynamic search could land on: each dynamic
    /// anchor of a name a `$dynamicRef` searches for, and each resource root
    /// marked `$recursiveAnchor`.
    fn dynamicCandidates(c: *Compiler) Error!void {
        var anchors = c.registry.anchors.iterator();
        while (anchors.next()) |entry| {
            if (!entry.value_ptr.dynamic) continue;
            if (!c.dynamic_names.contains(entry.key_ptr.name)) continue;
            _ = try c.nodeFor(entry.value_ptr.value);
        }
        if (!c.recursive) return;
        var scopes = c.registry.scopes.iterator();
        while (scopes.next()) |entry| {
            if (entry.value_ptr.recursive_anchor) _ = try c.nodeFor(entry.key_ptr.*);
        }
    }

    /// Refuses a cycle of in-place applications, and a chain of them past
    /// `Limits.reference_chain`: a depth-first walk with no recursion, each
    /// node's chain the longest below it. A searching reference may apply any
    /// of `dynamic` with its name, or of `recursive`: each search is a vertex
    /// of its own past the nodes, which its references lead to and which leads
    /// to what it could land on, so the graph is no larger than the schema.
    fn checkCycles(c: *Compiler, dynamic: []const Program.DynamicAnchor, recursive: []const Program.RecursiveRoot) Error!void {
        const nodes = c.nodes.items.len;
        const roots = nodes + c.dynamic_names.count(); // the search for a `$recursiveAnchor`
        const total = roots + 1;
        const edges = try c.arena.alloc(std.ArrayList(u32), total);
        @memset(edges, .empty);
        var in_place: std.ArrayList(Node) = .empty;
        for (c.nodes.items, edges[0..nodes]) |info, *out| for (c.instructions.items[info.first..][0..info.count]) |ins| {
            in_place.clearRetainingCapacity();
            try ins.op.inPlace(&in_place, c.arena);
            for (in_place.items) |n| try out.append(c.arena, n.raw());
            switch (ins.op) {
                .dynamic_ref => |dr| if (dr.anchor) |name| try out.append(c.arena, @intCast(nodes + c.dynamic_names.getIndex(name).?)), // `dynamicRef` put it there
                .recursive_ref => |rr| if (rr.anchored) try out.append(c.arena, @intCast(roots)),
                else => {},
            }
        };
        for (dynamic) |anchor| if (c.dynamic_names.getIndex(anchor.name)) |i| try edges[nodes + i].append(c.arena, anchor.node.raw());
        for (recursive) |root| try edges[roots].append(c.arena, root.node.raw());

        const State = enum(u2) { unseen, open, done };
        const state = try c.arena.alloc(State, total);
        @memset(state, .unseen);
        const chain = try c.arena.alloc(usize, total);
        @memset(chain, 0);
        const Frame = struct { vertex: u32, next: usize };
        var stack: std.ArrayList(Frame) = .empty;
        for (0..total) |start| {
            if (state[start] != .unseen) continue;
            try stack.append(c.arena, .{ .vertex = @intCast(start), .next = 0 });
            state[start] = .open;
            while (stack.items.len > 0) {
                const top = &stack.items[stack.items.len - 1];
                const below = edges[top.vertex].items;
                if (top.next < below.len) {
                    const child = below[top.next];
                    top.next += 1;
                    switch (state[child]) {
                        .open => {
                            // A search is reached from a node only.
                            c.culprit = c.nodeAt(if (child < nodes) child else top.vertex);
                            return error.ReferenceCycle;
                        },
                        .done => {},
                        .unseen => {
                            state[child] = .open;
                            try stack.append(c.arena, .{ .vertex = child, .next = 0 });
                        },
                    }
                    continue;
                }
                var longest: usize = 0;
                for (below) |child| longest = @max(longest, chain[child]);
                // A search applies nothing itself.
                chain[top.vertex] = if (top.vertex < nodes) longest + 1 else longest;
                if (chain[top.vertex] > c.limits.reference_chain) {
                    c.culprit = c.nodeAt(top.vertex);
                    return error.TooLarge;
                }
                state[top.vertex] = .done;
                _ = stack.pop();
            }
        }
    }

    /// The canonical encoding of an `enum` or `const` value.
    fn encoding(c: *Compiler, v: *const Value) Error![]const u8 {
        try c.expand(v);
        return canonical.encodeAlloc(c.arena, v.*, c.limits.exponent);
    }

    fn decimal(c: *Compiler, v: *const Value) Error!Decimal {
        const text = switch (v.*) {
            .number => |t| t,
            else => return error.Invalid,
        };
        try c.expand(v);
        const buffer = try c.arena.alloc(u8, Decimal.room(text, c.limits.exponent));
        return Decimal.parse(text, buffer, c.limits.exponent);
    }

    /// Counts the digits `v`'s numbers have past their spelling, before any
    /// is written: the program holds them, and `Limits.schema_bytes` bounds
    /// them as it does the document.
    fn expand(c: *Compiler, v: *const Value) Error!void {
        return c.hold(canonical.expansion(v.*, c.limits.exponent));
    }

    /// Counts `bytes` the program is to hold past the documents' own, before
    /// they are written.
    fn hold(c: *Compiler, bytes: usize) Error!void {
        c.held +|= bytes;
        if (aegis.units.Bytes(usize).fromRaw(c.held).compare(c.limits.schema_bytes) == .gt) return error.TooLarge;
    }

    /// A non-negative integer (`2.0` is one), saturating at `u64`'s largest.
    fn count(c: *Compiler, v: *const Value) Error!u64 {
        const d = try c.decimal(v);
        if (d.isZero()) return 0;
        if (d.negative or !d.isInteger()) return error.Invalid;
        if (d.digits.len + @as(usize, @intCast(d.exponent)) > 20) return std.math.maxInt(u64);
        var n: u128 = 0;
        for (d.digits) |digit| n = n * 10 + (digit - '0');
        for (0..@intCast(d.exponent)) |_| n *= 10;
        return std.math.cast(u64, n) orelse std.math.maxInt(u64);
    }

    /// Fills `d` with where `err` was met.
    fn diagnose(c: *Compiler, d: *Diagnostics, err: Error) void {
        const what = reason(err);
        const at = if (c.culprit) |n| c.nodes.items[n.raw()].source else c.at orelse {
            d.set(what, &.{c.registry.failed});
            return;
        };
        const scope = c.registry.scopes.get(at) orelse {
            d.set(what, &.{c.registry.failed});
            return;
        };
        // A reference that failed names the URI it was reading.
        if (err != error.Invalid and err != error.UnsupportedValue and err != error.ReferenceCycle and err != error.TooLarge and err != error.UnsupportedPattern and c.registry.failed.len > 0) {
            d.set(what, &.{c.registry.failed});
            return;
        }
        const keyword_name: ?[]const u8 = if (c.culprit == null) if (c.keyword) |k| k.name() else c.own_keyword else null;
        d.set(what, &.{scope.place.absolute(c.arena, scope.base, keyword_name) catch scope.base});
    }
};

fn member(members: []const Member, name: []const u8) ?*const Value {
    for (members) |*m| if (std.mem.eql(u8, m.key, name)) return &m.value;
    return null;
}

/// A `discriminator`'s `propertyName`, and its `mapping`'s entries.
fn discriminating(v: *const Value) Error!struct { []const u8, []const Member } {
    const members = try object(v);
    const property = try string(member(members, "propertyName") orelse return error.Invalid);
    return .{ property, if (member(members, "mapping")) |m| try object(m) else &.{} };
}

/// The name `reference` calls a schema of an OpenAPI document by, null where
/// it is to anywhere else. A component's name is made of `[a-zA-Z0-9._-]`
/// (OpenAPI 3.0.3, Components Object), so none is escaped.
fn componentName(reference: []const u8) ?[]const u8 {
    const place = "#/components/schemas/";
    const at = std.mem.findScalar(u8, reference, '#') orelse return null;
    if (!std.mem.startsWith(u8, reference[at..], place)) return null;
    const name = reference[at + place.len ..];
    return if (name.len > 0 and std.mem.findAny(u8, name, "/~%") == null) name else null;
}

fn types(v: *const Value) Error!Program.Types {
    var set: Program.Types = .empty;
    switch (v.*) {
        .string => |s| set.insert(try typeName(s)),
        .array => |items| for (items) |item| switch (item) {
            .string => |s| set.insert(try typeName(s)),
            else => return error.Invalid,
        },
        else => return error.Invalid,
    }
    return set;
}

fn typeName(s: []const u8) Error!Program.Type {
    return std.meta.stringToEnum(Program.Type, s) orelse error.Invalid;
}

fn array(v: *const Value) Error![]const Value {
    return switch (v.*) {
        .array => |items| items,
        else => error.Invalid,
    };
}

fn object(v: *const Value) Error![]const Member {
    return switch (v.*) {
        .object => |members| members,
        else => error.Invalid,
    };
}

fn string(v: *const Value) Error![]const u8 {
    return switch (v.*) {
        .string => |s| s,
        else => error.Invalid,
    };
}

fn boolean(v: *const Value) Error!bool {
    return switch (v.*) {
        .boolean => |b| b,
        else => error.Invalid,
    };
}

fn strings(arena: std.mem.Allocator, v: *const Value) Error![]const []const u8 {
    const items = try array(v);
    const out = try arena.alloc([]const u8, items.len);
    for (items, out) |*item, *o| o.* = try string(item);
    return out;
}

const testing = std.testing;
const expect = @import("shakedown").expect;

fn compiled(arena: std.mem.Allocator, text: []const u8, options: Options) Error!Program {
    const root = try arena.create(Value);
    root.* = strand.json.parseLeaky(Value, arena, text, .{}) catch return error.Invalid;
    return compile(arena, testing.io, root, options);
}

/// The keywords of `n`'s instructions, in the order they run.
fn keywordsOf(arena: std.mem.Allocator, p: *const Program, n: Node) ![]const Keyword {
    const list = p.instructionsOf(n);
    const out = try arena.alloc(Keyword, list.len);
    for (list, out) |ins, *o| o.* = ins.keyword.?;
    return out;
}

test "keywords compile to instructions, cheapest first, what depends on siblings last" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const p = try compiled(a,
        \\{"unevaluatedProperties": false, "properties": {"a": true}, "allOf": [{"type": "string"}],
        \\ "type": "object", "required": ["a"], "enum": [{"a": 1}], "title": "ignored", "x-unknown": 1}
    , .{});
    try expect.equalSlices(Keyword, &.{ .type, .required, .@"enum", .properties, .all_of, .unevaluated_properties }, try keywordsOf(a, &p, p.root));
    // `true` and `false` decide alone.
    const props = p.instructionsOf(p.root)[3].op.properties;
    try expect.equal(.any, p.node(props[0].node).verdict);
}

test "a node's names: each once, its schema in properties and its number where an object is searched for it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const p = try compiled(state.allocator(),
        \\{"properties": {"a": true, "b": true}, "required": ["b", "c"], "dependentRequired": {"c": ["d"]}, "dependentSchemas": {"e": true}}
    , .{});
    const info = p.node(p.root);
    try expect.equal(5, info.names.count());
    try expect.equal(4, info.seen);
    try testing.expect(info.names.get("a").?.property != null and info.names.get("a").?.seen == null);
    try testing.expect(info.names.get("b").?.property != null);
    var numbers: std.bit_set.Static(4) = .empty;
    for ([_][]const u8{ "b", "c", "d", "e" }) |name| numbers.set(info.names.get(name).?.seen.?);
    try expect.equal(4, numbers.count());
    try testing.expect(info.names.get("e").?.property == null);
}

test "each draft's keywords: draft-07's $ref hides its siblings, items as an array, dependencies" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const seven = try compiled(a,
        \\{"$schema": "http://json-schema.org/draft-07/schema#",
        \\ "definitions": {"s": {"type": "string"}},
        \\ "properties": {
        \\   "r": {"$ref": "#/definitions/s", "minLength": 3},
        \\   "t": {"items": [true, false], "additionalItems": {"type": "null"}},
        \\   "d": {"dependencies": {"a": ["b"], "c": {"required": ["e"]}}},
        \\   "x": {"$defs": {"no": 1}, "prefixItems": [true], "dependentRequired": {"a": ["b"]}}}}
    , .{});
    const props = seven.instructionsOf(seven.root)[0].op.properties;
    try expect.equalSlices(Keyword, &.{.ref}, try keywordsOf(a, &seven, props[0].node));
    const t = seven.instructionsOf(props[1].node);
    try expect.equal(2, t.len);
    try expect.equal(2, t[0].op.prefix_items.len);
    try expect.equal(2, t[1].op.items.from);
    const d = seven.instructionsOf(props[2].node);
    try expect.equal(1, d[0].op.dependent_required.len);
    try expect.equal(1, d[1].op.dependent_schemas.len);
    // 2019-09 and 2020-12 keywords are unknown to draft-07.
    try expect.equal(0, seven.instructionsOf(props[3].node).len);
    // 2020-12: `items` after `prefixItems`, `additionalItems` unknown.
    const twenty = try compiled(a,
        \\{"prefixItems": [true, true, true], "items": false, "additionalItems": false, "contains": true, "minContains": 2, "maxContains": 4}
    , .{});
    const ops = twenty.instructionsOf(twenty.root);
    try expect.equal(3, ops.len);
    for (ops) |ins| switch (ins.op) {
        .items => |it| try expect.equal(3, it.from),
        .contains => |ct| {
            try expect.equal(2, ct.min);
            try expect.equal(4, ct.max.?);
        },
        .prefix_items => {},
        else => return error.TestUnexpectedResult,
    };
}

test "numbers stay exact, counts may be written 2.0, and a bound past u64 saturates" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const p = try compiled(a,
        \\{"minimum": 1e-400, "maxLength": 2.0, "minItems": 1e30, "multipleOf": 0.01}
    , .{});
    for (p.instructionsOf(p.root)) |ins| switch (ins.op) {
        .minimum => |m| try expect.equal(-400, m.exponent),
        .max_length => |n| try expect.equal(2, n),
        .min_items => |n| try expect.equal(std.math.maxInt(u64), n),
        .multiple_of => |m| try expect.equal(-2, m.exponent),
        else => return error.TestUnexpectedResult,
    };
    const refused = [_][]const u8{
        "{\"minLength\": -1}",  "{\"minLength\": 1.5}",  "{\"multipleOf\": 0}",
        "{\"multipleOf\": -2}", "{\"type\": \"thing\"}", "{\"type\": 5}",
        "{\"required\": [1]}",  "{\"allOf\": []}",       "{\"properties\": {\"a\": 1}}",
        "{\"minimum\": \"1\"}", "{\"uniqueItems\": 1}",  "{\"$ref\": 1}",
        "{\"not\": []}",        "{\"enum\": 1}",
    };
    for (refused) |text| try expect.failure(error.Invalid, compiled(a, text, .{}));
    try expect.failure(error.TooLarge, compiled(a, "{\"maximum\": 1e5000}", .{}));
}

test "references resolve to nodes, recursion through the instance compiles, and a cycle in place is refused" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    // A tree: each node's children are read before it applies again.
    const tree = try compiled(a,
        \\{"$defs": {"node": {"properties": {"children": {"items": {"$ref": "#/$defs/node"}}}}}, "$ref": "#/$defs/node"}
    , .{});
    const target = tree.instructionsOf(tree.root)[0].op.ref;
    try expect.equal(.keywords, tree.node(target).verdict);
    const cycles = [_][]const u8{
        "{\"$ref\": \"#\"}",
        "{\"allOf\": [{\"$ref\": \"#\"}]}",
        "{\"$defs\": {\"a\": {\"$ref\": \"#/$defs/b\"}, \"b\": {\"not\": {\"$ref\": \"#/$defs/a\"}}}, \"$ref\": \"#/$defs/a\"}",
        "{\"if\": true, \"then\": {\"$ref\": \"#\"}}",
        "{\"dependentSchemas\": {\"a\": {\"$ref\": \"#\"}}}",
        "{\"$id\": \"http://e.com/x\", \"$defs\": {\"y\": {\"$id\": \"y\", \"anyOf\": [{\"$ref\": \"x\"}]}}, \"$ref\": \"y\"}",
    };
    for (cycles) |text| {
        var d: Diagnostics = .{};
        try expect.failure(error.ReferenceCycle, compiled(a, text, .{ .diagnostics = &d }));
        try testing.expect(d.location().len > 0);
    }
    // A chain in place past the bound.
    try expect.failure(error.TooLarge, compiled(a,
        \\{"$defs": {"a": {"$ref": "#/$defs/b"}, "b": {"$ref": "#/$defs/c"}, "c": true}, "$ref": "#/$defs/a"}
    , .{ .limits = .{ .reference_chain = 3 } }));
    _ = try compiled(a,
        \\{"$defs": {"a": {"$ref": "#/$defs/b"}, "b": {"$ref": "#/$defs/c"}, "c": true}, "$ref": "#/$defs/a"}
    , .{ .limits = .{ .reference_chain = 4 } });
    try expect.failure(error.UnresolvedReference, compiled(a, "{\"$ref\": \"#/$defs/none\"}", .{}));
    try expect.failure(error.UnresolvedReference, compiled(a, "{\"$ref\": \"http://e.com/remote.json\"}", .{}));
}

test "every embedded meta-schema compiles, each in its own draft" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    for (std.enums.values(Dialect)) |d| {
        const text = try a.print("{{\"$ref\": \"{s}\"}}", .{d.uri() orelse continue});
        const p = try compiled(a, text, .{});
        try testing.expect(p.nodes.len > 20);
    }
    // 2020-12's `$dynamicRef: "#meta"` searches, and every `meta` anchor is
    // compiled for it to land on.
    const p = try compiled(a, "{\"$ref\": \"https://json-schema.org/draft/2020-12/schema\"}", .{});
    var searching: usize = 0;
    for (p.instructions) |ins| if (ins.op == .dynamic_ref) {
        try testing.expectEqualStrings("meta", ins.op.dynamic_ref.anchor.?);
        searching += 1;
    };
    try testing.expect(searching > 5);
}

test "vocabularies: a custom meta-schema's $vocabulary decides which keywords are read" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var table: Loader.Table = .{ .documents = &.{
        .{ .uri = "http://localhost:1234/no-validation.json", .bytes =
        \\{"$schema": "https://json-schema.org/draft/2020-12/schema", "$id": "http://localhost:1234/no-validation.json",
        \\ "$vocabulary": {"https://json-schema.org/draft/2020-12/vocab/applicator": true, "https://json-schema.org/draft/2020-12/vocab/core": true}}
        },
        .{ .uri = "http://localhost:1234/custom-required.json", .bytes =
        \\{"$schema": "https://json-schema.org/draft/2020-12/schema",
        \\ "$vocabulary": {"https://json-schema.org/draft/2020-12/vocab/core": true, "http://example.com/vocab/custom": true}}
        },
        .{ .uri = "http://localhost:1234/custom-optional.json", .bytes =
        \\{"$schema": "https://json-schema.org/draft/2020-12/schema",
        \\ "$vocabulary": {"https://json-schema.org/draft/2020-12/vocab/core": true, "https://json-schema.org/draft/2020-12/vocab/validation": true, "http://example.com/vocab/custom": false}}
        },
    } };
    const p = try compiled(a,
        \\{"$schema": "http://localhost:1234/no-validation.json", "minimum": 5, "properties": {"a": {"maximum": 1}}}
    , .{ .loader = &table.loader });
    try expect.equalSlices(Keyword, &.{.properties}, try keywordsOf(a, &p, p.root));
    const inner = p.instructionsOf(p.root)[0].op.properties[0].node;
    try expect.equal(0, p.instructionsOf(inner).len);
    try expect.failure(error.UnsupportedVocabulary, compiled(a, "{\"$schema\": \"http://localhost:1234/custom-required.json\"}", .{ .loader = &table.loader }));
    const optional = try compiled(a, "{\"$schema\": \"http://localhost:1234/custom-optional.json\", \"minimum\": 1, \"items\": false}", .{ .loader = &table.loader });
    try expect.equalSlices(Keyword, &.{.minimum}, try keywordsOf(a, &optional, optional.root));
    try expect.failure(error.UnknownDialect, compiled(a, "{\"$schema\": \"http://localhost:1234/none.json\"}", .{ .loader = &table.loader }));
    try expect.failure(error.UnknownDialect, compiled(a, "{\"$schema\": \"http://json-schema.org/draft-03/schema#\"}", .{}));
}

test "a diagnostic names the keyword where compiling stopped" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var d: Diagnostics = .{};
    try expect.failure(error.Invalid, compiled(a, "{\"properties\": {\"a~b\": {\"type\": 5}}}", .{ .diagnostics = &d }));
    try testing.expectEqualStrings("urn:strand:schema#/properties/a~0b/type", d.location());
    try expect.failure(error.UnresolvedReference, compiled(a, "{\"$id\": \"http://e.com/s\", \"$ref\": \"other.json\"}", .{ .diagnostics = &d }));
    try testing.expectEqualStrings("http://e.com/other.json", d.location());
    // Two schemas with one URI, in a document read after its meta-schema was.
    var table: Loader.Table = .{ .documents = &.{.{ .uri = "http://e.com/meta.json", .bytes = "{\"$schema\": \"https://json-schema.org/draft/2020-12/schema\"}" }} };
    try expect.failure(error.Invalid, compiled(a,
        \\{"$schema": "http://e.com/meta.json", "$defs": {"a": {"$id": "x"}, "b": {"$id": "x"}}}
    , .{ .diagnostics = &d, .loader = &table.loader, .retrieval = "http://e.com/s.json" }));
    try testing.expectEqualStrings("http://e.com/s.json", d.location());
}

test "any graph of references: refused exactly when one applies a schema again in place" {
    const shakedown = @import("shakedown");
    try shakedown.check(testing.allocator, {}, struct {
        const max = 5;
        /// How one schema reaches another: in place (the same instance
        /// location) or through the instance (a member or an item).
        const Kind = enum { ref, all_of, any_of, not, then, properties, items };

        fn inPlaceKind(k: Kind) bool {
            return switch (k) {
                .ref, .all_of, .any_of, .not, .then => true,
                .properties, .items => false,
            };
        }

        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const gen = shakedown.gen;
            const s = case.source;
            var state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer state.deinit();
            const a = state.allocator();
            const n = gen.intRange(s, usize, 1, max);
            // reach[i][j]: schema i applies schema j in place.
            var reach: [max][max]bool = @splat(@splat(false));
            var text: std.ArrayList(u8) = .empty;
            try text.appendSlice(a, "{\"$defs\": {");
            for (0..n) |i| {
                if (i > 0) try text.appendSlice(a, ", ");
                try text.print(a, "\"d{d}\": {{\"type\": [\"object\", \"array\", \"null\"]", .{i});
                // At most one of each kind, so each keyword appears once.
                for (std.enums.values(Kind)) |kind| {
                    if (gen.intRange(s, u8, 0, 2) != 0) continue;
                    const j = gen.intRange(s, usize, 0, n - 1);
                    if (inPlaceKind(kind)) reach[i][j] = true;
                    const ref = try a.print("{{\"$ref\": \"#/$defs/d{d}\"}}", .{j});
                    switch (kind) {
                        .ref => try text.print(a, ", \"$ref\": \"#/$defs/d{d}\"", .{j}),
                        .all_of => try text.print(a, ", \"allOf\": [{s}]", .{ref}),
                        .any_of => try text.print(a, ", \"anyOf\": [true, {s}]", .{ref}),
                        .not => try text.print(a, ", \"not\": {s}", .{ref}),
                        .then => try text.print(a, ", \"if\": true, \"then\": {s}", .{ref}),
                        .properties => try text.print(a, ", \"properties\": {{\"p\": {s}}}", .{ref}),
                        .items => try text.print(a, ", \"items\": {s}", .{ref}),
                    }
                }
                try text.append(a, '}');
            }
            // The root applies every one in place.
            try text.appendSlice(a, "}, \"allOf\": [");
            for (0..n) |i| try text.print(a, "{s}{{\"$ref\": \"#/$defs/d{d}\"}}", .{ if (i > 0) ", " else "", i });
            try text.appendSlice(a, "]}");
            // Warshall's closure: a cycle is a schema reaching itself.
            for (0..n) |k| for (0..n) |i| for (0..n) |j| {
                if (reach[i][k] and reach[k][j]) reach[i][j] = true;
            };
            const cycle = for (0..n) |i| {
                if (reach[i][i]) break true;
            } else false;
            const result = compiled(a, text.items, .{});
            if (cycle) return expect.failure(error.ReferenceCycle, result);
            _ = try result;
        }
    }.one, .{ .cases = 3000, .seed = 0xc1c1e });
}
