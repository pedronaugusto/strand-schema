//! A schema with what it refers to: in one document, each other document
//! embedded in it (2020-12's §9.3), or with no reference at all, each replaced by the
//! schema it is to. The documents are read through the registry the compiler
//! reads through, from the caller's loader, so a reference means here what it
//! means there.
const std = @import("std");
const strand = @import("strand");
const compiler = @import("compile.zig");
const custom = @import("custom.zig");
const dialect = @import("dialect.zig");
const registry = @import("registry.zig");
const metaschemas = @import("metaschemas.zig");
const Limits = @import("Limits.zig");
const Loader = @import("Loader.zig");

const Value = strand.json.Value;
const Member = strand.core.Pair([]const u8, Value);
const Registry = registry.Registry;
const Scope = registry.Scope;

pub const Options = struct {
    /// The draft of a document with no `$schema`: 2020-12 when null.
    dialect: ?dialect.Dialect = null,
    /// Where the other documents come from; null refuses a reference to one.
    loader: ?*Loader = null,
    /// The URI the document was read from, its base when it has no `$id`.
    retrieval: ?[]const u8 = null,
    /// `Limits.schema_bytes` bounds each document, `Limits.subschemas` the
    /// schemas read and those `dereference` writes, `Limits.reference_chain` how
    /// deep it nests them, and `Limits.depth` how deep the value given may nest.
    limits: Limits = .{},
    /// Keywords of the caller's own, whose vocabularies a meta-schema may require.
    own_keywords: []const *const custom.Keyword = &.{},
    /// Where it failed, and why.
    diagnostics: ?*compiler.Diagnostics = null,
};

pub const Error = registry.Error || error{
    /// A document to embed, or to embed another in, whose draft gives a schema
    /// no URI of its own: OpenAPI 3.0's.
    NoIdentifier,
    /// A reference to a schema another draft or other vocabularies read: written
    /// in its place, it would be read as what is around it.
    DialectMismatch,
    /// A reference that means more than the schema it is to: a `$dynamicRef` or
    /// `$recursiveRef` that searches, or a branch a `discriminator` tells by its
    /// name.
    Irreplaceable,
    /// A schema that refers to itself, which has no end written out.
    ReferenceCycle,
};

/// `root` with each document that it or one of those refers to in its `$defs`,
/// or its `definitions` in a draft before 2019-09, under its URI and with that as
/// its identifier. Every schema is where it was in its document, and every
/// reference as it was, but one that would not lead there now: one by the URI
/// a document was read from where its `$id` is another; one from a root that has
/// no URI, which is written absolute; and, in a draft where `$ref` hides the
/// `$id` beside it, one to a document whose root is a `$ref`, which is one step
/// further in, in an `allOf`. The official meta-schemas are not embedded, nor one
/// that only a `$schema` names. `root` is given back where it refers to no other
/// document. The value is on `arena`, with all that was read for it, and in
/// parts `root`'s.
pub fn bundle(arena: std.mem.Allocator, io: std.Io, root: *const Value, options: Options) Error!Value {
    var r = reading(arena, io, options);
    if (!nestsWithin(root, options.limits.depth)) return failed(&r, options, null, error.TooLarge);
    var b: Bundler = .{ .arena = arena, .registry = &r, .root = root, .retrieved = options.retrieval != null };
    return b.run(options) catch |err| return failed(&r, options, b.at, err);
}

/// `root`, or the schema in it or elsewhere that the reference `entry` names,
/// with each `$ref` replaced by the schema it is to, and so with none; beside
/// other keywords that schema is one of an `allOf`. What only a reference uses,
/// `$defs`, anchors and identifiers, is left out. A schema that refers to itself
/// has no such form: `error.ReferenceCycle`. One referred to twice is written twice,
/// so the whole may be far larger than what it came from, and `Limits.subschemas`
/// bounds it; what is no schema (an `enum`'s values) is shared between them. The
/// value is on `arena`, with all that was read for it, and in parts `root`'s.
pub fn dereference(arena: std.mem.Allocator, io: std.Io, root: *const Value, entry: []const u8, options: Options) Error!Value {
    var r = reading(arena, io, options);
    if (!nestsWithin(root, options.limits.depth)) return failed(&r, options, null, error.TooLarge);
    var d: Dereferencer = .{ .arena = arena, .registry = &r, .limits = options.limits };
    return d.run(root, entry, options) catch |err| return failed(&r, options, d.at, err);
}

fn reading(arena: std.mem.Allocator, io: std.Io, options: Options) Registry {
    var r: Registry = .init(arena, io, options.loader, options.limits);
    r.own_keywords = options.own_keywords;
    // The document a diagnostic names before any other is read.
    r.failed = options.retrieval orelse registry.default_base;
    return r;
}

/// Whether `value` has at most `depth` arrays and objects in one another. What
/// is read from text was held to it there; a value of the caller's was not.
fn nestsWithin(value: *const Value, depth: usize) bool {
    switch (value.*) {
        .array => |items| {
            if (depth == 0) return false;
            for (items) |*item| if (!nestsWithin(item, depth - 1)) return false;
        },
        .object => |members| {
            if (depth == 0) return false;
            for (members) |*m| if (!nestsWithin(&m.value, depth - 1)) return false;
        },
        else => {},
    }
    return true;
}

/// `err`, which the schema `at` or the document the registry was reading met,
/// with `options.diagnostics` saying where.
fn failed(r: *const Registry, options: Options, at: ?*const Value, err: Error) Error {
    const d = options.diagnostics orelse return err;
    const what = switch (err) {
        error.NoIdentifier => "a document whose draft gives a schema no URI of its own",
        error.DialectMismatch => "a reference to a schema another draft or other vocabularies read",
        error.Irreplaceable => "a reference that means more than the schema it is to",
        error.ReferenceCycle => "a schema that refers to itself",
        else => |other| compiler.reason(other),
    };
    // One that failed to be read names the URI it was read by.
    const scope = switch (err) {
        error.NoIdentifier, error.DialectMismatch, error.Irreplaceable, error.ReferenceCycle => if (at) |value| r.scopes.get(value) else null,
        else => null,
    } orelse {
        d.set(what, &.{r.failed});
        return err;
    };
    // glint-ignore: Z026 -- with no memory for the location, the document's URI is what is said
    d.set(what, &.{scope.place.absolute(r.arena, scope.base, null) catch scope.base});
    return err;
}

/// The member `name` of an object's members.
fn member(members: []const Member, name: []const u8) ?*const Value {
    for (members) |*m| if (std.mem.eql(u8, m.key, name)) return &m.value;
    return null;
}

fn string(v: *const Value) Error![]const u8 {
    return switch (v.*) {
        .string => |text| text,
        else => error.Invalid,
    };
}

/// Whether two schemas read a keyword alike.
fn alike(a: Scope, b: Scope) bool {
    if (a.dialect != b.dialect or !a.vocabularies.eql(b.vocabularies) or a.own_vocabularies.len != b.own_vocabularies.len) return false;
    for (a.own_vocabularies, b.own_vocabularies) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

/// Whether `name` is in `d` a keyword whose value refers to a schema.
fn refers(d: dialect.Dialect, name: []const u8) bool {
    const k, _ = dialect.keyword(d, name) orelse return false;
    return k == .ref or k == .dynamic_ref or k == .recursive_ref;
}

const Bundler = struct {
    arena: std.mem.Allocator,
    registry: *Registry,
    root: *const Value,
    /// The root was given a URI.
    retrieved: bool,
    /// The documents to embed, in the order they were met.
    documents: std.array_hash_map.Auto(*const Value, void) = .empty,
    /// Schemas and documents still to be looked through for references, and
    /// the schemas that were.
    queue: std.ArrayList(*const Value) = .empty,
    seen: std.AutoHashMapUnmanaged(*const Value, void) = .empty,
    /// The schema looked at, for a diagnostic.
    at: ?*const Value = null,

    /// Where a document whose own root cannot have an identifier is, in the
    /// schema that has it for it.
    const within = "/allOf/0";

    fn run(b: *Bundler, options: Options) Error!Value {
        const start = try b.registry.add(options.retrieval, b.root, options.dialect orelse .draft2020_12);
        if (b.root.* != .object and b.root.* != .boolean) return error.Invalid;
        try b.queue.append(b.arena, b.root);
        while (b.queue.pop()) |value| try b.look(value);
        if (b.documents.count() == 0) return b.root.*;
        b.at = b.root;
        const rules = dialect.rules(start.scope.dialect);
        if (rules.identifier == null) return error.NoIdentifier;
        // Only an object refers to anything.
        var members = if (b.identified()) try b.resource(b.root) else try b.copiedMembers(b.root, b.root.object);
        const name = if (rules.vocabularies) "$defs" else "definitions";
        const at = for (members.items, 0..) |m, i| {
            if (std.mem.eql(u8, m.key, name)) break i;
        } else at: {
            try members.append(b.arena, .{ .key = name, .value = .{ .object = &.{} } });
            break :at members.items.len - 1;
        };
        var definitions: std.ArrayList(Member) = .empty;
        switch (members.items[at].value) {
            .object => |own| try definitions.appendSlice(b.arena, own),
            else => return error.Invalid,
        }
        var taken: std.StringHashMapUnmanaged(void) = .empty;
        for (definitions.items) |m| try taken.put(b.arena, m.key, {});
        for (b.documents.keys()) |document| {
            b.at = document;
            var key = b.registry.targetOf(document).scope.base;
            while (taken.contains(key)) key = try b.arena.print("{s}_", .{key});
            try taken.put(b.arena, key, {});
            try definitions.append(b.arena, .{ .key = key, .value = .{ .object = (try b.resource(document)).items } });
        }
        members.items[at].value = .{ .object = definitions.items };
        return .{ .object = members.items };
    }

    /// Looks through `value` for references, each document and schema one leads
    /// to queued. An object is a schema where the registry read it as one.
    fn look(b: *Bundler, value: *const Value) Error!void {
        switch (value.*) {
            .array => |items| for (items) |*item| try b.look(item),
            .object => |members| {
                if (b.registry.scopes.get(value)) |scope| {
                    const entry = try b.seen.getOrPut(b.arena, value);
                    if (entry.found_existing) return;
                    b.at = value;
                    for (members) |*m| if (refers(scope.dialect, m.key)) try b.follow(scope, try string(&m.value));
                }
                for (members) |*m| try b.look(&m.value);
            },
            else => {},
        }
    }

    fn follow(b: *Bundler, scope: Scope, reference: []const u8) Error!void {
        const target = try b.registry.lookup(scope.base, reference, scope.dialect);
        if (target.value.* != .object and target.value.* != .boolean) return error.Invalid;
        const document = target.scope.document;
        // Whoever reads the bundle has the meta-schemas.
        if (metaschemas.get(b.registry.documents.get(document).?) != null) return; // every document was put there
        if (document != b.root) {
            const entry = try b.documents.getOrPut(b.arena, document);
            if (!entry.found_existing) try b.queue.append(b.arena, document);
        }
        // It may be where no schema is expected, and be read as one only now.
        try b.queue.append(b.arena, target.value);
    }

    /// The identifier `document`'s root has, unless a `$ref` hides it.
    fn identifier(b: *const Bundler, document: *const Value) ?*const Value {
        const rules = dialect.rules(b.registry.targetOf(document).scope.dialect);
        if (document.* != .object or b.hides(document)) return null;
        return member(document.object, rules.identifier orelse return null);
    }

    /// Whether `document`'s root is a `$ref` that hides an identifier beside it.
    fn hides(b: *const Bundler, document: *const Value) bool {
        const rules = dialect.rules(b.registry.targetOf(document).scope.dialect);
        return rules.ref_alone and document.* == .object and member(document.object, "$ref") != null;
    }

    /// Whether the root has a URI that others may refer to it by.
    fn identified(b: *const Bundler) bool {
        if (b.retrieved) return true;
        const id = b.identifier(b.root) orelse return false;
        return id.* == .string and !std.mem.startsWith(u8, id.string, "#");
    }

    /// The members of `document`'s root as a resource in another document: its
    /// URI for its identifier, and its draft where it is not the root's.
    fn resource(b: *Bundler, document: *const Value) Error!std.ArrayList(Member) {
        const scope = b.registry.targetOf(document).scope;
        const name = dialect.rules(scope.dialect).identifier orelse return error.NoIdentifier;
        var out: std.ArrayList(Member) = .empty;
        const declared = if (document.* == .object) member(document.object, "$schema") else null;
        if (declared) |v| {
            try out.append(b.arena, .{ .key = "$schema", .value = v.* });
        } else if (!alike(scope, b.registry.targetOf(b.root).scope)) {
            // Its draft has an identifier, and so a meta-schema.
            try out.append(b.arena, .{ .key = "$schema", .value = .{ .string = scope.dialect.uri() orelse return error.NoIdentifier } });
        }
        // An identifier may name an anchor as well.
        const id = if (b.identifier(document)) |v| try string(v) else "";
        const fragment = if (std.mem.findScalar(u8, id, '#')) |h| id[h..] else "";
        try out.append(b.arena, .{ .key = name, .value = .{ .string = if (fragment.len > 1) try b.arena.print("{s}{s}", .{ scope.base, fragment }) else scope.base } });
        const members = switch (document.*) {
            .object => |members| members,
            // `true` is what the identifier alone is.
            .boolean => |allowed| {
                if (!allowed) try out.append(b.arena, .{ .key = "not", .value = .{ .object = &.{} } });
                return out;
            },
            else => return error.Invalid,
        };
        var rest = try b.copiedMembers(document, members);
        var kept: usize = 0;
        for (rest.items) |m| if (!std.mem.eql(u8, m.key, "$schema") and !std.mem.eql(u8, m.key, name)) {
            rest.items[kept] = m;
            kept += 1;
        };
        rest.shrinkRetainingCapacity(kept);
        if (b.hides(document)) {
            const inner = try b.arena.alloc(Value, 1);
            inner[0] = .{ .object = rest.items };
            try out.append(b.arena, .{ .key = "allOf", .value = .{ .array = inner } });
        } else try out.appendSlice(b.arena, rest.items);
        return out;
    }

    fn copied(b: *Bundler, value: *const Value) Error!Value {
        return switch (value.*) {
            .array => |items| {
                const out = try b.arena.alloc(Value, items.len);
                for (items, out) |*item, *to| to.* = try b.copied(item);
                return .{ .array = out };
            },
            .object => |members| .{ .object = (try b.copiedMembers(value, members)).items },
            else => value.*,
        };
    }

    /// `members`, those of `value`, with the references among them as they lead
    /// where they did.
    fn copiedMembers(b: *Bundler, value: *const Value, members: []const Member) Error!std.ArrayList(Member) {
        const scope = b.registry.scopes.get(value);
        var out: std.ArrayList(Member) = try .initCapacity(b.arena, members.len);
        for (members) |*m| {
            const reference = if (scope) |s| refers(s.dialect, m.key) else false;
            out.appendAssumeCapacity(.{ .key = m.key, .value = if (reference) .{ .string = try b.led(scope.?, try string(&m.value)) } else try b.copied(&m.value) });
        }
        return out;
    }

    /// `reference`, in a schema at `scope`, as it is in the bundle.
    fn led(b: *Bundler, scope: Scope, reference: []const u8) Error![]const u8 {
        const to = try b.registry.resource(scope.base, reference);
        const target = b.registry.targetOf(to.root).scope;
        const document = target.document;
        const embedded = document != b.root or b.identified();
        const step = if (embedded and to.root == document and b.hides(document) and isPointer(to.fragment)) within else "";
        const renamed = !std.mem.eql(u8, target.base, to.uri);
        const absolute = scope.document == b.root and document != b.root and !b.identified();
        if (step.len == 0 and !renamed and !absolute) return reference;
        const base = if (std.mem.eql(u8, target.base, scope.base)) "" else target.base;
        if (to.fragment.len == 0 and base.len > 0) return base;
        return b.arena.print("{s}#{s}{s}", .{ base, step, to.fragment });
    }
};

/// Whether `fragment`, percent-encoded or not, is a JSON Pointer to more than
/// the whole, and no anchor.
fn isPointer(fragment: []const u8) bool {
    return std.mem.startsWith(u8, fragment, "/") or std.ascii.startsWithIgnoreCase(fragment, "%2F");
}

const Dereferencer = struct {
    arena: std.mem.Allocator,
    registry: *Registry,
    limits: Limits,
    /// Schemas written so far, and how many are in one another now.
    written: usize = 0,
    depth: usize = 0,
    /// The schemas being written, each in the one before.
    open: std.AutoHashMapUnmanaged(*const Value, void) = .empty,
    /// Where the first is, and as what it is read.
    scope: ?Scope = null,
    /// The schema being written, for a diagnostic.
    at: ?*const Value = null,

    fn run(d: *Dereferencer, root: *const Value, entry: []const u8, options: Options) Error!Value {
        const document = try d.registry.add(options.retrieval, root, options.dialect orelse .draft2020_12);
        const start = try d.registry.lookup(document.scope.base, entry, document.scope.dialect);
        d.scope = start.scope;
        const declared = try d.declaration(start.scope, options.dialect orelse .draft2020_12);
        const made = try d.schema(start.value);
        if (declared == null or made != .object) return made;
        const out = try d.arena.alloc(Member, made.object.len + 1);
        out[0] = .{ .key = "$schema", .value = declared.? };
        @memcpy(out[1..], made.object);
        return .{ .object = out };
    }

    /// The `$schema` a schema at `scope` is read by on its own, null where it is
    /// read as `otherwise`, the draft of one that has none.
    fn declaration(d: *Dereferencer, scope: Scope, otherwise: dialect.Dialect) Error!?Value {
        const resource = d.registry.resources.get(scope.base) orelse scope.document;
        for ([_]*const Value{ resource, scope.document }) |root| {
            if (root.* != .object) continue;
            const declared = member(root.object, "$schema") orelse continue;
            if (alike(d.registry.targetOf(root).scope, scope)) return declared.*;
        }
        // It was read as the document that referred to it was, by its draft alone
        // or by a meta-schema of the caller's, which has no name here.
        if (scope.vocabularies.eql(dialect.defaults(scope.dialect)) and scope.own_vocabularies.len == 0) {
            if (scope.dialect == otherwise) return null;
            return if (scope.dialect.uri()) |uri| .{ .string = uri } else null;
        }
        return error.DialectMismatch;
    }

    /// `value`, a schema, with every reference in it replaced.
    fn schema(d: *Dereferencer, value: *const Value) Error!Value {
        d.written += 1;
        if (d.written > d.limits.subschemas or d.depth >= d.limits.reference_chain) return error.TooLarge;
        const members = switch (value.*) {
            .object => |members| members,
            .boolean => return value.*,
            else => return error.Invalid,
        };
        const outside = d.at;
        d.at = value;
        const scope = d.registry.targetOf(value).scope;
        if (!alike(scope, d.scope.?)) return error.DialectMismatch; // `run` set it
        if ((try d.open.getOrPut(d.arena, value)).found_existing) return error.ReferenceCycle;
        d.depth += 1;
        const rules = dialect.rules(scope.dialect);
        if (rules.discriminator and member(members, "discriminator") != null and namesBranches(members)) return error.Irreplaceable;
        const alone = rules.ref_alone and member(members, "$ref") != null;
        var out: std.ArrayList(Member) = .empty;
        var targets: std.ArrayList(Value) = .empty;
        for (members) |*m| {
            const k: ?dialect.Keyword = if (dialect.keyword(scope.dialect, m.key)) |known| known[0] else null;
            if (k) |keyword| switch (keyword) {
                .ref, .dynamic_ref, .recursive_ref => {
                    try targets.append(d.arena, try d.target(scope, keyword, try string(&m.value)));
                    continue;
                },
                .id, .schema, .anchor, .dynamic_anchor, .recursive_anchor, .defs, .definitions => continue,
                else => {},
            };
            if (alone) continue;
            const shape = dialect.shape(scope.dialect, m.key) orelse {
                try out.append(d.arena, m.*);
                continue;
            };
            // `definitions` and `dependencies` in a draft that has neither.
            if (k == null) continue;
            try out.append(d.arena, .{ .key = m.key, .value = try d.applied(shape, &m.value) });
        }
        // It is open no more: what refers to it from beside it is no cycle.
        d.depth -= 1;
        _ = d.open.remove(value);
        d.at = outside;
        if (targets.items.len == 0) return .{ .object = out.items };
        if (targets.items.len == 1 and out.items.len == 0) return targets.items[0];
        for (out.items) |*m| if (std.mem.eql(u8, m.key, "allOf") and m.value == .array) {
            m.value = .{ .array = try std.mem.concat(d.arena, Value, &.{ m.value.array, targets.items }) };
            return .{ .object = out.items };
        };
        try out.append(d.arena, .{ .key = "allOf", .value = .{ .array = targets.items } });
        return .{ .object = out.items };
    }

    /// The schema `reference` is to, written out, where it is that schema
    /// whatever the instance.
    fn target(d: *Dereferencer, scope: Scope, keyword: dialect.Keyword, reference: []const u8) Error!Value {
        const found = try d.registry.lookup(scope.base, reference, scope.dialect);
        const searches = switch (keyword) {
            .dynamic_ref => try d.registry.dynamicAnchorName(scope.base, reference) != null,
            .recursive_ref => found.scope.recursive_anchor,
            else => false,
        };
        if (searches) return error.Irreplaceable;
        return d.schema(found.value);
    }

    /// The value of a keyword that holds schemas as `shape` says.
    fn applied(d: *Dereferencer, shape: dialect.Shape, value: *const Value) Error!Value {
        return switch (shape) {
            .one => d.schema(value),
            .list => d.list(value),
            .one_or_list => if (value.* == .array) d.list(value) else d.schema(value),
            .map => {
                if (value.* != .object) return error.Invalid;
                const out = try d.arena.alloc(Member, value.object.len);
                for (value.object, out) |*m, *to| {
                    // The names a member requires, in `dependencies`.
                    to.* = .{ .key = m.key, .value = if (m.value == .array) m.value else try d.schema(&m.value) };
                }
                return .{ .object = out };
            },
        };
    }

    fn list(d: *Dereferencer, value: *const Value) Error!Value {
        if (value.* != .array) return error.Invalid;
        const out = try d.arena.alloc(Value, value.array.len);
        for (value.array, out) |*item, *to| to.* = try d.schema(item);
        return .{ .array = out };
    }
};

/// Whether a branch of the `oneOf` or `anyOf` beside a `discriminator` is a
/// reference, whose name it is told by.
fn namesBranches(members: []const Member) bool {
    for ([_][]const u8{ "oneOf", "anyOf" }) |name| {
        const branches = member(members, name) orelse continue;
        if (branches.* != .array) continue;
        for (branches.array) |branch| if (branch == .object and member(branch.object, "$ref") != null) return true;
    }
    return false;
}
