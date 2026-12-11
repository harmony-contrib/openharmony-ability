//! App continuation facade (restore + source-side snapshot).
//!
//! OHOS app continuation is lifecycle-driven: on the target device the system
//! launches the ability with `launchParam.launchReason === CONTINUATION` and the
//! source device's `wantParam` in `want.parameters`. `NativeAbility.onCreate` /
//! `onNewWant` forward that signal (as the boolean `isContinuation`, never a raw
//! enum number) into the lifecycle closures, which store it in the app's
//! session state (`OpenHarmonyAppInner`) — the same pattern the deep-link
//! cold-start path uses.
//!
//! This facade is a **pure synchronous** reader/writer of that per-app state: no
//! bridge plugin, no ArkTS action, no main-thread dispatch. Source-side state
//! saving goes through [`ContinuationClient::set_continuation_data`]: the
//! snapshot is stored in `OpenHarmonyAppInner` and read synchronously by the
//! ArkTS `onContinue` callback via
//! `ApplicationLifecycle.windowStageEventCallback.onReadContinueSnapshot` when
//! the system initiates a migration.

use openharmony_ability::OpenHarmonyApp;

// ── Client facade ─────────────────────────────────────────────────────────────

/// Sync facade for app-continuation restore queries and source-side snapshots.
///
/// Holds an [`OpenHarmonyApp`] clone and performs no ArkTS round-trips.
#[derive(Clone, Debug)]
pub struct ContinuationClient {
    app: OpenHarmonyApp,
}

impl ContinuationClient {
    /// Returns whether the current launch is an app-continuation restore.
    ///
    /// Peek-only: idempotent and does not consume
    /// [`take_continuation_data`](Self::take_continuation_data).
    pub fn is_continuation_restore(&self) -> bool {
        self.app.is_continuation_restore()
    }

    /// Returns the continuation payload JSON (`want.parameters` from the source
    /// device), then clears it.
    ///
    /// Draining: the second call returns `""`. An empty string also means the
    /// launch was not a continuation restore. The JSON is passed through
    /// verbatim — the wantParam schema is an application-level contract; parse
    /// it on the JS consumer side.
    pub fn take_continuation_data(&self) -> String {
        self.app.take_continuation_data()
    }

    /// Pre-registers the source-side continuation snapshot (overwrite semantics).
    ///
    /// The application calls this while running on the source device; the ArkTS
    /// `onContinue` callback later reads the snapshot synchronously via
    /// `ApplicationLifecycle.windowStageEventCallback.onReadContinueSnapshot`
    /// and forwards it as `wantParam.continuationData`. Passing `""` clears the
    /// snapshot (`onContinue` then refuses the migration with `MISMATCH`).
    /// Peek-only on read: a cancelled migration leaves the snapshot intact for
    /// a retry.
    pub fn set_continuation_data(&self, data: impl Into<String>) {
        let data = data.into();
        self.app.set_continue_snapshot(&data);
    }

    /// Returns the currently registered source-side continuation snapshot
    /// without consuming it (peek-only).
    pub fn continuation_snapshot(&self) -> String {
        self.app.continue_snapshot()
    }
}

pub trait ContinuationExt {
    /// Returns the continuation facade for this app.
    ///
    /// Cannot fail: unlike bridge-backed facades there is no bridge handle to
    /// acquire, so no `Result` wrapper.
    fn continuation(&self) -> ContinuationClient;
}

impl ContinuationExt for OpenHarmonyApp {
    fn continuation(&self) -> ContinuationClient {
        ContinuationClient { app: self.clone() }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn continuation_client_is_sync() {
        fn assert_sync<T: Sync>() {}
        assert_sync::<ContinuationClient>();
    }

    #[test]
    fn facade_delegates_restore_and_snapshot_per_app_instance() {
        let app_a = OpenHarmonyApp::new();
        let app_b = OpenHarmonyApp::new();
        let client_a = app_a.continuation();
        let client_b = app_b.continuation();

        app_a.store_continuation(true, r#"{"probe":1}"#);
        client_a.set_continuation_data("snapshot-a");
        client_b.set_continuation_data("snapshot-b");

        assert!(client_a.is_continuation_restore());
        assert!(!client_b.is_continuation_restore());
        assert_eq!(client_a.take_continuation_data(), r#"{"probe":1}"#);
        assert_eq!(client_b.take_continuation_data(), "");

        // Repeated reads see the same value (peek, not drain), isolated per app.
        assert_eq!(client_a.continuation_snapshot(), "snapshot-a");
        assert_eq!(client_a.continuation_snapshot(), "snapshot-a");
        assert_eq!(client_b.continuation_snapshot(), "snapshot-b");

        client_a.set_continuation_data("");
        assert_eq!(client_a.continuation_snapshot(), "");
        assert_eq!(client_b.continuation_snapshot(), "snapshot-b");
    }
}
