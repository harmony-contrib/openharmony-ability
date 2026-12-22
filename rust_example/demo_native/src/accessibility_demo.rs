//! Worker-safe announcement and reduced-motion observation assembly.
use napi_derive_ohos::napi;
use napi_ohos::Result;
use openharmony_ability_plugin_accessibility::{
    AccessibilityClient, AccessibilityMotionObservation, AccessibilitySendEventRequest,
};
use std::sync::{LazyLock, Mutex};
static MOTION: LazyLock<Mutex<Option<AccessibilityMotionObservation>>> =
    LazyLock::new(|| Mutex::new(None));
/// Speaks a native announcement through the paired API-12 plugin.
#[napi]
pub async fn demo_announce(text: String) -> Result<()> {
    AccessibilityClient::new(&super::current_app()?)?
        .send_event(AccessibilitySendEventRequest {
            announcement: Some(text),
            element_id: None,
        })
        .await
}

/// Reads the current font scale from the Ability configuration.
#[napi]
pub async fn demo_accessibility_font_scale() -> Result<f64> {
    AccessibilityClient::new(&super::current_app()?)?
        .get_font_scale()
        .await
}

/// Reports whether the screen reader is currently enabled.
#[napi]
pub async fn demo_accessibility_screen_reader_enabled() -> Result<bool> {
    AccessibilityClient::new(&super::current_app()?)?
        .is_open_accessibility()
        .await
}

/// Reports whether touch exploration is currently enabled.
#[napi]
pub async fn demo_accessibility_touch_explore_enabled() -> Result<bool> {
    AccessibilityClient::new(&super::current_app()?)?
        .is_touch_explore_enabled()
        .await
}
/// Logs initial and changed API-23 reduced-motion state.
#[napi]
pub async fn demo_observe_motion() -> Result<()> {
    let observation = AccessibilityClient::new(&super::current_app()?)?
        .observe_reduce_motion(|enabled| {
            openharmony_ability::info!("reduced motion: {enabled}");
        })
        .await?;
    *MOTION.lock().unwrap_or_else(|error| error.into_inner()) = Some(observation);
    Ok(())
}
/// Retires local delivery and awaits platform unsubscribe without blocking the UI.
#[napi]
pub async fn demo_stop_motion() -> Result<()> {
    let observation = MOTION
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .take();
    if let Some(observation) = observation {
        observation.close().await?;
    }
    Ok(())
}
