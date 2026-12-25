//! neomoond: the bus envelope, journal, cursors and claims, and the `msg` door.

pub mod alarms;
pub mod approve;
pub mod ask;
pub mod askd;
pub mod cooldown;
pub mod busy;
pub mod clock;
pub mod claim;
pub mod envelope;
pub mod events;
pub mod journal;
pub mod lease;
pub mod msg;
pub mod presence;
pub mod risk;
pub mod rpc;
pub mod sched;
pub mod schedd;
pub mod schedules;
pub mod session;
pub mod slots;
pub mod stage;
pub mod task;

/// The environment variable `key`, unless it is unset or empty.
pub fn env(key: &str) -> Option<String> {
    std::env::var(key).ok().filter(|v| !v.is_empty())
}
