#![allow(dead_code)]
extern crate self as idevice;
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
static CONNECTIONS: AtomicUsize = AtomicUsize::new(0);
mod tcp { pub mod handle { pub struct AdapterHandle; } }
struct RsdHandshake;
fn require_prepared_service(_: &RsdHandshake, _: &str) -> Result<(), ()> { Ok(()) }
trait RsdService { fn rsd_service_name() -> String; }
mod core_device {
    use super::*;
    pub const GENERAL_PASTEBOARD: &str = "general";
    pub struct PasteboardServiceClient;
    impl RsdService for PasteboardServiceClient { fn rsd_service_name() -> String { "pasteboard".into() } }
    impl PasteboardServiceClient {
        pub async fn connect_rsd(_: &mut tcp::handle::AdapterHandle, _: &mut RsdHandshake) -> Result<Self, ()> {
            CONNECTIONS.fetch_add(1, SeqCst); Ok(Self)
        }
        pub async fn set_text(&mut self, text: &str, board: &str) -> Result<(), ()> {
            assert_eq!(board, GENERAL_PASTEBOARD);
            match text { "reject" => Err(()), "hang" => std::future::pending().await, _ => Ok(()) }
        }
    }
}
include!("paste-text.rs");

#[tokio::test(start_paused = true)]
async fn paste_reuse_rejection_and_timeout() {
    use paste_text::*;
    let worker = tokio::spawn(serve(tcp::handle::AdapterHandle, RsdHandshake));
    tokio::task::yield_now().await;
    // (text, status, connections made so far): only a failure reconnects.
    for (text, status, connections) in [("é", 1, 1), ("reject", -3, 1), ("ok", 1, 2), ("hang", -4, 2), ("fin", 1, 3)] {
        let id = unsafe { skydive_paste_begin(text.as_ptr(), text.len()) };
        assert_ne!(id, 0);
        tokio::task::yield_now().await;
        if text == "hang" {
            assert_eq!(skydive_paste_poll(id, false), 0);
            tokio::time::advance(std::time::Duration::from_secs(3)).await;
            tokio::task::yield_now().await;
        }
        assert_eq!(skydive_paste_poll(id, true), status);
        assert_eq!(CONNECTIONS.load(SeqCst), connections);
    }
    worker.abort();
    let _ = worker.await;
    assert_eq!(unsafe { skydive_paste_begin("x".as_ptr(), 1) }, 0);
}
