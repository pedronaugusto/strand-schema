//! What a caller adds to a schema's meaning: formats and keywords of its own.
//! Each embeds the struct here and recovers itself with `@fieldParentPtr`; one that holds
//! nothing needs no type of its own. A schema compiled with one keeps the
//! pointer, so it outlives the schema, and every validation calls it, several
//! at once where the caller validates so: it changes nothing of its own.
const std = @import("std");
const strand = @import("strand");

const Value = strand.json.Value;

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

/// A keyword of the caller's: a name, the values a schema may give it, and
/// which instances are valid against one. Given to
/// `Schema.Options.own_keywords`, it is asserted where a schema has it, and
/// one a draft has already is read as the draft has it there.
pub const Keyword = struct {
    /// The member of a schema it is.
    name: []const u8,
    /// The vocabulary it is of, by its URI: the keyword is then read only in
    /// schemas whose meta-schema has that URI in its `$vocabulary`, which may
    /// require it. Null reads it in every schema.
    vocabulary: ?[]const u8 = null,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Whether a schema may give the keyword the value `argument`: asked
        /// once for each schema that has it, as it is compiled, which fails with
        /// `error.Invalid` where not.
        accept: *const fn (keyword: *const Keyword, argument: *const Value) bool,
        /// Null where `value`, an instance of any type, is valid against
        /// `argument`, a value `accept` took, and otherwise why it is not, in
        /// a few words. A number is spelled as the instance spells it.
        /// `scratch` is taken back when the value has been read, and a reason
        /// made there is copied first.
        check: *const fn (keyword: *const Keyword, scratch: std.mem.Allocator, argument: *const Value, value: *const Value) error{OutOfMemory}!?[]const u8,
    };
};
