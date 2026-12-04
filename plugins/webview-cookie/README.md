# @ohos-rs/ability-plugin-webview-cookie

English | [简体中文](README.zh-CN.md)

Read WebView cookies synchronously on the UI thread. `WebCookieManager.fetchCookieSync` is a static, UI-thread-only system API, so the async `ohos.webview` plugin cannot serve it to a main-thread caller (the TSFN round-trip would need that same main thread to pump). This package provides the dedicated main-thread-sync bridge plugin for that call.

This is the ArkTS implementation paired with the `ohos.webview` cookie path in the runtime.

## Install

```bash
ohpm install @ohos-rs/ability-plugin-webview-cookie
```

## Assembly

Add matching versions to the application's `oh-package.json5`. Internal repository dependencies continue to use `workspace:*`:

```json5
{
  "dependencies": {
    "@ohos-rs/ability": "1.0.0-beta.8",
    "@ohos-rs/ability-plugin-webview-cookie": "1.0.0-beta.0"
  }
}
```

```ts
import { LazyPlugin } from "@ohos-rs/ability";
import { WebviewCookiePlugin } from "@ohos-rs/ability-plugin-webview-cookie";

const plugins = [new LazyPlugin(() => new WebviewCookiePlugin())];
```

## Contract

- Plugin id: `ohos.webview-cookie`
- Required contexts: none (the cookie manager is process-global)
- `fetch-cookies`
  - request type: `ohos.webview.CookieFetchRequest` — `{ url: string; incognito?: boolean | null }`
  - response type: `ohos.webview.CookieFetchResponse` — `{ cookies: string }`
  - an absent `incognito` selects the default (non-incognito) store

## License

MIT OR Apache-2.0
