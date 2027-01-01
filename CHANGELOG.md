# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.6.0] - 2027-01-01

### Breaking

- strand-schema is on uplink 0.19: a program that uses it beside strand-schema moves to it.

### Changed

- Pins uplink 0.19.0; developed on preflight 0.28.1.

## [0.5.0] - 2027-01-01

### Breaking

- strand-schema is on strand 0.21 and uplink 0.18: a program that uses either beside it moves to it.
- A schema with a value JSON has none of is `error.UnsupportedValue` in every format: bytes, a key that is no text
  and a value under a CBOR tag were `error.Invalid`. `Diagnostics.what` names them.
- An instance with a YAML node under a tag the core schema lacks is `error.UnexpectedType`, as one under a CBOR tag
  is, where it was `error.UnsupportedValue`.

### Changed

- Pins strand 0.21.0 and uplink 0.18.0; developed on preflight 0.28.1.

## [0.4.0] - 2026-12-31

### Breaking

- strand-schema is on strand 0.20 and uplink 0.17: a program that uses either beside it moves to it.

### Changed

- Pins strand 0.20.0 and uplink 0.17.0; development on preflight 0.28.0.

## [0.3.0] - 2026-12-29

### Breaking

- `Schema.Record` has a new field with no default, `Schema.Record.cause`: a program that makes one gives
  it. Its `Schema.Record.message` is that cause in a sentence with its values, made for each record, where
  it was one fixed text a keyword: compare `cause`, and show `message`. It is `output.Record`, whose
  `Schema.Record.entered` is new.
- `Program.Instruction` has a new field with no default, `Program.Instruction.value`: the keyword's
  value in the schema. A program that makes an instruction gives it.
- `Program.Op` has new tags, and so has its tag type `std.meta.Tag(Program.Op)`: `Program.Op.own_format`, a
  format of the caller's; `Program.Op.written_type`, a `type` whose `integer` is a matter of spelling;
  `Program.Op.discriminated`, a `oneOf` or `anyOf` beside a `discriminator`; `Program.Op.content`, the
  content keywords asserted; `Program.Op.own_keyword`, a keyword of the caller's. A switch over every tag
  names them too.
- `Program.Instruction.keyword` is `?dialect.Keyword`, null for a keyword of the caller's: write
  `instruction.name()` (`Program.Instruction.name`) for either's name.
- `dialect.Dialect`, also `Dialect` and `registry.Dialect`, has new members, `Dialect.draft4`,
  `Dialect.draft6` and `Dialect.openapi3_0`: a switch over every one names them too. `Dialect.uri`,
  also `dialect.Dialect.uri` and `registry.Dialect.uri`, returns `?[]const u8`, null for the last: write `d.uri().?` for a draft. `$schema` naming draft-04 or draft-06 was
  `error.UnknownDialect`, and is read in that draft.
- `metaschemas.all` has draft-04's and draft-06's documents too: a program that counts on its length or on a
  place in it finds a document by its `uri`.
- `dialect.Keyword` has OpenAPI 3.0's own: `dialect.Keyword.nullable`, `dialect.Keyword.discriminator`,
  `dialect.Keyword.xml`, `dialect.Keyword.external_docs` and `dialect.Keyword.example`. A switch over every
  one names them too.
- `registry.Scope` has a new field with no default, `registry.Scope.document`: the root of the document a
  schema is in. A program that makes a scope gives it.
- The enum of `Program.Op.format` has a new member, `hostname_ascii`, which is `hostname` before draft-07: a
  switch over every format names it too.
- New fields, each with a default: `Program.entries`, `Program.unknown`, `Program.NodeInfo.annotations`,
  `registry.Scope.own_vocabularies`, `registry.Registry.own_keywords` and `registry.Registry.documents`.
  Nothing is to be written for them.

### Added

- `Schema.Cause`, on `Schema.Record.cause`: what a failing keyword turned on, in typed fields. The
  names an object lacks, the limit and the number found as they were written, the member or item no
  schema allows, the values a `const` or an `enum` names, the two items that are equal, the branches
  of a `oneOf` that are valid. `output.Cause.write` writes the sentence.
- `Schema.Options.own_formats`: formats of the caller's own (`custom.Format`), of strings or of numbers,
  asserted wherever a schema names them. One with a built-in format's name stands in its place.
- `Schema.Options.own_keywords`: keywords of the caller's own (`custom.Keyword`), each a function that takes
  the value a schema gives it and one that checks an instance's value. One may be of a vocabulary, which a
  meta-schema's `$vocabulary` may then require. `Schema.Cause` has `own_keyword`, its name and its reason.
- Drafts 04 and 06, by `$schema` or `Schema.Options.dialect`, their meta-schemas built in: draft-04's `id`,
  its `exclusiveMinimum` and `exclusiveMaximum` as flags, and its `integer`, which `1.0` is not.
- OpenAPI 3.0's schema object, by `Schema.Options.dialect` alone: `nullable`, and `discriminator` with its
  `mapping`. An object is what the branch it names makes of it, and `output.Cause.discriminator` says
  where it names none.
- `Schema.Options.entries`: many starts in one schema, each a reference (`#/components/schemas/Pet`), with
  what they share compiled once. `Schema.entry` finds one and `Schema.ValidateOptions.entry` takes it.
- `Loader.Table`, a loader over documents by URI, and `Schema.load`, which compiles entries of a loader's
  documents with no document of its own.
- `Schema.Options.content = .assert`: a string is decoded by its `contentEncoding` (RFC 4648's, read
  strictly), is a JSON document where its `contentMediaType` is JSON's, and that document is held to its
  `contentSchema`. They stay annotations unless asked for, and all three do under an encoding not known here.
- `Schema.Options.unknown_keywords = .report`: `Schema.unknown` lists each member of a schema compiled that
  is no keyword of its draft, and each `format` with no recognizer, by location.
- `Schema.validateValue`: a `strand.json.Value` or a `std.json.Value` already parsed, held to the schema by
  the rules its text is, with the same options. `Schema.ValueError` is what it can fail with.
- `Schema.ValidateOptions.annotations`: what the schemas a valid instance is valid against say of each value,
  with the three locations of each keyword. The keywords that assert nothing give their values, those no
  draft has among them, and those that apply schemas say to which members or items, as 2020-12 has each.
- `bundle.bundle`: a schema in one document with each other it refers to, embedded under its URI as
  2020-12's section 9.3 has it. `bundle.dereference`: a schema, or one definition of it, with each `$ref`
  replaced by the schema it is to; one that refers to itself has no such form and is
  `error.ReferenceCycle`.
- `output.write`: a validation's errors or annotations as JSON in 2020-12's `flag`, `basic` or `detailed`
  output. `Schema.Record.entered` and `Schema.Annotation.entered` name the schemas passed through.
- `dialect.Rules` and `dialect.rules`: what a draft says of a schema past which keywords it has.

### Changed

- Pins aegis 0.7.0, strand 0.19.0, xenoglyph 0.8.0, uplink 0.16.0, spectra 0.3.0 and almanac 0.3.0.

## [0.2.2] - 2026-12-28

### Changed

- Pins uplink 0.15.0.

### Fixed

- `Diagnostics.what` for `error.UnsupportedValue` names every value it is given for: beside a NaN and an infinity, a YAML
  node under a tag its core schema lacks. It spoke of numbers alone.

## [0.2.1] - 2026-12-26

### Changed

- Pins uplink 0.14.0 and spectra 0.2.1.

## [0.2.0] - 2026-12-25

### Breaking

- `Program.Op.additional_properties` has no `names`: a member `properties` names has a
  `property` in `Program.NodeInfo.names`, which holds every name the node's keywords mention.
- `Program.NodeInfo` has a `place` for its `Program.NodeInfo.location`: write
  `info.place.absolute(gpa, info.base, null)` for the location. `registry.Scope` has the same
  `place` where it had `registry.Scope.parent`, `registry.Scope.path` and
  `registry.Scope.resource`, `registry.Registry.anchors` is keyed by a `registry.AnchorName`, and
  `registry.Registry.pointerOf` is gone.
- `Program.Op` has two new tags, `unchecked_pattern` and `unchecked_members`: a `pattern`, and a
  `patternProperties` or the `additionalProperties` beside one, left unchecked under
  `.unsupported_pattern = .downgrade`. A switch over every tag names them too. Each holds its
  index in `Program.downgrades`, and `Program.NodeInfo.downgraded` is gone.
- What a validation gives in `.downgraded` beside `true` is what the verdict rests on: the list is
  empty where the instance is valid whatever the keywords left unchecked would say, as for a
  `pattern` over a number, or in one branch of an `anyOf` with another that is valid.
- `Schema.compile` and `Schema.validate` take the document and the instance as
  `[]const u8`: pass the text, with no `.init(...)` around it.
- `Schema.Diagnostic` is `Schema.Diagnostics`, with what it held
  (`Schema.Diagnostic.what`, `Schema.Diagnostic.location`, `Schema.Diagnostic.buffer`,
  `Schema.Diagnostic.len`): `Schema.Options.diagnostics` points to one.
- `Schema.validate` takes `Schema.ValidateOptions`, and `Schema.Output`,
  `Schema.Report` and `Schema.Errors` are gone: `.{ .flag = null }` is `.{}`,
  `.{ .flag = &report }` is `.{ .downgraded = &passed }` and `.{ .basic = &errors }` is
  `.{ .errors = &errors, .downgraded = &passed }`, each a pointer to a slice. The two are
  independent, and both are empty where the validation fails (`Schema.Output.flag`,
  `Schema.Output.basic`, `Schema.Report.downgraded`, `Schema.Errors.records`,
  `Schema.Errors.downgraded`).
- `Schema.validate` returns `Schema.ValidateError(Format)`, a named error set.
- A NaN or an infinity is `error.UnsupportedValue` from `Schema.compile` and
  `Schema.validate` in every format, where it was `error.TooLarge`, `error.UnexpectedType` or
  `error.Invalid` by the format. A ZON literal that is no number is `error.SyntaxError` from
  `Schema.validate`, where it was `error.TooLarge`. A `switch` that names every error of
  `Schema.CompileError`, `Decimal.ParseError` or `canonical.Error` names `error.UnsupportedValue`
  too, where it was `error.Invalid` from the last two. A YAML schema with a tag the core schema
  lacks is that error from `Schema.compile` as well. `canonical.Error` is the error set of
  `canonical.encode`, `canonical.encodeAlloc`, `canonical.number` and `canonical.string`.
- `Decimal.parse` reads a number in every spelling a format has (under Changed), and takes a buffer of
  `Decimal.room(text, max_exponent)` bytes, where it took one of the text's length.
  `canonical.number` reads them too.

### Changed

- Pins strand 0.18.0, aegis 0.6.0, xenoglyph 0.7.0, uplink 0.13.0, spectra 0.2.0 and almanac 0.2.0.
- `Schema.compile` and `Schema.validate` also read `strand.json.jsonc`, `strand.json.json5` and
  a `strand.json.Reading`.
- A number is read by its value in every spelling its format allows, in an instance and in a
  schema: `0x10`, `0o20`, `0b1_0000`, `.5`, `5.`, `+1`, `007`, `0x1.8p3`. A spelling JSON does
  not have was `error.TooLarge` in an instance and `error.Invalid` in a schema. The digits a
  power of two (`0x1p4000`) has past its spelling are bounded where they are held, by
  `Limits.state` in an instance and `Limits.schema_bytes` in a schema.

### Fixed

- An object is read in time in proportion to its members and to the names its schema's
  `properties`, `required`, `dependentRequired` and `dependentSchemas` mention, where each member
  was compared with each name.
- An instance is read whatever its length: one past 16 MiB, a string past 8 MiB, a number past
  1 KiB or a container of more than 1,048,576 values was refused by strand's default limits,
  which no option raised. `Limits.items`, `Limits.allocation` and `Limits.work` are strand's
  bounds on the values it reads, what it allocates and its work, with its defaults, each raised
  to what the instance's length needs.
- A reference to an anchor of a document by the URI it was read from finds it where the document's
  `$id` is another, as a reference to the document or a pointer in it did. It was
  `error.UnresolvedReference`.
- A schema document past `Limits.schema_bytes`, or nested past `Limits.depth` (128 at least), is
  `error.TooLarge`, the root document and a loader's alike. strand's own limits read one:
  what passed them was `error.Invalid`, and a `Limits.schema_bytes` past 16 MiB did nothing.
- `Options.diagnostics` names the document where it does not parse or is too large, where it was
  left empty.
- The search caches of the patterns a validation runs take at most `Limits.patterns`, 16 MiB by
  default, however many patterns a schema has: each took some 4 MiB of the scratch, counted by no
  limit. A pattern whose cache alone is past it is `error.TooLarge` from `Schema.compile`, and one
  text written twice is compiled once. A cache made counts as read where cancellation is checked.
- A `Schema` keeps its own copy of the document it was compiled from: the caller may free the
  document once `Schema.compile` returns, where property names pointed into it.
- `const`, `enum` and `uniqueItems` compare a value that holds a number in CBOR and MessagePack,
  which was `error.UnexpectedType`, and a schema in either format may hold numbers, which was
  `error.Invalid`.
- The integers of a CBOR or MessagePack instance count as read, so a long array of them is
  checked for cancellation once per MiB like any other. So do the members and items no schema
  applies to.
- Compiling takes memory in proportion to the schema: a subschema holds its own step of its
  location, not the whole of it, and a reference is resolved in one buffer. The base URIs its
  `$id`s resolve to, and the locations of downgraded keywords, are bounded by
  `Limits.schema_bytes`.
- A schema a `$ref`'s pointer reaches where its draft expects none (`#/components/schemas/Id`)
  has its own absolute location in errors and downgrades, and so have those in it. It counts
  against `Limits.subschemas`, and an anchor in it is no target of `$recursiveRef` or
  `$dynamicRef`, nor is a `$recursiveAnchor` on a schema that is no resource's root.
- A document's own `$schema` decides whether its `$ref` hides its `$id`, as draft-07 has it, and
  not the draft of `Options.dialect` or of the schema that refers to it.
- A meta-schema whose `$schema` names itself, or one that names it, is `error.Invalid` after one
  load of each.
- `Diagnostics` names the document that does not compile where its custom meta-schema was read
  first, not the meta-schema.
- A schema of many `$dynamicRef`s or `$recursiveRef`s, and many schemas they could land on, is
  checked for reference cycles in time and memory in proportion to it.
- Under `.unsupported_pattern = .downgrade`, `false` is given only for an instance that is invalid
  whatever the keywords left unchecked would say. One counted as valid wherever it stood, so a valid
  instance was refused where that decides against it: under `not`, in `oneOf`, as an `if`, in
  `contains` with `maxContains`. An instance whose validity rests on such a keyword is `true`, with
  the keyword in `.downgraded`.
- Under `.unsupported_pattern = .downgrade`, `unevaluatedProperties` refuses no member a
  downgraded `patternProperties` may match.
- `Schema.validate` holds in its scratch what the values open at once need, their slots and the
  state `Limits.state` bounds, and uses it again for the values after them.
- A failure in a branch that passes (`anyOf`, `if`, `contains`, `not`) takes nothing from the
  `Limits.errors` a validation gives, so an invalid instance always says which keywords made it
  so. What it keeps of failures until then is charged to `Limits.state`.
- `unevaluatedItems` and `unevaluatedProperties` take memory in proportion to the container, and
  charge `Limits.state` what they take.
- `uniqueItems` takes time in proportion to the array, and stops comparing at the first equal
  pair. `Limits.state` is charged 33 bytes for each place in its table, which is at most four
  fifths full.

## [0.1.3] - 2026-12-22

### Changed

- Pins strand 0.16.2 and uplink 0.12.3.

## [0.1.2] - 2026-12-22

### Changed

- Pins uplink 0.12.1. The URI and IRI formats and the resolution of `$id` and `$ref` are the same.

## [0.1.1] - 2026-12-21

### Changed

- Pins strand 0.16.1 and xenoglyph 0.6.3 and uplink 0.11.3 and spectra 0.1.1 and almanac 0.1.1 and aegis 0.5.1.
- Development on preflight 0.23.1, the workflow generated for it; `site` in ci/preflight.json says what the package is in a release's `site.json`.
- `build` adds `strand_schema` with its options written in the call (root `src/strand_schema.zig`), where a function built them, so preflight's release check reads what a release exports from `build.zig`'s text. The module is the same.

## [0.1.0] - 2026-12-20

### Added

- strand_schema, its own package: JSON Schema validation over strand's core, as it was
  strand's `strand_schema` module behind `-Dschema` (strand a49e6c5). Its root is
  `src/strand_schema.zig`; its API is unchanged. It takes every dependency with its default
  options, so a program with strand_schema and another strand user builds one strand.
- Its development under preflight's gate: ci/preflight.json (`"policy": "family"`, the README's
  `validate` region, `zig build check-consumer` among the extra checks) and ci/workflow.json
  with the hardened profile; ci.yml generated (`bay dev generate`). The hardened and
  hardened-tsan legs pass. The JSON-Schema-Test-Suite, test data and no package, is pinned
  as GitHub's archive of commit 38dea93, the same files under the same hash.

### Changed

- Pins strand 0.16.0, where what a JSON parse accepts is fixed when it compiles
  (`strand.json.Accept`, before `ParseOptions`). `Schema.compile` and `validate` read a
  JSON document or instance with the default acceptance, strictly, as they read it before;
  a format with no `Accept` is read with its options alone. Pins spectra 0.1.0 and uplink
  0.11.0; development on preflight 0.20.1 and shakedown 0.8.0.
- Requires Zig 0.17.1 (`minimum_zig_version`), the family's Zig.
