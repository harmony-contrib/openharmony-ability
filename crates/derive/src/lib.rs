//! Proc-macro crate for OpenHarmony native ability modules.
//!
//! [`macro@ability`] turns a plain Rust function into the full N-API module
//! entry: app registration, bridge session attachment, render/component
//! wiring and ArkTS platform callbacks, following the contracts documented
//! in the `openharmony_ability` crate.

use proc_macro::TokenStream;

use syn::ItemFn;

/// Defines one native ability module.
///
/// The attribute no longer accepts `webview` or `protocol` arguments. WebView is an application
/// plugin that mounts into this module's component root, rather than a framework-level render
/// special case.
#[proc_macro_attribute]
pub fn ability(attr: TokenStream, item: TokenStream) -> TokenStream {
    if !attr.is_empty() {
        return syn::Error::new(
            proc_macro2::Span::call_site(),
            "#[ability] no longer accepts arguments; compose capability plugins in ArkTS instead",
        )
        .to_compile_error()
        .into();
    }

    let ast = syn::parse_macro_input!(item as ItemFn);
    let fn_name = &ast.sig.ident;
    let block = &ast.block;
    let arg = &ast.sig.inputs;

    let render = quote::quote! {
        #[napi_derive_ohos::napi]
        pub fn render<'a>(
            env: &'a napi_ohos::Env,
            #[napi(ts_arg_type = "NodeContent")] slot: ::openharmony_ability::arkui::ArkUIHandle,
            render_owner: String,
            native_window_id: Option<i32>,
        ) -> napi_ohos::Result<()> {
            if render_owner.is_empty() {
                return Err(napi_ohos::Error::from_reason("renderOwner must not be empty"));
            }
            if ROOT_NODES.with(|nodes| nodes.borrow().contains_key(&0)) {
                return Err(napi_ohos::Error::from_reason(
                    "This native module is already rendered by another DefaultXComponent; use a distinct native module for every active component",
                ));
            }
            let root = ::openharmony_ability::render(
                env,
                slot,
                render_owner.clone(),
                (*APP).clone(),
                native_window_id.unwrap_or(0),
            )?;
            ROOT_NODES.with(|nodes| {
                nodes.borrow_mut().insert(0, (render_owner, root));
            });
            Ok(())
        }

        #[napi_derive_ohos::napi]
        pub fn render_window<'a>(
            env: &'a napi_ohos::Env,
            #[napi(ts_arg_type = "NodeContent")] slot: ::openharmony_ability::arkui::ArkUIHandle,
            render_owner: String,
            window_id: u32,
            native_window_id: Option<i32>,
        ) -> napi_ohos::Result<()> {
            if window_id == 0 || render_owner.is_empty() {
                return Err(napi_ohos::Error::from_reason("A sub-window needs a positive window ID and render owner"));
            }
            if ROOT_NODES.with(|nodes| nodes.borrow().contains_key(&window_id)) {
                return Err(napi_ohos::Error::from_reason("This sub-window is already rendered"));
            }
            let root = ::openharmony_ability::render_for_window(
                env, slot, render_owner.clone(), (*APP).clone(), i64::from(window_id), native_window_id.unwrap_or(0),
            )?;
            ROOT_NODES.with(|nodes| {
                nodes.borrow_mut().insert(window_id, (render_owner, root));
            });
            Ok(())
        }

        #[napi_derive_ohos::napi]
        pub fn dispose_render(render_owner: String) {
            let removed = ROOT_NODES.with(|nodes| {
                let mut nodes = nodes.borrow_mut();
                let mut ids: Vec<u32> = nodes
                    .iter()
                    .filter_map(|(&id, (owner, _))| (owner == &render_owner).then_some(id))
                    .collect();
                ids.sort_unstable();
                ids.into_iter()
                    .filter_map(|id| nodes.remove(&id))
                    .collect::<Vec<_>>()
            });
            for (owner, root) in removed {
                // Release native render state BEFORE dropping the root: `RootNode::drop`
                // unmounts and disposes the XComponent ArkUI node, so calling
                // `release_render` afterwards would remove gestures / unregister
                // callbacks on freed memory (SEGV in GestureEventHub::RemoveGesture,
                // observed on DefaultXComponent teardown).
                (*APP).release_render(&owner);
                drop(root);
            }
        }

        #[napi_derive_ohos::napi]
        pub fn dispose_window_render(window_id: u32) {
            let removed = ROOT_NODES.with(|nodes| {
                ::openharmony_ability::take_window_render_entry(&mut nodes.borrow_mut(), window_id)
            });
            if let Some((owner, root)) = removed {
                // Release before root drop — see dispose_render for the UAF rationale.
                (*APP).release_render(&owner);
                drop(root);
            }
        }

        #[napi_derive_ohos::napi]
        pub fn dispose_all_renders() {
            let removed = ROOT_NODES.with(|nodes| {
                let mut nodes = nodes.borrow_mut();
                let mut removed = Vec::with_capacity(nodes.len());
                if let Some(main) = nodes.remove(&0) {
                    removed.push(main);
                }
                removed.extend(nodes.drain().map(|(_, entry)| entry));
                removed
            });
            for (owner, root) in removed {
                // Release before root drop — see dispose_render for the UAF rationale.
                (*APP).release_render(&owner);
                drop(root);
            }
        }
    };

    let expanded = quote::quote! {
        pub(crate) fn #fn_name(#arg) #block

        mod openharmony_ability_mod {
            use super::*;

            static APP: std::sync::LazyLock<::openharmony_ability::OpenHarmonyApp> =
                std::sync::LazyLock::new(::openharmony_ability::OpenHarmonyApp::new);
            static APP_CONFIGURED: std::sync::OnceLock<()> = std::sync::OnceLock::new();

            struct BridgeSessionInitGuard<'a> {
                env: &'a napi_ohos::Env,
                owner: Option<String>,
            }

            impl<'a> BridgeSessionInitGuard<'a> {
                fn new(env: &'a napi_ohos::Env, owner: String) -> Self {
                    Self {
                        env,
                        owner: Some(owner),
                    }
                }

                fn disarm(&mut self) {
                    self.owner = None;
                }
            }

            impl Drop for BridgeSessionInitGuard<'_> {
                fn drop(&mut self) {
                    if let Some(owner) = self.owner.take() {
                        (*APP).release_bridge_session(Some(self.env), &owner);
                    }
                }
            }

            thread_local! {
                static ROOT_NODES: std::cell::RefCell<std::collections::HashMap<u32, (String, ::openharmony_ability::arkui::RootNode)>> = std::cell::RefCell::new(std::collections::HashMap::new());
            }

            #[napi_derive_ohos::napi]
            pub fn on_back_press_intercept() -> bool {
                (*APP).get_back_press_interceptor()
            }

            #[napi_derive_ohos::napi]
            pub fn init<'a>(
                env: &'a napi_ohos::Env,
                bindings: napi_ohos::bindgen_prelude::Object<'a>,
                bridge_owner: String,
                #[napi(ts_arg_type = "AbilityInitContext")]
                context: Option<napi_ohos::bindgen_prelude::Object<'a>>,
            ) -> napi_ohos::Result<::openharmony_ability::ApplicationLifecycle<'a>> {
                let (init_context, resource_manager) =
                    ::openharmony_ability::AbilityInitContext::from_object_with_resources(
                        context.as_ref(),
                    )?;
                ::openharmony_ability::info!(
                    "OHOS version: sdk_api={}, distribution_api={}",
                    ::openharmony_ability::version::sdk_api_version(),
                    ::openharmony_ability::version::distribution_api_version(),
                );
                ::openharmony_ability::attach_bridge_session(env, &bindings, &bridge_owner, &APP)?;
                let mut bridge_guard = BridgeSessionInitGuard::new(env, bridge_owner);
                (*APP).set_init_context(init_context);
                (*APP).set_init_resource_manager(resource_manager);
                // A native module can outlive one UIAbility instance. Configure its module-local
                // Rust plugin registry exactly once, while still refreshing the per-session init
                // context and lifecycle handle on every Ability recreation.
                APP_CONFIGURED.get_or_init(|| #fn_name((*APP).clone()));
                let lifecycle_handle = ::openharmony_ability::create_lifecycle_handle(env, (*APP).clone())?;
                bridge_guard.disarm();
                Ok(lifecycle_handle)
            }

            /// Releases the Ability-session transport without touching this module's independent
            /// DefaultXComponent render owner. Stale owners are ignored.
            #[napi_derive_ohos::napi]
            pub fn dispose_bridge(env: &napi_ohos::Env, bridge_owner: String) {
                (*APP).release_bridge_session(Some(env), &bridge_owner);
            }

            /// Synchronous ArkTS platform callback -> Rust plugin decision port.
            ///
            /// The N-API value is scoped to this call and the returned value must be produced
            /// before ArkTS resumes the originating platform callback. It is the dedicated
            /// typed inbound event port for ArkTS plugins.
            #[napi_derive_ohos::napi]
            pub fn on_bridge_sync_event<'a>(
                env: &'a napi_ohos::Env,
                plugin_id: String,
                event: String,
                request_type_name: String,
                response_type_name: String,
                value: napi_ohos::bindgen_prelude::Unknown<'a>,
            ) -> napi_ohos::Result<napi_ohos::bindgen_prelude::Unknown<'a>> {
                let event = ::openharmony_ability::BridgeMainThreadEvent::new(
                    env,
                    plugin_id,
                    event,
                    request_type_name,
                    response_type_name,
                    value,
                )?;
                (*APP).dispatch_bridge_main_thread_event(event)
            }

            /// ArkTS-only lifecycle transitions, currently UI-context readiness transitions.
            #[napi_derive_ohos::napi]
            pub fn on_bridge_lifecycle(kind: String) -> napi_ohos::Result<()> {
                let event = ::openharmony_ability::PluginLifecycleEvent::from_arkts(&kind)?;
                (*APP).dispatch_plugin_lifecycle(event)
            }

            #render
        }
    };

    expanded.into()
}
