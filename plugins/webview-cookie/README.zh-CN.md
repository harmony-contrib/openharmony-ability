# @ohos-rs/ability-plugin-webview-cookie

[English](README.md) | 简体中文

在 UI 线程同步读取 WebView Cookie。`WebCookieManager.fetchCookieSync` 是静态且只能在 UI 线程调用的系统接口，异步的 `ohos.webview` 插件无法为主线程调用方提供服务（TSFN 往返需要同一主线程泵消息），因此该调用由本专门的主线程同步桥接插件承载。

本包是 ArkTS 实现，与运行时的 `ohos.webview` Cookie 路径配套。

## 安装

```bash
ohpm install @ohos-rs/ability-plugin-webview-cookie
```

## 组装

在应用的 `oh-package.json5` 中加入匹配版本。仓库内部依赖继续使用 `workspace:*`：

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

## 契约

- 插件 ID：`ohos.webview-cookie`
- 必需上下文：无（Cookie 管理器为进程级，不属于单个 WebView）
- `fetch-cookies`
  - 请求类型：`ohos.webview.CookieFetchRequest` —— `{ url: string; incognito?: boolean | null }`
  - 响应类型：`ohos.webview.CookieFetchResponse` —— `{ cookies: string }`
  - `incognito` 缺省时读取默认（非无痕）Cookie 存储

## 许可

MIT OR Apache-2.0
