#if canImport(CryptoKit)
import CryptoKit
import Foundation

/// Responder side of WireGuard for one known peer. Each packet is decrypted,
/// reflected with its addresses exchanged, and encrypted back to the sender.
/// Deliberately minimal: it never initiates, routes or reaches another host.
struct WireGuardResponder {
    private struct Session {
        let peerIndex: [UInt8]
        let receive: SymmetricKey
        let send: SymmetricKey
        let created: Date
        var counter: UInt64 = 0
        var window = ReplayWindow()
    }

    private static let label = Array("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".utf8)
    private static let identifier = Array("WireGuard v1 zx2c4 Jason@zx2c4.com".utf8)
    private static let macLabel = Array("mac1----".utf8)
    private static let sessionLife: TimeInterval = 180

    private let key: Curve25519.KeyAgreement.PrivateKey
    private let publicKey: [UInt8]
    private let peer: [UInt8]
    private let route: LocalPacketRoute
    private var lastTimestamp: [UInt8] = []
    private var sessions: [UInt32: Session] = [:]

    init(privateKey: Curve25519.KeyAgreement.PrivateKey,
         peer: Curve25519.KeyAgreement.PublicKey, configuration: TunnelConfiguration) {
        key = privateKey
        publicKey = Array(privateKey.publicKey.rawRepresentation)
        self.peer = Array(peer.rawRepresentation)
        route = LocalPacketRoute(configuration: configuration)
    }

    /// Returns the reply datagram, or nil when the message is ignored.
    mutating func handle(_ message: [UInt8], now: Date = Date()) -> [UInt8]? {
        guard message.count >= 32, message[1...3].allSatisfy({ $0 == 0 }) else { return nil }
        switch message[0] {
        case 1: return try? respond(to: message, now: now)
        case 4: return try? relay(message, now: now)
        default: return nil
        }
    }

    private mutating func respond(to m: [UInt8], now: Date) throws -> [UInt8]? {
        guard m.count == 148,
              Blake2s.hash(Array(m[0..<116]), key: Blake2s.hash(Self.macLabel, publicKey), size: 16)
                == Array(m[116..<132]) else { return nil }
        let ephemeral = Array(m[8..<40]), sealedStatic = Array(m[40..<88]), sealedTime = Array(m[88..<116])
        var chain = Blake2s.hash(Self.label)
        var hash = Blake2s.hash(Blake2s.hash(chain, Self.identifier), publicKey)
        chain = Blake2s.kdf(chain, ephemeral, count: 1)[0]
        hash = Blake2s.hash(hash, ephemeral)
        var keys = Blake2s.kdf(chain, try Self.agree(key, ephemeral), count: 2)
        let identity = try Self.open(SymmetricKey(data: keys[1]), 0, sealedStatic, hash)
        guard identity == peer else { return nil }
        hash = Blake2s.hash(hash, sealedStatic)
        keys = Blake2s.kdf(keys[0], try Self.agree(key, peer), count: 2)
        let timestamp = try Self.open(SymmetricKey(data: keys[1]), 0, sealedTime, hash)
        // Strictly increasing TAI64N timestamps reject a replayed initiation.
        guard lastTimestamp.isEmpty || lastTimestamp.lexicographicallyPrecedes(timestamp) else { return nil }
        hash = Blake2s.hash(hash, sealedTime)
        chain = keys[0]

        let own = Curve25519.KeyAgreement.PrivateKey()
        let ownPublic = Array(own.publicKey.rawRepresentation)
        chain = Blake2s.kdf(chain, ownPublic, count: 1)[0]
        hash = Blake2s.hash(hash, ownPublic)
        chain = Blake2s.kdf(chain, try Self.agree(own, ephemeral), count: 1)[0]
        chain = Blake2s.kdf(chain, try Self.agree(own, peer), count: 1)[0]
        keys = Blake2s.kdf(chain, [UInt8](repeating: 0, count: 32), count: 3)
        hash = Blake2s.hash(hash, keys[1])
        let empty = try Self.seal(SymmetricKey(data: keys[2]), 0, [], hash)
        let transport = Blake2s.kdf(keys[0], [], count: 2)

        sessions = sessions.filter { now.timeIntervalSince($0.value.created) < Self.sessionLife }
        // Keep recent sessions so in-flight packets survive a rekey.
        while sessions.count > 2, let oldest = sessions.min(by: { $0.value.created < $1.value.created }) {
            sessions[oldest.key] = nil
        }
        var index = UInt32.random(in: .min ... .max)
        while sessions[index] != nil { index = UInt32.random(in: .min ... .max) }
        let sender = Array(m[4..<8])
        lastTimestamp = timestamp
        sessions[index] = Session(peerIndex: sender, receive: SymmetricKey(data: transport[0]),
                                  send: SymmetricKey(data: transport[1]), created: now)
        var reply: [UInt8] = [2, 0, 0, 0] + Self.bytes(index) + sender + ownPublic + empty
        reply += Blake2s.hash(reply, key: Blake2s.hash(Self.macLabel, peer), size: 16)
        return reply + [UInt8](repeating: 0, count: 16)
    }

    private mutating func relay(_ m: [UInt8], now: Date) throws -> [UInt8]? {
        let index = UInt32(truncatingIfNeeded: Self.integer(m[4..<8])), counter = Self.integer(m[8..<16])
        guard var session = sessions[index],
              now.timeIntervalSince(session.created) < Self.sessionLife,
              session.window.allows(counter) else { return nil }
        let packet = try Self.open(session.receive, counter, Array(m[16...]), [])
        session.window.record(counter)
        defer { sessions[index] = session }
        guard packet.count >= 20 else { return nil } // Empty keepalive.
        let length = Int(packet[2]) << 8 | Int(packet[3])
        guard length <= packet.count, let reflected = route.reflect(Data(packet[0..<length])) else { return nil }
        let padded = Array(reflected) + [UInt8](repeating: 0, count: (16 - reflected.count % 16) % 16)
        let sealed = try Self.seal(session.send, session.counter, padded, [])
        let reply = [4, 0, 0, 0] + session.peerIndex + Self.bytes(session.counter) + sealed
        session.counter += 1
        return reply
    }

    private static func agree(_ key: Curve25519.KeyAgreement.PrivateKey, _ other: [UInt8]) throws -> [UInt8] {
        let secret = try key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: other))
        return secret.withUnsafeBytes { Array($0) }
    }
    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: [0, 0, 0, 0] + bytes(counter))
    }
    private static func open(_ key: SymmetricKey, _ counter: UInt64, _ data: [UInt8], _ aad: [UInt8]) throws -> [UInt8] {
        let box = try ChaChaPoly.SealedBox(nonce: nonce(counter), ciphertext: data.dropLast(16), tag: data.suffix(16))
        return Array(try ChaChaPoly.open(box, using: key, authenticating: aad))
    }
    private static func seal(_ key: SymmetricKey, _ counter: UInt64, _ data: [UInt8], _ aad: [UInt8]) throws -> [UInt8] {
        let box = try ChaChaPoly.seal(data, using: key, nonce: nonce(counter), authenticating: aad)
        return Array(box.ciphertext) + Array(box.tag)
    }
    private static func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
    private static func integer(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}

/// Replay window that tolerates reordering within the last 1024 counters.
struct ReplayWindow {
    private static let size: UInt64 = 1024
    private var next: UInt64 = 0
    private var slots = [UInt64](repeating: .max, count: Int(size))

    func allows(_ counter: UInt64) -> Bool {
        guard counter < .max - Self.size, counter >= next || next - counter <= Self.size else { return false }
        return slots[Int(counter % Self.size)] != counter
    }
    mutating func record(_ counter: UInt64) {
        slots[Int(counter % Self.size)] = counter
        next = max(next, counter + 1)
    }
}
#endif
