//! A session's context: it is told once that it is nearly full, asks for its own compaction by the
//! last line of a reply, and is told to go on after it. What is said here is stored together with the
//! place in the journal that gave cause to it, so it is said once.

use anyhow::Result;
use rusqlite::Connection;
use serde_json::Value;

use crate::rest;
use crate::say::NEOMOON;
use crate::say::insert;
use crate::say::insert_content;

/// Tokens at which a session is told. The hard limit is 400k.
const NOTICE_AT: u64 = 300_000;

const GO_ON: &str = "Your context was compacted, as you asked. Go on with the work that is open. \
                     If none is, reply only with the line <!-- status -->";

/// What to keep, when the last line of a reply is `<!-- compact: what to keep -->`.
fn asked(reply: &str) -> Option<&str> {
    let line = reply.trim_end().lines().last()?.trim();
    let keep = line
        .strip_prefix("<!-- compact:")?
        .strip_suffix("-->")?
        .trim();
    (!keep.is_empty()).then_some(keep)
}

/// An answer of claude: how much it had read for it.
pub(crate) fn notice(
    db: &Connection,
    session: &str,
    run: i64,
    event: &Value,
) -> Result<()> {
    let usage = &event["message"]["usage"];
    let tokens: u64 = [
        "input_tokens",
        "cache_read_input_tokens",
        "cache_creation_input_tokens",
    ]
    .iter()
    .filter_map(|key| usage[key].as_u64())
    .sum();
    rest::holds(db, session, tokens)?;
    if tokens < NOTICE_AT
        || db.execute(
            "INSERT OR IGNORE INTO nearly_full (session) VALUES (?1)",
            [session],
        )? == 0
    {
        return Ok(());
    }
    let text = format!(
        "Your context holds {}k tokens. Go on with the job you are at. Once it is finished, never in \
         the middle of it, tidy up what you leave behind, save your state and end your reply with the line \
         <!-- compact: what to keep -->: you are compacted when the turn has ended.",
        tokens / 1000
    );
    insert(db, session, run, NEOMOON, &text, None)?;
    Ok(())
}

/// The end of a turn: a compaction, if the reply asks for one.
pub(crate) fn wish(
    db: &Connection,
    session: &str,
    run: i64,
    event: &Value,
) -> Result<()> {
    let Some(keep) = event["result"].as_str().and_then(asked) else {
        return Ok(());
    };
    let waiting: bool = db.query_row(
        "SELECT EXISTS (SELECT 1 FROM messages
         WHERE session = ?1 AND sender = ?2 AND text LIKE '/compact %' AND state != 'confirmed')",
        (session, NEOMOON),
        |r| r.get(0),
    )?;
    if !waiting {
        let command = format!("/compact {keep}");
        insert_content(db, session, run, NEOMOON, &command, &command, None)?;
    }
    Ok(())
}

/// claude has begun to compact. It need not name the command's uuid, and one that counts as not heard
/// would be said again to the next run, also when the user has cancelled it.
pub(crate) fn begun(
    db: &Connection,
    session: &str,
) -> Result<()> {
    db.execute(
        "UPDATE messages SET state = 'confirmed'
         WHERE session = ?1 AND sender = ?2 AND text LIKE '/compact %' AND state = 'written'",
        (session, NEOMOON),
    )?;
    Ok(())
}

/// The context was compacted. Only now is the session told to go on, so a compaction that was
/// cancelled says nothing. One that claude did by itself is inside a turn, which goes on.
pub(crate) fn done(
    db: &Connection,
    session: &str,
    run: i64,
    event: &Value,
) -> Result<()> {
    begun(db, session)?;
    db.execute("DELETE FROM nearly_full WHERE session = ?1", [session])?;
    if event["compact_metadata"]["trigger"] != "auto" {
        insert(db, session, run, NEOMOON, GO_ON, None)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::asked;

    #[test]
    fn only_the_last_line_asks() {
        assert_eq!(asked("Done.\n\n<!-- compact: step 2 -->\n"), Some("step 2"));
        assert_eq!(asked("<!-- compact: x -->\nand more"), None);
        assert_eq!(asked("<!-- compact:  -->"), None);
    }
}
