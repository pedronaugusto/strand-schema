# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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

- Requires Zig 0.17.1 (`minimum_zig_version`), the family's Zig.
