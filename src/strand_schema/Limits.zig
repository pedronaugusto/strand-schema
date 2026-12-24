//! What compiling a schema and validating an instance may take. Every bound
//! is checked as the work grows, `error.TooLarge` (or the error its field
//! names) past it; nothing is sized by the input alone.
const aegis = @import("aegis");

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
/// The largest decimal exponent a number may have, in a schema or an
/// instance: past it the number is refused, never approximated.
exponent: u32 = 4096,
/// How deep an instance may nest.
depth: usize = 128,
/// The largest schema document compiled. It bounds as much again of what the
/// schema holds past its documents (the digits numbers have past their
/// spelling, `0x1p4000`, and the locations of downgraded keywords), and of the
/// base URIs its `$id`s resolve to.
schema_bytes: Bytes = .literal("4MiB"),
/// Subschemas one compile makes.
subschemas: usize = 64 * 1024,
/// References followed in a chain before compiling refuses it.
reference_chain: usize = 256,
