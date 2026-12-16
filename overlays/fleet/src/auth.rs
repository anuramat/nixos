//! how a daemon proves which host it is
//!
//! It signs the hub's per-connection nonce, bound to the host's name, with
//! the primary user's ssh key, in the SSHSIG format, which the hub checks
//! against that host's public keys.

use std::collections::HashMap;
use std::path::Path;

use anyhow::Context;
use ssh_key::{HashAlg, LineEnding, PrivateKey, PublicKey, SshSig};

const NAMESPACE: &str = "fleet";

fn message(host: &str, nonce: &str) -> Vec<u8> {
    format!("fleet hello\n{host}\n{nonce}").into_bytes()
}

/// the hello's signature
///
/// # Errors
/// if the key can't sign
pub fn sign(key: &PrivateKey, host: &str, nonce: &str) -> anyhow::Result<String> {
    Ok(key
        .sign(NAMESPACE, HashAlg::Sha512, &message(host, nonce))?
        .to_pem(LineEnding::LF)?)
}

/// whether one of `keys` made `signature` for `host` and `nonce`
#[must_use]
pub fn verify(keys: &[PublicKey], host: &str, nonce: &str, signature: &str) -> bool {
    let Ok(sig) = SshSig::from_pem(signature) else {
        return false;
    };
    keys.iter()
        .any(|k| k.verify(NAMESPACE, &message(host, nonce), &sig).is_ok())
}

/// host -> its public keys
pub type Keys = HashMap<String, Vec<PublicKey>>;

/// the hub's keys file: `{"HOST": ["ssh-ed25519 AAAA... comment", ...]}`
///
/// # Errors
/// if it can't be read or parsed
pub fn load_keys(path: &Path) -> anyhow::Result<Keys> {
    let text =
        std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))?;
    let raw: HashMap<String, Vec<String>> =
        serde_json::from_str(&text).with_context(|| format!("parsing {}", path.display()))?;
    raw.into_iter()
        .map(|(host, keys)| {
            let keys = keys
                .iter()
                .map(|k| {
                    PublicKey::from_openssh(k).with_context(|| format!("a key of {host}: {k}"))
                })
                .collect::<anyhow::Result<_>>()?;
            Ok((host, keys))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use ssh_key::Algorithm;
    use ssh_key::rand_core::OsRng;

    use super::*;

    fn key() -> PrivateKey {
        PrivateKey::random(&mut OsRng, Algorithm::Ed25519).unwrap()
    }

    #[test]
    fn signatures() {
        let (a, b) = (key(), key());
        let a_keys = [a.public_key().clone()];
        let sig = sign(&a, "a", "n1").unwrap();
        let results = [
            // the right key, host and nonce
            verify(&a_keys, "a", "n1", &sig),
            // another nonce: a replay
            verify(&a_keys, "a", "n2", &sig),
            // another host's name
            verify(&a_keys, "b", "n1", &sig),
            // a wrong host's key: b signs, claiming to be a
            verify(&a_keys, "a", "n1", &sign(&b, "a", "n1").unwrap()),
            // garbage
            verify(&a_keys, "a", "n1", "nonsense"),
            // one of several keys
            verify(
                &[b.public_key().clone(), a.public_key().clone()],
                "a",
                "n1",
                &sig,
            ),
        ];
        similar_asserts::assert_eq!(results, [true, false, false, false, false, true]);
    }

    #[test]
    fn keys_file() {
        let a = key();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("keys.json");
        let line = a.public_key().to_openssh().unwrap();
        std::fs::write(&path, serde_json::json!({"a": [line]}).to_string()).unwrap();
        let keys = load_keys(&path).unwrap();
        assert!(verify(&keys["a"], "a", "n", &sign(&a, "a", "n").unwrap()));
        std::fs::write(&path, r#"{"a": ["not a key"]}"#).unwrap();
        assert!(load_keys(&path).is_err());
    }
}
