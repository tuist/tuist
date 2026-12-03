//! What every feature needs to call the server: the transport seam, argument
//! and identifier checks, retry keys, and how a status becomes a result.
//!
//! Features and the mobile client both import these from here, so a feature
//! never depends on the client that orchestrates it. Keep this module free of
//! `crate::` imports: it is the leaf a feature crate would take with it.
use serde_json::Value;
use tuist_oauth::Pkce;
use url::Url;

pub(crate) type Result<T> = std::result::Result<T, &'static str>;

/// Sends authorized requests for the signed-in person. The mobile client
/// implements it with its vault and native host; GPUI with its desktop session.
pub trait Transport {
    /// Sends `body` as JSON with the session's bearer token, and returns the
    /// response status and its parsed JSON body (null when empty or invalid).
    fn send(&mut self, method: &str, url: Url, body: Option<Value>) -> Result<(u64, Value)>;
}

pub(crate) const NOT_FOUND: &str = "Resource not found or server unsupported";
pub(crate) const BUSY: &str = "The thread is busy; try again when it finishes";
const REFUSED: &str = "The server refused the request";

pub(crate) fn successful((status, data): (u64, Value)) -> Result<Value> {
    match status {
        200..=299 => Ok(data),
        400 | 422 => Err(REFUSED),
        401 | 403 => Err("Access denied"),
        404 => Err(NOT_FOUND),
        409 => Err(BUSY),
        _ => Err("Server request failed"),
    }
}

pub(crate) fn text<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v.get(key)
        .and_then(Value::as_str)
        .filter(|v| !v.trim().is_empty())
        .ok_or("Missing required argument")
}

/// A lowercase hyphenated UUID, as the server's installation IDs are.
pub(crate) fn is_uuid(v: &str) -> bool {
    v.len() == 36
        && v.bytes().enumerate().all(|(i, b)| {
            if [8, 13, 18, 23].contains(&i) {
                b == b'-'
            } else {
                b.is_ascii_digit() || (b'a'..=b'f').contains(&b)
            }
        })
}

pub(crate) fn segment(v: &str) -> bool {
    !v.is_empty()
        && v != "."
        && v != ".."
        && v.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
}

/// A random version 4 UUID, which the server requires for idempotency keys.
pub(crate) fn new_request_id() -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    const HEX: &[u8] = b"0123456789abcdef";
    // Each base64url character of the verifier carries six random bits; keep four.
    let mut digits: Vec<u8> = Pkce::generate()
        .verifier
        .bytes()
        .take(32)
        .map(|b| ALPHABET.iter().position(|a| *a == b).unwrap_or(0) as u8 & 15)
        .collect();
    digits[12] = 4;
    digits[16] = 8 | (digits[16] & 3);
    let hex: String = digits.iter().map(|d| HEX[*d as usize] as char).collect();
    format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..32]
    )
}
