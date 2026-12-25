//! Built-in `ohos.node` surface plugin.
//!
//! This is the normalized replacement for the former WebView-mode dichotomy and the old slot
//! registry: every native module is bound to exactly one `DefaultXComponent` root tree at a time,
//! and plugins (WebView included) are FrameNode providers for that tree. An Ability hosts multiple
//! components by using multiple native modules. `FrameNode` values never cross N-API.
//!
//! The ArkTS half lives in `BridgeHost` (`native_ability`) and is installed automatically ahead
//! of business plugins, so no registration or factory is required on either side.

use napi_derive_ohos::napi;
use napi_ohos::{Error, Result};

use crate::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement, BridgePlugin,
    BridgeRuntime,
};

mod attachment_owner;
mod attachment_state;
mod content_root;
mod native_attachment;
pub use attachment_owner::NativeAttachment;
pub use content_root::ContentRoot;
pub use native_attachment::{NativeNodeReady, NativeNodeRetiring, NativeSubtreeReady};

/// Plugin identity shared with the ArkTS built-in surface plugin.
pub const NODE_SURFACE_PLUGIN_ID: &str = "ohos.node";

/// Request marker for `create-container`: the response carries the new handle.
#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct NodeCreateContainerRequest {}

impl_bridge_napi_type!(
    NodeCreateContainerRequest,
    "ohos.node.CreateContainerRequest"
);

/// Logical target for a managed container or borrowed root.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NodeWindowRequest {
    pub window_id: i64,
}

impl_bridge_napi_type!(NodeWindowRequest, "ohos.node.WindowRequest");

/// Appends the node of `child_handle` under the node of `parent_handle`.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NodeAppendChildRequest {
    pub parent_handle: u32,
    pub child_handle: u32,
}

impl_bridge_napi_type!(NodeAppendChildRequest, "ohos.node.AppendChildRequest");

/// Appends a handle-owned node to this module's component root.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NodeMountIntoRootRequest {
    pub handle: u32,
}

impl_bridge_napi_type!(NodeMountIntoRootRequest, "ohos.node.MountIntoRootRequest");

/// Detaches a handle-owned node from its parent and disposes it.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NodeDisposeRequest {
    pub handle: u32,
}

impl_bridge_napi_type!(NodeDisposeRequest, "ohos.node.DisposeRequest");

/// Opaque handle of a container `FrameNode` created in ArkTS.
#[napi(object)]
#[derive(Clone, Debug)]
pub struct NodeHandleResponse {
    pub handle: u32,
}

impl_bridge_napi_type!(NodeHandleResponse, "ohos.node.HandleResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct NodeAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(NodeAcknowledgement, "ohos.node.Acknowledgement");

impl NodeAcknowledgement {
    fn ensure(self) -> Result<()> {
        if self.accepted {
            Ok(())
        } else {
            Err(Error::from_reason(
                "ohos.node plugin rejected the requested node operation",
            ))
        }
    }
}

/// Rust facade marker for the built-in `ohos.node` plugin. It is installed automatically by the
/// ArkTS `BridgeHost`, so it is never registered through [`BridgePlugin`] registration on the
/// Rust side; outbound calls only use its identity.
pub struct NodeSurfaceBridgePlugin;

impl BridgePlugin for NodeSurfaceBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = NODE_SURFACE_PLUGIN_ID;
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::UiContext];
}

/// Outbound facade for composing this native module's component FrameNode tree from Rust.
#[derive(Clone)]
pub struct NodeSurface {
    bridge: BridgeRuntime,
}

impl NodeSurface {
    pub(crate) fn new(bridge: BridgeRuntime) -> Self {
        Self { bridge }
    }

    /// Creates an empty container `FrameNode` and returns its opaque handle.
    pub async fn create_container(&self) -> Result<u32> {
        let response = self
            .bridge
            .call_async::<NodeSurfaceBridgePlugin, NodeCreateContainerRequest, NodeHandleResponse>(
                "create-container",
                NodeCreateContainerRequest {},
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.handle)
    }

    async fn window_handle(&self, action: &str, window_id: i64) -> Result<u32> {
        crate::app::validate_window_id(window_id)?;
        let response = self
            .bridge
            .call_async::<NodeSurfaceBridgePlugin, NodeWindowRequest, NodeHandleResponse>(
                action,
                NodeWindowRequest { window_id },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.handle)
    }

    /// Creates a container using the target window's UIContext.
    pub async fn create_container_for(&self, window_id: i64) -> Result<u32> {
        if window_id == 0 {
            return self.create_container().await;
        }
        self.window_handle("create-container-for", window_id).await
    }

    /// Borrows this module's component root as a parent handle until it detaches.
    /// It cannot be disposed or appended as a child.
    pub async fn root_handle(&self) -> Result<u32> {
        self.root_handle_for(0).await
    }

    /// Borrows the root as a parent handle until the component detaches.
    /// It cannot be disposed or appended as a child.
    pub async fn root_handle_for(&self, window_id: i64) -> Result<u32> {
        self.window_handle("get-root", window_id).await
    }

    /// Appends the node of `child_handle` under the node of `parent_handle`.
    pub async fn append_child(&self, parent_handle: u32, child_handle: u32) -> Result<()> {
        self.bridge
            .call_async::<NodeSurfaceBridgePlugin, NodeAppendChildRequest, NodeAcknowledgement>(
                "append-child",
                NodeAppendChildRequest {
                    parent_handle,
                    child_handle,
                },
                BridgeCallOptions::default(),
            )
            .await?
            .ensure()
    }

    /// Appends a container to its owning window's component root.
    pub async fn mount_into_root(&self, handle: u32) -> Result<()> {
        self.bridge
            .call_async::<NodeSurfaceBridgePlugin, NodeMountIntoRootRequest, NodeAcknowledgement>(
                "mount-into-root",
                NodeMountIntoRootRequest { handle },
                BridgeCallOptions::default(),
            )
            .await?
            .ensure()
    }

    /// Detaches a handle-owned node from its parent and disposes it.
    pub async fn dispose(&self, handle: u32) -> Result<()> {
        self.bridge
            .call_async::<NodeSurfaceBridgePlugin, NodeDisposeRequest, NodeAcknowledgement>(
                "dispose",
                NodeDisposeRequest { handle },
                BridgeCallOptions::default(),
            )
            .await?
            .ensure()
    }
}

impl crate::OpenHarmonyApp {
    /// Passes a session-bound node facade and this module's borrowed root handle
    /// (`window_id = 0`) to Rust. See [`Self::with_root_frame_node_for`].
    pub async fn with_root_frame_node<F, Fut, T>(&self, operation: F) -> Result<T>
    where
        F: FnOnce(NodeSurface, u32) -> Fut,
        Fut: std::future::Future<Output = Result<T>>,
    {
        self.with_root_frame_node_for(0, operation).await
    }

    /// Passes a session-bound node facade and a borrowed root handle to Rust.
    /// Only opaque IDs cross N-API. The ArkTS host owns and validates the root.
    pub async fn with_root_frame_node_for<F, Fut, T>(
        &self,
        window_id: i64,
        operation: F,
    ) -> Result<T>
    where
        F: FnOnce(NodeSurface, u32) -> Fut,
        Fut: std::future::Future<Output = Result<T>>,
    {
        let nodes = self.node()?;
        let root = nodes.root_handle_for(window_id).await?;
        operation(nodes, root).await
    }
}

/// Convenience accessor: `app.node()` returns the outbound surface facade.
pub trait NodeExt {
    fn node(&self) -> Result<NodeSurface>;
}

impl NodeExt for crate::OpenHarmonyApp {
    fn node(&self) -> Result<NodeSurface> {
        Ok(NodeSurface::new(self.bridge()?))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::BridgeNapiType;

    #[test]
    fn node_actions_have_named_napi_contracts() {
        assert_eq!(
            <NodeWindowRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.node.WindowRequest"
        );
        assert_eq!(
            <NativeNodeReady as BridgeNapiType>::TYPE_NAME,
            "ohos.node.NativeNodeReady"
        );
        assert_eq!(
            <NativeSubtreeReady as BridgeNapiType>::TYPE_NAME,
            "ohos.node.NativeSubtreeReady"
        );
        assert_eq!(
            <NativeNodeRetiring as BridgeNapiType>::TYPE_NAME,
            "ohos.node.NativeNodeRetiring"
        );
        assert_eq!(
            <NodeCreateContainerRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.node.CreateContainerRequest"
        );
        assert_eq!(
            <NodeAppendChildRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.node.AppendChildRequest"
        );
        assert_eq!(
            <NodeMountIntoRootRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.node.MountIntoRootRequest"
        );
        assert_eq!(
            <NodeDisposeRequest as BridgeNapiType>::TYPE_NAME,
            "ohos.node.DisposeRequest"
        );
        assert_eq!(
            <NodeHandleResponse as BridgeNapiType>::TYPE_NAME,
            "ohos.node.HandleResponse"
        );
        assert_eq!(
            <NodeAcknowledgement as BridgeNapiType>::TYPE_NAME,
            "ohos.node.Acknowledgement"
        );
    }

    #[test]
    fn plugin_identity_is_the_builtin_contract() {
        assert_eq!(NodeSurfaceBridgePlugin::ID, "ohos.node");
        assert_eq!(
            NodeSurfaceBridgePlugin::REQUIRED_CONTEXTS,
            &[BridgeContextRequirement::UiContext]
        );
    }
}
