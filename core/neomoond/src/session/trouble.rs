//! What keeps a session from the API: the document's `trouble` field.

use serde::Deserialize;
use serde::Serialize;

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    /// The API's name does not resolve.
    Dns,
    /// It resolves, and no connection to it comes up.
    Route,
    /// The API is reached and does not serve (5xx, 529).
    Api,
    Limit,
    Auth,
    #[default]
    Other,
}

impl Kind {
    pub fn of_status(status: u16) -> Kind {
        match status {
            401 | 403 => Kind::Auth,
            429 => Kind::Limit,
            500..=599 => Kind::Api,
            _ => Kind::Other,
        }
    }
}

/// One trouble, from its first failure to the next answer of the API.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Trouble {
    pub kind: Kind,
    /// The HTTP status; absent when there was no HTTP answer.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub status: Option<u16>,
    pub since: f64,
    pub attempt: u64,
    pub max: u64,
    /// When claude tries again; absent once the turn gave up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next: Option<f64>,
    /// When the turn gave up; absent while claude still retries.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ended: Option<f64>,
    /// How often the broker has sent the session on again by itself.
    pub sends: u32,
}
