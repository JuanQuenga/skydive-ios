import CellUseRuntime
import DeviceHubClient
import DeviceHubCore
import Foundation

/// Enters text exactly as written, whatever keyboard is selected: accents, other
/// scripts, emoji, line breaks and long passages. It replaces the clipboard, then
/// pastes once into the focused field. A paste is never retried.
@MainActor enum TextPaster {
    static func paste(_ text: String, into device: DeviceSession, valid: () -> Bool) async throws {
        try Task.checkCancellation()
        guard valid() else { throw GlideError("Screen changed.") }
        let bytes = Array(text.utf8)
        let id = skydive_paste_begin(bytes,bytes.count)
        guard id != 0 else { throw GlideError("Paste unavailable.") }
        defer { _ = skydive_paste_poll(id,true) }
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(4500))
        while true {
            let status = skydive_paste_poll(id,false)
            if status == 1 { break }
            guard status == 0, ContinuousClock.now < deadline else { throw GlideError("Paste unavailable.") }
            try await Task.sleep(for:.milliseconds(10))
            guard valid() else { throw GlideError("Screen changed.") }
        }
        try Task.checkCancellation()
        guard valid() else { throw GlideError("Screen changed.") }
        try await device.command(.keyTap(.character("v"),modifiers:.command))
    }
}
