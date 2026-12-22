//! C interface that lets Reynard answer the Bitwarden extension the way the desktop app does.
//!
//! The app forwards every native-messaging JSON from the extension to `rbw_receive`, posts whatever
//! `send` hands back to the same port, and answers `request` with `rbw_reply`.

use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char, c_void},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
};

mod login;

use bitwarden_ipc::{
    CommunicationBackend, CommunicationBackendReceiver, Endpoint, HostId, InMemorySessionRepository,
    ErrorKind, IncomingMessage, IpcClient, IpcClientExt, IpcClientImpl, IpcErrorKind, NoiseCryptoProvider,
    NoiseCryptoProviderState, OutgoingMessage, RpcHandler, RpcRequest, RpcRequestInfo, Source,
    discover::{DiscoverHandler, DiscoverResponse},
};
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, oneshot};

type SendCallback = extern "C" fn(context: *mut c_void, json: *const c_char);
type RequestCallback =
    extern "C" fn(context: *mut c_void, id: u64, kind: *const c_char, user_id: *const c_char);

/// The app side. The context pointer is only ever handed back to the app.
struct Host {
    context: usize,
    send: SendCallback,
    request: RequestCallback,
    next_id: AtomicU64,
    waiting: Mutex<HashMap<u64, oneshot::Sender<Option<String>>>>,
}

impl Host {
    async fn ask(&self, kind: &str, user_id: &str) -> Option<String> {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (reply, answer) = oneshot::channel();
        self.waiting.lock().ok()?.insert(id, reply);
        let kind = CString::new(kind).ok()?;
        let user_id = CString::new(user_id).ok()?;
        (self.request)(self.context as *mut c_void, id, kind.as_ptr(), user_id.as_ptr());
        answer.await.ok().flatten()
    }
}

#[derive(Debug)]
struct PortError;

impl IpcErrorKind for PortError {
    fn kind(&self) -> ErrorKind {
        ErrorKind::Other
    }
}

#[derive(Clone)]
struct PortBackend {
    host: Arc<Host>,
    incoming: broadcast::Sender<IncomingMessage>,
}

struct PortReceiver(tokio::sync::Mutex<broadcast::Receiver<IncomingMessage>>);

impl CommunicationBackend for PortBackend {
    type SendError = PortError;
    type Receiver = PortReceiver;

    async fn send(&self, message: OutgoingMessage) -> Result<(), PortError> {
        // The extension treats a plain message as coming from the desktop main process, so mark
        // ours as forwarded from the renderer, which is the endpoint it talks to.
        let json = serde_json::json!({
            "type": "forwarded-bitwarden-ipc-message",
            "originalSource": "DesktopRenderer",
            "message": message,
        });
        let json = CString::new(json.to_string()).map_err(|_| PortError)?;
        (self.host.send)(self.host.context as *mut c_void, json.as_ptr());
        Ok(())
    }

    async fn subscribe(&self) -> PortReceiver {
        PortReceiver(tokio::sync::Mutex::new(self.incoming.subscribe()))
    }
}

impl CommunicationBackendReceiver for PortReceiver {
    type ReceiveError = PortError;

    async fn receive(&self) -> Result<IncomingMessage, PortError> {
        self.0.lock().await.recv().await.map_err(|_| PortError)
    }
}

// The three requests mirror bitwarden-shared-unlock's biometrics RPC, whose definitions are only
// compiled for WebAssembly.
#[derive(Serialize, Deserialize)]
struct GetBiometricsStatusRequest {
    user_id: String,
}

#[derive(Serialize, Deserialize)]
enum BiometricsStatus {
    Available,
    UnlockNeeded,
    HardwareUnavailable,
    NotEnabled,
}

#[derive(Serialize, Deserialize)]
struct UnlockBiometricsRequest {
    user_id: String,
}

#[derive(Serialize, Deserialize)]
struct UnlockBiometricsResponse {
    user_key: Option<String>,
}

#[derive(Serialize, Deserialize)]
struct AuthenticateBiometricsRequest;

impl RpcRequest for GetBiometricsStatusRequest {
    type Response = BiometricsStatus;
    const NAME: &str = "GetBiometricsStatus";
}

impl RpcRequest for UnlockBiometricsRequest {
    type Response = UnlockBiometricsResponse;
    const NAME: &str = "UnlockBiometrics";
}

impl RpcRequest for AuthenticateBiometricsRequest {
    type Response = bool;
    const NAME: &str = "AuthenticateBiometrics";
}

struct StatusHandler(Arc<Host>);
struct UnlockHandler(Arc<Host>);
struct AuthenticateHandler(Arc<Host>);

impl RpcHandler for StatusHandler {
    type Request = GetBiometricsStatusRequest;

    async fn handle(&self, request: Self::Request, _info: RpcRequestInfo) -> BiometricsStatus {
        match self.0.ask("status", &request.user_id).await.as_deref() {
            Some("Available") => BiometricsStatus::Available,
            Some("UnlockNeeded") => BiometricsStatus::UnlockNeeded,
            Some("HardwareUnavailable") => BiometricsStatus::HardwareUnavailable,
            _ => BiometricsStatus::NotEnabled,
        }
    }
}

impl RpcHandler for UnlockHandler {
    type Request = UnlockBiometricsRequest;

    async fn handle(
        &self,
        request: Self::Request,
        _info: RpcRequestInfo,
    ) -> UnlockBiometricsResponse {
        UnlockBiometricsResponse {
            user_key: self.0.ask("unlock", &request.user_id).await,
        }
    }
}

impl RpcHandler for AuthenticateHandler {
    type Request = AuthenticateBiometricsRequest;

    async fn handle(&self, _request: Self::Request, _info: RpcRequestInfo) -> bool {
        self.0.ask("authenticate", "").await.as_deref() == Some("true")
    }
}

type Client = IpcClientImpl<
    NoiseCryptoProvider,
    PortBackend,
    InMemorySessionRepository<NoiseCryptoProviderState>,
>;

pub struct Bridge {
    runtime: tokio::runtime::Runtime,
    host: Arc<Host>,
    incoming: broadcast::Sender<IncomingMessage>,
    _client: Client,
}

#[derive(Deserialize)]
struct PortMessage {
    #[serde(rename = "type")]
    kind: String,
    message: PortPayload,
}

#[derive(Deserialize)]
struct PortPayload {
    destination: Endpoint,
    payload: Vec<u8>,
    topic: Option<String>,
}

/// Starts one bridge per native-messaging port. Returns null if it cannot start.
///
/// # Safety
/// `context` must stay valid until `rbw_free`. Callbacks arrive on a background thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_new(
    context: *mut c_void,
    send: SendCallback,
    request: RequestCallback,
) -> *mut Bridge {
    let Ok(runtime) = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
    else {
        return std::ptr::null_mut();
    };
    let host = Arc::new(Host {
        context: context as usize,
        send,
        request,
        next_id: AtomicU64::new(1),
        waiting: Mutex::default(),
    });
    let (incoming, _) = broadcast::channel(256);
    let backend = PortBackend {
        host: host.clone(),
        incoming: incoming.clone(),
    };
    let client: Client = IpcClientImpl::new(
        NoiseCryptoProvider::default(),
        backend,
        InMemorySessionRepository::default(),
    );
    let started = runtime.block_on(async {
        client
            .register_rpc_handler(DiscoverHandler::new(DiscoverResponse {
                version: env!("CARGO_PKG_VERSION").to_owned(),
            }))
            .await;
        client.register_rpc_handler(StatusHandler(host.clone())).await;
        client.register_rpc_handler(UnlockHandler(host.clone())).await;
        client.register_rpc_handler(AuthenticateHandler(host.clone())).await;
        client.start(None).await.is_ok()
    });
    if !started {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Bridge {
        runtime,
        host,
        incoming,
        _client: client,
    }))
}

/// Feeds one message from the extension. Anything that is not an IPC message is ignored.
///
/// # Safety
/// `bridge` comes from `rbw_new`; `json` is a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_receive(bridge: *mut Bridge, json: *const c_char) -> bool {
    let (Some(bridge), false) = (unsafe { bridge.as_ref() }, json.is_null()) else {
        return false;
    };
    let json = unsafe { CStr::from_ptr(json) };
    let Ok(message) = serde_json::from_slice::<PortMessage>(json.to_bytes()) else {
        return false;
    };
    if message.kind != "bitwarden-ipc-message" {
        return false;
    }
    let _guard = bridge.runtime.enter();
    bridge
        .incoming
        .send(IncomingMessage {
            payload: message.message.payload,
            destination: message.message.destination,
            source: Source::BrowserBackground { id: HostId::Own },
            topic: message.message.topic,
        })
        .is_ok()
}

/// Answers a `request` callback. A null value means refused or failed.
///
/// # Safety
/// `bridge` comes from `rbw_new`; `value` is null or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_reply(bridge: *mut Bridge, id: u64, value: *const c_char) {
    let Some(bridge) = (unsafe { bridge.as_ref() }) else {
        return;
    };
    let value = (!value.is_null())
        .then(|| unsafe { CStr::from_ptr(value) }.to_string_lossy().into_owned());
    let reply = bridge.host.waiting.lock().ok().and_then(|mut map| map.remove(&id));
    if let Some(reply) = reply {
        let _ = reply.send(value);
    }
}

/// Stops the bridge. No callback runs after this returns.
///
/// # Safety
/// `bridge` comes from `rbw_new` and is not used again. Do not call from inside a callback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_free(bridge: *mut Bridge) {
    if !bridge.is_null() {
        drop(unsafe { Box::from_raw(bridge) });
    }
}
