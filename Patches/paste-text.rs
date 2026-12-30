// Only the active paired screenshot session may place text on the pasteboard.
// The app then pastes it into the focused field. Nothing is ever read back.
mod paste_text {
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use tokio::sync::Notify;
    use zeroize::Zeroizing;
    static WAKE: Notify = Notify::const_new();
    const MAX_BYTES: usize = 32 * 1024;

    struct Request {
        id: u64,
        text: Option<Zeroizing<String>>,
        created: Instant,
        status: i32,
    }
    static SLOT: Mutex<(bool, u64, Option<Request>)> = Mutex::new((false, 0, None));

    pub(super) struct Owner;
    impl Owner {
        pub(super) fn register() -> Option<Self> {
            let mut slot = SLOT.lock().ok()?;
            if slot.0 { return None; }
            slot.0 = true;
            Some(Self)
        }

        pub(super) fn next(&self) -> Option<(u64, Zeroizing<String>)> {
            let mut slot = SLOT.lock().ok()?;
            let r = slot.2.as_mut()?;
            let text = r.text.take()?;
            if r.created.elapsed() > Duration::from_millis(1200) {
                r.status = -1;
                return None;
            }
            Some((r.id, text))
        }
    }
    impl Drop for Owner {
        fn drop(&mut self) {
            if let Ok(mut slot) = SLOT.lock() {
                slot.0 = false;
                slot.2 = None;
            }
        }
    }

    fn begin(text: &str) -> u64 {
        if text.is_empty() || text.len() > MAX_BYTES { return 0; }
        let Ok(mut slot) = SLOT.lock() else { return 0 };
        if !slot.0 || slot.2.is_some() { return 0; }
        slot.1 = slot.1.wrapping_add(1).max(1);
        slot.2 = Some(Request {
            id: slot.1, text: Some(Zeroizing::new(text.to_owned())), created: Instant::now(), status: 0,
        });
        WAKE.notify_one();
        slot.1
    }

    /// Queue UTF-8 text, returning zero when it is invalid or no session can accept it.
    ///
    /// # Safety
    /// `bytes` must be null or point to `count` readable bytes for this call.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skydive_paste_begin(bytes: *const u8, count: usize) -> u64 {
        if bytes.is_null() || count > MAX_BYTES { return 0; }
        // SAFETY: the caller guarantees `count` readable bytes, bounded above.
        let bytes = unsafe { std::slice::from_raw_parts(bytes, count) };
        std::str::from_utf8(bytes).map_or(0, begin)
    }

    /// Only offer pasting when this phone exposes the pasteboard service.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_paste_available() -> bool {
        SLOT.lock().is_ok_and(|slot| slot.0)
    }

    /// Zero pending, one ready to paste, negative unavailable/connection/rejection/timeout.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_paste_poll(id: u64, clear: bool) -> i32 {
        let Ok(mut slot) = SLOT.lock() else { return -1 };
        let Some(status) = slot.2.as_ref().filter(|r| r.id == id).map(|r| r.status) else { return -1 };
        if clear { slot.2 = None; }
        status
    }

    pub(super) fn finish(id: u64, status: i32) {
        if let Ok(mut slot) = SLOT.lock() {
            if let Some(r) = slot.2.as_mut().filter(|r| r.id == id) { r.status = status; }
        }
    }

    pub(super) async fn serve(mut adapter: super::tcp::handle::AdapterHandle,
                              mut handshake: super::RsdHandshake) {
        use idevice::{RsdService, core_device::{GENERAL_PASTEBOARD, PasteboardServiceClient}};
        use tokio::time::timeout;
        if super::require_prepared_service(&handshake, &PasteboardServiceClient::rsd_service_name()).is_err() {
            return std::future::pending().await;
        }
        let Some(owner) = Owner::register() else { return std::future::pending().await };
        let mut client = None;
        loop {
            WAKE.notified().await;
            let Some((id, text)) = owner.next() else { continue };
            // Connect on first use. Discard an interrupted stream before the next one.
            if client.is_none() {
                client = timeout(Duration::from_millis(1500),
                    PasteboardServiceClient::connect_rsd(&mut adapter, &mut handshake)).await.ok().and_then(Result::ok);
            }
            let Some(active) = client.as_mut() else {
                finish(id, -2);
                continue;
            };
            let status = match timeout(Duration::from_millis(2500),
                                       active.set_text(&text, GENERAL_PASTEBOARD)).await {
                Ok(Ok(_)) => 1,
                Ok(Err(_)) => -3,
                Err(_) => -4,
            };
            if status != 1 { client = None; }
            finish(id, status);
        }
    }

    #[cfg(test)]
    #[test]
    fn scoped_text_requests() {
        assert_eq!(begin("é"), 0);
        let owner = Owner::register().unwrap();
        assert!(Owner::register().is_none());
        assert!(skydive_paste_available());
        assert_eq!(begin(""), 0);
        assert_eq!(begin(&"a".repeat(MAX_BYTES + 1)), 0);
        assert_eq!(unsafe { skydive_paste_begin(std::ptr::null(), 0) }, 0);
        let invalid = [0xff_u8];
        assert_eq!(unsafe { skydive_paste_begin(invalid.as_ptr(), 1) }, 0);
        let text = "Été à Noël 🎄\nça va";
        let id = unsafe { skydive_paste_begin(text.as_ptr(), text.len()) };
        assert_ne!(id, 0);
        assert_eq!(begin("second"), 0);
        let (picked, value) = owner.next().unwrap();
        assert_eq!((picked, value.as_str()), (id, text));
        assert!(owner.next().is_none());
        assert_eq!(skydive_paste_poll(id, false), 0);
        finish(id, 1);
        assert_eq!(skydive_paste_poll(id, true), 1);
        assert_eq!(skydive_paste_poll(id, false), -1);
        assert_ne!(begin("next"), 0);
        drop(owner);
        assert!(!skydive_paste_available());
        assert_eq!(begin("late"), 0);
    }
}
