//! The effort a session or one of its subagents thinks with. Claude Code's stream does not say it; the
//! assistant entries of its session files do, so the broker looks at the end of the one a line of the
//! stream was written to (read only, on the event: nothing polls).

use std::fs;
use std::io::Read;
use std::io::Seek;
use std::io::SeekFrom;
use std::path::Path;
use std::path::PathBuf;

use serde_json::Value;

use super::safe;

/// The most of a session file's end that is read: an entry of a request can be over 100 kB.
const TAIL_MAX: u64 = 256 * 1024;
const META_MAX: u64 = 16 * 1024;

/// Ids come from the stream and become file names.
fn plain(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// The file of the session `session` under `projects`, or with `agent` (the id of the call that
/// started it) that subagent's, which its `.meta.json` names.
fn file(
    projects: &Path,
    session: &str,
    agent: Option<&str>,
) -> Option<PathBuf> {
    if !plain(session) {
        return None;
    }
    let dirs = fs::read_dir(projects)
        .into_iter()
        .flatten()
        .flatten()
        .map(|d| d.path());
    let Some(agent) = agent else {
        return dirs
            .map(|d| d.join(format!("{session}.jsonl")))
            .find(|f| f.is_file());
    };
    dirs.map(|d| d.join(session).join("subagents"))
        .flat_map(|d| fs::read_dir(d).into_iter().flatten().flatten())
        .map(|e| e.path())
        .filter(|p| p.to_string_lossy().ends_with(".meta.json"))
        .find(|p| {
            let meta = safe::read_bounded(p, META_MAX).unwrap_or_default();
            serde_json::from_slice::<Value>(&meta).is_ok_and(|m| m["toolUseId"] == agent)
        })
        .map(|p| PathBuf::from(p.to_string_lossy().replace(".meta.json", ".jsonl")))
}

/// The effort of the newest assistant entry of the file that says one.
pub fn read(
    projects: &Path,
    session: &str,
    agent: Option<&str>,
) -> Option<String> {
    let mut open = safe::open_read(&file(projects, session, agent)?).ok()?;
    let len = open.metadata().ok()?.len();
    open.seek(SeekFrom::Start(len.saturating_sub(TAIL_MAX)))
        .ok()?;
    let mut tail = Vec::new();
    open.take(TAIL_MAX).read_to_end(&mut tail).ok()?;
    tail.split(|b| *b == b'\n')
        .rev()
        .filter_map(|l| serde_json::from_slice::<Value>(l).ok())
        .find_map(|e| {
            let effort = e["effort"].as_str().filter(|_| e["type"] == "assistant")?;
            Some(effort.to_owned())
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_effort_is_that_of_the_newest_assistant_entry_of_the_session_or_of_the_agents_file() {
        let projects = safe::tests::scratch("effort");
        let subagents = projects.join("p/s-1/subagents");
        fs::create_dir_all(&subagents).unwrap();
        let entry = |effort: &str| format!("{{\"type\":\"assistant\",\"effort\":\"{effort}\"}}\n");
        let session = entry("high")
            + &entry("low")
            + "{\"type\":\"api-request\",\"effort\":\"max\"}\n{\"type\":\"ass";
        fs::write(projects.join("p/s-1.jsonl"), session).unwrap();
        fs::write(
            subagents.join("agent-a.meta.json"),
            r#"{"toolUseId":"toolu_1"}"#,
        )
        .unwrap();
        fs::write(subagents.join("agent-a.jsonl"), entry("xhigh")).unwrap();
        assert_eq!(read(&projects, "s-1", None).as_deref(), Some("low"));
        assert_eq!(
            read(&projects, "s-1", Some("toolu_1")).as_deref(),
            Some("xhigh")
        );
        assert_eq!(read(&projects, "s-1", Some("toolu_2")), None);
        assert_eq!(read(&projects, "../p/s-1", None), None);
        let _ = fs::remove_dir_all(&projects);
    }
}
