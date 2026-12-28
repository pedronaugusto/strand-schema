//! What compiling a schema and validating an instance may take. Every bound
//! is checked as the work grows, `error.TooLarge` (or the error its field
//! names) past it; nothing is sized by the input alone.
const aegis = @import("aegis");
const strand = @import("strand");

const Limits = @This();
const Bytes = aegis.units.Bytes(usize);

/// Active evaluations at once: a schema node at an instance location. The
/// schema's size times the instance's depth bounds them; this bounds that.
frames: usize = 64 * 1024,
/// Per-container state, where a keyword needs some (`unevaluatedProperties`,
/// `unevaluatedItems`, `uniqueItems`, `dependentRequired`,
/// `dependentSchemas`), and why each schema failed so far, for a validation
/// asked for its errors, charged as it grows. It bounds as much again of the
/// digits numbers have past their spelling (`0x1p4000`) in the values
/// `const`, `enum` and `uniqueItems` compare, over the whole validation.
state: Bytes = .literal("16MiB"),
/// The search caches of the patterns a validation runs (`pattern`,
/// `patternProperties`): it keeps them while they fit, and gives them all
/// back where the next does not, to be made again as they are needed. A
/// pattern whose cache alone is larger does not compile.
patterns: Bytes = .literal("16MiB"),
/// Records of why an instance is invalid that a validation gives.
errors: usize = 100,
/// The largest decimal exponent a number may have, in a schema or in a value
/// one applies to: past it the number is refused, never approximated.
exponent: u32 = 4096,
/// How deep an instance may nest, and a schema where this is more than 128.
depth: usize = 128,
/// Values strand reads of one instance, YAML's behind an alias again at each
/// use; or one for each of the instance's bytes, where that is more.
items: usize = 1024 * 1024,
/// What strand may allocate as it reads one instance: the text it decodes, and
/// the values `const`, `enum` and `uniqueItems` compare, read whole; or twice
/// the instance's bytes, where that is more.
allocation: Bytes = .literal("32MiB"),
/// strand's work reading one instance, about a unit for a byte each time it is
/// read (one below nested `uniqueItems`, once for each); or eight for each of
/// the instance's bytes, where that is more.
work: usize = 128 * 1024 * 1024,
/// The largest schema document compiled, and an eighth of what strand may
/// allocate as it reads one. It bounds as much again of what the
/// schema holds past its documents (the digits numbers have past their
/// spelling, `0x1p4000`, and the locations of downgraded and unknown keywords), and of the
/// base URIs its `$id`s resolve to.
schema_bytes: Bytes = .literal("4MiB"),
/// Subschemas one compile makes.
subschemas: usize = 64 * 1024,
/// References followed in a chain before compiling refuses it.
reference_chain: usize = 256,

/// strand's limits for reading an instance of `bytes`: these, and past them
/// what a document of that length can spell, a string or a number as long as
/// it is.
pub fn instance(l: Limits, bytes: usize) strand.core.Limits {
    var reading = sized(bytes);
    reading.depth = l.depth;
    reading.items = @max(l.items, bytes);
    reading.container_items = reading.items;
    reading.allocation_bytes = .fromRaw(@max(l.allocation.raw(), bytes *| 2));
    reading.work = @max(l.work, bytes *| 8);
    return reading;
}

/// strand's limits for reading a schema document of `bytes`, which
/// `schema_bytes` bounds.
pub fn document(l: Limits, bytes: usize) strand.core.Limits {
    var reading = sized(bytes);
    reading.depth = @max(reading.depth, l.depth);
    reading.allocation_bytes = .fromRaw(@max(reading.allocation_bytes.raw(), l.schema_bytes.raw() *| 8));
    return reading;
}

fn sized(bytes: usize) strand.core.Limits {
    var reading: strand.core.Limits = .sized(bytes);
    // Its digits are bounded by `exponent`, whose bound a longer spelling keeps.
    reading.numeric_bytes = .fromRaw(@max(reading.numeric_bytes.raw(), bytes));
    return reading;
}
