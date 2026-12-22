//! Per-WebView async handle driving one controller in a [`WebviewClient`] session.

use std::collections::BTreeMap;

use napi_ohos::bindgen_prelude::Uint8Array;
use napi_ohos::{Error, Result};

use crate::{
    client::{async_script_call_options, snapshot_call_options, WebviewClient},
    contracts::{
        WebviewAcknowledgement, WebviewAsyncScriptResponse, WebviewAudioMutedRequest,
        WebviewBooleanResponse, WebviewCaptureResponse, WebviewControllerRequest, WebviewCookie,
        WebviewCookiesResponse, WebviewDocumentOptionsRequest, WebviewPdfConfig,
        WebviewPickColorResponse, WebviewPointerEventsRequest, WebviewPrintRequest,
        WebviewPrintResponse, WebviewRestoreStateRequest, WebviewScriptRequest,
        WebviewScriptResponse, WebviewSetBoundsRequest, WebviewStateResponse,
        WebviewStringResponse, WebviewUserAgentRequest, WebviewViewportRequest,
    },
    cookies,
    native::NativeWebviewSettings,
    protocol::{WebviewProtocolRequest, WebviewProtocolResponder, WebviewProtocolResponse},
};

/// Per-WebView handle pairing a module-local ID with a [`WebviewClient`] clone.
#[derive(Clone)]
pub struct WebviewHandle {
    client: WebviewClient,
    id: String,
}

impl WebviewHandle {
    pub(crate) fn new(client: WebviewClient, id: String) -> Self {
        Self { client, id }
    }

    /// Returns the module-local WebView id this handle drives.
    pub fn id(&self) -> &str {
        &self.id
    }

    /// Resolves the live process-unique ArkWeb controller tag for this WebView.
    pub fn native_tag(&self) -> Result<String> {
        self.client.native_tag_for(&self.id)
    }

    fn controller_request(&self) -> WebviewControllerRequest {
        WebviewControllerRequest {
            id: self.id.clone(),
            visible: None,
            color: None,
            url: None,
            html: None,
            headers: None,
            zoom: None,
            x: None,
            y: None,
        }
    }

    async fn acknowledge(&self, action: &str, request: WebviewControllerRequest) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(action, request)
            .await?
            .ensure()
    }

    async fn string_value(
        &self,
        action: &str,
        request: WebviewControllerRequest,
    ) -> Result<Option<String>> {
        Ok(self
            .client
            .call::<_, WebviewStringResponse>(action, request)
            .await?
            .value)
    }

    /// Declares a custom-scheme handler for this controller ID.
    pub fn custom_protocol<S, F>(&self, scheme: S, callback: F) -> Result<()>
    where
        S: AsRef<str>,
        F: Fn(&str, WebviewProtocolRequest, bool) -> Option<WebviewProtocolResponse>
            + Send
            + Sync
            + 'static,
    {
        self.client.custom_protocol(&self.id, scheme, callback)
    }

    /// Declares an async custom-scheme handler for this controller ID.
    pub fn custom_protocol_async<S, F>(&self, scheme: S, callback: F) -> Result<()>
    where
        S: AsRef<str>,
        F: Fn(&str, WebviewProtocolRequest, bool, WebviewProtocolResponder) + Send + Sync + 'static,
    {
        self.client
            .custom_protocol_async(&self.id, scheme, callback)
    }

    /// Assigns https-scheme protocols to this WebView for native interception.
    pub async fn register_https_intercept(&self, protocols: Vec<String>) -> Result<()> {
        self.client
            .register_https_intercept(self.id.clone(), protocols)
            .await
    }

    /// Shows or hides this WebView.
    pub async fn set_visible(&self, visible: bool) -> Result<()> {
        self.acknowledge(
            "set-visible",
            WebviewControllerRequest {
                visible: Some(visible),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Sets the WebView background color (CSS color string).
    pub async fn set_background_color(&self, color: impl Into<String>) -> Result<()> {
        self.acknowledge(
            "set-background-color",
            WebviewControllerRequest {
                color: Some(color.into()),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Removes this WebView from the component tree.
    pub async fn remove(&self) -> Result<()> {
        self.acknowledge("remove", self.controller_request()).await
    }

    /// Returns the URL currently owned by this WebView controller.
    pub async fn url(&self) -> Result<String> {
        self.string_value("get-url", self.controller_request())
            .await?
            .ok_or_else(|| Error::from_reason("WebView controller returned no current URL"))
    }

    /// Loads `url` in this WebView.
    pub async fn load_url(&self, url: impl Into<String>) -> Result<()> {
        self.acknowledge(
            "load-url",
            WebviewControllerRequest {
                url: Some(url.into()),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Loads `url` with extra HTTP headers attached to the request.
    pub async fn load_url_with_headers(
        &self,
        url: impl Into<String>,
        headers: BTreeMap<String, String>,
    ) -> Result<()> {
        self.acknowledge(
            "load-url",
            WebviewControllerRequest {
                url: Some(url.into()),
                headers: Some(headers),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Loads an HTML document directly into this WebView.
    pub async fn load_html(&self, html: impl Into<String>) -> Result<()> {
        self.acknowledge(
            "load-html",
            WebviewControllerRequest {
                html: Some(html.into()),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Sets the page zoom factor.
    pub async fn set_zoom(&self, zoom: f64) -> Result<()> {
        if !zoom.is_finite() {
            return Err(Error::from_reason("WebView zoom must be finite"));
        }
        self.acknowledge(
            "set-zoom",
            WebviewControllerRequest {
                zoom: Some(zoom),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Reloads the current page.
    pub async fn reload(&self) -> Result<()> {
        self.acknowledge("reload", self.controller_request()).await
    }

    /// Opts into passive mouse/primary-touch notifications.
    pub async fn set_pointer_events(&self, enabled: bool) -> Result<()> {
        self.client
            .call::<WebviewPointerEventsRequest, WebviewAcknowledgement>(
                "set-pointer-events",
                WebviewPointerEventsRequest {
                    id: self.id.clone(),
                    enabled,
                },
            )
            .await?
            .ensure()
    }

    /// Moves input focus to this WebView.
    pub async fn focus(&self) -> Result<()> {
        self.acknowledge("focus", self.controller_request()).await
    }

    /// Returns the cookies visible to `url` as an HTTP `Cookie` header value.
    pub async fn cookies_with_url(&self, url: impl Into<String>) -> Result<String> {
        self.client.session().ensure_active()?;
        let url = url.into();
        cookies::validate_cookie_url(&url)?;
        let id = self.id.clone();
        let session = self.client.session_arc();
        self.client
            .bridge()
            .main_thread()
            .run(move || {
                session.ensure_active()?;
                let incognito = session.incognito_for(&id)?;
                cookies::fetch_cookies_native(&url, incognito, false)
            })
            .await?
    }

    /// Places a page without resizing its document when the visible clip changes.
    pub async fn set_viewport(&self, request: WebviewViewportRequest) -> Result<()> {
        request.validate()?;
        if request.id != self.id {
            return Err(Error::from_reason("viewport targets another WebView"));
        }
        let response: WebviewAcknowledgement = self
            .client
            .call::<WebviewViewportRequest, WebviewAcknowledgement>("set-viewport", request)
            .await?;
        response.ensure()
    }

    /// Returns full cookie attributes, including HttpOnly and session cookies (API 23+).
    pub async fn cookies_details(&self) -> Result<Vec<WebviewCookie>> {
        let response: WebviewCookiesResponse = self
            .client
            .call::<WebviewControllerRequest, WebviewCookiesResponse>(
                "cookies-details",
                self.controller_request(),
            )
            .await?;
        Ok(response.cookies)
    }

    /// Deletes cookies natively for this controller's cookie store without wiping other state.
    pub async fn clear_cookies(&self) -> Result<()> {
        self.client.session().ensure_active()?;
        let id = self.id.clone();
        let session = self.client.session_arc();
        self.client
            .bridge()
            .main_thread()
            .run(move || {
                session.ensure_active()?;
                let incognito = session.incognito_for(&id)?;
                cookies::clear_all_cookies_native(incognito)
            })
            .await?
    }

    /// Clears cookies, JavaScript storage, HTTP auth, resource cache and this view's history.
    pub async fn clear_all_browsing_data(&self) -> Result<()> {
        self.client.session().ensure_active()?;
        let id = self.id.clone();
        let session = self.client.session_arc();
        self.client
            .bridge()
            .main_thread()
            .run(move || {
                session.ensure_active()?;
                let incognito = session.incognito_for(&id)?;
                cookies::clear_all_cookies_native(incognito)
            })
            .await??;
        self.acknowledge("clear-all-browsing-data", self.controller_request())
            .await
    }

    /// Updates one or more WebView bounds components (position and/or size) in vp units.
    ///
    /// Any `None` component leaves the corresponding axis untouched on the ArkTS side.
    pub async fn set_bounds(
        &self,
        x: Option<f64>,
        y: Option<f64>,
        width: Option<f64>,
        height: Option<f64>,
    ) -> Result<()> {
        let request = WebviewSetBoundsRequest {
            id: self.id.clone(),
            x,
            y,
            width,
            height,
        };
        request.validate()?;
        self.client
            .call::<WebviewSetBoundsRequest, WebviewAcknowledgement>("set-bounds", request)
            .await?
            .ensure()
    }

    /// Sets a cookie for `url` in this controller's cookie store.
    pub async fn set_cookie(&self, url: impl Into<String>, value: impl Into<String>) -> Result<()> {
        self.client.session().ensure_active()?;
        let url = url.into();
        cookies::validate_cookie_url(&url)?;
        let value = value.into();
        if value.chars().any(char::is_control) {
            return Err(Error::from_reason(
                "cookie value must not contain control characters",
            ));
        }
        let id = self.id.clone();
        let session = self.client.session_arc();
        self.client
            .bridge()
            .main_thread()
            .run(move || {
                session.ensure_active()?;
                let incognito = session.incognito_for(&id)?;
                cookies::config_cookie_native(&url, &value, incognito)
            })
            .await?
    }

    /// Prints an existing PDF file at `path` using `@kit.BasicServicesKit` `print.print()`.
    ///
    /// The caller retains ownership of `path`; the plugin never deletes the file.
    pub async fn print(&self, path: impl Into<String>) -> Result<()> {
        self.client
            .call_with_options::<_, WebviewAcknowledgement>(
                "print",
                WebviewPrintRequest {
                    id: self.id.clone(),
                    path: path.into(),
                    pdf_config: None,
                },
                snapshot_call_options(),
            )
            .await?
            .ensure()
    }

    /// Toggles process-global `WebviewController.setWebDebuggingAccess`.
    pub async fn set_web_debugging_access(&self, enabled: bool) -> Result<()> {
        self.acknowledge(
            "set-web-debugging-access",
            WebviewControllerRequest {
                visible: Some(enabled),
                ..self.controller_request()
            },
        )
        .await
    }

    /// Generates a PDF from the currently loaded page and writes it to `path`.
    pub async fn create_pdf(
        &self,
        path: impl Into<String>,
        pdf_config: Option<WebviewPdfConfig>,
    ) -> Result<()> {
        let response = self
            .client
            .call_with_options::<_, WebviewPrintResponse>(
                "create-pdf",
                WebviewPrintRequest {
                    id: self.id.clone(),
                    path: path.into(),
                    pdf_config,
                },
                snapshot_call_options(),
            )
            .await?;
        if response.success {
            Ok(())
        } else {
            Err(Error::from_reason(
                "WebView create-pdf failed (API 14+ required or page not loaded)",
            ))
        }
    }

    /// Captures the current page as raw PNG bytes with its dimensions.
    pub async fn capture_webview(&self) -> Result<WebviewCaptureResponse> {
        self.client
            .call_with_options::<_, WebviewCaptureResponse>(
                "capture-webview",
                self.controller_request(),
                snapshot_call_options(),
            )
            .await
    }

    /// Reads the RGBA color of a single pixel at snapshot coordinates `(x, y)`.
    pub async fn pick_color(&self, x: u32, y: u32) -> Result<WebviewPickColorResponse> {
        let mut request = self.controller_request();
        request.x = Some(x as f64);
        request.y = Some(y as f64);
        self.client
            .call_with_options::<_, WebviewPickColorResponse>(
                "pick-color",
                request,
                snapshot_call_options(),
            )
            .await
    }

    /// Sets the WebView's custom user-agent string.
    pub async fn set_user_agent(&self, user_agent: impl Into<String>) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(
                "set-user-agent",
                WebviewUserAgentRequest {
                    id: self.id.clone(),
                    user_agent: user_agent.into(),
                },
            )
            .await?
            .ensure()
    }

    /// Updates document preferences in place; await this before the next navigation.
    pub async fn update_document_options(
        &self,
        options: WebviewDocumentOptionsRequest,
    ) -> Result<()> {
        self.client
            .call::<_, WebviewAcknowledgement>(
                "update-document-options",
                options.for_controller(&self.id)?,
            )
            .await?
            .ensure()
    }

    /// Evaluates JavaScript in the currently loaded page and returns its string result.
    pub async fn evaluate_script(&self, script: impl Into<String>) -> Result<Option<String>> {
        let response = self
            .client
            .call::<_, WebviewScriptResponse>(
                "evaluate-script",
                WebviewScriptRequest {
                    id: self.id.clone(),
                    script: script.into(),
                    timeout_ms: None,
                },
            )
            .await?;
        Ok(response.result)
    }

    pub async fn evaluate_async_script(
        &self,
        script: impl Into<String>,
    ) -> Result<WebviewAsyncScriptResponse> {
        self.evaluate_async_script_with_timeout(script, 55_000)
            .await
    }

    pub async fn evaluate_async_script_with_timeout(
        &self,
        script: impl Into<String>,
        timeout_ms: u32,
    ) -> Result<WebviewAsyncScriptResponse> {
        if timeout_ms == 0 {
            return Err(Error::from_reason(
                "WebView async script timeout must be positive",
            ));
        }
        let clamped = timeout_ms.clamp(100, 300_000);
        self.client
            .call_with_options::<WebviewScriptRequest, WebviewAsyncScriptResponse>(
                "evaluate-async-script",
                WebviewScriptRequest {
                    id: self.id.clone(),
                    script: script.into(),
                    timeout_ms: Some(clamped),
                },
                async_script_call_options(clamped),
            )
            .await
    }

    pub async fn reload_ignore_cache(&self) -> Result<()> {
        self.acknowledge("reload-ignore-cache", self.controller_request())
            .await
    }

    pub async fn serialize_state(&self) -> Result<Option<Vec<u8>>> {
        Ok(self
            .client
            .call::<WebviewControllerRequest, WebviewStateResponse>(
                "serialize-state",
                self.controller_request(),
            )
            .await?
            .state
            .map(|bytes| bytes.as_ref().to_vec()))
    }

    pub async fn restore_state(&self, state: impl Into<Vec<u8>>) -> Result<bool> {
        Ok(self
            .client
            .call::<WebviewRestoreStateRequest, WebviewBooleanResponse>(
                "restore-state",
                WebviewRestoreStateRequest {
                    id: self.id.clone(),
                    state: Uint8Array::new(state.into()),
                },
            )
            .await?
            .value)
    }

    pub async fn set_audio_muted(&self, muted: bool) -> Result<()> {
        self.client
            .call::<WebviewAudioMutedRequest, WebviewAcknowledgement>(
                "set-audio-muted",
                WebviewAudioMutedRequest {
                    id: self.id.clone(),
                    muted,
                },
            )
            .await?
            .ensure()
    }

    /// Updates native-embedding preferences for subsequent documents.
    pub async fn configure_native(&self, settings: NativeWebviewSettings) -> Result<()> {
        if settings.id != self.id {
            return Err(Error::from_reason("native settings controller ID mismatch"));
        }
        self.client
            .call::<_, WebviewAcknowledgement>("configure-native", settings)
            .await?
            .ensure()
    }

    /// Navigates to the previous history entry, if present.
    pub async fn go_back(&self) -> Result<()> {
        self.acknowledge("go-back", self.controller_request()).await
    }

    /// Navigates to the next history entry, if present.
    pub async fn go_forward(&self) -> Result<()> {
        self.acknowledge("go-forward", self.controller_request())
            .await
    }

    /// Returns whether history has a previous entry.
    pub async fn can_go_back(&self) -> Result<bool> {
        Ok(self
            .client
            .call::<_, WebviewBooleanResponse>("can-go-back", self.controller_request())
            .await?
            .value)
    }

    /// Returns whether history has a following entry.
    pub async fn can_go_forward(&self) -> Result<bool> {
        Ok(self
            .client
            .call::<_, WebviewBooleanResponse>("can-go-forward", self.controller_request())
            .await?
            .value)
    }

    /// Stops the current navigation.
    pub async fn stop_loading(&self) -> Result<()> {
        self.acknowledge("stop-loading", self.controller_request())
            .await
    }
}
