//! Main-thread bridge event routing for [`crate::WebviewBridgePlugin`].

use std::sync::Arc;

use napi_ohos::{bindgen_prelude::Unknown, Error, Result};
use openharmony_ability::{BridgeContextRequirement, BridgeMainThreadEvent, NativeAttachment};

use crate::{
    callbacks,
    contracts::{
        NativeWebviewControllerEvent, WebviewAudioStateEvent, WebviewControllerEvent,
        WebviewDownloadEndEvent, WebviewDownloadStartRequest, WebviewDragEvent, WebviewDropEvent,
        WebviewEngineLifecycleEvent, WebviewEngineLifecycleResponse, WebviewEventAcknowledgement,
        WebviewFullScreenChangeEvent, WebviewHttpAuthRequestEvent, WebviewLoadErrorEvent,
        WebviewNavigationRequest, WebviewNewWindowRequest, WebviewPageEvent,
        WebviewPermissionRequestEvent, WebviewPointerEvent, WebviewPrintStateEvent,
        WebviewRenderExitedEvent, WebviewScaleChangeEvent, WebviewSchemeDeclaration,
        WebviewSslErrorEvent, WebviewTitleChangeEvent,
    },
    js_proxy,
    native::{NativeWebviewEvent, NativeWebviewKeyEvent},
    protocol::{self, WebviewProtocol},
    session::WebviewSessionState,
};

pub(crate) const BEFORE_ENGINE_INIT_EVENT: &str = "before-engine-init";
pub(crate) const SEAL_ENGINE_SCHEMES_EVENT: &str = "seal-engine-schemes";
pub(crate) const ENGINE_INITIALIZED_EVENT: &str = "engine-initialized";
pub(crate) const CONTROLLER_ATTACHED_EVENT: &str = "controller-attached";

pub(crate) fn required_contexts_for_event(
    event_name: &str,
    default_contexts: &'static [BridgeContextRequirement],
) -> &'static [BridgeContextRequirement] {
    match event_name {
        "native-node-retiring" | "native-controller-removed" => &[],
        SEAL_ENGINE_SCHEMES_EVENT | BEFORE_ENGINE_INIT_EVENT | ENGINE_INITIALIZED_EVENT => {
            &[BridgeContextRequirement::Ability]
        }
        _ => default_contexts,
    }
}

pub(crate) fn dispatch_main_thread_event<'env>(
    session: &Arc<WebviewSessionState>,
    event: BridgeMainThreadEvent<'env>,
) -> Result<Unknown<'env>> {
    match event.name() {
        SEAL_ENGINE_SCHEMES_EVENT | BEFORE_ENGINE_INIT_EVENT | ENGINE_INITIALIZED_EVENT => {
            on_engine_lifecycle_event(&event)
        }
        CONTROLLER_ATTACHED_EVENT | "controller-removed" => on_controller_event(session, &event),
        "navigation-request" | "new-window-request" | "download-start" => {
            on_callback_decision_event(session, &event)
        }
        "drag-enter"
        | "drag-over"
        | "drag-drop"
        | "drag-leave"
        | "page-begin"
        | "page-end"
        | "pointer-down"
        | "download-end"
        | "title-change"
        | "print-state"
        | "audio-state-changed"
        | "window-exit"
        | "render-exited"
        | "permission-request"
        | "http-auth-request"
        | "ssl-error"
        | "load-error"
        | "scale-change"
        | "fullscreen-change" => on_callback_ack_event(session, &event),
        "native-node-ready"
        | "native-node-retiring"
        | "native-event"
        | "native-key-event"
        | "native-controller-attached"
        | "native-controller-removed" => on_native_tree_event(session, &event),
        _ => Err(unsupported_main_thread_event(&event)),
    }
}

fn on_engine_lifecycle_event<'env>(event: &BridgeMainThreadEvent<'env>) -> Result<Unknown<'env>> {
    match event.name() {
        SEAL_ENGINE_SCHEMES_EVENT => {
            let lifecycle = event.decode::<WebviewEngineLifecycleEvent>()?;
            expect_engine_phase(&lifecycle, SEAL_ENGINE_SCHEMES_EVENT)?;
            WebviewProtocol::seal_before_engine_init()?;
            event.respond(engine_lifecycle_response()?)
        }
        BEFORE_ENGINE_INIT_EVENT => {
            let lifecycle = event.decode::<WebviewEngineLifecycleEvent>()?;
            expect_engine_phase(&lifecycle, BEFORE_ENGINE_INIT_EVENT)?;
            WebviewProtocol::validate_process_schemes(&engine_scheme_pairs(&lifecycle))?;
            WebviewProtocol::flush_before_engine_init()?;
            event.respond(engine_lifecycle_response()?)
        }
        ENGINE_INITIALIZED_EVENT => {
            let lifecycle = event.decode::<WebviewEngineLifecycleEvent>()?;
            expect_engine_phase(&lifecycle, ENGINE_INITIALIZED_EVENT)?;
            WebviewProtocol::mark_engine_initialized(&engine_scheme_pairs(&lifecycle))?;
            event.respond(engine_lifecycle_response()?)
        }
        _ => Err(unsupported_main_thread_event(event)),
    }
}

fn on_native_tree_event<'env>(
    session: &Arc<WebviewSessionState>,
    event: &BridgeMainThreadEvent<'env>,
) -> Result<Unknown<'env>> {
    match event.name() {
        "native-node-ready" => {
            event
                .decode::<openharmony_ability::NativeNodeReady>()?
                .attach(event)?;
            event.respond(openharmony_ability::NodeAcknowledgement { accepted: true })
        }
        "native-node-retiring" => {
            let receipt = event.decode::<openharmony_ability::NativeNodeRetiring>()?;
            NativeAttachment::retire(receipt.target_id)?;
            event.respond(openharmony_ability::NodeAcknowledgement { accepted: true })
        }
        "native-event" => {
            let notification = event.decode::<NativeWebviewEvent>()?;
            let native_events = session.native_events();
            NativeAttachment::dispatch(notification.target_id, || {
                native_events.dispatch(notification.target_id, notification)
            })?;
            event.respond(WebviewEventAcknowledgement { accepted: true })
        }
        "native-key-event" => {
            let notification = event.decode::<NativeWebviewKeyEvent>()?;
            if session.is_current_controller(&notification.id, &notification.native_tag)? {
                if notification.target_id != 0 {
                    let target_id = notification.target_id;
                    let dispatched = notification.clone();
                    let native_key_events = session.native_key_events();
                    NativeAttachment::dispatch(target_id, || {
                        native_key_events.dispatch(target_id, dispatched)
                    })?;
                }
                callbacks::dispatch_key_event(session, notification)?;
            }
            event.respond(WebviewEventAcknowledgement { accepted: true })
        }
        "native-controller-attached" => {
            let receipt = event.decode::<NativeWebviewControllerEvent>()?;
            let incognito = receipt.incognito == Some(true);
            if receipt.incognito.is_none() {
                openharmony_ability::warn!(
                    "[webview] controller '{}' attached without a cookie store mode; \
                     falling back to the persistent store",
                    receipt.native_tag
                );
            }
            let target_id = receipt.target_id;
            let (id, tag) = controller_identity(WebviewControllerEvent {
                id: receipt.id,
                native_tag: receipt.native_tag,
                incognito: None,
            })?;
            NativeAttachment::dispatch(target_id, || {
                session.on_controller_attached(&id, &tag, incognito)?;
                protocol::on_controller_attached(session, &id, &tag)?;
                js_proxy::on_controller_attached(session, &id, &tag)
            })??;
            event.respond(WebviewEventAcknowledgement { accepted: true })
        }
        "native-controller-removed" => {
            let receipt = event.decode::<NativeWebviewControllerEvent>()?;
            handle_native_controller_removed(session, receipt)?;
            event.respond(WebviewEventAcknowledgement { accepted: true })
        }
        _ => Err(unsupported_main_thread_event(event)),
    }
}

fn handle_native_controller_removed(
    session: &WebviewSessionState,
    receipt: NativeWebviewControllerEvent,
) -> Result<()> {
    let target_id = receipt.target_id;
    let (id, tag) = controller_identity(WebviewControllerEvent {
        id: receipt.id,
        native_tag: receipt.native_tag,
        incognito: None,
    })?;
    // Always retire controller state even when the NativeAttachment target was already
    // dropped or retired; otherwise ArkTS sees a failed retirement and leaks the entry.
    match NativeAttachment::dispatch(target_id, || session.retire_controller(&id, &tag)) {
        Ok(result) => result?,
        Err(dispatch_error) => {
            openharmony_ability::debug!(
                "[webview] native attachment target {target_id} already retired on \
                 native-controller-removed for '{id}': {dispatch_error}; retiring controller"
            );
            session.retire_controller(&id, &tag)?;
        }
    }
    Ok(())
}

fn on_controller_event<'env>(
    session: &Arc<WebviewSessionState>,
    event: &BridgeMainThreadEvent<'env>,
) -> Result<Unknown<'env>> {
    match event.name() {
        CONTROLLER_ATTACHED_EVENT => {
            let controller = event.decode::<WebviewControllerEvent>()?;
            let incognito = controller.incognito == Some(true);
            if controller.incognito.is_none() {
                openharmony_ability::warn!(
                    "[webview] WebView '{}' attached without a cookie store mode; \
                     falling back to the persistent store",
                    controller.id
                );
            }
            let (webview_id, native_tag) = controller_identity(controller)?;
            session.on_controller_attached(&webview_id, &native_tag, incognito)?;
            protocol::on_controller_attached(session, &webview_id, &native_tag)?;
            js_proxy::on_controller_attached(session, &webview_id, &native_tag)?;
            event.respond(WebviewEventAcknowledgement { accepted: true })
        }
        "controller-removed" => {
            let controller = event.decode::<WebviewControllerEvent>()?;
            let (webview_id, native_tag) = controller_identity(controller)?;
            session.retire_controller(&webview_id, &native_tag)?;
            event.respond(WebviewEventAcknowledgement { accepted: true })
        }
        _ => Err(unsupported_main_thread_event(event)),
    }
}

fn on_callback_decision_event<'env>(
    session: &WebviewSessionState,
    event: &BridgeMainThreadEvent<'env>,
) -> Result<Unknown<'env>> {
    match event.name() {
        "navigation-request" => {
            let request = event.decode::<WebviewNavigationRequest>()?;
            event.respond(callbacks::navigation_decision(session, request)?)
        }
        "new-window-request" => {
            let request = event.decode::<WebviewNewWindowRequest>()?;
            event.respond(callbacks::new_window_decision(session, request)?)
        }
        "download-start" => {
            let request = event.decode::<WebviewDownloadStartRequest>()?;
            event.respond(callbacks::download_start_decision(session, request)?)
        }
        _ => Err(unsupported_main_thread_event(event)),
    }
}

fn on_callback_ack_event<'env>(
    session: &WebviewSessionState,
    event: &BridgeMainThreadEvent<'env>,
) -> Result<Unknown<'env>> {
    match event.name() {
        "drag-enter" => {
            callbacks::dispatch_drag_enter(session, event.decode::<WebviewDragEvent>()?)?;
        }
        "drag-over" => {
            callbacks::dispatch_drag_over(session, event.decode::<WebviewDragEvent>()?)?;
        }
        "drag-drop" => {
            callbacks::dispatch_drag_drop(session, event.decode::<WebviewDropEvent>()?)?;
        }
        "drag-leave" => {
            callbacks::dispatch_drag_leave(session, event.decode::<WebviewDragEvent>()?)?;
        }
        "page-begin" => {
            callbacks::dispatch_page_begin(session, event.decode::<WebviewPageEvent>()?)?;
        }
        "page-end" => {
            callbacks::dispatch_page_end(session, event.decode::<WebviewPageEvent>()?)?;
        }
        "pointer-down" => {
            callbacks::dispatch_pointer_down(session, event.decode::<WebviewPointerEvent>()?)?;
        }
        "download-end" => {
            callbacks::dispatch_download_end(session, event.decode::<WebviewDownloadEndEvent>()?)?;
        }
        "title-change" => {
            callbacks::dispatch_title_change(session, event.decode::<WebviewTitleChangeEvent>()?)?;
        }
        "scale-change" => {
            callbacks::dispatch_scale_change(session, event.decode::<WebviewScaleChangeEvent>()?)?;
        }
        "fullscreen-change" => {
            callbacks::dispatch_fullscreen_change(
                session,
                event.decode::<WebviewFullScreenChangeEvent>()?,
            )?;
        }
        "print-state" => {
            session.dispatch_print_state(event.decode::<WebviewPrintStateEvent>()?)?;
        }
        "audio-state-changed" => {
            callbacks::dispatch_audio_state(session, event.decode::<WebviewAudioStateEvent>()?)?;
        }
        "window-exit" => {
            callbacks::dispatch_window_exit(session, event.decode::<WebviewControllerEvent>()?)?;
        }
        "render-exited" => {
            callbacks::dispatch_render_exited(
                session,
                event.decode::<WebviewRenderExitedEvent>()?,
            )?;
        }
        "permission-request" => {
            callbacks::dispatch_permission_request(
                session,
                event.decode::<WebviewPermissionRequestEvent>()?,
            )?;
        }
        "http-auth-request" => {
            callbacks::dispatch_http_auth_request(
                session,
                event.decode::<WebviewHttpAuthRequestEvent>()?,
            )?;
        }
        "ssl-error" => {
            callbacks::dispatch_ssl_error(session, event.decode::<WebviewSslErrorEvent>()?)?;
        }
        "load-error" => {
            callbacks::dispatch_load_error(session, event.decode::<WebviewLoadErrorEvent>()?)?;
        }
        _ => return Err(unsupported_main_thread_event(event)),
    }
    event.respond(WebviewEventAcknowledgement { accepted: true })
}

fn unsupported_main_thread_event(event: &BridgeMainThreadEvent<'_>) -> Error {
    Error::from_reason(format!(
        "Unsupported ohos.webview main-thread event '{}'",
        event.name()
    ))
}

fn expect_engine_phase(event: &WebviewEngineLifecycleEvent, expected: &str) -> Result<()> {
    if event.phase == expected {
        Ok(())
    } else {
        Err(Error::from_reason(format!(
            "Invalid WebView engine lifecycle phase '{}', expected '{expected}'",
            event.phase
        )))
    }
}

fn engine_scheme_pairs(event: &WebviewEngineLifecycleEvent) -> Vec<(String, u32)> {
    event
        .schemes
        .iter()
        .map(|declaration| (declaration.scheme.clone(), declaration.options))
        .collect()
}

fn engine_lifecycle_response() -> Result<WebviewEngineLifecycleResponse> {
    Ok(WebviewEngineLifecycleResponse {
        accepted: true,
        schemes: WebviewProtocol::declared_schemes()?
            .into_iter()
            .map(|(scheme, options)| WebviewSchemeDeclaration { scheme, options })
            .collect(),
    })
}

pub(crate) fn controller_identity(event: WebviewControllerEvent) -> Result<(String, String)> {
    if event.id.trim().is_empty() {
        return Err(Error::from_reason(
            "WebView controller event id must not be empty",
        ));
    }
    if event.native_tag.trim().is_empty() {
        return Err(Error::from_reason(
            "WebView controller event nativeTag must not be empty",
        ));
    }
    Ok((event.id, event.native_tag))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn controller_event_separates_business_id_from_process_native_tag() {
        let identity = controller_identity(WebviewControllerEvent {
            id: "detail".to_owned(),
            native_tag: "ohos.webview.bridge-1.demo-native.7".to_owned(),
            incognito: None,
        })
        .unwrap();
        assert_eq!(identity.0, "detail");
        assert_eq!(identity.1, "ohos.webview.bridge-1.demo-native.7");
        assert!(controller_identity(WebviewControllerEvent {
            id: "detail".to_owned(),
            native_tag: " ".to_owned(),
            incognito: None,
        })
        .is_err());
    }

    #[test]
    fn expect_engine_phase_validates_exact_match() {
        let event = WebviewEngineLifecycleEvent {
            phase: "before-init".to_string(),
            schemes: vec![],
        };
        assert!(expect_engine_phase(&event, "before-init").is_ok());
        assert!(expect_engine_phase(&event, "initialized").is_err());
    }

    #[test]
    fn engine_scheme_pairs_extracts_scheme_and_options() {
        let event = WebviewEngineLifecycleEvent {
            phase: "before-init".to_string(),
            schemes: vec![
                WebviewSchemeDeclaration {
                    scheme: "tauri".to_string(),
                    options: 1,
                },
                WebviewSchemeDeclaration {
                    scheme: "myapp".to_string(),
                    options: 2,
                },
            ],
        };
        assert_eq!(
            engine_scheme_pairs(&event),
            vec![("tauri".to_string(), 1u32), ("myapp".to_string(), 2u32)]
        );
        assert!(engine_scheme_pairs(&WebviewEngineLifecycleEvent {
            phase: "before-init".to_string(),
            schemes: vec![],
        })
        .is_empty());
    }

    #[test]
    fn native_controller_removed_retires_state_even_when_target_already_dropped() {
        let session = WebviewSessionState::default();
        session
            .on_controller_attached("embedded", "tag-dropped-1", false)
            .unwrap();
        assert_eq!(session.native_tag_for("embedded").unwrap(), "tag-dropped-1");

        // Target ID 999_999 is not registered in NativeAttachment (simulating an already-dropped
        // native slot). Retirement must still succeed and clean up session state.
        handle_native_controller_removed(
            &session,
            NativeWebviewControllerEvent {
                id: "embedded".into(),
                target_id: 999_999,
                native_tag: "tag-dropped-1".into(),
                incognito: None,
            },
        )
        .unwrap();
        assert!(session.native_tag_for("embedded").is_err());
    }
}
