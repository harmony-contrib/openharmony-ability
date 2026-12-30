# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]


## [1.0.0-beta.13] - 2026-12-29

- Align the package version to `1.0.0-beta.13` and resolve internal HAR dependencies through `workspace:*`.

## [1.0.0-beta.12] - 2026-12-28

### Added

- List user-installed CA certificates through DeviceCertificateKit on API 12 and later.
  The calling module must declare `ohos.permission.ACCESS_CERT_MANAGER`.
