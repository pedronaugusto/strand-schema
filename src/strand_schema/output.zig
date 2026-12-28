//! What a validation says beside its verdict: why an instance is invalid, one
//! `Record` a failing keyword, each with its `Cause`, the values the failure
//! turned on in fields a program reads.
const std = @import("std");
const strand = @import("strand");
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
};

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

test "a sentence cuts a long text where a character ends, and a long list" {
    // 63 bytes and a character of two: the cut falls before it.
    const most: [63]u8 = @splat('a');
    try expectSentence("the string does not match the pattern \"" ++ most ++ "\"...", .{ .pattern = &most ++ "é" });
    try expectSentence("the string does not match the pattern \"" ++ most ++ "a\"", .{ .pattern = &most ++ "a" });
    const positions: [10]u64 = @splat(7);
    try expectSentence("no keyword allows the items at 7, 7, 7, 7, 7, 7, 7, 7 and 2 more", .{ .unevaluated_items = &positions });
}
