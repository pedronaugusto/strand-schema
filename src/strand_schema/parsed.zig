//! A value already parsed, read as its text would be: an access over a tree,
//! with what the evaluator asks of strand's own over a text. It checks what a
//! reader checks of text and a tree made by hand may lack: that a string is
//! UTF-8, a value passed over as well, and that nothing nests past
//! `Limits.depth`. It copies only what is compared whole of a
//! `std.json.Value`, within `Limits.allocation`.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Limits = @import("Limits.zig");

const Value = strand.json.Value;
const Member = strand.core.Pair([]const u8, Value);
const Bytes = aegis.units.Bytes(usize);

/// Why a tree is not read.
pub const TreeError = error{
    OutOfMemory,
    /// A string or a member's name that is not UTF-8.
    InvalidUtf8,
    /// A value nested past `Limits.depth`.
    DepthLimit,
    /// Values compared whole that take more than `Limits.allocation`.
    AllocationLimit,
    /// A NaN or an infinity, compared whole.
    UnsupportedValue,
    /// A value of a kind JSON has none of. A format has some; no tree does.
    UnexpectedType,
};

/// A tree to read, `strand.json.Value` or `std.json.Value`, and what reading
/// it may take.
pub fn Source(comptime Tree: type) type {
    if (Tree != Value and Tree != std.json.Value) @compileError("a value already parsed is a strand.json.Value or a std.json.Value, not a " ++ @typeName(Tree));
    return struct {
        value: *const Tree,
        reading: Reading,

        pub const Error = TreeError;
        const Self = @This();

        pub fn init(value: *const Tree, memory: std.mem.Allocator, limits: Limits) Self {
            return .{ .value = value, .reading = .{ .memory = memory, .limits = limits } };
        }

        /// The whole value, to be compared.
        pub fn whole(self: *Self) TreeError!Value {
            _ = try passOver(Tree, &self.reading, self.value, 0);
            return converted(Tree, &self.reading, self.value);
        }

        /// The value read by `seed`, as a strand seed reads one.
        pub fn read(self: *Self, seed: anytype) SeedResult(Tree, @TypeOf(seed)) {
            return readSeed(Tree, &self.reading, self.value, seed);
        }
    };
}

/// One reading of a tree.
const Reading = struct {
    memory: std.mem.Allocator,
    limits: Limits,
    /// Values being read now, each in the one before.
    depth: usize = 0,
    /// Copied so far.
    copied: Bytes = .fromRaw(0),

    fn charge(r: *Reading, bytes: usize) TreeError!void {
        const total = r.copied.add(.fromRaw(bytes)) catch return error.AllocationLimit;
        if (total.compare(r.limits.allocation) == .gt) return error.AllocationLimit;
        r.copied = total;
    }

    fn alloc(r: *Reading, comptime T: type, n: usize) TreeError![]T {
        try r.charge(n *| @sizeOf(T));
        return r.memory.alloc(T, n);
    }

    fn print(r: *Reading, comptime format: []const u8, args: anytype) TreeError![]const u8 {
        const made = try r.memory.print(format, args);
        try r.charge(made.len);
        return made;
    }
};

/// One value of a tree, whichever tree it is of.
fn Shape(comptime Tree: type) type {
    return union(enum) {
        none,
        boolean: bool,
        number: []const u8,
        integer: i64,
        floating: f64,
        text: []const u8,
        items: []const Tree,
        members: Members(Tree),
    };
}

/// An object's members, in order: strand's are pairs, the standard library's
/// lie apart.
fn Members(comptime Tree: type) type {
    return struct {
        of: if (Tree == Value) []const Member else struct { keys: []const []const u8, values: []const Tree },

        fn len(m: @This()) usize {
            return if (Tree == Value) m.of.len else m.of.keys.len;
        }

        fn key(m: @This(), i: usize) []const u8 {
            return if (Tree == Value) m.of[i].key else m.of.keys[i];
        }

        fn value(m: @This(), i: usize) *const Tree {
            return if (Tree == Value) &m.of[i].value else &m.of.values[i];
        }
    };
}

fn shapeOf(comptime Tree: type, value: *const Tree) Shape(Tree) {
    if (Tree == Value) return switch (value.*) {
        .null_value => .none,
        .boolean => |b| .{ .boolean = b },
        .number => |text| .{ .number = text },
        .string => |text| .{ .text = text },
        .array => |items| .{ .items = items },
        .object => |members| .{ .members = .{ .of = members } },
    };
    return switch (value.*) {
        .null => .none,
        .bool => |b| .{ .boolean = b },
        .integer => |n| .{ .integer = n },
        .float => |f| .{ .floating = f },
        .number_string => |text| .{ .number = text },
        .string => |text| .{ .text = text },
        .array => |items| .{ .items = items.items },
        .object => |members| .{ .members = .{ .of = .{ .keys = members.keys(), .values = members.values() } } },
    };
}

fn checked(text: []const u8) TreeError![]const u8 {
    return if (std.unicode.utf8ValidateSlice(text)) text else error.InvalidUtf8;
}

/// Checks a value no schema reads, `open` containers deep, as strand checks the
/// text of one: its strings, and how deep it nests. About how long it is as
/// text, for what is counted as read.
fn passOver(comptime Tree: type, r: *const Reading, value: *const Tree, open: usize) TreeError!usize {
    var size: usize = 2;
    switch (shapeOf(Tree, value)) {
        .none, .boolean, .integer, .floating => size += 2,
        .number => |text| size +|= text.len,
        .text => |text| size +|= (try checked(text)).len,
        .items => |items| {
            if (open >= r.limits.depth) return error.DepthLimit;
            for (items) |*item| size +|= try passOver(Tree, r, item, open + 1);
        },
        .members => |members| {
            if (open >= r.limits.depth) return error.DepthLimit;
            for (0..members.len()) |i| {
                size +|= (try checked(members.key(i))).len;
                size +|= try passOver(Tree, r, members.value(i), open + 1);
            }
        },
    }
    return size;
}

/// A value passed over already, which bounds how deep it nests, as strand's
/// own. Its text is the tree's; its containers and the numbers no text spells
/// are made.
fn converted(comptime Tree: type, r: *Reading, value: *const Tree) TreeError!Value {
    if (Tree == Value) return value.*;
    return switch (shapeOf(Tree, value)) {
        .none => .null_value,
        .boolean => |b| .{ .boolean = b },
        .number => |text| .{ .number = text },
        .integer => |n| .{ .number = try r.print("{d}", .{n}) },
        .floating => |f| if (std.math.isFinite(f)) .{ .number = try r.print("{e}", .{f}) } else error.UnsupportedValue,
        .text => |text| .{ .string = text },
        .items => |items| {
            const made = try r.alloc(Value, items.len);
            for (items, made) |*item, *to| to.* = try converted(Tree, r, item);
            return .{ .array = made };
        },
        .members => |members| {
            const made = try r.alloc(Member, members.len());
            for (made, 0..) |*to, i| to.* = .{ .key = members.key(i), .value = try converted(Tree, r, members.value(i)) };
            return .{ .object = made };
        },
    };
}

fn SeedResult(comptime Tree: type, comptime Seed: type) type {
    return @TypeOf(@as(Seed, undefined).strandDeserializeSeed(@as(*Access(Tree), undefined)));
}

fn readSeed(comptime Tree: type, r: *Reading, value: *const Tree, seed: anytype) SeedResult(Tree, @TypeOf(seed)) {
    if (r.depth >= r.limits.depth) return error.DepthLimit;
    r.depth += 1;
    defer r.depth -= 1;
    var access: Access(Tree) = .{ .reading = r, .value = value };
    return seed.strandDeserializeSeed(&access);
}

/// What a seed reads one value of a tree through: strand's access, as far as
/// the evaluator goes. What is read is what a peek said is there.
fn Access(comptime Tree: type) type {
    return struct {
        reading: *Reading,
        value: *const Tree,
        /// Where the integer a peek gives lies.
        magnitude: [8]u8 = undefined,

        pub const Error = TreeError;
        const Self = @This();

        pub fn peek(self: *Self) TreeError!strand.core.Event {
            return switch (shapeOf(Tree, self.value)) {
                .none => .none,
                .boolean => |b| .{ .boolean = b },
                .number => |text| .{ .number = .{ .bytes = text, .lifetime = .borrowed } },
                .integer => |n| {
                    std.mem.writeInt(u64, &self.magnitude, @abs(n), .little);
                    return .{ .integer = .{ .negative = n < 0, .magnitude = &self.magnitude } };
                },
                .floating => |f| .{ .floating = f },
                .text => |text| .{ .text = .{ .bytes = text, .lifetime = .borrowed } },
                .items => |items| .{ .begin = .{ .kind = .sequence, .len = items.len } },
                .members => |members| .{ .begin = .{ .kind = .map, .len = members.len() } },
            };
        }

        pub fn read(self: *Self, comptime T: type) TreeError!T {
            const shape = shapeOf(Tree, self.value);
            return switch (T) {
                ?bool => if (shape == .none) null else shape.boolean,
                bool => shape.boolean,
                i128 => shape.integer,
                f64 => shape.floating,
                []const u8 => checked(shape.text),
                else => @compileError("the evaluator reads no " ++ @typeName(T)),
            };
        }

        pub fn number(self: *Self) TreeError![]const u8 {
            return shapeOf(Tree, self.value).number;
        }

        pub fn begin(self: *Self, _: strand.core.Kind) TreeError!Compound(Tree) {
            return .{ .reading = self.reading, .shape = shapeOf(Tree, self.value) };
        }
    };
}

/// An array's items or an object's members, one after another.
fn Compound(comptime Tree: type) type {
    return struct {
        reading: *Reading,
        shape: Shape(Tree),
        next: usize = 0,

        const Self = @This();

        /// A value passed over: `start` is its position among its container's,
        /// and `end` as much further as it is long.
        pub const Held = struct { start: usize, end: usize };

        fn at(self: *const Self, i: usize) *const Tree {
            return switch (self.shape) {
                .items => |items| &items[i],
                .members => |members| members.value(i),
                else => aegis.assert.never("only a container is begun"),
            };
        }

        /// The next one's value.
        fn take(self: *Self) *const Tree {
            defer self.next += 1;
            return self.at(self.next);
        }

        pub fn hasNext(self: *Self) TreeError!bool {
            return self.next < switch (self.shape) {
                .items => |items| items.len,
                .members => |members| members.len(),
                else => aegis.assert.never("only a container is begun"),
            };
        }

        /// The next member's name; its value is read after it.
        pub fn key(self: *Self, comptime T: type) TreeError!T {
            if (T != []const u8) @compileError("a member's name is text, no " ++ @typeName(T));
            return checked(self.shape.members.key(self.next));
        }

        pub fn elementSeed(self: *Self, seed: anytype) SeedResult(Tree, @TypeOf(seed)) {
            return readSeed(Tree, self.reading, self.take(), seed);
        }

        pub fn hold(self: *Self) TreeError!Held {
            const start = self.next;
            return .{ .start = start, .end = start +| try passOver(Tree, self.reading, self.take(), self.reading.depth) };
        }

        pub fn readHeld(self: *Self, comptime T: type, held: Held) TreeError!T {
            if (T != Value) @compileError("a value held is read whole to be compared, not as a " ++ @typeName(T));
            return converted(Tree, self.reading, self.at(held.start));
        }

        pub fn readHeldSeed(self: *Self, seed: anytype, held: Held) SeedResult(Tree, @TypeOf(seed)) {
            return readSeed(Tree, self.reading, self.at(held.start), seed);
        }

        pub fn finish(_: *Self) TreeError!void {}

        pub fn abort(_: *Self) void {}
    };
}
