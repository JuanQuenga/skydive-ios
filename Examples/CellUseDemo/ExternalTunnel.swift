#if EXTERNAL_TUNNEL
import CellUseTunnel
import Darwin
import Foundation
import NetworkExtension
import PhoneProbeCore
import Security

/// Stands in for the embedded tunnel when a free Apple account signs the app and
/// Network Extensions are unavailable. The WireGuard app provides the local VPN;
/// its only peer is a relay that Skydive hosts on 127.0.0.1. Any other app that
/// reflects packets for the same peer also works.
@MainActor
final class ExternalTunnelController {
    enum Failure: Error { case notActive, keychain }

    private var keys: WireGuardKeys?
    private var relay: WireGuardRelay?

    init() { try? startRelay() }

    private var route: ConnectionRoute? {
        try? ConnectionRoute(mode: .localVPN, peer: TunnelConfiguration.standard.deviceAddress)
    }

    var status: NEVPNStatus {
        guard let route else { return .invalid }
        return VPNRouteCheck.status(for: route) == .tunnel ? .connected : .disconnected
    }

    func connect(displayName: String) async throws {
        try? startRelay()
        // WireGuard retries its handshake about every 5 seconds.
        for _ in 0..<4 {
            try Task.checkCancellation()
            if status == .connected { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard status == .connected, let echo = EchoProbe() else { throw Failure.notActive }
        for _ in 0..<75 {
            echo.send()
            try await Task.sleep(for: .milliseconds(200))
            if echo.received() { return }
        }
        throw Failure.notActive
    }

    /// WireGuard owns the VPN, so there is nothing to stop here.
    func disconnect() {}

    /// Writes the profile to import into WireGuard. It contains a private key.
    func exportConfiguration() throws -> URL {
        try startRelay()
        guard let keys else { throw Failure.keychain }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Skydive.conf")
        try Data(keys.clientConfiguration().utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    private func startRelay() throws {
        if relay == nil {
            let keys = try Self.loadKeys()
            self.keys = keys
            relay = WireGuardRelay(keys: keys)
        }
        relay?.restart()
    }

    private static func loadKeys() throws -> WireGuardKeys {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Skydive") + ".wireguard",
            kSecAttrAccount as String: "keys"]
        var item: CFTypeRef?
        let found = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item)
        if found == errSecSuccess, let data = item as? Data { return try WireGuardKeys(rawRepresentation: data) }
        // Never replace the keys just because the Keychain is locked.
        guard found == errSecItemNotFound else { throw Failure.keychain }
        let keys = WireGuardKeys()
        let added = SecItemAdd(query.merging([
            kSecValueData as String: keys.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure.keychain }
        return keys
    }
}

/// Sends a datagram to the peer from and to the same port. A working tunnel
/// reflects it back to this socket, which checks the whole path.
private final class EchoProbe {
    private let descriptor: Int32

    init?() {
        descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard bind(descriptor, raw, length) == 0, getsockname(descriptor, raw, &length) == 0 else { return false }
                pointer.pointee.sin_addr.s_addr = inet_addr(TunnelConfiguration.standard.deviceAddress)
                return Darwin.connect(descriptor, raw, length) == 0
            }
        }
        // deinit closes the descriptor on failure.
        guard ready, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return nil }
    }

    func send() { _ = Darwin.send(descriptor, [UInt8(0x53)], 1, 0) }
    func received() -> Bool {
        var byte: UInt8 = 0
        return recv(descriptor, &byte, 1, 0) == 1 && byte == 0x53
    }
    deinit { if descriptor >= 0 { close(descriptor) } }
}
#endif
