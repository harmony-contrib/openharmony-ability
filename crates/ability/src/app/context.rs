//! Resolve platform objects inside one N-API callback, without retaining them across awaits.

use futures_channel::oneshot;
use napi_ohos::{
    bindgen_prelude::{FromNapiValue, Function, JsObjectValue, Object, PromiseRaw},
    Env, Error, Result,
};
use std::sync::Arc;

use super::OpenHarmonyApp;
use crate::bridge::ContextTarget;

pub(super) fn validate_window_id(id: i64) -> Result<()> {
    if !(0..=i64::from(i32::MAX)).contains(&id) {
        return Err(Error::from_reason("Invalid logical window ID"));
    }
    Ok(())
}

fn call_getter<'env>(object: Object<'env>, name: &str) -> Result<Object<'env>> {
    let get: Function<'_, (), Option<Object<'env>>> = object.get_named_property(name)?;
    get.apply(object, ())?
        .ok_or_else(|| Error::from_reason(format!("{name} returned no object")))
}

impl OpenHarmonyApp {
    async fn with_context<F, T>(&self, target: ContextTarget, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        if let ContextTarget::Window(id) | ContextTarget::Ui(id) = target {
            validate_window_id(id)?;
        }
        let endpoint = Arc::clone(&self.main_thread_endpoint);
        self.main_thread()?
            .run_napi(move |env| {
                let context = endpoint
                    .with(|slot| {
                        slot.as_ref()
                            .ok_or_else(|| Error::from_reason("Context session ended"))?
                            .resolve(env, target)
                    })
                    .map_err(|error| Error::from_reason(error.to_string()))??;
                operation(env, context)
            })
            .await
    }

    /// Queues an operation on the N-API/UI thread with this module's component UIContext.
    /// Call from any thread after the component attaches. This selects logical
    /// window zero, even when the component is hosted in a subwindow.
    /// See [`Self::with_ui_context_for`] for managed windows and callback lifetime.
    pub async fn with_ui_context<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_ui_context_for(0, operation).await
    }

    /// Queues the operation on the N-API/UI thread, even when called there.
    /// Use zero for this module's component or a logical ID from `create_os_window`
    /// or `Event::SubWindowSurfaceCreate`. The context is resolved at execution time.
    /// Missing, detached or foreign windows return an error.
    /// Use `Env` and `Object` only inside the synchronous callback. Return owned
    /// Rust data and avoid blocking the UI thread while awaiting this future.
    pub async fn with_ui_context_for<F, T>(&self, window_id: i64, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_context(ContextTarget::Ui(window_id), operation)
            .await
    }

    /// Starts an ArkTS Promise on the component UI thread and awaits its owned result.
    pub async fn with_ui_context_promise<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<PromiseRaw<'env, T>>
            + Send
            + 'static,
        T: FromNapiValue + Send + 'static,
    {
        self.with_ui_context_promise_for(0, operation).await
    }

    /// Like [`Self::with_ui_context_for`], with an ArkTS Promise result. Session
    /// teardown cancels the Rust wait. The platform operation may still finish.
    pub async fn with_ui_context_promise_for<F, T>(&self, window_id: i64, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<PromiseRaw<'env, T>>
            + Send
            + 'static,
        T: FromNapiValue + Send + 'static,
    {
        validate_window_id(window_id)?;
        let runtime = self.bridge()?;
        let shutdown = runtime.waiters.subscribe(None)?;
        let (sender, result) = oneshot::channel();
        self.with_ui_context_for(window_id, move |env, ui| {
            if runtime.is_closed() {
                return Err(Error::from_reason("Bridge session ended"));
            }
            let promise = operation(env, ui)?;
            crate::bridge::observe_promise(promise, sender, (), Ok);
            Ok(())
        })
        .await?;
        shutdown.until_closed(result).await
    }

    /// Uses the session's UIAbilityContext, even before its component mounts.
    pub async fn with_ability_context<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_context(ContextTarget::Ability, operation).await
    }

    /// Uses the selected UIContext's host. A missing host fails without falling back to the session Ability.
    pub async fn with_ability_context_for<F, T>(&self, window_id: i64, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_ui_context_for(window_id, move |env, ui| {
            operation(env, call_getter(ui, "getHostContext")?)
        })
        .await
    }

    /// Uses the active WindowStage of this Ability session.
    pub async fn with_window_stage<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_context(ContextTarget::Stage, operation).await
    }

    /// Uses the ArkTS Window hosting this module's component.
    pub async fn with_window<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_window_for(0, operation).await
    }

    /// Uses the ArkTS Window for a logical ID, with the same dispatch rules as [`Self::with_ui_context_for`].
    pub async fn with_window_for<F, T>(&self, window_id: i64, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_context(ContextTarget::Window(window_id), operation)
            .await
    }

    /// Uses the PromptAction bound to this module's component.
    pub async fn with_prompt_action<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_prompt_action_for(0, operation).await
    }

    /// Uses the selected window’s PromptAction on the N-API thread.
    pub async fn with_prompt_action_for<F, T>(&self, window_id: i64, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_ui_context_for(window_id, move |env, ui| {
            operation(env, call_getter(ui, "getPromptAction")?)
        })
        .await
    }

    /// Uses the ArkTS resourceManager of the session Ability on the N-API thread.
    pub async fn with_resource_manager<F, T>(&self, operation: F) -> Result<T>
    where
        F: for<'env> FnOnce(&'env Env, Object<'env>) -> Result<T> + Send + 'static,
        T: Send + 'static,
    {
        self.with_ability_context(move |env, context| {
            operation(env, context.get_named_property("resourceManager")?)
        })
        .await
    }
}
