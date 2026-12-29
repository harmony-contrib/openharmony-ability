# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.11](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.10...openharmony-ability-plugin-clipboard-v1.0.0-beta.11) - 2026-12-29

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.10](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.9...openharmony-ability-plugin-clipboard-v1.0.0-beta.10) - 2026-12-21

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.9](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.8...openharmony-ability-plugin-clipboard-v1.0.0-beta.9) - 2026-12-17

### Added
- *(ability,window,webview,menu,clipboard)* end-state port of #158 onto post-#150 architecture ([#160](https://github.com/harmony-contrib/openharmony-ability/pull/160)) ([#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) [#158](https://github.com/harmony-contrib/openharmony-ability/issues/158) [#150](https://github.com/harmony-contrib/openharmony-ability/issues/150) [#160](https://github.com/harmony-contrib/openharmony-ability/issues/160) )

## [1.0.0-beta.8](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.7...openharmony-ability-plugin-clipboard-v1.0.0-beta.8) - 2026-12-16

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.7](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.6...openharmony-ability-plugin-clipboard-v1.0.0-beta.7) - 2026-12-15

### Other
- [**breaking**] unify core/plugin architecture, enforce binary named N-API contracts, and preserve raw mouse/touch input ([#149](https://github.com/harmony-contrib/openharmony-ability/pull/149)) ([#150](https://github.com/harmony-contrib/openharmony-ability/pull/150))

## [1.0.0-beta.6](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.5...openharmony-ability-plugin-clipboard-v1.0.0-beta.6) - 2026-12-08

### Other
- update Cargo.toml dependencies

## [1.0.0-beta.5](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.4...openharmony-ability-plugin-clipboard-v1.0.0-beta.5) - 2026-11-02

### Other
- updated the following local packages: openharmony-ability

## [1.0.0-beta.4](https://github.com/harmony-contrib/openharmony-ability/compare/openharmony-ability-plugin-clipboard-v1.0.0-beta.3...openharmony-ability-plugin-clipboard-v1.0.0-beta.4) - 2026-10-27

### Fixed
- *(clipboard)* converge on native multi-MIME transport ([#94](https://github.com/harmony-contrib/openharmony-ability/pull/94)) ([#94](https://github.com/harmony-contrib/openharmony-ability/issues/94) [#94](https://github.com/harmony-contrib/openharmony-ability/issues/94) )

### Other
- release plz ci ([#112](https://github.com/harmony-contrib/openharmony-ability/pull/112))
- Fix desktop window, menu and input lifecycles ([#93](https://github.com/harmony-contrib/openharmony-ability/pull/93))

- Use native `OH_Pasteboard` and scoped UDMF owners. Withdraw ArkTS clipboard
  actions, change events, permission prompts and legacy metadata fallback.
- Retain `read_records`, `write_records`, `read_mime`, `write_mime` and convenience
  methods as async-shaped synchronous native operations, with typed `ClipboardError`.
- Move metadata configuration to Rust `with_metadata_mime_type`; the paired HAR now
  takes no options and supplies registration identity only.
- Preserve opaque nonempty MIME bytes and multiple encoded images without PixelMap
  conversion. Use typed UDS for plain text/HTML, including empty strings when accepted.
  NUL/non-UTF-8 text is rejected; empty opaque data returns `EmptyBinaryUnsupported`
  because `OH_UdmfRecord_AddGeneralEntry` rejects `count == 0`.
- `read_authorized_records` returns `AuthorizationRequired`; callers obtain permission
  explicitly before ordinary reads. `revision() -> Result<u32>` pulls the API-18 native
  counter.

## [1.0.0-beta.3]

- Introduce the `ohos.clipboard` async facade for text, HTML, RGBA/encoded images, URI lists,
  ordered clipboard records and clearing clipboard contents.
- Support text-record metadata and clipboard-change revision tracking through named N-API events.
- Validate record batches and image data; metadata interoperability is configured by the
  ArkTS factory's application-specific MIME type.
- Surface blocked-read diagnostics for `ohos.permission.READ_PASTEBOARD` and signing-profile ACLs.
- Inherit version `1.0.0-beta.3`, Rust edition `2021`, and license `MIT OR Apache-2.0`
  from the Cargo workspace.
