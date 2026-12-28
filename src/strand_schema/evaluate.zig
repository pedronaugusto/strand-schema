//! Validation: an instance's events streamed through a program, with no tree.
//! At each value the schemas that apply there are slots: the roots the value
//! was reached by, and below each the schemas it applies in place (a
//! reference, `allOf`, `anyOf`, `oneOf`, `not`, `if`/`then`/`else`,
//! `dependentSchemas`), all side by side, so one pass serves every branch. A
//! scalar is checked by every slot; a container's members and items are
//! each read once, against the schemas its slots apply to them; and at the
//! value's end each slot's outcome is settled from its checks and its
//! children's, the deepest first: valid, invalid, or undecided where it rests
//! on a keyword left unchecked, by the rules docs/design.md states. Memory is that of the values open at once:
//! each has a level of its own, given back and used again for the next value
//! as deep. It is their slots, bounded by `Limits.frames`; per object a bit for
//! each name its schemas mention; and, charged to `Limits.state`, two bits per
//! member or item where `unevaluatedProperties` or `unevaluatedItems` needs
//! them, a keyed hash per item for `uniqueItems`, and why each slot failed, and
//! what it says of the value, where the errors and the annotations are asked for. Beside them are the search caches of the patterns
//! run, within `Limits.patterns`. For `const`, `enum`, `uniqueItems` and the
//! caller's own keywords a value is held whole, and nowhere else: strand reads it
//! into the validation's scratch, where that and the text it decodes stay until
//! the caller resets it, within `Limits.allocation`.
//! Each slot knows the resources entered on the way to it, the dynamic scope a
//! `$dynamicRef` or `$recursiveRef` searches. The reading is a strand seed
//! (`Read`), so every format whose values can be read a second time is
//! validated alike.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Limits = @import("Limits.zig");
const Decimal = @import("Decimal.zig");
const canonical = @import("canonical.zig");
const Program = @import("Program.zig");
const Pointer = @import("Location.zig");
const dialect = @import("dialect.zig");
const formats = @import("formats.zig");
const custom = @import("custom.zig");
const output = @import("output.zig");
const spectra = @import("spectra");

const Node = Program.Node;
const Value = strand.json.Value;
const Cause = output.Cause;

/// What a schema makes of a value. Valid and invalid hold whatever the
/// keywords left unchecked (`Program.downgrades`) would have said; undecided
/// depends on them.
pub const Outcome = enum { invalid, undecided, valid };

pub const Error = error{
    OutOfMemory,
    /// More schemas applying at once than `Limits.frames`.
    TooManyFrames,
    /// An instance nested deeper than a location names
    /// (`Location.max_steps`), met only where errors or annotations are asked for.
    TooDeep,
    /// A number past `Limits.exponent`, or state, digits held or annotations
    /// given past `Limits.state`.
    TooLarge,
    /// A NaN or an infinity, which JSON has no number for.
    UnsupportedValue,
    /// A number in no spelling there is.
    SyntaxError,
    /// The validation's `Io` was canceled; it checks once per MiB read.
    Canceled,
};

/// The longest number the evaluator spells itself, a binary format's: the
/// text of a longer one is the reader's, which lasts as long as the validation.
const made_number_bytes = 64;

/// How much of the instance is read between checks for cancellation.
const cancel_interval = 1 << 20;

/// The resources entered on the way to a slot, innermost first: the dynamic
/// scope.
pub const Scope = struct {
    base: []const u8,
    outer: ?*const Scope,
};

/// A schema to apply at a location, the dynamic scope it is reached in, and
/// (tracing) the keyword location it is reached by.
pub const Root = struct { node: Node, scope: ?*const Scope, path: ?*const Path = null };

/// A keyword location, by its last step: a keyword and, where it holds many
/// schemas, which of them, on what leads to it; and the schema there.
pub const Path = struct {
    outer: ?*const Path,
    keyword: dialect.Keyword,
    under: Under,
    node: Node,

    pub const Under = union(enum) { none, name: []const u8, index: u64 };
};

/// One failing keyword as the location of the value keeps it. A branch may yet
/// pass, so its `Record` is written only once the validation gives it.
pub const Failure = struct {
    /// Where the value is in the instance.
    instance: []const Pointer.Step,
    /// How its schema was reached.
    path: ?*const Path,
    node: Node,
    /// Its name, as a location has it; null for the schema itself, `false`.
    keyword: ?[]const u8,
    cause: Cause,
};

/// One annotation as the location of the value keeps it. The schema it is of
/// may yet be under one that fails, so its `output.Annotation` is written
/// only once the validation gives it.
pub const Note = struct {
    instance: []const Pointer.Step,
    path: ?*const Path,
    node: Node,
    keyword: []const u8,
    says: Says,

    /// What `output.Annotation.value` is made of.
    pub const Says = union(enum) {
        /// The keyword's own value.
        value: *const Value,
        names: []const []const u8,
        positions: []const u64,
        last: u64,
        every,
    };
};

/// One validation's work: the program, where its slots come from, and the
/// key its `uniqueItems` hashes take.
pub const Evaluator = struct {
    program: *const Program,
    /// Where the levels are, and what is kept past the value it was made for.
    scratch: std.mem.Allocator,
    limits: Limits,
    /// Keys `uniqueItems`' hashes, from the validation's `Io`, so an instance
    /// cannot be built to make them collide.
    hash_key: [16]u8,
    /// The memory of each value open now, by its depth, the first `depth` of
    /// them in use.
    levels: std.ArrayList(*Level) = .empty,
    depth: usize = 0,
    /// Slots open now, across every value being read.
    frames: usize = 0,
    /// Bytes of per-container state held now.
    state: usize = 0,
    /// Bytes of digits past their spelling in the values encoded so far.
    expanded: usize = 0,
    /// The node the validation starts at.
    root: Node,
    /// Keeping why each slot failed, up to `Limits.errors`.
    collect: bool = false,
    /// Keeping what each slot that has not failed annotates.
    annotate: bool = false,
    /// Bytes of annotations given.
    given: usize = 0,
    /// Where in the instance the value being read is.
    instance: Pointer = .{},
    /// The validation's `Io`, checked for cancellation.
    io: std.Io,
    /// Bytes of instance read, with the digits its powers of two have past
    /// their spelling, the encodings of the values read whole and the search
    /// caches made, and where the next check for cancellation falls.
    read_bytes: u64 = 0,
    next_check: u64 = cancel_interval,
    /// The patterns' search caches, each made when its pattern is run, in
    /// `cache_memory`, and the bytes they take, at most `Limits.patterns`.
    caches: std.AutoHashMapUnmanaged(*const spectra.Regex, spectra.Regex.Cache) = .empty,
    cache_memory: ?std.heap.ArenaAllocator = null,
    cached: usize = 0,
    /// The keywords left unchecked that applied to a value read, as indexes
    /// into `Program.downgrades`.
    passed: std.array_hash_map.Auto(u32, void) = .empty,

    /// Keeping where each value is and how each schema was reached.
    fn tracing(e: *const Evaluator) bool {
        return e.collect or e.annotate;
    }

    const Level = struct { arena: std.heap.ArenaAllocator, at: Location };

    /// The next value's location, with no slot yet, and its memory: what was
    /// held for the last value as deep is gone.
    pub fn begin(e: *Evaluator) Error!*Location {
        if (e.depth == e.levels.items.len) {
            const made = try e.scratch.create(Level);
            made.arena = .init(e.scratch);
            try e.levels.append(e.scratch, made);
        }
        const level = e.levels.items[e.depth];
        _ = level.arena.reset(.retain_capacity); // false where it kept less than it could
        level.at = .{ .memory = level.arena.allocator() };
        e.depth += 1;
        return &level.at;
    }

    /// The slots for `roots` at `at`: each root and, below it, what it
    /// applies in place.
    pub fn open(e: *Evaluator, at: *Location, roots: []const Root) Error!void {
        at.undecidable = e.program.downgrades.len > 0;
        for (roots) |root| try at.roots.append(at.memory, try e.expand(at, root.node, root.scope, root.path));
        for (at.slots.items) |slot| for (e.program.instructionsOf(slot.node)) |ins| switch (ins.op) {
            .unevaluated_items, .unevaluated_properties => at.tracking = true,
            .unique_items => at.unique = true,
            else => {},
        };
    }

    /// Makes the slot for `n` and, after it, the slots of what it applies
    /// in place, its links pointing at them in its instructions' order. A
    /// searching reference applies what the dynamic scope finds. The depth
    /// is the compiler's bounded chain.
    fn expand(e: *Evaluator, at: *Location, n: Node, outer: ?*const Scope, path: ?*const Path) Error!u32 {
        if (e.frames >= e.limits.frames) return error.TooManyFrames;
        const index: u32 = @intCast(at.slots.items.len);
        const info = e.program.node(n);
        // Entering a resource adds it to the dynamic scope.
        const scope: *const Scope = if (outer) |o| (if (std.mem.eql(u8, o.base, info.base)) o else try enter(at, info.base, o)) else try enter(at, info.base, null);
        try at.slots.append(at.memory, .{ .node = n, .outcome = if (info.verdict == .none) .invalid else .valid, .links = @intCast(at.links.items.len), .scope = scope, .path = path });
        // Counted once it exists, so `close` gives back exactly the slots there are.
        e.frames += 1;
        if (e.annotate and info.verdict == .keywords) {
            try e.charge(at, @sizeOf(Gathered));
            const gathered = try at.memory.create(Gathered);
            gathered.* = .{};
            at.slots.items[index].gathered = gathered;
        }
        if (info.verdict != .keywords) {
            if (info.verdict == .none) try e.fail(at, index, null, .false_schema);
            return index;
        }
        var children: std.ArrayList(Node) = .empty;
        defer children.deinit(at.memory);
        var paths: std.ArrayList(?*const Path) = .empty;
        defer paths.deinit(at.memory);
        for (e.program.instructionsOf(n)) |ins| {
            const before = children.items.len;
            switch (ins.op) {
                .dynamic_ref => |d| try children.append(at.memory, if (d.anchor) |name| e.dynamicTarget(scope, name) orelse d.node else d.node),
                .recursive_ref => |r| try children.append(at.memory, if (r.anchored) e.recursiveTarget(scope) orelse r.node else r.node),
                else => try ins.op.inPlace(&children, at.memory),
            }
            if (e.tracing()) try inPlacePaths(at, path, ins, children.items[before..], &paths);
        }
        const start = at.links.items.len;
        try at.links.appendNTimes(at.memory, 0, children.items.len);
        for (children.items, 0..) |c, k| {
            const slot = try e.expand(at, c, scope, if (e.tracing()) paths.items[k] else null);
            at.links.items[start + k] = slot;
        }
        return index;
    }

    fn enter(at: *Location, base: []const u8, outer: ?*const Scope) Error!*const Scope {
        const scope = try at.memory.create(Scope);
        scope.* = .{ .base = base, .outer = outer };
        return scope;
    }

    /// The outermost resource in `scope` with a `$dynamicAnchor` named
    /// `name`: its schema.
    fn dynamicTarget(e: *Evaluator, scope: *const Scope, name: []const u8) ?Node {
        var found: ?Node = null;
        var at: ?*const Scope = scope;
        while (at) |s| : (at = s.outer) {
            for (e.program.dynamic_anchors) |anchor| {
                if (std.mem.eql(u8, anchor.base, s.base) and std.mem.eql(u8, anchor.name, name)) found = anchor.node;
            }
        }
        return found;
    }

    /// The outermost resource in `scope` whose root is marked
    /// `$recursiveAnchor: true`.
    fn recursiveTarget(e: *Evaluator, scope: *const Scope) ?Node {
        var found: ?Node = null;
        var at: ?*const Scope = scope;
        while (at) |s| : (at = s.outer) {
            for (e.program.recursive_roots) |root| {
                if (std.mem.eql(u8, root.base, s.base)) found = root.node;
            }
        }
        return found;
    }

    /// Marks the slot at `index` failed and, collecting, keeps why: the
    /// keyword (null for the schema itself) and its cause, what that points to
    /// in `at`'s memory or lasting as long as the validation.
    fn fail(e: *Evaluator, at: *Location, index: u32, keyword: ?[]const u8, cause: Cause) Error!void {
        const s = &at.slots.items[index];
        s.outcome = .invalid;
        if (!e.collect or s.errors.items.len >= e.limits.errors) return;
        try e.keepFailure(at, s, .{ .instance = try e.whereIs(at), .path = s.path, .node = s.node, .keyword = keyword, .cause = cause });
    }

    /// Where in the instance the value at `at` is, kept once for all that is
    /// said of it.
    fn whereIs(e: *Evaluator, at: *Location) Error![]const Pointer.Step {
        const instance = at.where orelse try e.keepAll(at, Pointer.Step, e.instance.steps.constItems());
        at.where = instance;
        return instance;
    }

    /// Keeps that the slot `s` of `at` annotates the value with what `keyword`
    /// says.
    fn note(e: *Evaluator, at: *Location, s: *const Slot, keyword: []const u8, says: Note.Says) Error!void {
        const index = try e.keepNote(at, .{ .instance = try e.whereIs(at), .path = s.path, .node = s.node, .keyword = keyword, .says = says });
        try s.gathered.?.notes.append(at.memory, index); // only a slot that gathers has notes
    }

    /// The note's index in `at`. It is charged with the place a slot has for it.
    fn keepNote(e: *Evaluator, at: *Location, kept: Note) Error!u32 {
        try e.charge(at, @sizeOf(Note) + @sizeOf(u32));
        try at.notes.append(at.memory, kept);
        return @intCast(at.notes.items.len - 1);
    }

    /// The notes of `inner`'s root `k`, copied to `at` for its slot `s` as
    /// `take` copies failures: which of `at`'s they are.
    fn takeNotes(e: *Evaluator, at: *Location, s: *const Slot, inner: *const Location, k: usize) Error!Taken {
        const first: u32 = @intCast(at.notes.items.len);
        const theirs = inner.slots.items[inner.roots.items[k]].gathered orelse return .{ .first = first, .count = 0 }; // `true` annotates nothing
        // Each is copied again at every level above it.
        try e.consumed(@sizeOf(Note) *| theirs.notes.items.len);
        var last: ?struct { of: Note, kept: Note } = null;
        for (theirs.notes.items) |i| {
            const of = inner.notes.items[i];
            var kept = of;
            kept.instance = if (last != null and last.?.of.instance.ptr == of.instance.ptr) last.?.kept.instance else try e.keepAll(at, Pointer.Step, of.instance);
            kept.path = if (last != null and last.?.of.path == of.path) last.?.kept.path else try e.keepPath(at, of.path, s.path);
            switch (kept.says) {
                .names => |*list| list.* = try e.keepAll(at, []const u8, list.*),
                .positions => |*list| list.* = try e.keepAll(at, u64, list.*),
                .value, .last, .every => {},
            }
            _ = try e.keepNote(at, kept);
            last = .{ .of = of, .kept = kept };
        }
        return .{ .first = first, .count = @intCast(theirs.notes.items.len) };
    }

    /// The failures of `inner`'s root `k`, which failed slot `s` of `at`,
    /// become the slot's: copied, since `inner`'s memory is the next value's.
    /// A slot keeps the first `Limits.errors` of its own and its children's,
    /// so those a validation gives are the first of them all.
    fn take(e: *Evaluator, at: *Location, s: *Slot, inner: *const Location, k: usize) Error!void {
        const theirs = inner.slots.items[inner.roots.items[k]].errors.items;
        var last: ?struct { of: Failure, kept: Failure } = null;
        for (theirs[0..@min(theirs.len, e.limits.errors - s.errors.items.len)]) |i| {
            const failure = inner.failures.items[i];
            var kept = failure;
            // One value's failures share where it is, and one schema's how it
            // was reached.
            kept.instance = if (last != null and last.?.of.instance.ptr == failure.instance.ptr) last.?.kept.instance else try e.keepAll(at, Pointer.Step, failure.instance);
            kept.path = if (last != null and last.?.of.path == failure.path) last.?.kept.path else try e.keepPath(at, failure.path, s.path);
            kept.cause = try e.keepCause(at, failure.cause);
            try e.keepFailure(at, s, kept);
            last = .{ .of = failure, .kept = kept };
        }
    }

    /// Everything a location keeps of its failures is charged to its state.
    fn keepFailure(e: *Evaluator, at: *Location, s: *Slot, failure: Failure) Error!void {
        try e.charge(at, @sizeOf(Failure) + @sizeOf(u32));
        try at.failures.append(at.memory, failure);
        try s.errors.append(at.memory, @intCast(at.failures.items.len - 1));
    }

    fn keepAll(e: *Evaluator, at: *Location, comptime T: type, items: []const T) Error![]const T {
        try e.charge(at, @sizeOf(T) * items.len);
        return at.memory.dupe(T, items);
    }

    /// `cause`, a child's, with what its memory held in `at`'s. The names are
    /// the schema's or the reader's, which last.
    fn keepCause(e: *Evaluator, at: *Location, cause: Cause) Error!Cause {
        var kept = cause;
        switch (kept) {
            .minimum, .exclusive_minimum, .maximum, .exclusive_maximum, .multiple_of => |*b| if (b.found.len <= made_number_bytes) {
                b.found = try e.keepAll(at, u8, b.found);
            },
            .one_of, .unevaluated_items => |*list| list.* = try e.keepAll(at, u64, list.*),
            .required, .unevaluated_properties => |*list| list.* = try e.keepAll(at, []const u8, list.*),
            .dependent_required => |*list| list.* = try e.keepAll(at, Cause.Dependent, list.*),
            .own_keyword => |*own| own.reason = try e.keepAll(at, u8, own.reason),
            else => {},
        }
        return kept;
    }

    /// `path` down to `kept`, which it goes through and `at` holds already.
    fn keepPath(e: *Evaluator, at: *Location, path: ?*const Path, kept: ?*const Path) Error!?*const Path {
        var first = kept;
        var link = &first;
        var from = path;
        while (from != kept) {
            const step = from.?; // a child's path begins with its owner's
            try e.charge(at, @sizeOf(Path));
            const copy = try at.memory.create(Path);
            copy.* = .{ .outer = kept, .keyword = step.keyword, .under = step.under, .node = step.node };
            link.* = copy;
            link = &copy.outer;
            from = step.outer;
        }
        return first;
    }

    /// `failure` written out, on the validation's scratch.
    pub fn record(e: *const Evaluator, failure: Failure) error{OutOfMemory}!output.Record {
        const found = try e.locate(failure.instance, failure.path, failure.node, failure.keyword);
        var message: std.Io.Writer.Allocating = .init(e.scratch);
        const cause = placed(failure);
        cause.write(&message.writer) catch return error.OutOfMemory;
        return .{
            .instance_location = found.instance,
            .keyword_location = found.keyword,
            .absolute_keyword_location = found.absolute,
            .cause = cause,
            .message = message.written(),
            .entered = found.entered,
        };
    }

    /// `kept` written out, the same. What annotations take is bounded together
    /// by `Limits.state`: there may be as many as the instance has values.
    pub fn annotation(e: *Evaluator, kept: Note) Error!output.Annotation {
        const found = try e.locate(kept.instance, kept.path, kept.node, kept.keyword);
        const value: Value = switch (kept.says) {
            .value => |v| v.*,
            .every => .{ .boolean = true },
            .last => |i| .{ .number = try e.scratch.print("{d}", .{i}) },
            .names => |names| names: {
                const items = try e.scratch.alloc(Value, names.len);
                for (names, items) |name, *to| to.* = .{ .string = name };
                break :names .{ .array = items };
            },
            .positions => |positions| positions: {
                const items = try e.scratch.alloc(Value, positions.len);
                for (positions, items) |i, *to| to.* = .{ .number = try e.scratch.print("{d}", .{i}) };
                break :positions .{ .array = items };
            },
        };
        e.given +|= @sizeOf(output.Annotation) + found.instance.len + found.keyword.len + found.absolute.len + found.entered.len * @sizeOf(output.Entered);
        if (aegis.units.Bytes(usize).fromRaw(e.given).compare(e.limits.state) == .gt) return error.TooLarge;
        return .{
            .instance_location = found.instance,
            .keyword_location = found.keyword,
            .absolute_keyword_location = found.absolute,
            .value = value,
            .entered = found.entered,
        };
    }

    const Found = struct { instance: []const u8, keyword: []const u8, absolute: []const u8, entered: []const output.Entered };

    /// The three locations of `keyword` in `node`, reached by `path`, and the
    /// schemas entered on the way, on the validation's scratch.
    fn locate(e: *const Evaluator, steps: []const Pointer.Step, path: ?*const Path, node: Node, keyword: ?[]const u8) error{OutOfMemory}!Found {
        var instance: std.Io.Writer.Allocating = .init(e.scratch);
        Pointer.writeSteps(&instance.writer, steps) catch return error.OutOfMemory;
        // The path is linked from its last step to its first.
        var way: std.ArrayList(*const Path) = .empty;
        defer way.deinit(e.scratch);
        var from = path;
        while (from) |step| : (from = step.outer) try way.append(e.scratch, step);
        std.mem.reverse(*const Path, way.items);
        var entered: std.ArrayList(output.Entered) = .empty;
        const start = e.program.node(e.root);
        try entered.append(e.scratch, .{ .at = 0, .base = start.base, .place = start.place });
        var written: std.Io.Writer.Allocating = .init(e.scratch);
        for (way.items) |step| {
            writeStep(&written.writer, step) catch return error.OutOfMemory;
            const info = e.program.node(step.node);
            const refers = switch (step.keyword) {
                .ref, .dynamic_ref, .recursive_ref => true,
                else => false,
            };
            // A resource begins at a place in none.
            if (refers or info.place.outer == null) try entered.append(e.scratch, .{ .at = written.written().len, .base = info.base, .place = info.place });
        }
        if (keyword) |name| written.writer.print("/{s}", .{name}) catch return error.OutOfMemory;
        const info = e.program.node(node);
        return .{
            .instance = instance.written(),
            .keyword = written.written(),
            .absolute = try info.place.absolute(e.scratch, info.base, keyword),
            .entered = entered.items,
        };
    }

    /// Counts `bytes` of instance read, and once per MiB checks whether the
    /// validation was canceled.
    fn consumed(e: *Evaluator, bytes: usize) Error!void {
        e.read_bytes += bytes;
        if (e.read_bytes < e.next_check) return;
        e.next_check = e.read_bytes + cancel_interval;
        e.io.checkCancel() catch return error.Canceled;
    }

    /// Whether `re` matches anywhere in `s`, as ECMAScript's `test` does.
    fn matches(e: *Evaluator, re: *const spectra.Regex, s: []const u8) Error!bool {
        const cache = e.caches.getPtr(re) orelse try e.makeCache(re);
        return re.isMatch(cache, s, .{}) catch error.TooLarge;
    }

    /// The search cache of `re`, which has none now. Where it does not fit
    /// beside the others, they are given back and their memory used again.
    /// Its bytes count as read: a small object may have every pattern's made
    /// again, and many are canceled as soon as text is.
    fn makeCache(e: *Evaluator, re: *const spectra.Regex) Error!*spectra.Regex.Cache {
        const bytes = re.cacheBytes();
        try e.consumed(bytes);
        if (aegis.units.Bytes(usize).fromRaw(e.cached +| bytes).compare(e.limits.patterns) == .gt) {
            e.caches.clearRetainingCapacity();
            if (e.cache_memory) |*memory| _ = memory.reset(.retain_capacity); // false where it kept less than it could
            e.cached = 0;
        }
        if (e.cache_memory == null) e.cache_memory = .init(e.scratch);
        try e.caches.ensureUnusedCapacity(e.scratch, 1);
        e.caches.putAssumeCapacityNoClobber(re, try re.cache(e.cache_memory.?.allocator()));
        e.cached += bytes;
        return e.caches.getPtr(re).?; // put there
    }

    /// Charges `bytes` of per-container state to `at`, given back when it
    /// closes; past `Limits.state` nothing is charged.
    fn charge(e: *Evaluator, at: *Location, bytes: usize) Error!void {
        const charged = aegis.units.Bytes(usize).fromRaw(e.state).add(.fromRaw(bytes)) catch return error.TooLarge;
        if (charged.compare(e.limits.state) == .gt) return error.TooLarge;
        e.state += bytes;
        at.charged += bytes;
    }

    /// Closes `at`, the last value begun: its slots are no longer open, and
    /// its memory is the next one's.
    pub fn close(e: *Evaluator, at: *Location) void {
        e.depth -= 1;
        aegis.assert.invariant(at == &e.levels.items[e.depth].at, "values close in the order they were begun, the last first");
        e.frames -= at.slots.items.len;
        e.state -= at.charged;
    }
};

/// The slots at one location, and what the value read there has settled.
pub const Location = struct {
    /// What is held for the value, until the next one as deep begins.
    memory: std.mem.Allocator,
    slots: std.ArrayList(Slot) = .empty,
    /// Each slot's in-place children, in its instructions' order.
    links: std.ArrayList(u32) = .empty,
    /// The slots of the roots, in the order they were given.
    roots: std.ArrayList(u32) = .empty,
    /// The value's canonical encoding, where a `const` or an `enum` asks for
    /// it, and the value itself, where a keyword of the caller's does.
    encoding: ?[]const u8 = null,
    whole: ?Value = null,
    /// Some slot reads `unevaluatedProperties` or `unevaluatedItems`: every
    /// slot keeps which members or items it evaluated.
    tracking: bool = false,
    /// How many members or items each slot has room for, where tracking.
    tracked: usize = 0,
    /// The program leaves keywords unchecked, so a slot may be undecided.
    undecidable: bool = false,
    /// Some slot reads `uniqueItems`.
    unique: bool = false,
    /// The value read here, where it is a string.
    text: ?[]const u8 = null,
    /// What the value read here is, where it is a container.
    container: enum { none, object, array } = .none,
    /// The first two equal items of the array, by position; where errors are
    /// not kept, only that there are two.
    duplicate: ?Cause.Pair = null,
    /// Collecting: where each item lies, for `uniqueItems`. Tracing: each
    /// member's name, for `unevaluatedProperties`.
    starts: std.ArrayList(usize) = .empty,
    members: std.ArrayList([]const u8) = .empty,
    /// Where each distinct item so far lies, by its hash, for `uniqueItems`:
    /// under the next free one where another item had the same.
    distinct: Distinct = .empty,
    /// Collecting: why its slots failed; annotating: what they annotate; and
    /// where the value is, once either is said.
    failures: std.ArrayList(Failure) = .empty,
    notes: std.ArrayList(Note) = .empty,
    where: ?[]const Pointer.Step = null,
    /// State charged for this location, given back when it closes.
    charged: usize = 0,

    /// Keyed by hashes already, so the table takes a part of each.
    const Distinct = std.HashMapUnmanaged(u128, struct { start: usize, end: usize }, struct {
        pub fn hash(_: @This(), key: u128) u64 {
            return @truncate(key);
        }

        pub fn eql(_: @This(), a: u128, b: u128) bool {
            return a == b;
        }
    }, distinct_load);
    /// How full the table gets, in hundredths.
    const distinct_load: u64 = 80;

    /// What the slots ask of the whole value.
    pub const Wants = struct {
        encoding: bool = false,
        value: bool = false,

        pub fn any(w: Wants) bool {
            return w.encoding or w.value;
        }
    };

    pub fn wants(at: *const Location, p: *const Program) Wants {
        var found: Wants = .{};
        for (at.slots.items) |s| for (p.instructionsOf(s.node)) |ins| switch (ins.op) {
            .@"const", .@"enum" => found.encoding = true,
            .own_keyword => found.value = true,
            else => {},
        };
        return found;
    }

    /// What root `i` makes of the value, once settled.
    pub fn outcome(at: *const Location, i: usize) Outcome {
        return at.slots.items[at.roots.items[i]].outcome;
    }
};

pub const Slot = struct {
    node: Node,
    /// What its checks so far make of the value, before its children are
    /// combined.
    outcome: Outcome,
    /// Where its children's links begin in `Location.links`.
    links: u32 = 0,
    /// The items `contains`' schema finds valid, and those it leaves
    /// undecided.
    contained: u64 = 0,
    contained_undecided: u64 = 0,
    /// Members or items read.
    count: u64 = 0,
    /// For an object: the value of the member its `discriminator` reads.
    tag: Cause.Tag = .missing,
    /// For an object: which of the names it is searched for
    /// (`Program.Name.seen`) it has.
    seen: std.bit_set.Dynamic = .{},
    /// The resources entered on the way to it.
    scope: ?*const Scope = null,
    /// Where tracked: which members or items it evaluated (its own, and once
    /// settled its valid children's) or its `unevaluated*` finds valid, and
    /// which of them it may have, by what is undecided.
    evaluated: std.bit_set.Dynamic = .{},
    possible: std.bit_set.Dynamic = .{},
    /// Tracing: its keyword location. Collecting: why it failed, by index into
    /// `Location.failures`, at most `Limits.errors` of them.
    path: ?*const Path = null,
    errors: std.ArrayList(u32) = .empty,
    /// Annotating: what it has to say, unless it fails.
    gathered: ?*Gathered = null,

    /// One of its checks is undecided: so is it, unless another fails.
    fn undecide(s: *Slot) void {
        if (s.outcome == .valid) s.outcome = .undecided;
    }
};

/// What a slot annotates its value with, as it is read.
pub const Gathered = struct {
    /// Its annotations and those of the schemas it applied, by index into
    /// `Location.notes`.
    notes: std.ArrayList(u32) = .empty,
    /// The names of the members `properties`, `patternProperties` and
    /// `additionalProperties` applied a schema to.
    named: std.ArrayList([]const u8) = .empty,
    matched: std.ArrayList([]const u8) = .empty,
    others: std.ArrayList([]const u8) = .empty,
    /// The positions of the items valid against `contains`.
    contained: std.ArrayList(u64) = .empty,
    /// The members or items valid against its `unevaluated*`, which applies
    /// only where nothing else evaluated them, and what they were annotated
    /// with if so.
    unevaluated: std.ArrayList(Unevaluated) = .empty,

    pub const Unevaluated = struct { index: usize, notes: Taken };
};

/// Which of a location's notes were taken together.
pub const Taken = struct { first: u32, count: u32 };

/// The keyword locations of the slots `ins` applies in place, those of
/// `nodes`, below `path`. No keyword of the caller's applies any.
fn inPlacePaths(at: *const Location, path: ?*const Path, ins: Program.Instruction, nodes: []const Node, out: *std.ArrayList(?*const Path)) Error!void {
    switch (ins.op) {
        .all_of, .any_of, .one_of, .discriminated => for (nodes, 0..) |n, k| try out.append(at.memory, try below(at, path, ins.keyword.?, .{ .index = k }, n)),
        .conditional => |c| {
            try out.append(at.memory, try below(at, path, .@"if", .none, c.@"if"));
            if (c.then) |n| try out.append(at.memory, try below(at, path, .then, .none, n));
            if (c.@"else") |n| try out.append(at.memory, try below(at, path, .@"else", .none, n));
        },
        .dependent_schemas => |deps| for (deps) |dep| try out.append(at.memory, try below(at, path, ins.keyword.?, .{ .name = dep.name }, dep.node)),
        else => for (nodes) |n| try out.append(at.memory, try below(at, path, ins.keyword.?, .none, n)),
    }
}

/// The keyword location `under` `keyword`, below `path`, where `node` is, in
/// `at`'s memory.
fn below(at: *const Location, path: ?*const Path, keyword: dialect.Keyword, under: Path.Under, node: Node) error{OutOfMemory}!*const Path {
    const made = try at.memory.create(Path);
    made.* = .{ .outer = path, .keyword = keyword, .under = under, .node = node };
    return made;
}

/// `node`, `under` the keyword of `ins`, as `s` applies it to a member or an
/// item, the value at `inner`.
fn reached(e: *const Evaluator, inner: *const Location, s: *const Slot, ins: Program.Instruction, under: Path.Under, node: Node) error{OutOfMemory}!Root {
    // No keyword of the caller's applies a schema.
    return .{ .node = node, .scope = s.scope, .path = if (e.tracing()) try below(inner, s.path, ins.keyword.?, under, node) else null };
}

/// The step of a keyword location that `step` is.
fn writeStep(w: *std.Io.Writer, step: *const Path) std.Io.Writer.Error!void {
    try w.print("/{s}", .{step.keyword.name()});
    switch (step.under) {
        .none => {},
        .name => |name| {
            try w.writeByte('/');
            try Pointer.writeToken(w, name);
        },
        .index => |i| try w.print("/{d}", .{i}),
    }
}

/// What a failure over a scalar `v` turned on.
fn scalarCause(ins: Program.Instruction, v: Value) Cause {
    return switch (ins.op) {
        .minimum => .{ .minimum = .{ .limit = ins.value.number, .found = v.number } },
        .exclusive_minimum => .{ .exclusive_minimum = .{ .limit = ins.value.number, .found = v.number } },
        .maximum => .{ .maximum = .{ .limit = ins.value.number, .found = v.number } },
        .exclusive_maximum => .{ .exclusive_maximum = .{ .limit = ins.value.number, .found = v.number } },
        .multiple_of => .{ .multiple_of = .{ .limit = ins.value.number, .found = v.number } },
        .min_length => |m| .{ .min_length = .{ .limit = m, .found = codePoints(v.string) } },
        .max_length => |m| .{ .max_length = .{ .limit = m, .found = codePoints(v.string) } },
        .pattern => .{ .pattern = ins.value.string },
        .format, .own_format => .{ .format = ins.value.string },
        else => aegis.assert.never("no other instruction fails over a scalar alone"),
    };
}

/// A failure's cause as its record gives it: of a `false` schema, the member
/// or the item where a keyword over them led to it.
fn placed(failure: Failure) Cause {
    if (failure.cause != .false_schema or failure.instance.len == 0) return failure.cause;
    const path = failure.path orelse return failure.cause;
    return switch (path.keyword) {
        .properties, .pattern_properties, .additional_properties, .prefix_items, .items, .additional_items => switch (failure.instance[failure.instance.len - 1]) {
            .name => |name| .{ .unexpected_member = name },
            .index => |i| .{ .unexpected_item = i },
        },
        else => failure.cause,
    };
}

/// JSON's type of a value, as `type` names it (`integer` aside).
const Kind = enum { null, boolean, number, string, object, array };

/// Reads one value against the slots of `at` and settles them: a strand
/// seed, which consumes exactly one value through its access, in any format,
/// builds nothing, and hands each member and item a seed of its own.
pub const Read = struct {
    e: *Evaluator,
    at: *Location,

    pub fn strandDeserializeSeed(self: Read, access: anytype) (@TypeOf(access.*).Error || Error)!void {
        try read(self.e, self.at, access);
    }
};

fn read(e: *Evaluator, at: *Location, access: anytype) (@TypeOf(access.*).Error || Error)!void {
    switch (try access.peek()) {
        .none => {
            _ = try access.read(?bool);
            try e.consumed(1);
            try scalar(e, at, .null, .{ .null_value = {} });
        },
        .boolean => {
            const b = try access.read(bool);
            try e.consumed(1);
            try scalar(e, at, .boolean, .{ .boolean = b });
        },
        .number => {
            const text = try access.number();
            try e.consumed(text.len + 1);
            try scalar(e, at, .number, .{ .number = text });
        },
        .floating => {
            // A format's binary float (CBOR's, MessagePack's): the shortest
            // spelling that reads back as it.
            const f = try access.read(f64);
            if (!std.math.isFinite(f)) return error.UnsupportedValue;
            const text = try at.memory.print("{e}", .{f});
            try e.consumed(text.len);
            try scalar(e, at, .number, .{ .number = text });
        },
        .integer => {
            const n = try access.read(i128);
            const text = try at.memory.print("{d}", .{n});
            try e.consumed(text.len);
            try scalar(e, at, .number, .{ .number = text });
        },
        .text => {
            const s = try access.read([]const u8);
            try e.consumed(s.len + 2);
            try scalar(e, at, .string, .{ .string = s });
        },
        .begin => |header| switch (header.kind) {
            .map, .record => {
                at.container = .object;
                try e.consumed(2);
                var compound = try access.begin(header.kind);
                defer compound.abort();
                try typeChecks(e, at, .object, null);
                try prepareObject(e, at);
                while (try compound.hasNext()) {
                    const key = try compound.key([]const u8);
                    try e.consumed(key.len + 4);
                    try member(e, at, &compound, key);
                }
                try compound.finish();
                try finishObject(e, at);
            },
            .sequence, .tuple => {
                at.container = .array;
                try e.consumed(2);
                var compound = try access.begin(header.kind);
                defer compound.abort();
                try typeChecks(e, at, .array, null);
                var i: u64 = 0;
                while (try compound.hasNext()) : (i += 1) try item(e, at, &compound, i);
                try compound.finish();
                for (at.slots.items) |*s| s.count = i;
                try finishArray(e, at);
            },
            else => return error.UnexpectedType,
        },
        else => return error.UnexpectedType,
    }
    try settle(e, at);
}

/// A scalar's checks, in every slot.
fn scalar(e: *Evaluator, at: *Location, kind: Kind, value: Value) Error!void {
    try readWhole(e, at, at.wants(e.program), value);
    const digits: []u8 = if (value == .number) try at.memory.alloc(u8, Decimal.room(value.number, e.limits.exponent)) else &.{};
    defer at.memory.free(digits);
    var number: ?Decimal = null;
    if (value == .number) {
        // A power of two (`0x1p4000`) has far more digits than its spelling:
        // they count as read, so many of them are canceled as soon as text is.
        try e.consumed(digits.len -| value.number.len);
        number = Decimal.parse(value.number, digits, e.limits.exponent) catch |err| return unread(err);
    }
    try typeChecks(e, at, kind, if (number) |n| .{ .value = n, .text = value.number } else null);
    if (value == .string) {
        at.text = value.string;
        try leaveUnchecked(e, at, .string);
    }
    for (at.slots.items, 0..) |*s, si| {
        if ((s.outcome == .invalid and !e.collect) or e.program.node(s.node).verdict != .keywords) continue;
        for (e.program.instructionsOf(s.node)) |ins| {
            const pass = switch (ins.op) {
                .minimum => |m| if (number) |n| n.order(m) != .lt else true,
                .exclusive_minimum => |m| if (number) |n| n.order(m) == .gt else true,
                .maximum => |m| if (number) |n| n.order(m) != .gt else true,
                .exclusive_maximum => |m| if (number) |n| n.order(m) == .lt else true,
                .multiple_of => |m| if (number) |n| try n.multipleOf(m, at.memory) else true,
                .min_length => |m| if (value == .string) codePoints(value.string) >= m else true,
                .max_length => |m| if (value == .string) codePoints(value.string) <= m else true,
                .pattern => |re| if (value == .string) try e.matches(re, value.string) else true,
                .format => |format| if (value == .string) try formats.check(at.memory, format, value.string) else true,
                .own_format => |own| if (formatted(own, value)) |text| try own.vtable.check(own, at.memory, text) else true,
                // It fails by the keyword of the three that it is.
                .content => |c| pass: {
                    if (value == .string) try content(e, at, @intCast(si), c, value.string);
                    break :pass true;
                },
                else => true,
            };
            if (!pass) {
                try e.fail(at, @intCast(si), ins.name(), scalarCause(ins, value));
                // Collecting, every keyword that fails is said.
                if (!e.collect) break;
            }
        }
    }
}

/// Holds `text` to `c` in the slot at `index`: decoded, read as JSON, and that
/// document valid.
fn content(e: *Evaluator, at: *Location, index: u32, c: Program.Content, text: []const u8) Error!void {
    var bytes = text;
    if (c.encoding) |encoding| {
        bytes = try encoding.of.decode(at.memory, text) orelse return e.fail(at, index, dialect.Keyword.content_encoding.name(), .{ .content_encoding = encoding.name });
        try e.consumed(bytes.len);
    }
    const media_type = c.media_type orelse return;
    const s = &at.slots.items[index];
    const root: ?Root = if (c.schema) |n| .{ .node = n, .scope = s.scope } else null;
    const outcome = try document(e, at, bytes, root) orelse return e.fail(at, index, dialect.Keyword.content_media_type.name(), .{ .content_media_type = media_type });
    switch (outcome) {
        .valid => {},
        .undecided => s.undecide(),
        .invalid => try e.fail(at, index, dialect.Keyword.content_schema.name(), .content_schema),
    }
}

/// What `root` makes of the JSON document `bytes`, which a string at `at` holds;
/// null where it is none. It is read as an instance of its own, a level below
/// the string: `Limits.depth` bounds them together, so content in content ends.
fn document(e: *Evaluator, at: *Location, bytes: []const u8, root: ?Root) Error!?Outcome {
    var limits = e.limits.instance(bytes.len);
    limits.depth = e.limits.depth -| e.depth;
    const parsing: strand.json.ParseOptions = .{ .limits = limits };
    // Its text is gone with the string's memory, so nothing of it is kept.
    const collecting = e.collect;
    const annotating = e.annotate;
    e.collect = false;
    e.annotate = false;
    defer {
        e.collect = collecting;
        e.annotate = annotating;
    }
    const inner = try e.begin();
    defer e.close(inner);
    const roots: []const Root = if (root) |*r| r[0..1] else &.{};
    try e.open(inner, roots);
    const wants = inner.wants(e.program);
    if (wants.any()) try readWhole(e, inner, wants, strand.json.parseLeaky(Value, at.memory, bytes, parsing) catch |err| return notRead(err));
    strand.json.parseLeakySeeded(Read{ .e = e, .at = inner }, at.memory, bytes, parsing) catch |err| return notRead(err);
    return if (root == null) .valid else inner.outcome(0);
}

/// Null where `err` says that a string's content is no document, and otherwise
/// the validation's own error.
fn notRead(err: anyerror) Error!?Outcome {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.TooManyFrames => error.TooManyFrames,
        error.Canceled => error.Canceled,
        error.TooLarge => error.TooLarge,
        error.InputLimit, error.DepthLimit, error.ItemLimit, error.LengthLimit, error.AllocationLimit, error.WorkLimit => error.TooLarge,
        else => null,
    };
}

/// The text of `v` a format of the caller's checks, null where the format is
/// not of such a value.
fn formatted(own: *const custom.Format, v: Value) ?[]const u8 {
    return switch (own.of) {
        .string => if (v == .string) v.string else null,
        .number => if (v == .number) v.number else null,
    };
}

/// Every slot whose schema holds a keyword left unchecked that applies to a
/// string, or to an object's members, is undecided, and the keyword is one the
/// validation passed: also in a slot that failed already, so that what is
/// passed does not depend on whether the errors are asked for.
fn leaveUnchecked(e: *Evaluator, at: *Location, value: enum { string, members }) Error!void {
    if (!at.undecidable) return;
    for (at.slots.items) |*s| for (e.program.instructionsOf(s.node)) |ins| {
        const index = switch (ins.op) {
            .unchecked_pattern => |d| if (value == .string) d else continue,
            .unchecked_members => |d| if (value == .members) d else continue,
            else => continue,
        };
        try e.passed.put(e.scratch, index, {});
        s.undecide();
    };
}

/// A string instance's length in code points. strand hands over text only as UTF-8 (each
/// format's decoder or its core checks it), so a string that is not cannot reach here.
fn codePoints(s: []const u8) u64 {
    return std.unicode.utf8CountCodepoints(s) catch aegis.assert.never("strand checks every text it hands over as UTF-8");
}

/// A number of the instance: its value, and its text there.
const Number = struct {
    value: Decimal,
    text: []const u8,

    /// Whether it is written with no fraction and no exponent, in any of the
    /// spellings a format has.
    fn writtenWhole(n: Number) bool {
        const digits = std.mem.trimStart(u8, n.text, "+-");
        const hexadecimal = std.ascii.startsWithIgnoreCase(digits, "0x");
        return std.mem.findAny(u8, digits, if (hexadecimal) ".pP" else ".eE") == null;
    }
};

/// `type`, `const` and `enum`, in every slot.
fn typeChecks(e: *Evaluator, at: *Location, kind: Kind, number: ?Number) Error!void {
    for (at.slots.items, 0..) |*s, si| {
        if ((s.outcome == .invalid and !e.collect) or e.program.node(s.node).verdict != .keywords) continue;
        for (e.program.instructionsOf(s.node)) |ins| {
            const pass = switch (ins.op) {
                .type => |types| typeMatches(types, kind, if (number) |n| n.value.isInteger() else false),
                .written_type => |types| typeMatches(types, kind, if (number) |n| n.writtenWhole() else false),
                .@"const" => |c| if (at.encoding) |enc| std.mem.eql(u8, enc, c) else true,
                .@"enum" => |list| if (at.encoding) |enc| for (list) |c| {
                    if (std.mem.eql(u8, enc, c)) break true;
                } else false else true,
                else => true,
            };
            if (!pass) {
                try e.fail(at, @intCast(si), ins.name(), typeCause(ins, kind, number));
                // Collecting, every keyword that fails is said.
                if (!e.collect) break;
            }
        }
    }
}

/// What a failure of `type`, `const` or `enum` turned on.
fn typeCause(ins: Program.Instruction, kind: Kind, number: ?Number) Cause {
    return switch (ins.op) {
        .type, .written_type => |types| .{ .type = .{ .expected = types, .found = switch (kind) {
            .null => .null,
            .boolean => .boolean,
            .number => if (if (ins.op == .type) number.?.value.isInteger() else number.?.writtenWhole()) .integer else .number,
            .string => .string,
            .object => .object,
            .array => .array,
        } } },
        .@"const" => .{ .@"const" = ins.value.* },
        .@"enum" => .{ .@"enum" = ins.value.array },
        else => aegis.assert.never("no other instruction is a check of a value's type or of the whole value"),
    };
}

fn typeMatches(types: Program.Types, kind: Kind, whole: bool) bool {
    return switch (kind) {
        .null => types.contains(.null),
        .boolean => types.contains(.boolean),
        .string => types.contains(.string),
        .object => types.contains(.object),
        .array => types.contains(.array),
        .number => types.contains(.number) or (types.contains(.integer) and whole),
    };
}

/// A bit in each slot for each name the object is searched for there: bounded
/// by the schema, not the instance.
fn prepareObject(e: *Evaluator, at: *Location) Error!void {
    for (at.slots.items) |*s| try s.seen.resize(at.memory, e.program.node(s.node).seen, false);
}

/// Whether the object read has the member `name`, one its schema `info`
/// searches it for.
fn present(info: *const Program.NodeInfo, s: *const Slot, name: []const u8) bool {
    return s.seen.isSet(info.names.get(name).?.seen.?); // the compiler numbered it
}

/// Where a child's outcome goes: into its slot's checks (and, tracked, its
/// evaluated members or items), counted for `contains`, or recorded for its
/// `unevaluated*`.
const Owner = struct {
    slot: u32,
    kind: enum { all, contains, unevaluated },
    /// For `contains`: whether a match counts as evaluated.
    evaluates: bool = false,
};

/// Room in every slot's tracking for the member or item at `index`, the next
/// one: twice what there was, once that is full, charged to the state.
fn track(e: *Evaluator, at: *Location, index: u64) Error!void {
    if (!at.tracking or index < at.tracked) return;
    const room = @max(64, at.tracked * 2);
    // Two bits for each, in every slot.
    try e.charge(at, at.slots.items.len * ((room - at.tracked) / 4));
    for (at.slots.items) |*s| {
        try s.evaluated.resize(at.memory, room, false);
        try s.possible.resize(at.memory, room, false);
    }
    at.tracked = room;
}

fn member(e: *Evaluator, at: *Location, compound: anytype, key: []const u8) !void {
    const index = if (at.slots.items.len > 0) at.slots.items[0].count else 0;
    try track(e, at, index);
    if (e.tracing() and at.tracking) {
        try e.charge(at, @sizeOf([]const u8));
        try at.members.append(at.memory, key);
    }
    const inner = try e.begin();
    defer e.close(inner);
    var roots: std.ArrayList(Root) = .empty;
    var owners: std.ArrayList(Owner) = .empty;
    // The slots whose `discriminator` reads this member.
    var tagged: std.ArrayList(u32) = .empty;
    for (at.slots.items, 0..) |*s, si| {
        s.count += 1;
        const info = e.program.node(s.node);
        if (info.verdict != .keywords) continue;
        const slot: u32 = @intCast(si);
        const name: Program.Name = info.names.get(key) orelse .{};
        if (name.seen) |i| s.seen.set(i);
        for (e.program.instructionsOf(s.node)) |ins| switch (ins.op) {
            .properties => if (name.property) |n| {
                try roots.append(inner.memory, try reached(e, inner, s, ins, .{ .name = key }, n));
                try owners.append(inner.memory, .{ .slot = slot, .kind = .all });
                if (s.gathered) |g| try nameIn(e, at, &g.named, key);
            },
            .pattern_properties => |list| {
                const before = roots.items.len;
                for (list) |entry| if (try e.matches(entry.pattern, key)) {
                    try roots.append(inner.memory, try reached(e, inner, s, ins, .{ .name = entry.source }, entry.node));
                    try owners.append(inner.memory, .{ .slot = slot, .kind = .all });
                };
                if (s.gathered) |g| if (roots.items.len > before) try nameIn(e, at, &g.matched, key);
            },
            .unchecked_members => if (at.tracking) s.possible.set(@intCast(index)),
            .additional_properties => |ap| {
                var named = name.property != null;
                if (!named) for (ap.patterns) |re| if (try e.matches(re, key)) {
                    named = true;
                    break;
                };
                if (!named) {
                    try roots.append(inner.memory, try reached(e, inner, s, ins, .none, ap.node));
                    try owners.append(inner.memory, .{ .slot = slot, .kind = .all });
                    if (s.gathered) |g| try nameIn(e, at, &g.others, key);
                }
            },
            .unevaluated_properties => |n| {
                try roots.append(inner.memory, try reached(e, inner, s, ins, .none, n));
                try owners.append(inner.memory, .{ .slot = slot, .kind = .unevaluated });
            },
            .discriminated => |d| if (std.mem.eql(u8, d.property, key)) try tagged.append(inner.memory, slot),
            .property_names => |n| switch (try nameOutcome(e, n, s.scope, key)) {
                .valid => {},
                .undecided => s.undecide(),
                .invalid => try e.fail(at, slot, ins.name(), .{ .property_names = key }),
            },
            else => {},
        };
    }
    if (e.tracing()) try e.instance.push(.{ .name = key });
    defer if (e.tracing()) e.instance.pop();
    try child(e, at, inner, compound, .{ .roots = roots.items, .owners = owners.items, .always = tagged.items.len > 0 }, index, null);
    for (tagged.items) |slot| at.slots.items[slot].tag = if (inner.text) |text| .{ .text = text } else .other;
}

/// Adds `key`, a member read, to `names`, which `at` keeps.
fn nameIn(e: *Evaluator, at: *Location, names: *std.ArrayList([]const u8), key: []const u8) Error!void {
    try e.charge(at, @sizeOf([]const u8));
    try names.append(at.memory, key);
}

/// What `n` makes of `key`, as a string instance.
fn nameOutcome(e: *Evaluator, n: Node, scope: ?*const Scope, key: []const u8) Error!Outcome {
    const at = try e.begin();
    defer e.close(at);
    try e.open(at, &.{.{ .node = n, .scope = scope }});
    try scalar(e, at, .string, .{ .string = key });
    try settle(e, at);
    return at.outcome(0);
}

fn item(e: *Evaluator, at: *Location, compound: anytype, i: u64) !void {
    try e.consumed(1);
    try track(e, at, i);
    const inner = try e.begin();
    defer e.close(inner);
    var roots: std.ArrayList(Root) = .empty;
    var owners: std.ArrayList(Owner) = .empty;
    for (at.slots.items, 0..) |*s, si| {
        if (e.program.node(s.node).verdict != .keywords) continue;
        const slot: u32 = @intCast(si);
        for (e.program.instructionsOf(s.node)) |ins| switch (ins.op) {
            .prefix_items => |nodes| if (i < nodes.len) {
                try roots.append(inner.memory, try reached(e, inner, s, ins, .{ .index = i }, nodes[@intCast(i)]));
                try owners.append(inner.memory, .{ .slot = slot, .kind = .all });
            },
            .items => |it| if (i >= it.from) {
                try roots.append(inner.memory, try reached(e, inner, s, ins, .none, it.node));
                try owners.append(inner.memory, .{ .slot = slot, .kind = .all });
            },
            .contains => |ct| {
                try roots.append(inner.memory, try reached(e, inner, s, ins, .none, ct.node));
                try owners.append(inner.memory, .{ .slot = slot, .kind = .contains, .evaluates = ct.evaluates });
            },
            .unevaluated_items => |n| {
                try roots.append(inner.memory, try reached(e, inner, s, ins, .none, n));
                try owners.append(inner.memory, .{ .slot = slot, .kind = .unevaluated });
            },
            else => {},
        };
    }
    if (e.tracing()) try e.instance.push(.{ .index = @intCast(i) });
    defer if (e.tracing()) e.instance.pop();
    // One equal pair settles `uniqueItems`.
    if (!at.unique or at.duplicate != null) return child(e, at, inner, compound, .{ .roots = roots.items, .owners = owners.items }, i, null);
    // `uniqueItems`: the item read whole once for its encoding and its keyed
    // hash; an equal hash compares encodings, the earlier item read again.
    const held = try compound.hold();
    const encoding = try encodeHeld(e, inner, compound, held);
    try reserveDistinct(e, at);
    if (e.collect) {
        try e.charge(at, @sizeOf(usize));
        try at.starts.append(at.memory, held.start);
    }
    var key = std.crypto.auth.siphash.SipHash128(1, 3).toInt(encoding, &e.hash_key);
    while (true) : (key +%= 1) {
        const entry = at.distinct.getOrPutAssumeCapacity(key);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{ .start = held.start, .end = held.end };
            break;
        }
        const other = try encodeHeld(e, inner, compound, .{ .start = entry.value_ptr.start, .end = entry.value_ptr.end });
        if (std.mem.eql(u8, other, encoding)) {
            const first = std.mem.findScalar(usize, at.starts.items, entry.value_ptr.start) orelse 0;
            at.duplicate = .{ .first = first, .second = i };
            break;
        }
    }
    try child(e, at, inner, compound, .{ .roots = roots.items, .owners = owners.items }, i, .{ .start = held.start, .end = held.end, .encoding = encoding });
}

/// Room for one more distinct item: twice what there was, once that is full,
/// charged to the state.
fn reserveDistinct(e: *Evaluator, at: *Location) Error!void {
    const capacity = at.distinct.capacity();
    if (at.distinct.count() < capacity * Location.distinct_load / 100) return;
    const grown = @max(8, capacity * 2);
    // A key, where the item lies, and the table's own byte.
    try e.charge(at, @as(usize, grown - capacity) * (@sizeOf(Location.Distinct.KV) + 1));
    try at.distinct.ensureTotalCapacity(at.memory, @intCast(grown * Location.distinct_load / 100));
}

/// A held value's canonical encoding, in `at`'s memory.
fn encodeHeld(e: *Evaluator, at: *const Location, compound: anytype, held: anytype) ![]const u8 {
    const whole = try compound.readHeld(Value, .{ .start = held.start, .end = held.end });
    return encodingOf(e, at, whole);
}

/// Keeps of `value`, the one at `at`, what its slots want.
pub fn readWhole(e: *Evaluator, at: *Location, wants: Location.Wants, value: Value) Error!void {
    if (wants.encoding) at.encoding = try encodingOf(e, at, value);
    if (wants.value) at.whole = value;
}

/// `value`'s canonical encoding, in `at`'s memory. It is held, so the digits
/// its numbers have past their spelling are bounded over the whole validation,
/// and it counts as read: many are canceled as soon as text is.
fn encodingOf(e: *Evaluator, at: *const Location, value: Value) Error![]const u8 {
    e.expanded +|= canonical.expansion(value, e.limits.exponent);
    if (aegis.units.Bytes(usize).fromRaw(e.expanded).compare(e.limits.state) == .gt) return error.TooLarge;
    const encoding = canonical.encodeAlloc(at.memory, value, e.limits.exponent) catch |err| return unread(err);
    try e.consumed(encoding.len);
    return encoding;
}

/// Why a number of the instance was not read, as a validation says it.
fn unread(err: canonical.Error) Error {
    return switch (err) {
        error.Invalid => error.SyntaxError,
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedValue => error.UnsupportedValue,
        error.TooLarge => error.TooLarge,
    };
}

/// A value already passed over and encoded, to be read again from where it
/// lies.
const Held = struct { start: usize, end: usize, encoding: []const u8 };

/// The schemas a member or an item is read against, and where the outcome of
/// each goes. With none it is passed over, unless `always` says to read it.
const Applied = struct { roots: []const Root, owners: []const Owner, always: bool = false };

/// Reads the next member's or item's value at `inner` against `applied`;
/// `held`, a value already passed over, is read from where it lies.
fn child(e: *Evaluator, at: *Location, inner: *Location, compound: anytype, applied: Applied, index: u64, held: ?Held) !void {
    if (applied.roots.len == 0 and !applied.always) {
        if (held == null) {
            const passed = try compound.hold();
            try e.consumed(passed.end -| passed.start);
        }
        return;
    }
    try e.open(inner, applied.roots);
    const wants = inner.wants(e.program);
    if (held) |h| {
        if (wants.encoding) inner.encoding = h.encoding;
        if (wants.value) inner.whole = try compound.readHeld(Value, .{ .start = h.start, .end = h.end });
        try compound.readHeldSeed(Read{ .e = e, .at = inner }, .{ .start = h.start, .end = h.end });
    } else if (wants.any()) {
        // A `const`, an `enum` or a keyword of the caller's: the value is read
        // whole once for it, then streamed for everything else.
        const passed = try compound.hold();
        if (wants.value) try e.consumed(passed.end -| passed.start);
        try readWhole(e, inner, wants, try compound.readHeld(Value, passed));
        try compound.readHeldSeed(Read{ .e = e, .at = inner }, passed);
    } else {
        try compound.elementSeed(Read{ .e = e, .at = inner });
    }
    const j: usize = @intCast(index);
    for (applied.owners, 0..) |owner, k| {
        const outcome = inner.outcome(k);
        const s = &at.slots.items[owner.slot];
        // Invalid already, the slot annotates nothing whatever follows.
        if (outcome != .invalid and s.outcome != .invalid) if (s.gathered) |g| try gather(e, at, s, g, inner, k, owner, index);
        switch (owner.kind) {
            .all => {
                switch (outcome) {
                    .valid => {},
                    .undecided => s.undecide(),
                    .invalid => {
                        s.outcome = .invalid;
                        if (e.collect) try e.take(at, s, inner, k);
                    },
                }
                if (at.tracking) s.evaluated.set(j);
            },
            .contains => switch (outcome) {
                .valid => {
                    s.contained += 1;
                    if (at.tracking and owner.evaluates) s.evaluated.set(j);
                },
                .undecided => {
                    s.contained_undecided += 1;
                    if (at.tracking and owner.evaluates) s.possible.set(j);
                },
                .invalid => {},
            },
            // Evaluated or valid, `unevaluated*` has nothing against it.
            .unevaluated => switch (outcome) {
                // What it annotates depends on whether anything else did, so
                // where that is asked for, `settle` sets it.
                .valid => if (s.gathered == null or s.outcome == .invalid) s.evaluated.set(j),
                .undecided => s.possible.set(j),
                .invalid => {},
            },
        }
    }
}

/// Annotating: what the child at `inner` says as its root `k`, not invalid, for
/// the slot `s` it is `owner`'s in, at `index` of its container.
fn gather(e: *Evaluator, at: *Location, s: *const Slot, g: *Gathered, inner: *const Location, k: usize, owner: Owner, index: u64) Error!void {
    const valid = inner.outcome(k) == .valid;
    // Whether it applies is not known yet, and undecided it says nothing.
    if (owner.kind == .unevaluated and !valid) return;
    const taken = try e.takeNotes(at, s, inner, k);
    if (owner.kind == .unevaluated) {
        try e.charge(at, @sizeOf(Gathered.Unevaluated));
        return g.unevaluated.append(at.memory, .{ .index = @intCast(index), .notes = taken });
    }
    try adoptNotes(at, g, taken);
    if (owner.kind == .contains and owner.evaluates and valid) {
        try e.charge(at, @sizeOf(u64));
        try g.contained.append(at.memory, index);
    }
}

/// The notes `taken` are the slot's that gathers in `g`.
fn adoptNotes(at: *const Location, g: *Gathered, taken: Taken) error{OutOfMemory}!void {
    for (0..taken.count) |i| try g.notes.append(at.memory, taken.first + @as(u32, @intCast(i)));
}

/// Collecting: each of `required` the object read does not have.
fn missing(e: *Evaluator, at: *Location, info: *const Program.NodeInfo, s: *const Slot, required: []const []const u8) Error![]const []const u8 {
    if (!e.collect) return &.{};
    var names: std.ArrayList([]const u8) = .empty;
    for (required) |name| if (!present(info, s, name)) try names.append(at.memory, name);
    try e.charge(at, @sizeOf([]const u8) * names.items.len);
    return names.items;
}

/// Collecting: each name a member the object read has requires, and it does
/// not have.
fn missingDependents(e: *Evaluator, at: *Location, info: *const Program.NodeInfo, s: *const Slot, deps: []const Program.Dependency) Error![]const Cause.Dependent {
    if (!e.collect) return &.{};
    var names: std.ArrayList(Cause.Dependent) = .empty;
    for (deps) |dep| if (present(info, s, dep.name)) for (dep.required) |name| {
        if (!present(info, s, name)) try names.append(at.memory, .{ .member = dep.name, .missing = name });
    };
    try e.charge(at, @sizeOf(Cause.Dependent) * names.items.len);
    return names.items;
}

/// What a failure of an object's `s` turned on.
fn objectCause(e: *Evaluator, at: *Location, info: *const Program.NodeInfo, s: *const Slot, ins: Program.Instruction) Error!Cause {
    return switch (ins.op) {
        .required => |list| .{ .required = try missing(e, at, info, s, list) },
        .dependent_required => |deps| .{ .dependent_required = try missingDependents(e, at, info, s, deps) },
        .min_properties => |m| .{ .min_properties = .{ .limit = m, .found = s.count } },
        .max_properties => |m| .{ .max_properties = .{ .limit = m, .found = s.count } },
        else => aegis.assert.never("no other instruction fails over an object's members alone"),
    };
}

/// What a failure of an array's `s` turned on.
fn arrayCause(at: *const Location, s: *const Slot, ins: Program.Instruction) Cause {
    return switch (ins.op) {
        .min_items => |m| .{ .min_items = .{ .limit = m, .found = s.count } },
        .max_items => |m| .{ .max_items = .{ .limit = m, .found = s.count } },
        .contains => |ct| .{ .contains = .{ .min = ct.min, .max = ct.max, .found = s.contained } },
        .unique_items => .{ .unique_items = at.duplicate.? }, // it failed for one
        else => aegis.assert.never("no other instruction fails over an array's items alone"),
    };
}

fn finishObject(e: *Evaluator, at: *Location) Error!void {
    if (at.slots.items.len > 0 and at.slots.items[0].count > 0) try leaveUnchecked(e, at, .members);
    for (at.slots.items, 0..) |*s, si| {
        const info = e.program.node(s.node);
        if ((s.outcome == .invalid and !e.collect) or info.verdict != .keywords) continue;
        for (e.program.instructionsOf(s.node)) |ins| {
            const pass = switch (ins.op) {
                .required => |list| for (list) |name| {
                    if (!present(info, s, name)) break false;
                } else true,
                .min_properties => |m| s.count >= m,
                .max_properties => |m| s.count <= m,
                .dependent_required => |deps| for (deps) |dep| {
                    if (!present(info, s, dep.name)) continue;
                    if (for (dep.required) |name| {
                        if (!present(info, s, name)) break true;
                    } else false) break false;
                } else true,
                else => true,
            };
            if (!pass) {
                try e.fail(at, @intCast(si), ins.name(), try objectCause(e, at, info, s, ins));
                // Collecting, every keyword that fails is said.
                if (!e.collect) break;
            }
        }
    }
}

fn finishArray(e: *Evaluator, at: *Location) Error!void {
    for (at.slots.items, 0..) |*s, si| {
        if ((s.outcome == .invalid and !e.collect) or e.program.node(s.node).verdict != .keywords) continue;
        for (e.program.instructionsOf(s.node)) |ins| {
            const pass = switch (ins.op) {
                .min_items => |m| s.count >= m,
                .max_items => |m| s.count <= m,
                .contains => |ct| pass: {
                    const most = s.contained + s.contained_undecided;
                    if (s.contained < ct.min or (ct.max != null and most > ct.max.?)) s.undecide();
                    break :pass most >= ct.min and (ct.max == null or s.contained <= ct.max.?);
                },
                .unique_items => at.duplicate == null,
                else => true,
            };
            if (!pass) {
                try e.fail(at, @intCast(si), ins.name(), arrayCause(at, s, ins));
                // Collecting, every keyword that fails is said.
                if (!e.collect) break;
            }
        }
    }
}

/// Each slot's outcome from its own checks and its children's, the deepest
/// first: a slot's children were made after it. Where tracked, a slot's
/// evaluated members or items take in those of each child whose outcome
/// keeps its annotations (a valid reference, `allOf`, `anyOf` or `oneOf`
/// branch, `if` and the branch it chose, a present `dependentSchemas`; never
/// `not`), those of an undecided one are possible, and then its
/// `unevaluated*` judges the rest.
fn settle(e: *Evaluator, at: *Location) Error!void {
    var i = at.slots.items.len;
    while (i > 0) {
        i -= 1;
        const index: u32 = @intCast(i);
        const s = &at.slots.items[i];
        const info = e.program.node(s.node);
        if (info.verdict != .keywords) continue;
        var link = s.links;
        for (e.program.instructionsOf(s.node)) |ins| switch (ins.op) {
            .ref, .dynamic_ref, .recursive_ref => {
                try require(e, at, index, link);
                link += 1;
            },
            .all_of => |nodes| for (nodes) |_| {
                try require(e, at, index, link);
                link += 1;
            },
            .any_of => |nodes| {
                try anyOf(e, at, index, link, nodes.len);
                link += @intCast(nodes.len);
            },
            .one_of => |nodes| {
                try oneOf(e, at, index, link, nodes.len);
                link += @intCast(nodes.len);
            },
            .discriminated => |d| {
                if (at.container == .object) try byDiscriminator(e, at, index, link, d) else switch (d.of) {
                    .any => try anyOf(e, at, index, link, d.nodes.len),
                    .one => try oneOf(e, at, index, link, d.nodes.len),
                }
                link += @intCast(d.nodes.len);
            },
            .not => {
                switch (at.slots.items[at.links.items[link]].outcome) {
                    .valid => try e.fail(at, index, ins.name(), .not),
                    .undecided => s.undecide(),
                    .invalid => {},
                }
                link += 1;
            },
            .conditional => |c| {
                const condition = try keep(e, at, s, link);
                link += 1;
                const then: ?u32 = if (c.then != null) link else null;
                if (then != null) link += 1;
                const otherwise: ?u32 = if (c.@"else" != null) link else null;
                if (otherwise != null) link += 1;
                switch (condition) {
                    .valid => if (then) |l| try require(e, at, index, l),
                    .invalid => if (otherwise) |l| try require(e, at, index, l),
                    .undecided => try either(e, at, index, then, otherwise),
                }
            },
            .dependent_schemas => |deps| for (deps) |dep| {
                // Applies only where its member is present.
                if (at.container == .object and present(info, s, dep.name)) try require(e, at, index, link);
                link += 1;
            },
            .own_keyword => |own| if (s.outcome != .invalid or e.collect) {
                if (try own.of.vtable.check(own.of, at.memory, ins.value, &at.whole.?)) |why| // read whole for it
                    try e.fail(at, index, own.token, .{ .own_keyword = .{ .name = own.of.name, .reason = why } });
            },
            // Each over its own kind of container only.
            .unevaluated_items => if (at.tracking and at.container == .array) try unevaluated(e, at, index, ins),
            .unevaluated_properties => if (at.tracking and at.container == .object) try unevaluated(e, at, index, ins),
            else => {},
        };
        if (s.gathered) |g| {
            // One that fails says nothing, nor does anything below it.
            if (s.outcome == .invalid) g.notes.clearRetainingCapacity() else try annotate(e, at, s, g);
        }
    }
}

/// What the slot `s`, not invalid, says itself: the values of the keywords that
/// are annotations, and what its applicators applied to, but for
/// `unevaluated*`, which `unevaluated` says.
fn annotate(e: *Evaluator, at: *Location, s: *const Slot, g: *const Gathered) Error!void {
    for (e.program.node(s.node).annotations) |a| {
        if (!a.of_strings or at.text != null) try e.note(at, s, a.keyword, .{ .value = a.value });
    }
    if (at.container == .none) return;
    const object = at.container == .object;
    for (e.program.instructionsOf(s.node)) |ins| switch (ins.op) {
        .properties => if (object) try e.note(at, s, ins.name(), .{ .names = g.named.items }),
        .pattern_properties => if (object) try e.note(at, s, ins.name(), .{ .names = g.matched.items }),
        .additional_properties => if (object) try e.note(at, s, ins.name(), .{ .names = g.others.items }),
        .prefix_items => |nodes| if (!object and s.count > 0)
            try e.note(at, s, ins.name(), if (s.count <= nodes.len) .every else .{ .last = nodes.len - 1 }),
        .items => |it| if (!object and s.count > it.from) try e.note(at, s, ins.name(), .every),
        .contains => |ct| if (!object and ct.evaluates) try e.note(at, s, ins.name(), .{ .positions = g.contained.items }),
        else => {},
    };
}

/// How many of the `count` children from link `first` on are valid, and how
/// many undecided.
fn tally(e: *Evaluator, at: *Location, s: *Slot, first: u32, count: usize) Error!struct { valid: usize, undecided: usize } {
    var valid: usize = 0;
    var undecided: usize = 0;
    for (0..count) |k| switch (try keep(e, at, s, first + @as(u32, @intCast(k)))) {
        .valid => valid += 1,
        .undecided => undecided += 1,
        .invalid => {},
    };
    return .{ .valid = valid, .undecided = undecided };
}

/// `anyOf` in the slot at `index`, its branches the `count` children from link
/// `first` on.
fn anyOf(e: *Evaluator, at: *Location, index: u32, first: u32, count: usize) Error!void {
    const s = &at.slots.items[index];
    const found = try tally(e, at, s, first, count);
    if (found.valid > 0) return;
    if (found.undecided > 0) return s.undecide();
    try e.fail(at, index, dialect.Keyword.any_of.name(), .any_of);
    for (0..count) |k| try adopt(e, at, index, first + @as(u32, @intCast(k)));
}

/// `oneOf`, the same.
fn oneOf(e: *Evaluator, at: *Location, index: u32, first: u32, count: usize) Error!void {
    const s = &at.slots.items[index];
    const found = try tally(e, at, s, first, count);
    if (found.valid <= 1 and found.undecided > 0) return s.undecide();
    if (found.valid == 1) return;
    try e.fail(at, index, dialect.Keyword.one_of.name(), .{ .one_of = try validBranches(e, at, at.links.items[first..][0..count]) });
    if (found.valid == 0) for (0..count) |k| try adopt(e, at, index, first + @as(u32, @intCast(k)));
}

/// The branch the object's `discriminator` names, of those from link `first`
/// on: the slot at `index` is valid only with it, and with one named.
fn byDiscriminator(e: *Evaluator, at: *Location, index: u32, first: u32, d: Program.Discriminated) Error!void {
    const tag = at.slots.items[index].tag;
    const branch = switch (tag) {
        .text => |text| d.choices.get(text),
        .missing, .other => null,
    };
    if (branch) |k| return require(e, at, index, first + k);
    try e.fail(at, index, dialect.Keyword.discriminator.name(), .{ .discriminator = .{ .property = d.property, .found = tag } });
}

/// Judges what nothing evaluated of the container by the slot's
/// `unevaluated*`: refused where it cannot have been evaluated and is
/// invalid, and evaluated from here on.
fn unevaluated(e: *Evaluator, at: *Location, index: u32, ins: Program.Instruction) Error!void {
    const s = &at.slots.items[index];
    const count: usize = @intCast(s.count);
    if (s.gathered) |g| try judged(e, at, s, g, ins);
    var refused = false;
    var positions: std.ArrayList(u64) = .empty;
    for (0..count) |j| if (!s.evaluated.isSet(j)) {
        if (s.possible.isSet(j)) {
            s.undecide();
            continue;
        }
        refused = true;
        // One decides; collecting, the first of them are named.
        if (!e.collect or positions.items.len >= e.limits.errors) break;
        try positions.append(at.memory, j);
    };
    if (refused) try e.fail(at, index, ins.name(), if (ins.op == .unevaluated_items)
        .{ .unevaluated_items = try e.keepAll(at, u64, positions.items) }
    else
        .{ .unevaluated_properties = try membersAt(e, at, positions.items) });
    if (count > 0) s.evaluated.setRangeValue(.{ .start = 0, .end = count }, true);
}

/// Annotating: evaluates the members or items valid against the slot's
/// `unevaluated*`, and says what it applied to: those of them nothing else
/// evaluated, which are annotated by it too.
fn judged(e: *Evaluator, at: *Location, s: *Slot, g: *Gathered, ins: Program.Instruction) Error!void {
    var names: std.ArrayList([]const u8) = .empty;
    var applied = false;
    for (g.unevaluated.items) |u| {
        const free = !s.evaluated.isSet(u.index) and !s.possible.isSet(u.index);
        s.evaluated.set(u.index);
        if (!free) continue;
        applied = true;
        try adoptNotes(at, g, u.notes);
        if (at.container == .object) try nameIn(e, at, &names, at.members.items[u.index]);
    }
    if (at.container == .object) return e.note(at, s, ins.name(), .{ .names = names.items });
    if (applied) try e.note(at, s, ins.name(), .every);
}

/// The names of the members at `positions`, which a location that tracks
/// them keeps where errors or annotations are asked for.
fn membersAt(e: *Evaluator, at: *Location, positions: []const u64) Error![]const []const u8 {
    try e.charge(at, @sizeOf([]const u8) * positions.len);
    const names = try at.memory.alloc([]const u8, positions.len);
    for (positions, names) |j, *name| name.* = at.members.items[@intCast(j)];
    return names;
}

/// Collecting: which of the branches at `links` are valid, by position.
fn validBranches(e: *Evaluator, at: *Location, links: []const u32) Error![]const u64 {
    if (!e.collect) return &.{};
    var positions: std.ArrayList(u64) = .empty;
    for (links, 0..) |slot, k| if (at.slots.items[slot].outcome == .valid) try positions.append(at.memory, k);
    try e.charge(at, @sizeOf(u64) * positions.items.len);
    return positions.items;
}

/// The slot at `index` fails with its child at `link`: collecting, the
/// child's failures become the slot's.
fn adopt(e: *Evaluator, at: *Location, index: u32, link: u32) Error!void {
    const s = &at.slots.items[index];
    s.outcome = .invalid;
    if (!e.collect) return;
    const theirs = at.slots.items[at.links.items[link]].errors.items;
    const kept = theirs[0..@min(theirs.len, e.limits.errors - s.errors.items.len)];
    try e.charge(at, @sizeOf(u32) * kept.len);
    try s.errors.appendSlice(at.memory, kept);
}

/// The slot at `index` is valid only with its child at `link`.
fn require(e: *Evaluator, at: *Location, index: u32, link: u32) Error!void {
    const s = &at.slots.items[index];
    switch (try keep(e, at, s, link)) {
        .valid => {},
        .undecided => s.undecide(),
        .invalid => try adopt(e, at, index, link),
    }
}

/// The slot at `index` is valid only with its child at `then` or the one at
/// `otherwise`, whichever an undecided `if` would choose; where there is none,
/// that choice is valid.
fn either(e: *Evaluator, at: *Location, index: u32, then: ?u32, otherwise: ?u32) Error!void {
    const s = &at.slots.items[index];
    const chosen: Outcome = if (then) |l| allow(at, s, l) else .valid;
    const other: Outcome = if (otherwise) |l| allow(at, s, l) else .valid;
    if (chosen == .invalid and other == .invalid) {
        try adopt(e, at, index, then.?); // a missing one is valid
        try adopt(e, at, index, otherwise.?);
    } else if (chosen != .valid or other != .valid) s.undecide();
}

/// The outcome of the child at `link`. Where tracked, what it evaluated, the
/// slot evaluated too if the child is valid, and may have if it is undecided;
/// and what it annotates, the slot does.
fn keep(e: *Evaluator, at: *Location, s: *Slot, link: u32) Error!Outcome {
    const c = &at.slots.items[at.links.items[link]];
    if (c.outcome != .invalid) if (s.gathered) |g| if (c.gathered) |theirs| {
        try e.charge(at, @sizeOf(u32) * theirs.notes.items.len);
        try g.notes.appendSlice(at.memory, theirs.notes.items);
    };
    if (c.outcome != .valid) return allow(at, s, link);
    if (at.tracking) {
        s.evaluated.setUnion(c.evaluated);
        if (at.undecidable) s.possible.setUnion(c.possible);
    }
    return .valid;
}

/// The outcome of the child at `link`, which may not apply. Where tracked,
/// what it evaluated the slot may have, unless the child is invalid.
fn allow(at: *Location, s: *Slot, link: u32) Outcome {
    const c = &at.slots.items[at.links.items[link]];
    if (at.tracking and c.outcome != .invalid) {
        s.possible.setUnion(c.evaluated);
        s.possible.setUnion(c.possible);
    }
    return c.outcome;
}
