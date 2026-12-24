import Foundation

// Hosts the relay for the interop test. Prints the client private key and the
// relay public key. SIGUSR1 reopens the socket, as after an app suspension.
let keys = WireGuardKeys()
print(keys.client.rawRepresentation.base64EncodedString(),
      keys.relay.publicKey.rawRepresentation.base64EncodedString())
fflush(stdout)
let relay = WireGuardRelay(keys: keys, port: 51999)
relay.restart()
signal(SIGUSR1, SIG_IGN)
let reopen = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
reopen.setEventHandler { relay.restart() }
reopen.resume()
dispatchMain()
