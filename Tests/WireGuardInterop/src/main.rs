//! Drives the Swift relay with boringtun as the WireGuard client.
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};
use std::net::UdpSocket;
use std::process::Command;
use std::thread::sleep;
use std::time::Duration;

const PEER: [u8; 4] = [10, 7, 0, 1];
const CLIENT: [u8; 4] = [10, 7, 1, 1];

struct Client {
    tunnel: Tunn,
    socket: UdpSocket,
}

impl Client {
    fn new(private: [u8; 32], relay: [u8; 32]) -> Self {
        let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
        socket.connect("127.0.0.1:51999").unwrap();
        socket.set_read_timeout(Some(Duration::from_millis(500))).unwrap();
        let (private, relay) = (StaticSecret::from(private), PublicKey::from(relay));
        Client { tunnel: Tunn::new(private, relay, None, None, 1, None).unwrap(), socket }
    }

    /// Returns the initiation and whether the relay completed the handshake.
    fn handshake(&mut self) -> (Vec<u8>, bool) {
        let (mut out, mut input) = ([0; 2048], [0; 2048]);
        let TunnResult::WriteToNetwork(message) = self.tunnel.format_handshake_initiation(&mut out, true) else {
            panic!("no initiation")
        };
        let initiation = message.to_vec();
        self.socket.send(&initiation).unwrap();
        let Ok(count) = self.socket.recv(&mut input) else { return (initiation, false) };
        let done = match self.tunnel.decapsulate(None, &input[..count], &mut out) {
            TunnResult::WriteToNetwork(keepalive) => self.socket.send(keepalive).is_ok(),
            TunnResult::Done => true,
            _ => false,
        };
        (initiation, done)
    }

    fn send(&mut self, packet: &[u8]) -> Vec<u8> {
        let mut out = [0; 4096];
        let TunnResult::WriteToNetwork(message) = self.tunnel.encapsulate(packet, &mut out) else {
            panic!("no session")
        };
        self.socket.send(message).unwrap();
        message.to_vec()
    }

    fn receive(&mut self) -> Option<Vec<u8>> {
        let (mut out, mut input) = ([0; 4096], [0; 4096]);
        let count = self.socket.recv(&mut input).ok()?;
        match self.tunnel.decapsulate(None, &input[..count], &mut out) {
            TunnResult::WriteToTunnelV4(packet, _) => Some(packet.to_vec()),
            _ => None,
        }
    }

    fn echo(&mut self, packet: &[u8]) -> Option<Vec<u8>> {
        self.send(packet);
        self.receive()
    }
}

fn key(text: &str) -> [u8; 32] {
    base64::decode(text).unwrap().try_into().unwrap()
}

fn packet(size: usize, protocol: u8, source: [u8; 4], destination: [u8; 4]) -> Vec<u8> {
    let mut bytes: Vec<u8> = (0..size).map(|index| (index * 7) as u8).collect();
    bytes[..12].copy_from_slice(&[0x45, 0, (size >> 8) as u8, size as u8, 0, 0, 0, 0, 64, protocol, 0, 0]);
    bytes[12..16].copy_from_slice(&source);
    bytes[16..20].copy_from_slice(&destination);
    bytes
}

fn check(name: &str, passed: bool) {
    println!("{} {name}", if passed { "ok  " } else { "FAIL" });
    if !passed {
        std::process::exit(1);
    }
}

fn main() {
    let arguments: Vec<String> = std::env::args().collect();
    let (private, relay) = (key(&arguments[1]), key(&arguments[2]));

    check("unknown client key is refused", !Client::new([7; 32], relay).handshake().1);

    let mut client = Client::new(private, relay);
    let (initiation, done) = client.handshake();
    check("handshake completes", done);
    client.socket.send(&initiation).unwrap();
    check("replayed initiation is refused", client.receive().is_none());

    let reflected = [20, 21, 40, 60, 576, 1279, 1280, 1420].iter().all(|&size| {
        [6, 17].iter().all(|&protocol| {
            client.echo(&packet(size, protocol, CLIENT, PEER)) == Some(packet(size, protocol, PEER, CLIENT))
        })
    });
    check("TCP and UDP packets are reflected intact", reflected);
    check("other destinations are dropped", client.echo(&packet(60, 6, CLIENT, [8, 8, 8, 8])).is_none());

    let probe = packet(60, 6, CLIENT, PEER);
    let mut message = client.send(&probe);
    client.receive();
    client.socket.send(&message).unwrap();
    check("replayed packet is refused", client.receive().is_none());
    message[8] = 200; // An unused counter, so only authentication can reject it.
    client.socket.send(&message).unwrap();
    check("altered packet is refused", client.receive().is_none());

    sleep(Duration::from_millis(1100));
    check("rekey keeps traffic flowing", client.handshake().1 && client.echo(&probe).is_some());

    Command::new("kill").args(["-USR1", &arguments[3]]).status().unwrap();
    sleep(Duration::from_millis(300));
    check("session survives a reopened socket", (0..2).any(|_| client.echo(&probe).is_some()));

    let mut delivered = 0;
    for _ in 0..500 {
        for _ in 0..32 {
            client.send(&packet(1280, 6, CLIENT, PEER));
        }
        delivered += (0..32).filter(|_| client.receive().is_some()).count();
    }
    check("16000 packets arrive without loss", delivered == 16000);
}
