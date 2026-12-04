# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0-beta.0] - 2026-12-04

- Introduce the `ohos.webview-cookie` main-thread-sync plugin (`WebviewCookiePlugin`) serving `fetch-cookies` through `WebCookieManager.fetchCookieSync`, which the async `ohos.webview` plugin cannot reach without a main-thread round-trip deadlock.
- Select the default or incognito cookie store from the request's `incognito` flag, keeping the wire contract compatible when the field is absent.
- Declare no required bridge contexts: the cookie manager is process-global rather than per-webview.
