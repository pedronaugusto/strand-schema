# strand_schema design

How strand_schema validates, and what it holds itself to.

## Scope

In: drafts 2020-12 with every vocabulary, 2019-09, 07, 06 and 04, by `$schema` or by the
caller, and OpenAPI 3.0's schema object by the caller (they differ in how a schema is read and
compiled; the evaluator is one); references by RFC 3986 against `$id`, anchors and JSON Pointer
fragments, the official meta-schemas built in, other documents only through the caller's
`Loader`, a table among them; one schema or several of one document; the caller's own formats and
keywords; the verdict alone, or with the failing keywords and their values, the annotations, and
the specification's `flag`, `basic` and `detailed` output; instances in JSON, JSONC, JSON5, ZON,
YAML, TOML, XML, CBOR and MessagePack, or already parsed, and schemas in any of those formats; a
schema bundled with the documents it refers to, or written with no reference.

Out, by decision:

- Filling in defaults, coercing a value and dropping a member: a check does not change what it
  checks. A program that wants a default reads it among the annotations.
- The `verbose` output: a unit for every keyword that says nothing, sized by the schema times
  the instance.
- An own keyword that holds subschemas: applying a schema is the evaluator's, and what a keyword
  could do with one `$ref`, `allOf` and their kin do.
- OpenAPI 3.0's references to a path item, a response or a parameter: they are no schemas.
  OpenAPI 3.1's schemas are 2020-12's.
- Instances in CSV, INI, `.env` and URL-encoded forms: `const`, `enum` and `uniqueItems`
  read a value a second time, which strand's readers of those cannot do.
- A NaN or an infinity, which JSON has no number for: `UnsupportedValue`, in a schema, and in
  an instance where a schema applies to the value or it is compared.
- Bytes, a key that is no text and a value under a tag, which JSON has none of either:
  `UnsupportedValue` in a schema, `UnexpectedType` in such an instance.
- Fetching remote schemas: the caller's loader does it.

Not there yet: CDDL for CBOR.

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
| `oneOf`, `anyOf` beside a `discriminator`, of an object | the branch named is invalid, or none is named | the branch named is undecided |
| `contentSchema` | the content is invalid against its schema | the content is undecided |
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

## What differs between drafts

A draft is a value of `Dialect`, and everything that differs between two is in `dialect.zig`:
which keywords there are and the vocabulary of each, where a subschema may stand, and one
`Rules` for the rest: the member that identifies a schema (`$id`, draft 04's `id`, none in
OpenAPI), whether `$ref` hides its siblings, whether an identifier may be a fragment, whether a
boolean is a schema everywhere, whether `items` may be a list, whether `exclusiveMinimum` is a
boolean beside `minimum`, whether `1.0` is an integer, whether `contains` evaluates. The
registry and the compiler ask the rules and never the draft, and what they make is one set of
instructions: draft 04's `minimum: 5, exclusiveMinimum: true` is the instruction 2020-12's
`exclusiveMinimum: 5` is. So the evaluator does not know which draft a schema was written in,
and a document may refer to one of another.

OpenAPI 3.0 has no `$schema` to be named by, so only `Options.dialect` chooses it. `nullable:
true` adds `null` to the `type` beside it, and does nothing where there is none, as OpenAPI
3.0.3 says. `discriminator` beside `oneOf` or `anyOf` chooses the branch: the member it names
holds a schema's name, or a key of `mapping`, and the object is what that branch alone makes of
it. A member that is missing, is no string or names no branch is invalid, and the failure says
which it was. The other branches are read with the rest, since the member may come last, and are
not asked. A value that is no object is read by the plain `oneOf` or `anyOf`. A `discriminator`
with neither beside it is an annotation: which schemas extend this one is not said in it.

## What a failure says

A failing keyword gives a `Cause` beside its three locations: a union with a field for each kind
of failure and in it the values it turned on, the name that is missing, the limit and what was
found, the member no schema allows. `message` is that cause written out, long values cut. The
limit is the schema's own text and the number found the instance's, so neither is rounded by
being reported. The limit costs an instruction one pointer to the keyword's value; what was
found is made only where errors are asked for, and what a failure keeps is charged to
`Limits.state`.

A `false` schema fails where it stands, not at the object that holds the member: `Cause` names
the member where a keyword over members led to it, which is what an `additionalProperties:
false` means.

## Own formats and keywords

`Options.own_formats` and `Options.own_keywords` list what the caller adds, each a struct with a
table of functions that the caller embeds in a type of its own, as a `Loader` is. A format has a
name and a check of a string's or a number's text. It is asserted wherever a schema names it,
whatever `Options.formats` says, since giving it asks for it, and one with the name of a
built-in format stands in its place. A keyword has a name, a function that reads its value once
as the schema is compiled and may refuse it, and a check of an instance's value against it,
which gives null or the reason it fails. It gets the value read whole, so that value is held as
one of `const` is, within `Limits.allocation`; a schema with none holds nothing. A keyword may
name a vocabulary: a meta-schema may then require it, and turns the keyword on or leaves it out,
as `$vocabulary` does for the others. Where a draft has a keyword of that name, the draft's is the one read.

Neither is a second path. A format is an instruction beside the built-in one; the keywords are
instructions that run at the value's end with the rest, and fail as the rest do.

## Entries

A program starts at a schema, and may have more than one start. `Options.entries` lists
references (`#/components/schemas/Pet`, an anchor, a document's URI), each compiled with all it
reaches, into one program: what two share is there once. `Schema.entry` gives the start a
reference was compiled to, and `ValidateOptions.entry` takes it. With entries given the document
itself is no schema unless `#` is among them, so one that only holds schemas is read as that.
`Schema.load` compiles entries with no document of its own, from the loader alone, and
`Loader.Table` is a loader over documents by URI: a registry that fetches nothing.

## Content

`contentEncoding`, `contentMediaType` and `contentSchema` are annotations unless
`Options.content` is `.assert`. Then a string is decoded, read as JSON where the media type is
`application/json` or ends in `+json`, and the document read is held to `contentSchema` by the
evaluator that read the string, as an instance of its own. RFC 4648's encodings are read
strictly: the alphabet, the padding, and no bits left over. An encoding or a media type not
known here is an annotation still, and so is a media type under such an encoding, whose text is
not the document; RFC 2045's `7bit`, `8bit` and `binary` leave the text as it is. The decoded
bytes count as read, and what a document nests counts towards `Limits.depth` with what it is in,
so content in content ends.

## Unknown keywords

The specification has an unknown keyword be an annotation, and most are a misspelling.
`Options.unknown_keywords = .report` lists them: `Schema.unknown` gives each member of a schema
compiled that its draft, its vocabularies and the caller's own keywords have no meaning for, and
each `format` no recognizer has. A schema nothing reaches is not compiled and not listed.

## A value already parsed

The evaluator reads through an access: a peek, a read, a container begun and its members in
turn. `Schema.validateValue` gives it one over a `strand.json.Value` or a `std.json.Value`, and
nothing else changes, so text and tree cannot come to different verdicts. The tree is not
trusted to be what a reader makes: a string that is not UTF-8 is refused, and so is one nested
past `Limits.depth`. A value of `std.json.Value` compared whole is copied, within
`Limits.allocation`.

## Annotations and output

A schema that is not invalid annotates its value, and one that is invalid annotates nothing, nor
does anything below it; below `not` nothing annotates. Asked for them, a validation gathers each
slot's annotations as it gathers failures: kept on the slot, handed to the one that applied it,
dropped where that one fails. They are the values of the keywords that assert nothing, unknown
and own ones too, and what the applicators evaluated, as 2020-12's §10 and §11 state it for
each. All are charged to `Limits.state`. A schema undecided (below) gives its own; an `if`
undecided gives none of its branches'.

`output.write` writes failures or annotations in 2020-12's §12: `flag`, `basic`, a list, and
`detailed`, a hierarchy built from the paths the units came by, in which a node with one child
is that child, as §12.4.3 says. It is built after the validation, from what it gave, so one that
asks for no output pays nothing.

## Bundling

`bundle.bundle` gives a schema with each document it refers to embedded under `$defs`
(`definitions` before 2019-09) by its absolute URI, as 2020-12's §9.3.1 has it, its references
as they were: a reference is to a URI, and the document at it is now inside. One is rewritten
only where it would lead elsewhere: by the URI a document was read from where its `$id` is
another, from a root with no URI, and, before 2019-09, to a document whose root is a `$ref`,
which would hide the identifier beside it and so goes one step in, in an `allOf`. The official
meta-schemas stay references, and OpenAPI 3.0, which gives a schema no identifier, embeds none.
`bundle.dereference` gives one with each `$ref` replaced by its schema, beside its siblings in
an `allOf` where it has any. That is a tree, so a schema that refers to itself has none and is
`ReferenceCycle`; a tree doubles at every shared schema, so its size is counted against
`Limits.subschemas`. It refuses `$dynamicRef` and `$recursiveRef`, which mean what the
instance's path makes them; a schema another draft or other vocabularies read; and a branch a
`discriminator` tells by its reference. Both read documents through the registry the compiler reads through,
and give a `strand.json.Value`.
