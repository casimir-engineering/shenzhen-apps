//! TLS for a pipe (ADR 0028 § 2, "Identity stays above"): each helper run makes one self-signed Ed25519 certificate,
//! no WebPKI roots are loaded and no name is checked. On a LAN the peer's certificate is taken as it comes, as TCP has
//! none; the Noise session above authenticates the friend. Online (stage 2b) both sides pin the SHA-256 fingerprint
//! the authenticated signalling carried: the client the server's certificate, the server the client's (which the
//! client presents), so nobody else can take either end of the connection.

use std::sync::Arc;

use ring::rand::SystemRandom;
use ring::signature::{Ed25519KeyPair, KeyPair};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{CryptoProvider, WebPkiSupportedAlgorithms};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::{CertificateError, DigitallySignedStruct, Error, SignatureScheme};

/// The one application protocol: Friends sessions, version 1.
pub const ALPN: &[u8] = b"szf/1";

/// A SHA-256 fingerprint of a certificate's DER.
pub type Fingerprint = [u8; 32];

/// This run's certificate and its key.
pub(crate) struct Identity {
    pub certificate: CertificateDer<'static>,
    key: Vec<u8>,
    pub fingerprint: Fingerprint,
}

impl std::fmt::Debug for Identity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Identity").field("fingerprint", &self.fingerprint).finish_non_exhaustive()
    }
}

pub fn fingerprint(der: &[u8]) -> Fingerprint {
    let digest = ring::digest::digest(&ring::digest::SHA256, der);
    digest.as_ref().try_into().expect("SHA-256 is 32 bytes")
}

/// A DER element: tag, definite length, contents.
fn der(tag: u8, contents: &[u8]) -> Vec<u8> {
    let mut out = vec![tag];
    let length = contents.len();
    if length < 0x80 {
        out.push(length as u8);
    } else {
        let bytes: Vec<u8> = length.to_be_bytes().into_iter().skip_while(|b| *b == 0).collect();
        out.push(0x80 | bytes.len() as u8);
        out.extend(bytes);
    }
    out.extend_from_slice(contents);
    out
}

const SEQUENCE: u8 = 0x30;
/// AlgorithmIdentifier for Ed25519 (RFC 8410): the OID 1.3.101.112, no parameters.
const ED25519: &[u8] = &[0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70];

impl Identity {
    /// A fresh key and an X.509 v3 certificate for it, signed by itself: CN "szf", valid 2025 to 2049, no extensions.
    pub fn generate() -> Result<Self, Error> {
        let random = SystemRandom::new();
        let pkcs8 = Ed25519KeyPair::generate_pkcs8(&random).map_err(|_| Error::General("key generation".into()))?;
        let pair = Ed25519KeyPair::from_pkcs8(pkcs8.as_ref()).map_err(|_| Error::General("key".into()))?;
        let mut serial = [0u8; 8];
        ring::rand::SecureRandom::fill(&random, &mut serial).map_err(|_| Error::General("random".into()))?;
        serial[0] = (serial[0] & 0x7f) | 0x01; // positive, minimal
        let name = der(
            SEQUENCE,
            &der(0x31, &der(SEQUENCE, &[&[0x06, 0x03, 0x55, 0x04, 0x03][..], &der(0x0c, b"szf")].concat())),
        );
        let validity = der(SEQUENCE, &[der(0x17, b"250101000000Z"), der(0x17, b"491231235959Z")].concat());
        let mut key_bits = vec![0u8];
        key_bits.extend_from_slice(pair.public_key().as_ref());
        let spki = der(SEQUENCE, &[ED25519, &der(0x03, &key_bits)].concat());
        let tbs = der(
            SEQUENCE,
            &[&[0xa0, 0x03, 0x02, 0x01, 0x02][..], &der(0x02, &serial), ED25519, &name, &validity, &name, &spki]
                .concat(),
        );
        let mut signature = vec![0u8];
        signature.extend_from_slice(pair.sign(&tbs).as_ref());
        let certificate = der(SEQUENCE, &[&tbs[..], ED25519, &der(0x03, &signature)].concat());
        Ok(Self {
            fingerprint: fingerprint(&certificate),
            certificate: CertificateDer::from(certificate),
            key: pkcs8.as_ref().to_vec(),
        })
    }

    fn key(&self) -> PrivateKeyDer<'static> {
        PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(self.key.clone()))
    }
}

impl Drop for Identity {
    fn drop(&mut self) {
        self.key.iter_mut().for_each(|b| *b = 0);
    }
}

/// Only what these connections use, so a phone links nothing else of ring's (ADR 0015 § 12's size): TLS 1.3 with
/// AES-128-GCM (QUIC's Initial packets need it) or ChaCha20-Poly1305, X25519, and Ed25519 certificates.
fn provider() -> Arc<CryptoProvider> {
    use rustls::crypto::ring as ring_provider;
    Arc::new(CryptoProvider {
        cipher_suites: vec![
            ring_provider::cipher_suite::TLS13_AES_128_GCM_SHA256,
            ring_provider::cipher_suite::TLS13_CHACHA20_POLY1305_SHA256,
        ],
        kx_groups: vec![ring_provider::kx_group::X25519],
        signature_verification_algorithms: ED25519_ONLY,
        secure_random: ring_provider::default_provider().secure_random,
        key_provider: &Ed25519Keys,
    })
}

static ED25519_ONLY: WebPkiSupportedAlgorithms = WebPkiSupportedAlgorithms {
    all: &[webpki::ring::ED25519],
    mapping: &[(SignatureScheme::ED25519, &[webpki::ring::ED25519])],
};

/// Loads this run's Ed25519 key, and no other kind.
#[derive(Debug)]
struct Ed25519Keys;

impl rustls::crypto::KeyProvider for Ed25519Keys {
    fn load_private_key(&self, key: PrivateKeyDer<'static>) -> Result<Arc<dyn rustls::sign::SigningKey>, Error> {
        match key {
            PrivateKeyDer::Pkcs8(pkcs8) => rustls::crypto::ring::sign::any_eddsa_type(&pkcs8),
            _ => Err(Error::General("an Ed25519 key only".into())),
        }
    }
}

/// Takes the server's certificate as it comes, or only the one whose fingerprint is pinned; the handshake's signature
/// is still checked against the certificate's key, so a pinned fingerprint means the peer holds that key.
#[derive(Debug)]
struct PeerCertificate {
    pin: Option<Fingerprint>,
    algorithms: WebPkiSupportedAlgorithms,
}

impl ServerCertVerifier for PeerCertificate {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, Error> {
        match self.pin {
            Some(pin) if fingerprint(end_entity) != pin => {
                Err(Error::InvalidCertificate(CertificateError::ApplicationVerificationFailure))
            }
            _ => Ok(ServerCertVerified::assertion()),
        }
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        // QUIC is TLS 1.3 only.
        Err(Error::PeerIncompatible(rustls::PeerIncompatible::Tls12NotOffered))
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.algorithms.supported_schemes()
    }
}

/// `own`: this run's certificate, presented to an online server that pins it; `None` presents none (a LAN).
pub(crate) fn client_crypto(pin: Option<Fingerprint>, own: Option<&Identity>) -> Result<rustls::ClientConfig, Error> {
    let provider = provider();
    let verifier = PeerCertificate { pin, algorithms: provider.signature_verification_algorithms };
    let builder = rustls::ClientConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier));
    let mut config = match own {
        Some(identity) => builder.with_client_auth_cert(vec![identity.certificate.clone()], identity.key())?,
        None => builder.with_no_client_auth(),
    };
    config.alpn_protocols = vec![ALPN.to_vec()];
    Ok(config)
}

/// Online: only a client presenting the certificate whose fingerprint is pinned, its handshake signature checked
/// against that certificate's key.
#[derive(Debug)]
struct PinnedClient {
    pin: Fingerprint,
    algorithms: WebPkiSupportedAlgorithms,
}

impl rustls::server::danger::ClientCertVerifier for PinnedClient {
    fn root_hint_subjects(&self) -> &[rustls::DistinguishedName] {
        &[]
    }

    fn verify_client_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _now: UnixTime,
    ) -> Result<rustls::server::danger::ClientCertVerified, Error> {
        if fingerprint(end_entity) != self.pin {
            return Err(Error::InvalidCertificate(CertificateError::ApplicationVerificationFailure));
        }
        Ok(rustls::server::danger::ClientCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        Err(Error::PeerIncompatible(rustls::PeerIncompatible::Tls12NotOffered))
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.algorithms.supported_schemes()
    }
}

/// An online server's: this run's certificate, and only the client whose certificate the signalling pinned.
pub(crate) fn server_crypto_pinned(identity: &Identity, client: Fingerprint) -> Result<rustls::ServerConfig, Error> {
    let provider = provider();
    let verifier = PinnedClient { pin: client, algorithms: provider.signature_verification_algorithms };
    let mut config = rustls::ServerConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_client_cert_verifier(Arc::new(verifier))
        .with_single_cert(vec![identity.certificate.clone()], identity.key())?;
    config.alpn_protocols = vec![ALPN.to_vec()];
    Ok(config)
}

pub(crate) fn server_crypto(identity: &Identity) -> Result<rustls::ServerConfig, Error> {
    let mut config = rustls::ServerConfig::builder_with_provider(provider())
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_no_client_auth()
        .with_single_cert(vec![identity.certificate.clone()], identity.key())?;
    config.alpn_protocols = vec![ALPN.to_vec()];
    Ok(config)
}
