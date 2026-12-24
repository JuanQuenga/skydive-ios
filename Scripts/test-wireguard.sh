#!/usr/bin/env bash
# Check the Swift relay against boringtun over the loopback interface.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
relay=""
trap '[[ -z "$relay" ]] || kill "$relay" 2>/dev/null || true; rm -rf "$tmp"' EXIT
cp Tests/WireGuardInterop/relay.swift "$tmp/main.swift"
swiftc -swift-version 6 Sources/CellUseTunnel/{Blake2s,WireGuardRelay,WireGuardResponder,LocalPacketRoute,TunnelConfiguration}.swift \
  "$tmp/main.swift" -o "$tmp/relay"
cargo build --quiet --release --locked --manifest-path Tests/WireGuardInterop/Cargo.toml --target-dir .build/wireguard-interop
"$tmp/relay" > "$tmp/keys" &
relay=$!
for _ in {1..50}; do [[ -s "$tmp/keys" ]] && break; sleep 0.1; done
sleep 0.3
read -r client peer < "$tmp/keys"
.build/wireguard-interop/release/wireguard-interop "$client" "$peer" "$relay"
