//! STUN and TURN messages for QUIC paths (RFC 8489, RFC 8656): Binding for a path's server-reflexive candidate, a
//! punch (a Binding indication, which every receiver drops), and TURN's Allocate, ChannelBind and Refresh under the
//! long-term credentials the host hands out per sid. Only what a client sends and reads; strict about what it reads
//! (whole messages, attributes inside, MESSAGE-INTEGRITY checked on every success that matters).

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};

use hmac::{Hmac, Mac};
use sha1::Sha1;

pub const BINDING_REQUEST: u16 = 0x0001;
pub const BINDING_SUCCESS: u16 = 0x0101;
pub const BINDING_INDICATION: u16 = 0x0011;
pub const ALLOCATE: u16 = 0x0003;
pub const REFRESH: u16 = 0x0004;
pub const CHANNEL_BIND: u16 = 0x0009;
const SUCCESS: u16 = 0x0100;
const ERROR: u16 = 0x0110;
const CLASS_MASK: u16 = 0x0110;

const MAGIC_COOKIE: u32 = 0x2112_a442;
const HEADER: usize = 20;

const ATTR_USERNAME: u16 = 0x0006;
const ATTR_MESSAGE_INTEGRITY: u16 = 0x0008;
const ATTR_ERROR_CODE: u16 = 0x0009;
const ATTR_CHANNEL_NUMBER: u16 = 0x000c;
const ATTR_LIFETIME: u16 = 0x000d;
const ATTR_XOR_PEER_ADDRESS: u16 = 0x0012;
const ATTR_REALM: u16 = 0x0014;
const ATTR_NONCE: u16 = 0x0015;
const ATTR_XOR_RELAYED_ADDRESS: u16 = 0x0016;
const ATTR_REQUESTED_TRANSPORT: u16 = 0x0019;
const ATTR_XOR_MAPPED_ADDRESS: u16 = 0x0020;
const UDP: u8 = 17;

pub type Transaction = [u8; 12];

pub fn transaction() -> Transaction {
    let mut t = [0u8; 12];
    szfriends_crypto::random_bytes(&mut t);
    t
}

/// A message being built: header, attributes, then MESSAGE-INTEGRITY when keyed.
struct Builder(Vec<u8>);

impl Builder {
    fn new(kind: u16, transaction: &Transaction) -> Self {
        let mut out = Vec::with_capacity(160);
        out.extend_from_slice(&kind.to_be_bytes());
        out.extend_from_slice(&[0, 0]);
        out.extend_from_slice(&MAGIC_COOKIE.to_be_bytes());
        out.extend_from_slice(transaction);
        Self(out)
    }

    fn attribute(mut self, kind: u16, value: &[u8]) -> Self {
        self.0.extend_from_slice(&kind.to_be_bytes());
        self.0.extend_from_slice(&(value.len() as u16).to_be_bytes());
        self.0.extend_from_slice(value);
        self.0.resize(self.0.len() + (4 - value.len() % 4) % 4, 0);
        self
    }

    fn address(self, kind: u16, address: SocketAddr) -> Self {
        let value = xor_address(address, &self.0[4..HEADER]);
        self.attribute(kind, &value)
    }

    fn finish(mut self, credentials: Option<&Credentials>) -> Vec<u8> {
        if let Some(credentials) = credentials {
            let mut with = Self(std::mem::take(&mut self.0))
                .attribute(ATTR_USERNAME, credentials.username.as_bytes())
                .attribute(ATTR_REALM, credentials.realm.as_bytes())
                .attribute(ATTR_NONCE, credentials.nonce.as_bytes());
            let offset = with.0.len();
            let mac = integrity(&with.0, offset, &credentials.key);
            with = with.attribute(ATTR_MESSAGE_INTEGRITY, &mac);
            self.0 = with.0;
        }
        let length = (self.0.len() - HEADER) as u16;
        self.0[2..4].copy_from_slice(&length.to_be_bytes());
        self.0
    }
}

/// XOR-MAPPED-ADDRESS's encoding (RFC 8489 § 14.2) of `address`, `xor` being the header's cookie and transaction.
fn xor_address(address: SocketAddr, xor: &[u8]) -> Vec<u8> {
    let mut value = vec![0u8, 0];
    value.extend_from_slice(&(address.port() ^ (MAGIC_COOKIE >> 16) as u16).to_be_bytes());
    match address.ip() {
        IpAddr::V4(v4) => {
            value[1] = 1;
            value.extend(v4.octets().iter().zip(xor).map(|(a, b)| a ^ b));
        }
        IpAddr::V6(v6) => {
            value[1] = 2;
            value.extend(v6.octets().iter().zip(xor).map(|(a, b)| a ^ b));
        }
    }
    value
}

fn parse_xor_address(value: &[u8], xor: &[u8]) -> Option<SocketAddr> {
    if value.len() < 4 {
        return None;
    }
    let port = u16::from_be_bytes([value[2], value[3]]) ^ (MAGIC_COOKIE >> 16) as u16;
    match (value[1], value.len()) {
        (1, 8) => {
            let raw: [u8; 4] = std::array::from_fn(|i| value[4 + i] ^ xor[i]);
            Some(SocketAddr::new(IpAddr::V4(Ipv4Addr::from(raw)), port))
        }
        (2, 20) => {
            let raw: [u8; 16] = std::array::from_fn(|i| value[4 + i] ^ xor[i]);
            Some(SocketAddr::new(IpAddr::V6(Ipv6Addr::from(raw)), port))
        }
        _ => None,
    }
}

/// HMAC-SHA1 over the message up to `offset`, its length counting the MESSAGE-INTEGRITY attribute.
fn integrity(bytes: &[u8], offset: usize, key: &[u8]) -> [u8; 20] {
    let mut header = [0u8; HEADER];
    header.copy_from_slice(&bytes[..HEADER]);
    header[2..4].copy_from_slice(&((offset - HEADER + 24) as u16).to_be_bytes());
    let mut mac = <Hmac<Sha1> as Mac>::new_from_slice(key).expect("any key length");
    mac.update(&header);
    mac.update(&bytes[HEADER..offset]);
    mac.finalize().into_bytes().into()
}

/// TURN's long-term credentials (RFC 8489 § 9.2): the host's username and password, the server's realm and nonce.
#[derive(Clone)]
pub struct Credentials {
    pub username: String,
    pub realm: String,
    pub nonce: String,
    key: [u8; 16],
}

impl std::fmt::Debug for Credentials {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Credentials")
    }
}

impl Credentials {
    pub fn new(username: &str, password: &str, realm: &str, nonce: &str) -> Self {
        let key = super::md5::digest(format!("{username}:{realm}:{password}").as_bytes());
        Self { username: username.to_owned(), realm: realm.to_owned(), nonce: nonce.to_owned(), key }
    }
}

pub fn binding_request(transaction: &Transaction) -> Vec<u8> {
    Builder::new(BINDING_REQUEST, transaction).finish(None)
}

/// A punch: a Binding indication, which needs no answer and which every receiver here drops.
pub fn punch() -> Vec<u8> {
    Builder::new(BINDING_INDICATION, &transaction()).finish(None)
}

/// An Allocate request for a UDP relay; unauthenticated first, to learn the realm and nonce.
pub fn allocate(transaction: &Transaction, credentials: Option<&Credentials>) -> Vec<u8> {
    Builder::new(ALLOCATE, transaction).attribute(ATTR_REQUESTED_TRANSPORT, &[UDP, 0, 0, 0]).finish(credentials)
}

/// A Refresh; lifetime 0 releases the allocation.
pub fn refresh(transaction: &Transaction, lifetime: u32, credentials: &Credentials) -> Vec<u8> {
    Builder::new(REFRESH, transaction).attribute(ATTR_LIFETIME, &lifetime.to_be_bytes()).finish(Some(credentials))
}

/// ChannelBind `channel` (0x4000 to 0x4fff) to `peer`; it installs the permission for the peer's address too.
pub fn channel_bind(transaction: &Transaction, channel: u16, peer: SocketAddr, credentials: &Credentials) -> Vec<u8> {
    let mut number = channel.to_be_bytes().to_vec();
    number.extend_from_slice(&[0, 0]);
    Builder::new(CHANNEL_BIND, transaction)
        .attribute(ATTR_CHANNEL_NUMBER, &number)
        .address(ATTR_XOR_PEER_ADDRESS, peer)
        .finish(Some(credentials))
}

/// A parsed answer.
#[derive(Debug, Default)]
pub struct Answer {
    pub kind: u16,
    pub transaction: Transaction,
    pub mapped: Option<SocketAddr>,
    pub relayed: Option<SocketAddr>,
    pub lifetime: Option<u32>,
    pub error: u16,
    pub realm: Option<String>,
    pub nonce: Option<String>,
    integrity: Option<usize>,
}

impl Answer {
    pub fn success(&self) -> bool {
        self.kind & CLASS_MASK == SUCCESS
    }

    pub fn failure(&self) -> bool {
        self.kind & CLASS_MASK == ERROR
    }

    pub fn method(&self) -> u16 {
        self.kind & !CLASS_MASK
    }

    /// Whether MESSAGE-INTEGRITY is there and checks under `credentials`.
    pub fn verified(&self, bytes: &[u8], credentials: &Credentials) -> bool {
        let Some(offset) = self.integrity.filter(|o| o + 24 <= bytes.len()) else { return false };
        let expected = integrity(bytes, offset, &credentials.key);
        expected.iter().zip(&bytes[offset + 4..offset + 24]).fold(0u8, |acc, (a, b)| acc | (a ^ b)) == 0
    }
}

/// One whole response or indication, or `None`.
pub fn parse(bytes: &[u8]) -> Option<Answer> {
    if bytes.len() < HEADER || bytes[0] & 0xc0 != 0 || bytes[4..8] != MAGIC_COOKIE.to_be_bytes() {
        return None;
    }
    let length = usize::from(u16::from_be_bytes([bytes[2], bytes[3]]));
    if length % 4 != 0 || HEADER + length != bytes.len() {
        return None;
    }
    let mut answer = Answer { kind: u16::from_be_bytes([bytes[0], bytes[1]]), ..Answer::default() };
    answer.transaction.copy_from_slice(&bytes[8..HEADER]);
    let xor = &bytes[4..HEADER];
    let mut at = HEADER;
    while at < bytes.len() {
        if bytes.len() - at < 4 {
            return None;
        }
        let kind = u16::from_be_bytes([bytes[at], bytes[at + 1]]);
        let size = usize::from(u16::from_be_bytes([bytes[at + 2], bytes[at + 3]]));
        if (size + 3) & !3 > bytes.len() - at - 4 {
            return None;
        }
        let value = &bytes[at + 4..at + 4 + size];
        if answer.integrity.is_none() {
            let text = || std::str::from_utf8(value).ok().map(str::to_owned);
            match kind {
                ATTR_XOR_MAPPED_ADDRESS if answer.mapped.is_none() => answer.mapped = parse_xor_address(value, xor),
                ATTR_XOR_RELAYED_ADDRESS if answer.relayed.is_none() => answer.relayed = parse_xor_address(value, xor),
                ATTR_LIFETIME if size == 4 && answer.lifetime.is_none() => {
                    answer.lifetime = Some(u32::from_be_bytes([value[0], value[1], value[2], value[3]]))
                }
                ATTR_ERROR_CODE if size >= 4 && answer.error == 0 => {
                    answer.error = u16::from(value[2] & 7) * 100 + u16::from(value[3]);
                }
                ATTR_REALM if answer.realm.is_none() => answer.realm = text(),
                ATTR_NONCE if answer.nonce.is_none() => answer.nonce = text(),
                ATTR_MESSAGE_INTEGRITY if size == 20 => answer.integrity = Some(at),
                _ => {}
            }
        }
        at += 4 + ((size + 3) & !3);
    }
    Some(answer)
}
