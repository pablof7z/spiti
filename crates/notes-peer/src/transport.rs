use std::{net::Ipv4Addr, time::Duration};

use anyhow::{Result, anyhow};
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use iroh::{
    Endpoint, RelayMode, SecretKey,
    dns::{DnsResolver, FallbackMode},
    endpoint::{Builder, RecvStream, SendStream, presets},
};
use loro_protocol::{MAX_MESSAGE_SIZE, ProtocolMessage, decode, encode};
use tokio::time::timeout;
use tokio_util::codec::{FramedRead, FramedWrite, LengthDelimitedCodec};

pub const ALPN: &[u8] = b"household/notes/loro/1";
pub const BLOB_ALPN: &[u8] = b"household/notes/blobs/1";
pub const PAIRING_ALPN: &[u8] = b"household/notes/pair/1";
const FRAME_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Clone)]
pub enum PeerNetwork {
    Loopback,
    Public,
}

impl PeerNetwork {
    pub async fn bind(&self, key: SecretKey, port: u16) -> Result<Endpoint> {
        self.bind_with_alpns(key, port, &[ALPN, BLOB_ALPN]).await
    }

    pub async fn bind_with_alpn(&self, key: SecretKey, port: u16, alpn: &[u8]) -> Result<Endpoint> {
        self.bind_with_alpns(key, port, &[alpn]).await
    }

    pub async fn bind_with_alpns(
        &self,
        key: SecretKey,
        port: u16,
        alpns: &[&[u8]],
    ) -> Result<Endpoint> {
        let builder = match self {
            Self::Loopback => Endpoint::builder(presets::Minimal)
                .clear_ip_transports()
                .bind_addr((Ipv4Addr::LOCALHOST, port))?
                .relay_mode(RelayMode::Disabled),
            Self::Public => public_endpoint_builder(),
        };
        #[cfg(target_os = "android")]
        let builder = builder.ca_tls_config(iroh::tls::CaTlsConfig::embedded());
        Ok(builder
            .secret_key(key)
            .alpns(alpns.iter().map(|a| a.to_vec()).collect())
            .bind()
            .await?)
    }
}

pub(crate) fn public_endpoint_builder() -> Builder {
    // A silent system resolver can exhaust Iroh's lookup deadline before its
    // default deferred fallback gets a chance to answer.
    Endpoint::builder(presets::N0).dns_resolver(
        DnsResolver::builder()
            .with_system_defaults()
            .with_fallback_mode(FallbackMode::Eager)
            .build(),
    )
}

/// Registers Android's `JavaVM` and global `Application` `Context` with Iroh's
/// `n0-dns-resolver` (`ndk_context`) so system Wi-Fi/VPN DNS servers are read
/// via `ConnectivityManager` without panicking. Called once from Kotlin
/// (`io.f7z.spiti.peer.AndroidDnsInit.nativeInitContext`) on `Application.onCreate`.
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn Java_io_f7z_spiti_peer_AndroidDnsInit_nativeInitContext(
    env: *mut std::ffi::c_void,
    _class: *mut std::ffi::c_void,
    application_context: *mut std::ffi::c_void,
) {
    use std::ffi::c_void;
    use std::sync::Once;

    // Standard JNI 1.1+ JNINativeInterface table offsets:
    // index 21 = NewGlobalRef(JNIEnv*, jobject) -> jobject
    // index 219 = GetJavaVM(JNIEnv*, JavaVM**) -> jint
    const JNI_NEW_GLOBAL_REF_INDEX: usize = 21;
    const JNI_GET_JAVA_VM_INDEX: usize = 219;

    static INIT: Once = Once::new();
    if env.is_null() || application_context.is_null() {
        return;
    }

    INIT.call_once(|| unsafe {
        let vtable = *(env as *const *const *const c_void);
        if vtable.is_null() {
            return;
        }
        let new_global_ref: unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void =
            std::mem::transmute(*vtable.add(JNI_NEW_GLOBAL_REF_INDEX));
        let get_java_vm: unsafe extern "C" fn(*mut c_void, *mut *mut c_void) -> i32 =
            std::mem::transmute(*vtable.add(JNI_GET_JAVA_VM_INDEX));

        let mut vm: *mut c_void = std::ptr::null_mut();
        if get_java_vm(env, &mut vm) != 0 || vm.is_null() {
            return;
        }
        let global_ctx = new_global_ref(env, application_context);
        if global_ctx.is_null() {
            return;
        }
        iroh::dns::install_android_jni_context(vm, global_ctx);
    });
}

/// One ordered Iroh stream, carrying upstream Loro Protocol messages.
pub struct PeerStream {
    reader: FramedRead<RecvStream, LengthDelimitedCodec>,
    writer: FramedWrite<SendStream, LengthDelimitedCodec>,
}

impl PeerStream {
    pub fn new(send: SendStream, recv: RecvStream) -> Self {
        let codec = LengthDelimitedCodec::builder()
            .max_frame_length(MAX_MESSAGE_SIZE)
            .new_codec();
        Self {
            reader: FramedRead::new(recv, codec.clone()),
            writer: FramedWrite::new(send, codec),
        }
    }

    pub async fn send(&mut self, message: &ProtocolMessage) -> Result<()> {
        let payload = encode(message).map_err(|error| anyhow!(error))?;
        timeout(FRAME_TIMEOUT, self.writer.send(Bytes::from(payload))).await??;
        Ok(())
    }

    pub(crate) fn finish(&mut self) -> Result<()> {
        self.writer.get_mut().finish()?;
        Ok(())
    }

    pub async fn receive(&mut self) -> Result<Option<ProtocolMessage>> {
        let Some(payload) = timeout(FRAME_TIMEOUT, self.reader.next()).await? else {
            return Ok(None);
        };
        let message = decode(&payload?).map_err(|error| anyhow!(error))?;
        Ok(Some(message))
    }
}
