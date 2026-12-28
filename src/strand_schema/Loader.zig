//! Where a compile gets a document no schema it has holds: the caller's, by
//! URI, through a file, uplink, or a `Table` of them. strand fetches nothing itself. A
//! loader embeds this and recovers itself with `@fieldParentPtr`.
const std = @import("std");

const Loader = @This();

vtable: *const VTable,

pub const VTable = struct {
    /// The document at `uri` (absolute, with no fragment), allocated on
    /// `gpa`, which the compile owns from then on.
    load: *const fn (loader: *Loader, gpa: std.mem.Allocator, io: std.Io, uri: []const u8) LoadError![]const u8,
};

pub const LoadError = error{
    /// No document at the URI.
    NotFound,
    /// The loader will not fetch the URI (its scheme, its host, a policy).
    Refused,
    Canceled,
    OutOfMemory,
    /// The document was there and reading it failed.
    ReadFailed,
};

/// A loader over documents the caller has, each found by the URI given for it:
/// schemas that refer to one another, with nothing fetched. A document's own
/// `$id` names it once it is read, and does not find it. The documents are the
/// caller's until the compile returns.
pub const Table = struct {
    loader: Loader = .{ .vtable = &.{ .load = find } },
    documents: []const Document,

    pub const Document = struct {
        /// Absolute, with no fragment.
        uri: []const u8,
        /// JSON.
        bytes: []const u8,
    };

    fn find(l: *Loader, gpa: std.mem.Allocator, _: std.Io, uri: []const u8) LoadError![]const u8 {
        const self: *Table = @fieldParentPtr("loader", l);
        for (self.documents) |d| if (std.mem.eql(u8, d.uri, uri)) return gpa.dupe(u8, d.bytes);
        return error.NotFound;
    }
};

/// The document at `uri`, from the loader's own `load`.
pub fn load(l: *Loader, gpa: std.mem.Allocator, io: std.Io, uri: []const u8) LoadError![]const u8 {
    return l.vtable.load(l, gpa, io, uri);
}
