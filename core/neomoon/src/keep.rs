//! Keep the wanted sessions running: `serve` starts one that has no run, after a reboot too. The
//! end of a run wakes it (its unit writes to `ended`), so nothing is asked again and again.
//!
//! What is here in memory only spares questions and paces the starts. Another version begins
//! without it and asks once for each session.

use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::Path;
use std::time::Duration;
use std::time::Instant;

use anyhow::Result;
use serde_json::Value;
use serde_json::json;

use crate::ENDED;
use crate::Store;
use crate::start::Unit;
use crate::start::unit_state;
use crate::tell;

/// A run that ends sooner than this after its start counts as failed.
const LONG: Duration = Duration::from_secs(600);
const FIRST_PAUSE: Duration = Duration::from_secs(5);
const LONGEST_PAUSE: Duration = Duration::from_secs(300);
/// Until a unit that is ending has ended, or another program has started one.
const SOON: Duration = Duration::from_secs(1);
/// So many failures in a row are told of, once.
const TELL: u32 = 3;

#[derive(Default)]
struct Seen {
    alive: bool,
    /// It has no run and needs none until something is said to it.
    rests: bool,
    /// The length of `ended` when it was seen alive.
    ended: u64,
    /// Since when it is known to live, until its end is seen.
    since: Option<Instant>,
    /// Whether that run was started here: only such a one can fail.
    ours: bool,
    /// When to look again at one that is not alive.
    again: Option<Instant>,
    /// Starts in a row that failed or did not last.
    failed: u32,
    why: String,
}

impl Seen {
    fn fail(
        &mut self,
        id: &str,
        why: String,
    ) {
        self.failed += 1;
        let pause = FIRST_PAUSE * 2u32.pow((self.failed - 1).min(6));
        let pause = pause.min(LONGEST_PAUSE);
        self.again = Some(Instant::now() + pause);
        self.why = why;
        eprintln!("{id}: {}; again in {} s", self.why, pause.as_secs());
    }

    /// Its run has ended: why that is a failure, if it is one. A run that lasted, whoever started
    /// it, ends the failures before it.
    fn gone(&mut self) -> Option<Duration> {
        let lived = self.since.take()?.elapsed();
        if lived >= LONG {
            self.failed = 0;
            return None;
        }
        self.ours.then_some(lived)
    }

    fn look(
        &mut self,
        store: &mut Store,
        id: &str,
        spec: &Path,
    ) -> Result<()> {
        // read before the unit is asked: an end after this makes it longer
        let ended = fs::metadata(store.session_dir(id).join(ENDED)).map_or(0, |m| m.len());
        // it may still be ending
        if store.rests(id)? {
            *self = Seen {
                ended,
                rests: true,
                ..Seen::default()
            };
            return Ok(());
        }
        self.rests = false;
        if self.alive && self.ended == ended {
            return Ok(());
        }
        if !self.alive && self.again.is_some_and(|at| at > Instant::now()) {
            return Ok(());
        }
        self.alive = false;
        self.again = None;
        let unit = unit_state(&store.unit_name(id)?)?;
        if unit != Unit::Alive {
            store.run_over(id)?;
        }
        match unit {
            Unit::Alive => {
                // another run than the last one known: started by hand, or before this program
                self.gone();
                self.alive = true;
                self.since = Some(Instant::now());
                self.ours = false;
            }
            Unit::Ending => self.again = Some(Instant::now() + SOON),
            Unit::Gone => {
                if let Some(lived) = self.gone() {
                    let what = if store.is_program(id)? {
                        "the program"
                    } else {
                        "claude"
                    };
                    self.fail(id, format!("{what} ended after {} s", lived.as_secs()));
                    return Ok(());
                }
                if store.start_wanted(id, spec)? {
                    self.alive = true;
                    self.since = Some(Instant::now());
                    self.ours = true;
                } else {
                    self.again = Some(Instant::now() + SOON);
                }
            }
        }
        self.ended = ended;
        Ok(())
    }

    /// Its failures are over once a run has lasted.
    fn trouble(&self) -> Option<&str> {
        let lasts = self.alive && self.since.is_some_and(|at| at.elapsed() >= LONG);
        (self.failed > 0 && !lasts).then_some(&self.why)
    }
}

#[derive(Default)]
pub(crate) struct Keeper(BTreeMap<String, Seen>);

impl Keeper {
    /// Start what is wanted and has no run.
    pub(crate) fn look(
        &mut self,
        store: &mut Store,
    ) -> Result<()> {
        let wanted = store.wanted()?;
        self.0.retain(|id, _| wanted.contains_key(id));
        for (id, spec) in &wanted {
            let seen = self.0.entry(id.clone()).or_default();
            let before = seen.failed;
            if let Err(e) = seen.look(store, id, spec) {
                seen.fail(id, format!("{e:#}"));
            }
            if before < TELL && seen.failed == TELL {
                let to = env::var("NEOMOON_TELL").ok();
                let text = format!(
                    "Neomoon: session {id} failed {TELL} times in a row, the last: {}. It is tried \
                     again with pauses of up to {} min; `neomoon stop {} {id}` ends that.",
                    seen.why,
                    LONGEST_PAUSE.as_secs() / 60,
                    store.dir.display(),
                );
                // nothing is said to a session about itself
                tell(
                    &store.dir,
                    to.as_deref().filter(|to| to != id),
                    "keeper",
                    &text,
                );
            }
        }
        Ok(())
    }

    /// Whether it cannot be kept running.
    pub(crate) fn is_failing(
        &self,
        id: &str,
    ) -> bool {
        self.0.get(id).is_some_and(|s| s.trouble().is_some())
    }

    /// How long until the next look is due, if one is.
    pub(crate) fn due(&self) -> Option<Duration> {
        let next = self
            .0
            .values()
            .filter(|s| !s.alive)
            .filter_map(|s| s.again)
            .min()?;
        // one that is overdue could not be looked at: no faster than this
        let left = next.saturating_duration_since(Instant::now());
        Some(if left.is_zero() { SOON } else { left })
    }

    /// For the health answer. It is no check: a session that ends by its own fault must not have a
    /// good generation taken back.
    pub(crate) fn report(&self) -> Value {
        self.0
            .iter()
            .map(|(id, s)| {
                let seen = json!({"alive": s.alive, "rests": s.rests, "failed": s.failed, "reason": s.trouble()});
                (id.clone(), seen)
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_run_that_lasted_ends_the_failures_whoever_started_it() {
        let after = |ours, lived| {
            let mut seen = Seen {
                failed: 2,
                since: Some(Instant::now().checked_sub(lived).unwrap()),
                ours,
                ..Seen::default()
            };
            (seen.gone().is_some(), seen.failed)
        };
        let short = Duration::from_millis(1);
        assert_eq!(after(true, LONG), (false, 0));
        assert_eq!(after(false, LONG), (false, 0));
        assert_eq!(after(true, short), (true, 2));
        assert_eq!(after(false, short), (false, 2));
    }
}
