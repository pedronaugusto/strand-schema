//! What a caller adds to a schema's meaning: formats of its own. Each embeds
//! the struct here and recovers itself with `@fieldParentPtr`; one that holds
//! nothing needs no type of its own. A schema compiled with one keeps the
//! pointer, so it outlives the schema, and every validation calls it, several
//! at once where the caller validates so: it changes nothing of its own.
const std = @import("std");

/// A format of the caller's: a name, and which texts are of it. Given to
/// `Schema.Options.own_formats`, it is asserted wherever a schema names it,
/// whatever `Schema.Options.formats` says, and one named as a built-in format
/// is stands in its place.
pub const Format = struct {
    /// What `format` calls it.
    name: []const u8,
    /// The values it is of: any other is valid, as JSON Schema has it.
    of: enum { string, number } = .string,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Whether `text` is of the format: a string, or a number as the
        /// instance spells it, in its own format's spelling (`0x10` in TOML).
        /// `scratch` is taken back when the value has been read.
        check: *const fn (format: *const Format, scratch: std.mem.Allocator, text: []const u8) error{OutOfMemory}!bool,
    };
};
