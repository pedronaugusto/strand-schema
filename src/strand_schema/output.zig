//! What a validation says beside its verdict: why an instance is invalid, one
//! `Record` a failing keyword, each with its `Cause`, the values the failure
//! turned on in fields a program reads; what a valid one is annotated with, one
//! `Annotation` a keyword; and either `write`n as JSON in the forms
//! 2020-12's §12 gives.
const std = @import("std");
const strand = @import("strand");
const Decimal = @import("Decimal.zig");
const Limits = @import("Limits.zig");
const Location = @import("Location.zig");
const Program = @import("Program.zig");

const Value = strand.json.Value;

/// Why an invalid instance is invalid: one failing keyword.
pub const Record = struct {
    /// The JSON Pointer to the value that failed.
    instance_location: []const u8,
    /// The path through the schema to the keyword, references and all.
    keyword_location: []const u8,
    /// The keyword's absolute location: its resource's URI and the pointer.
    absolute_keyword_location: []const u8,
    /// The values the failure turned on.
    cause: Cause,
    /// `cause` in a sentence, a long value cut.
    message: []const u8,
    /// The schemas entered on the way, the first the one validation started at.
    entered: []const Entered = &.{},
};

/// What a keyword says of a value that is valid against its schema.
pub const Annotation = struct {
    /// The JSON Pointer to the value.
    instance_location: []const u8,
    /// The path through the schema to the keyword, references and all.
    keyword_location: []const u8,
    /// The keyword's absolute location: its resource's URI and the pointer.
    absolute_keyword_location: []const u8,
    /// The keyword's own value; or for one that applies schemas to members the
    /// names of those it applied one to, for `contains` the positions of the
    /// items valid against it, and for the others over items how far they
    /// went, as 2020-12's §10.3 and §11 have each: the last position, or `true`
    /// for every item.
    value: Value,
    /// The schemas entered on the way, the first the one validation started at.
    entered: []const Entered = &.{},
};

/// A schema on the way to a keyword that a reference led to, or that has a
/// URI of its own: the keyword location up to `at` is where it was entered, and
/// `place.absolute` of `base` where it is. What follows, up to the next, is
/// the pointer within it. `place` is the schema's.
pub const Entered = struct { at: usize, base: []const u8, place: *const Location.Place };

/// What a keyword that failed turned on: a field for each kind of failure. A
/// limit, a name or a value of the schema's is as the schema writes it, and a
/// number found as the instance does, neither rounded.
pub const Cause = union(enum) {
    /// The schema is `false`, and no keyword over members or items led to it.
    false_schema,
    /// A member whose schema is `false`: one `additionalProperties: false` or
    /// its kin allows no value of. The record's instance location is the
    /// member's own.
    unexpected_member: []const u8,
    /// An item whose schema is `false`, by its position.
    unexpected_item: u64,
    type: Mismatch,
    /// The value the schema requires.
    @"const": Value,
    /// The values the schema lists.
    @"enum": []const Value,
    minimum: Bound,
    exclusive_minimum: Bound,
    maximum: Bound,
    exclusive_maximum: Bound,
    multiple_of: Bound,
    min_length: Count,
    max_length: Count,
    min_items: Count,
    max_items: Count,
    min_properties: Count,
    max_properties: Count,
    /// The pattern no part of the string matches.
    pattern: []const u8,
    /// The format the value is not of, by its name.
    format: []const u8,
    /// The encoding the string is not in, by its name.
    content_encoding: []const u8,
    /// The media type the content is no document of.
    content_media_type: []const u8,
    /// The document the string holds is invalid. What of it failed has no
    /// location in the instance, and is not said.
    content_schema,
    /// The first two equal items, by position.
    unique_items: Pair,
    contains: Contained,
    /// Every required name the object does not have.
    required: []const []const u8,
    /// Every name another member requires and the object does not have.
    dependent_required: []const Dependent,
    /// The name `propertyNames` refuses.
    property_names: []const u8,
    /// No branch is valid; each branch's own failures are records beside this.
    any_of,
    /// The branches that are valid, by position: none, or more than one.
    one_of: []const u64,
    /// The member a `discriminator` reads names no branch.
    discriminator: Unnamed,
    /// A keyword of the caller's refuses the value.
    own_keyword: Refusal,
    /// The schema that must not be valid is.
    not,
    /// The items nothing evaluated and their schema refuses, by position, at
    /// most `Limits.errors` of them.
    unevaluated_items: []const u64,
    /// The members nothing evaluated and their schema refuses, at most
    /// `Limits.errors` of them.
    unevaluated_properties: []const []const u8,

    pub const Mismatch = struct {
        expected: Program.Types,
        /// What the value is; `integer` for a number with no fractional part.
        found: Program.Type,
    };

    /// A number past a bound, both as written.
    pub const Bound = struct { limit: []const u8, found: []const u8 };

    /// A length or a count past a bound.
    pub const Count = struct { limit: u64, found: u64 };

    /// Two items, by position.
    pub const Pair = struct { first: u64, second: u64 };

    /// How many items are valid against the schema of `contains`, and how
    /// many must be.
    pub const Contained = struct { min: u64, max: ?u64, found: u64 };

    /// The member that should name an object's schema, and what is there.
    pub const Unnamed = struct { property: []const u8, found: Tag };
    pub const Tag = union(enum) {
        missing,
        /// A value that is no string.
        other,
        /// A string that names no branch.
        text: []const u8,
    };

    /// A keyword of the caller's, by its name, and what it says is wrong.
    pub const Refusal = struct { name: []const u8, reason: []const u8 };

    /// `member` is there and requires `missing`, which is not.
    pub const Dependent = struct { member: []const u8, missing: []const u8 };

    /// The cause in a sentence with its values, each text cut at 64 bytes and
    /// each list at eight.
    pub fn write(c: Cause, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (c) {
            .false_schema => try w.writeAll("no value is allowed here"),
            .unexpected_member => |name| {
                try w.writeAll("the member ");
                try quote(w, name);
                try w.writeAll(" is not allowed");
            },
            .unexpected_item => |i| try w.print("the item at {d} is not allowed", .{i}),
            .type => |m| {
                try w.writeAll("the value is of type ");
                try w.writeAll(@tagName(m.found));
                try w.writeAll(", not ");
                var types = m.expected.iterator();
                var first = true;
                while (types.next()) |t| {
                    if (!first) try w.writeAll(" or ");
                    first = false;
                    try w.writeAll(@tagName(t));
                }
                if (first) try w.writeAll("any the schema names");
            },
            .@"const" => |v| {
                try w.writeAll("the value is not ");
                try value(w, v);
            },
            .@"enum" => |values| {
                try w.writeAll("the value is none of ");
                try list(w, Value, values, value);
            },
            .minimum => |b| try bound(w, b, "below the minimum"),
            .exclusive_minimum => |b| try bound(w, b, "not above the exclusive minimum"),
            .maximum => |b| try bound(w, b, "above the maximum"),
            .exclusive_maximum => |b| try bound(w, b, "not below the exclusive maximum"),
            .multiple_of => |b| try bound(w, b, "not a multiple of"),
            .min_length => |n| try w.print("the string is {d} characters long, shorter than {d}", .{ n.found, n.limit }),
            .max_length => |n| try w.print("the string is {d} characters long, longer than {d}", .{ n.found, n.limit }),
            .min_items => |n| try w.print("the array has {d} items, fewer than {d}", .{ n.found, n.limit }),
            .max_items => |n| try w.print("the array has {d} items, more than {d}", .{ n.found, n.limit }),
            .min_properties => |n| try w.print("the object has {d} members, fewer than {d}", .{ n.found, n.limit }),
            .max_properties => |n| try w.print("the object has {d} members, more than {d}", .{ n.found, n.limit }),
            .pattern => |source| {
                try w.writeAll("the string does not match the pattern ");
                try quote(w, source);
            },
            .format => |name| {
                try w.writeAll("the value is not of the format ");
                try quote(w, name);
            },
            .content_encoding => |name| {
                try w.writeAll("the string is not in the encoding ");
                try quote(w, name);
            },
            .content_media_type => |name| {
                try w.writeAll("the content is no document of the media type ");
                try quote(w, name);
            },
            .content_schema => try w.writeAll("the content is invalid against contentSchema"),
            .unique_items => |pair| try w.print("the items at {d} and {d} are equal", .{ pair.first, pair.second }),
            .contains => |n| {
                try w.print("{d} items are valid against contains, where at least {d}", .{ n.found, n.min });
                if (n.max) |max| try w.print(" and at most {d}", .{max});
                try w.writeAll(" must be");
            },
            .required => |names| {
                try w.writeAll("the object lacks ");
                try list(w, []const u8, names, quote);
            },
            .dependent_required => |missing| {
                try w.writeAll("the object lacks ");
                try list(w, Dependent, missing, dependent);
            },
            .property_names => |name| {
                try w.writeAll("the name ");
                try quote(w, name);
                try w.writeAll(" is not allowed");
            },
            .any_of => try w.writeAll("the value is valid against no schema of anyOf"),
            .one_of => |valid| if (valid.len == 0) {
                try w.writeAll("the value is valid against no schema of oneOf");
            } else {
                try w.writeAll("the value is valid against more than one schema of oneOf, those at ");
                try list(w, u64, valid, position);
            },
            .discriminator => |d| {
                try w.writeAll("the member ");
                try quote(w, d.property);
                switch (d.found) {
                    .missing => try w.writeAll(", which names the object's schema, is missing"),
                    .other => try w.writeAll(", which names the object's schema, is no string"),
                    .text => |name| {
                        try w.writeAll(" names no schema: ");
                        try quote(w, name);
                    },
                }
            },
            .own_keyword => |own| {
                try quote(w, own.name);
                try w.writeAll(" refuses the value: ");
                try cut(w, own.reason);
            },
            .not => try w.writeAll("the value is valid against the schema of not"),
            .unevaluated_items => |items| {
                try w.writeAll("no keyword allows the items at ");
                try list(w, u64, items, position);
            },
            .unevaluated_properties => |names| {
                try w.writeAll("no keyword allows the members ");
                try list(w, []const u8, names, quote);
            },
        }
    }
};

/// The forms of 2020-12's §12.4: the verdict alone; each unit in a list; or the
/// units under the schemas they came through, one with a single unit below it
/// standing for both. The fourth, `verbose`, is not made.
pub const Format = enum { flag, basic, detailed };

/// What a validation gave: the verdict, and what was asked for with it.
pub const Result = struct {
    valid: bool,
    errors: []const Record = &.{},
    annotations: []const Annotation = &.{},
};

pub const WriteError = std.Io.Writer.Error || Decimal.ParseError || error{OutOfMemory};

/// `result` as JSON in `format`: its errors where it is invalid, its
/// annotations where not. What it needs to do so is on `gpa` and given back. An
/// annotation's number in a spelling that JSON has not (`0x10`, from a schema
/// in another format) is written by its value, within `Limits`' default
/// `exponent`.
pub fn write(w: *std.Io.Writer, gpa: std.mem.Allocator, format: Format, result: Result) WriteError!void {
    if (format == .flag) return w.print("{{\"valid\":{}}}", .{result.valid});
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(gpa);
    if (result.valid) {
        for (result.annotations) |*a| try units.append(gpa, .{ .keyword = a.keyword_location, .instance = a.instance_location, .absolute = a.absolute_keyword_location, .entered = a.entered, .says = .{ .annotation = &a.value } });
    } else {
        for (result.errors) |*r| try units.append(gpa, .{ .keyword = r.keyword_location, .instance = r.instance_location, .absolute = r.absolute_keyword_location, .entered = r.entered, .says = .{ .@"error" = r.message } });
    }
    if (format == .detailed) return detailed(w, gpa, result.valid, units.items);
    try w.print("{{\"valid\":{}", .{result.valid});
    if (!result.valid or units.items.len > 0) {
        try w.writeAll(below(result.valid));
        for (units.items, 0..) |unit, i| {
            if (i > 0) try w.writeByte(',');
            try head(w, gpa, result.valid, .{ .keyword = unit.keyword, .instance = unit.instance, .of = unit }, unit.says);
            try w.writeByte('}');
        }
        try w.writeByte(']');
    }
    try w.writeByte('}');
}

/// An error or an annotation to write.
const Unit = struct {
    keyword: []const u8,
    instance: []const u8,
    absolute: []const u8,
    entered: []const Entered,
    says: union(enum) { @"error": []const u8, annotation: *const Value },
};

/// Where in both documents, the keyword location a part of `of`'s.
const Spot = struct { keyword: []const u8, instance: []const u8, of: ?Unit };

/// What begins the list of a unit's own.
fn below(valid: bool) []const u8 {
    return if (valid) ",\"annotations\":[" else ",\"errors\":[";
}

/// A unit's object up to the units it holds, not closed.
fn head(w: *std.Io.Writer, gpa: std.mem.Allocator, valid: bool, spot: Spot, says: ?@FieldType(Unit, "says")) WriteError!void {
    try w.print("{{\"valid\":{},\"keywordLocation\":", .{valid});
    try std.json.Stringify.encodeJsonString(spot.keyword, .{}, w);
    if (spot.of) |unit| if (try absoluteOf(gpa, unit, spot.keyword.len)) |absolute| {
        defer gpa.free(absolute);
        try w.writeAll(",\"absoluteKeywordLocation\":\"");
        try writeUri(w, absolute);
        try w.writeByte('"');
    };
    try w.writeAll(",\"instanceLocation\":");
    try std.json.Stringify.encodeJsonString(spot.instance, .{}, w);
    switch (says orelse return) {
        .@"error" => |message| {
            try w.writeAll(",\"error\":");
            try std.json.Stringify.encodeJsonString(message, .{}, w);
        },
        .annotation => |v| {
            try w.writeAll(",\"annotation\":");
            try writeJson(w, gpa, v.*);
        },
    }
}

/// The absolute location of the first `length` bytes of `unit`'s keyword
/// location, on `gpa`: from the last schema entered before there. Null where the
/// unit does not say which were.
fn absoluteOf(gpa: std.mem.Allocator, unit: Unit, length: usize) error{OutOfMemory}!?[]const u8 {
    if (length == unit.keyword.len) return try gpa.dupe(u8, unit.absolute);
    var last: ?Entered = null;
    for (unit.entered) |entered| {
        if (entered.at <= length) last = entered;
    }
    const from = last orelse return null;
    const start = try from.place.absolute(gpa, from.base, null);
    defer gpa.free(start);
    return try std.mem.concat(gpa, u8, &.{ start, unit.keyword[from.at..length] });
}

/// `text`, a URI whose fragment is a JSON Pointer as it stands, with what a URI
/// may not have in it percent-encoded (RFC 3986 §3.5; RFC 6901 §6).
fn writeUri(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    const fragment = std.mem.findScalar(u8, text, '#') orelse text.len;
    for (text, 0..) |c, i| {
        const kept = std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-._~!$&'()*+,;=:@/?", c) != null;
        // Before the fragment it is a URI already, or an IRI, or what a caller
        // gave for one.
        if (if (i <= fragment) std.ascii.isGraphical(c) and c != '"' and c != '\\' else kept) try w.writeByte(c) else try w.print("%{X:0>2}", .{c});
    }
}

/// `v` as JSON. A schema's own value: `Limits.depth` bounds how deep.
fn writeJson(w: *std.Io.Writer, gpa: std.mem.Allocator, v: Value) WriteError!void {
    switch (v) {
        .null_value => try w.writeAll("null"),
        .boolean => |b| try w.writeAll(if (b) "true" else "false"),
        .number => |text| try writeNumber(w, gpa, text),
        .string => |text| try std.json.Stringify.encodeJsonString(text, .{}, w),
        .array => |items| {
            try w.writeByte('[');
            for (items, 0..) |item, i| {
                if (i > 0) try w.writeByte(',');
                try writeJson(w, gpa, item);
            }
            try w.writeByte(']');
        },
        .object => |members| {
            try w.writeByte('{');
            for (members, 0..) |m, i| {
                if (i > 0) try w.writeByte(',');
                try std.json.Stringify.encodeJsonString(m.key, .{}, w);
                try w.writeByte(':');
                try writeJson(w, gpa, m.value);
            }
            try w.writeByte('}');
        },
    }
}

fn writeNumber(w: *std.Io.Writer, gpa: std.mem.Allocator, text: []const u8) WriteError!void {
    if (isJsonNumber(text)) return w.writeAll(text);
    const most = (Limits{}).exponent;
    const buffer = try gpa.alloc(u8, Decimal.room(text, most));
    defer gpa.free(buffer);
    const n = try Decimal.parse(text, buffer, most);
    if (n.isZero()) return w.writeByte('0');
    if (n.negative) try w.writeByte('-');
    try w.writeAll(n.digits);
    if (n.exponent != 0) try w.print("e{d}", .{n.exponent});
}

/// Whether `text` is a number as RFC 8259's §6 spells one.
fn isJsonNumber(text: []const u8) bool {
    var rest = if (std.mem.startsWith(u8, text, "-")) text[1..] else text;
    const whole = digitsAt(rest);
    if (whole == 0 or (whole > 1 and rest[0] == '0')) return false;
    rest = rest[whole..];
    if (std.mem.startsWith(u8, rest, ".")) {
        const n = digitsAt(rest[1..]);
        if (n == 0) return false;
        rest = rest[1 + n ..];
    }
    if (rest.len > 0 and (rest[0] == 'e' or rest[0] == 'E')) {
        rest = rest[1..];
        if (rest.len > 0 and (rest[0] == '+' or rest[0] == '-')) rest = rest[1..];
        const n = digitsAt(rest);
        if (n == 0) return false;
        rest = rest[n..];
    }
    return rest.len == 0;
}

/// How many digits `text` begins with.
fn digitsAt(text: []const u8) usize {
    for (text, 0..) |c, i| if (!std.ascii.isDigit(c)) return i;
    return text.len;
}

/// What follows a keyword in a keyword location before the next one, and
/// whether the schema there is applied to a member or an item; for any keyword
/// not here nothing, and to the same value.
const Way = struct { then: enum { nothing, name, position, maybe_position } = .nothing, descends: bool = false };
const ways: std.StaticStringMap(Way) = .initComptime(.{
    .{ "properties", Way{ .then = .name, .descends = true } },
    .{ "patternProperties", Way{ .then = .name, .descends = true } },
    .{ "additionalProperties", Way{ .descends = true } },
    .{ "unevaluatedProperties", Way{ .descends = true } },
    .{ "prefixItems", Way{ .then = .position, .descends = true } },
    .{ "items", Way{ .then = .maybe_position, .descends = true } },
    .{ "additionalItems", Way{ .descends = true } },
    .{ "unevaluatedItems", Way{ .descends = true } },
    .{ "contains", Way{ .descends = true } },
    .{ "dependentSchemas", Way{ .then = .name } },
    .{ "dependencies", Way{ .then = .name } },
    .{ "allOf", Way{ .then = .position } },
    .{ "anyOf", Way{ .then = .position } },
    .{ "oneOf", Way{ .then = .position } },
});

/// The schemas units came through, each once at each value: a tree, its root
/// first.
const Tree = struct {
    gpa: std.mem.Allocator,
    branches: std.ArrayList(Branch) = .empty,
    /// Each branch by the one it is under and the steps from there.
    known: std.HashMapUnmanaged(Key, u32, Key.Context, std.hash_map.default_max_load_percentage) = .empty,

    const Branch = struct {
        spot: Spot,
        says: ?@FieldType(Unit, "says") = null,
        /// The first and the last under it, and the next beside it.
        first: ?u32 = null,
        last: ?u32 = null,
        next: ?u32 = null,
    };

    const Key = struct {
        under: u32,
        keyword: []const u8,
        instance: []const u8,

        const Context = struct {
            pub fn hash(_: Context, key: Key) u64 {
                var h: std.hash.Wyhash = .init(key.under);
                h.update(key.keyword);
                h.update("#");
                h.update(key.instance);
                return h.final();
            }

            pub fn eql(_: Context, a: Key, b: Key) bool {
                return a.under == b.under and std.mem.eql(u8, a.keyword, b.keyword) and std.mem.eql(u8, a.instance, b.instance);
            }
        };
    };

    fn deinit(t: *Tree) void {
        t.branches.deinit(t.gpa);
        t.known.deinit(t.gpa);
    }

    /// Puts `unit` under the schemas it came through.
    fn add(t: *Tree, unit: Unit) error{OutOfMemory}!void {
        if (t.branches.items.len == 0) try t.branches.append(t.gpa, .{ .spot = .{ .keyword = "", .instance = "", .of = unit } });
        var at: u32 = 0;
        var under: u32 = 0;
        var k: usize = 0;
        var i: usize = 0;
        while (k < unit.keyword.len) {
            const way = ways.get(unit.keyword[k + 1 .. stepEnd(unit.keyword, k)]) orelse Way{};
            const after = stepEnd(unit.keyword, k);
            const more = switch (way.then) {
                .nothing => false,
                .name, .position => after < unit.keyword.len,
                .maybe_position => after + 1 < unit.keyword.len and std.ascii.isDigit(unit.keyword[after + 1]),
            };
            under = at;
            at = try t.step(at, unit, &k, &i, way.descends and !more);
            if (!more) continue;
            under = at;
            at = try t.step(at, unit, &k, &i, way.descends);
        }
        const branch = &t.branches.items[at];
        if (branch.says == null) {
            branch.says = unit.says;
            return;
        }
        // A second of one keyword over one value.
        const beside = try t.append(under, branch.spot);
        t.branches.items[beside].says = unit.says;
    }

    /// The branch one step of the keyword location past `k` from `under`, and
    /// with `descends` one of the instance's past `i`.
    fn step(t: *Tree, under: u32, unit: Unit, k: *usize, i: *usize, descends: bool) error{OutOfMemory}!u32 {
        const from = k.*;
        const at = i.*;
        k.* = stepEnd(unit.keyword, from);
        if (descends and at < unit.instance.len) i.* = stepEnd(unit.instance, at);
        const entry = try t.known.getOrPut(t.gpa, .{ .under = under, .keyword = unit.keyword[from..k.*], .instance = unit.instance[at..i.*] });
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = try t.append(under, .{ .keyword = unit.keyword[0..k.*], .instance = unit.instance[0..i.*], .of = unit });
        return entry.value_ptr.*;
    }

    fn append(t: *Tree, under: u32, spot: Spot) error{OutOfMemory}!u32 {
        const made: u32 = @intCast(t.branches.items.len);
        try t.branches.append(t.gpa, .{ .spot = spot });
        const parent = &t.branches.items[under];
        if (parent.last) |last| t.branches.items[last].next = made else parent.first = made;
        parent.last = made;
        return made;
    }
};

/// Where the step of the pointer `text` that begins at `from` ends.
fn stepEnd(text: []const u8, from: usize) usize {
    return std.mem.findScalarPos(u8, text, from + 1, '/') orelse text.len;
}

/// `units` under the schemas they came through, with no recursion: a location
/// may be as long as the references it went through.
fn detailed(w: *std.Io.Writer, gpa: std.mem.Allocator, valid: bool, units: []const Unit) WriteError!void {
    var tree: Tree = .{ .gpa = gpa };
    defer tree.deinit();
    for (units) |unit| try tree.add(unit);
    if (tree.branches.items.len == 0) try tree.branches.append(gpa, .{ .spot = .{ .keyword = "", .instance = "", .of = null } });
    const branches = tree.branches.items;
    // The next branch to write in each list open.
    var open: std.ArrayList(?u32) = .empty;
    defer open.deinit(gpa);
    try head(w, gpa, valid, branches[0].spot, branches[0].says);
    if (branches[0].first == null) {
        if (!valid and branches[0].says == null) try w.writeAll(",\"errors\":[]");
        return w.writeByte('}');
    }
    try w.writeAll(below(valid));
    try open.append(gpa, branches[0].first);
    while (open.items.len > 0) {
        const top = &open.items[open.items.len - 1];
        const at = top.* orelse {
            _ = open.pop();
            try w.writeAll("]}");
            if (open.items.len > 0 and open.items[open.items.len - 1] != null) try w.writeByte(',');
            continue;
        };
        top.* = branches[at].next;
        // One that says nothing and has one below it is that one (§12.4.3).
        var shown_as = at;
        while (branches[shown_as].says == null and branches[shown_as].first != null and branches[shown_as].first == branches[shown_as].last) shown_as = branches[shown_as].first.?;
        const branch = branches[shown_as];
        try head(w, gpa, valid, branch.spot, branch.says);
        if (branch.first) |first| {
            try w.writeAll(below(valid));
            try open.append(gpa, first);
        } else {
            try w.writeByte('}');
            if (top.* != null) try w.writeByte(',');
        }
    }
}

/// How much of a text and of a list a sentence holds.
const shown_bytes = 64;
const shown_entries = 8;

/// The first of `entries`, each by `one`, and how many there are after them.
fn list(w: *std.Io.Writer, comptime T: type, entries: []const T, comptime one: fn (*std.Io.Writer, T) std.Io.Writer.Error!void) std.Io.Writer.Error!void {
    for (entries[0..@min(entries.len, shown_entries)], 0..) |entry, i| {
        if (i > 0) try w.writeAll(", ");
        try one(w, entry);
    }
    if (entries.len > shown_entries) try w.print(" and {d} more", .{entries.len - shown_entries});
}

fn position(w: *std.Io.Writer, i: u64) std.Io.Writer.Error!void {
    try w.print("{d}", .{i});
}

fn dependent(w: *std.Io.Writer, d: Cause.Dependent) std.Io.Writer.Error!void {
    try quote(w, d.missing);
    try w.writeAll(", which ");
    try quote(w, d.member);
    try w.writeAll(" requires");
}

fn bound(w: *std.Io.Writer, b: Cause.Bound, comptime relation: []const u8) std.Io.Writer.Error!void {
    try cut(w, b.found);
    try w.writeAll(" is " ++ relation ++ " ");
    try cut(w, b.limit);
}

/// `text` as JSON writes it, its first `shown_bytes` where it is longer.
fn quote(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    const n = shown(text);
    try std.json.Stringify.encodeJsonString(text[0..n], .{}, w);
    if (n < text.len) try w.writeAll("...");
}

/// `text` as it stands, its first `shown_bytes` where it is longer.
fn cut(w: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    const n = shown(text);
    try w.writeAll(text[0..n]);
    if (n < text.len) try w.writeAll("...");
}

/// How much of `text` is shown, ending where a character does.
fn shown(text: []const u8) usize {
    if (text.len <= shown_bytes) return text.len;
    var n: usize = shown_bytes;
    while (n > 0 and (text[n] & 0xC0) == 0x80) n -= 1;
    return n;
}

fn value(w: *std.Io.Writer, v: Value) std.Io.Writer.Error!void {
    switch (v) {
        .null_value => try w.writeAll("null"),
        .boolean => |b| try w.writeAll(if (b) "true" else "false"),
        .number => |text| try cut(w, text),
        .string => |text| try quote(w, text),
        .array => |items| try w.print("an array of {d}", .{items.len}),
        .object => |members| try w.print("an object of {d}", .{members.len}),
    }
}

const testing = std.testing;

fn expectSentence(want: []const u8, c: Cause) !void {
    var buffer: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try c.write(&w);
    try testing.expectEqualStrings(want, w.buffered());
}

test "a cause reads as a sentence with its values" {
    try expectSentence("the member \"a\\\"b\" is not allowed", .{ .unexpected_member = "a\"b" });
    try expectSentence("the value is of type string, not object or integer", .{ .type = .{ .expected = .initMany(&.{ .integer, .object }), .found = .string } });
    try expectSentence("-300 is below the minimum -273.15", .{ .minimum = .{ .limit = "-273.15", .found = "-300" } });
    try expectSentence("the value is none of 1, \"a\", null, an array of 0", .{ .@"enum" = &.{ .{ .number = "1" }, .{ .string = "a" }, .null_value, .{ .array = &.{} } } });
    try expectSentence("the object lacks \"b\", which \"a\" requires", .{ .dependent_required = &.{.{ .member = "a", .missing = "b" }} });
    try expectSentence("3 items are valid against contains, where at least 1 and at most 2 must be", .{ .contains = .{ .min = 1, .max = 2, .found = 3 } });
    try expectSentence("\"even\" refuses the value: 3 is odd", .{ .own_keyword = .{ .name = "even", .reason = "3 is odd" } });
    try expectSentence("the member \"pet\" names no schema: \"Cow\"", .{ .discriminator = .{ .property = "pet", .found = .{ .text = "Cow" } } });
    try expectSentence("the value is valid against more than one schema of oneOf, those at 0, 2", .{ .one_of = &.{ 0, 2 } });
}

test "an absolute location is written with what a URI may not have percent-encoded, on either side of its fragment" {
    var buffer: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try write(&w, testing.allocator, .basic, .{ .valid = false, .errors = &.{.{
        .instance_location = "",
        .keyword_location = "/$ref/type",
        .absolute_keyword_location = "file:///a b\n\"\\\x7f/\u{e9}#/$defs/^\u{e9}/type",
        .cause = .false_schema,
        .message = "m",
    }} });
    try testing.expectEqualStrings("{\"valid\":false,\"errors\":[{\"valid\":false,\"keywordLocation\":\"/$ref/type\"," ++
        "\"absoluteKeywordLocation\":\"file:///a%20b%0A%22%5C%7F/%C3%A9#/$defs/%5E%C3%A9/type\"," ++
        "\"instanceLocation\":\"\",\"error\":\"m\"}]}", w.buffered());
}

test "a sentence cuts a long text where a character ends, and a long list" {
    // 63 bytes and a character of two: the cut falls before it.
    const most: [63]u8 = @splat('a');
    try expectSentence("the string does not match the pattern \"" ++ most ++ "\"...", .{ .pattern = &most ++ "é" });
    try expectSentence("the string does not match the pattern \"" ++ most ++ "a\"", .{ .pattern = &most ++ "a" });
    const positions: [10]u64 = @splat(7);
    try expectSentence("no keyword allows the items at 7, 7, 7, 7, 7, 7, 7, 7 and 2 more", .{ .unevaluated_items = &positions });
}
