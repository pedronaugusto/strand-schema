# strand_schema design

How strand_schema validates, and what it holds itself to.

## Scope

In: draft 2020-12 with every vocabulary, and 2019-09 and draft-07 by `$schema` (the
dialects differ in how a schema is read and compiled; the evaluator is one); references by RFC
3986 against `$id`, anchors and JSON Pointer fragments, the official meta-schemas
built in, remote documents only through the caller's `Loader`; the verdict alone or
with the failing keywords, the specification's `flag` and `basic` output; instances in
JSON, JSONC, JSON5, ZON, YAML, TOML, XML, CBOR and MessagePack, and schemas in any
of them.

Out, by decision:

- Drafts 4 and 6: rare in current schemas, and their differences would be more
  compiler tables.
- Custom vocabularies and keywords: a meta-schema requiring a vocabulary strand_schema
  does not know is refused, as the specification asks.
- CDDL for CBOR, until a consumer asks.
- Instances in CSV, INI, `.env` and URL-encoded forms: `const`, `enum` and `uniqueItems`
  read a value a second time, which strand's readers of those cannot do.
- A NaN or an infinity, which JSON has no number for: `UnsupportedValue`, in a schema, and in
  an instance where a schema applies to the value or it is compared.
- Fetching remote schemas: the caller's loader does it.

`Limits` bound what a hostile schema or instance can buy: the schema's bytes and
subschemas, the reference chain, the depth, the evaluation's frames and state, its patterns'
search caches, a number's exponent, what strand reads and allocates of an instance, and the
errors kept.

## Validation

`strand_schema` compiles a schema once into a program and
validates an instance by streaming the core's events through it, with no tree.
The validator is a seed: `Schema.validate` parses the instance with
`parseLeakySeeded` and its `Read` seed, which reads one value through its access
carrying the validation's work, and hands each member and item a seed of its own,
so one evaluator validates every format whose values can be read again. At each
value the schemas that apply there are slots, side by side, each settled at the
value's end from its checks and its children's. What is held for a value is given back
when the next one as deep begins, so the evaluator's memory is that of the values open at
once, and the search caches of the patterns run, which are kept while they fit in
`Limits.patterns` and all given back where the next does not. The text strand decodes, and
the values it reads whole for `const`, `enum` and `uniqueItems`, stay in the caller's
scratch within `Limits.allocation`.

strand reads the instance within limits of its own, and each is a `Limits` field or the
instance's length: its bytes, and those of a string, a name or a number in it, are bounded by
that length alone, which is the caller's; the values read (`Limits.items`), what is allocated
(`Limits.allocation`) and the work (`Limits.work`) by those fields, or by what a document of
that length needs where it is more. So an instance is read under the defaults whatever its
length, and what can pass them is what takes more than its length: YAML's aliases, and long
arrays under `uniqueItems`, whose items are each read whole.

Numbers compare as exact decimals, digits and a power of ten, never as doubles. Each is
read by its value in every spelling its format allows: a sign of either kind, a bare
point, hexadecimal, octal and binary, Zig's hexadecimal floats, `_` between digits.
`Limits.exponent` bounds the powers of ten of a number's first and last digit, and past
it the number is `TooLarge`. A number in another base has as many decimal digits as its
value, not its spelling: that count is bounded from its bits before any is written, so
`0x1p999999999` is refused with no memory taken for it. Those digits count as instance
read where cancellation is checked. The ones past the spelling are also bounded where they
are held: by `Limits.state` in the values `const`, `enum` and `uniqueItems` compare, and by
`Limits.schema_bytes` in a schema.

A value no schema applies to is passed over by strand's own skip, which checks its syntax and
no more: a NaN there that the format can spell, or a number past `Limits.exponent`, decides
nothing. `{"type": "object"}` so reads a large object at the speed it is skipped, and
`{"additionalProperties": true}`, which asks for each member, holds every one to the rules
above.

A schema that can apply itself again at the same instance location, reading none
of the instance (a `$ref` back to itself, through `allOf`, `anyOf`, `oneOf`, `not`,
`if`, `then`, `else` or `dependentSchemas`, or a dynamic reference that could land
on it), is refused when it is compiled, with `ReferenceCycle`. At one location a
condition always comes out the same, so such a cycle either never runs or runs
forever on that instance; the specification leaves that undefined, and refusing it
at compile time means validation always finishes, with no check while it runs.

Formats are annotations unless `Options.formats = .assert` or a meta-schema turns
on 2020-12's format-assertion vocabulary; asserted, each is a strict recognizer of
its grammar: almanac's RFC 3339 checks for `date-time`, `date`, `time` and
`duration`, uplink's RFC 3986 and 3987 parser for the URI and IRI formats, spectra's
ECMA-262 reading for `regex`, and grammars of strand's own for the rest.
`idn-hostname` and `idn-email` check IDNA2008's validity of the name as written; a
caller who wants UTS #46's mapping of user input first applies xenoglyph's
`idna.toAscii`. `pattern` and `patternProperties` run on spectra's ECMAScript
dialect; one spectra cannot run in linear time is refused, or under
`unsupported_pattern = .downgrade` left unchecked, as "What is left unchecked" says. A
validation checks its `Io` for cancellation once per MiB of instance read, a search cache made
counted as its bytes.

## What is left unchecked

A schema applied to a value is valid, invalid or undecided. Undecided comes from the
keywords left unchecked alone, and from nothing else:

- a downgraded `pattern` leaves a string undecided; any other value is valid;
- a downgraded `patternProperties` leaves an object with a member undecided, and so does an
  `additionalProperties` beside it, whose members depend on what its patterns match; an
  object with no member, and any other value, is valid.

Each keyword combines what is below it so that valid and invalid hold whatever the
unchecked keywords would have said:

| Keyword | Invalid | Undecided |
|---|---|---|
| a schema's keywords together, `allOf`, `$ref`, `$dynamicRef`, `$recursiveRef`, `properties`, `patternProperties`, `additionalProperties`, `propertyNames`, `prefixItems`, `items`, `additionalItems`, `dependentSchemas` and `dependencies` where the member is present | one of them is invalid | none is invalid, one is undecided |
| `anyOf` | every branch is invalid | none is valid, one is undecided |
| `oneOf` | two are valid, or every one is invalid | at most one is valid, one is undecided |
| `not` | its schema is valid | its schema is undecided |
| `if` valid, or invalid | the branch it chooses is invalid | that branch is undecided |
| `if` undecided | `then` and `else` are both invalid | one of the two is not valid; a missing one is valid |
| `contains` | the valid and undecided items together are fewer than `minContains`, or the valid ones alone more than `maxContains` | neither, and the valid items alone are fewer than `minContains`, or with the undecided more than `maxContains` |
| `unevaluatedProperties`, `unevaluatedItems` | a member or item that nothing may have evaluated is invalid against its schema | none is, and one is invalid against its schema that something may have evaluated, or is left undecided by it |

Everything else is valid or invalid. A member or item may have been evaluated where an
undecided branch evaluated it, where a branch an undecided `if` may choose did, where an
undecided item of `contains` is it, or where a downgraded `patternProperties` is beside
it. Of a valid branch it was evaluated; of an invalid one, not.

At the root undecided is `true`: `Schema.validate` gives `false` only for an instance that
is invalid whatever the unchecked keywords say. `ValidateOptions.downgraded` then names
the keywords left unchecked on the way, and is empty where the instance is valid whatever they
say; beside `false` it names those whose failures the errors cannot tell. Two keywords
with one pattern are undecided each on its own, so an instance may be undecided where
reading them together would decide it.

