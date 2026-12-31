//! `neomoond sched add|del|list|show|enable|disable|fire`: the persistent schedules, the table the
//! scheduler fires (`~/claude/.services/sched/schedules.json`; `CLAUDE_SCHED_DIR` is another
//! directory, `SCHEDULER_TABLE` another file). Every change is made under a lock and written whole;
//! the scheduler and its page, which may be in another sandbox, go by the file's time.

use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::time::Duration;
use std::time::Instant;

use serde::Deserialize;
use serde::Serialize;
use serde_json::Value;
use serde_json::json;

use crate::sched::Cron;

#[derive(clap::ValueEnum, Clone, Copy, Debug, Default, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Target {
    #[default]
    Auto,
    Live,
    Headless,
}

#[derive(clap::ValueEnum, Clone, Copy, Debug, Default, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Catchup {
    #[default]
    Skip,
    Once,
}

#[derive(clap::Args, Clone, Debug, Deserialize, Serialize)]
pub struct Schedule {
    /// Unique, in kebab-case
    #[arg(value_parser = name)]
    pub name: String,
    /// Five fields: minute, hour, day of month, month, day of week
    #[arg(long, value_parser = cron)]
    pub cron: String,
    #[arg(long)]
    pub prompt: String,
    /// Whose session gets it: the live one, a new headless one, or whichever fits
    #[arg(long, value_enum, default_value_t)]
    #[serde(default)]
    pub target: Target,
    /// `once` fires at the next start what was missed while the service was down, `skip` only
    /// what is less than ten minutes late
    #[arg(long, value_enum, default_value_t)]
    #[serde(default)]
    pub catchup: Catchup,
    /// Skip the fire over this percentage of the budget
    #[arg(long, value_parser = clap::value_parser!(u8).range(0..=100))]
    pub budget: Option<u8>,
    #[arg(long, default_value = "haiku")]
    #[serde(default = "haiku")]
    pub model: String,
    /// The role whose budget it counts against
    #[arg(long)]
    pub role: Option<String>,
    #[arg(skip = true)]
    #[serde(default = "yes")]
    pub enabled: bool,
    #[arg(skip)]
    pub created: Option<String>,
}

fn haiku() -> String {
    "haiku".into()
}

fn yes() -> bool {
    true
}

fn name(word: &str) -> Result<String, String> {
    let part = |p: &str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit());
    word.split('-')
        .all(part)
        .then(|| word.to_owned())
        .ok_or("use kebab-case".into())
}

fn cron(expr: &str) -> Result<String, String> {
    Cron::parse(expr)?;
    Ok(expr.split_whitespace().collect::<Vec<_>>().join(" "))
}

pub struct Table {
    pub path: PathBuf,
}

impl Table {
    pub fn from_env() -> Self {
        let env = |key| crate::env(key).map(PathBuf::from);
        let services = env("CLAUDE_SERVICES_DIR")
            .unwrap_or_else(|| env("HOME").unwrap_or_default().join("claude/.services"));
        let path = env("SCHEDULER_TABLE").unwrap_or_else(|| {
            env("CLAUDE_SCHED_DIR")
                .unwrap_or_else(|| services.join("sched"))
                .join("schedules.json")
        });
        Self { path }
    }

    /// Where fires are asked for: a folder of its own, the one the service may write.
    pub fn asks(&self) -> PathBuf {
        self.path.with_file_name("fire")
    }

    /// The rows as they are written, `[]` without a file.
    pub fn rows(&self) -> Result<Value, String> {
        self.adopt()?;
        match std::fs::read_to_string(&self.path) {
            Ok(text) => serde_json::from_str(&text).map_err(|e| format!("{}: {e}", self.path.display())),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(json!([])),
            Err(e) => Err(format!("{}: {e}", self.path.display())),
        }
    }

    pub fn load(&self) -> Result<Vec<Schedule>, String> {
        serde_json::from_value(self.rows()?).map_err(|e| format!("{}: {e}", self.path.display()))
    }

    /// Until 2026-12-25 the table was Nushell's own format: one of those is read once, through nu.
    fn adopt(&self) -> Result<(), String> {
        let old = self.path.with_extension("nuon");
        if self.path.exists() || !old.exists() {
            return Ok(());
        }
        let out = Command::new("nu")
            .args(["--no-config-file", "-c", "open --raw $env.OLD_TABLE | from nuon | to json"])
            .env("OLD_TABLE", &old)
            .output()
            .map_err(|e| format!("{} needs nu once: {e}", old.display()))?;
        if !out.status.success() {
            return Err(String::from_utf8_lossy(&out.stderr).chars().take(200).collect());
        }
        let rows: Value = serde_json::from_slice(&out.stdout).map_err(|e| e.to_string())?;
        self.write(&if rows.is_null() { json!([]) } else { rows })?;
        std::fs::rename(&old, old.with_extension("nuon.old")).map_err(|e| e.to_string())
    }

    fn write(
        &self,
        rows: &impl Serialize,
    ) -> Result<(), String> {
        let text = serde_json::to_string_pretty(rows).map_err(|e| e.to_string())?;
        crate::session::safe::write_atomic(&self.path, &(text + "\n")).map_err(|e| format!("{}: {e}", self.path.display()))
    }

    /// Read, change and write the table as one step to every other writer.
    fn change(
        &self,
        edit: impl FnOnce(&mut Vec<Schedule>) -> Result<(), String>,
    ) -> Result<(), String> {
        let dir = self.path.parent().unwrap_or(Path::new("."));
        std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        let _lock = crate::journal::lock_bounded(&dir.join("schedules.lock")).map_err(|e| e.to_string())?;
        let mut rows = self.load()?;
        edit(&mut rows)?;
        self.write(&rows)
    }
}

fn find<'a>(
    rows: &'a mut [Schedule],
    name: &str,
) -> Result<&'a mut Schedule, String> {
    rows.iter_mut()
        .find(|r| r.name == name)
        .ok_or_else(|| format!("no schedule named {name}"))
}

pub fn add(row: Schedule) -> Result<String, String> {
    let name = row.name.clone();
    Table::from_env().change(|rows| {
        if find(rows, &row.name).is_ok() {
            return Err(format!("a schedule named {} exists already", row.name));
        }
        rows.push(Schedule {
            created: Some(chrono::Local::now().to_rfc3339()),
            ..row
        });
        Ok(())
    })?;
    Ok(format!("added {name}"))
}

pub fn del(name: &str) -> Result<String, String> {
    Table::from_env().change(|rows| {
        find(rows, name)?;
        rows.retain(|r| r.name != name);
        Ok(())
    })?;
    Ok(format!("deleted {name}"))
}

pub fn enable(
    name: &str,
    on: bool,
) -> Result<String, String> {
    Table::from_env().change(|rows| {
        find(rows, name)?.enabled = on;
        Ok(())
    })?;
    Ok(format!("{} {name}", if on { "enabled" } else { "disabled" }))
}

/// One line a schedule: its name, cron and model, and what is not the usual.
pub fn list() -> Result<String, String> {
    let rows = Table::from_env().load()?;
    let width = |text: fn(&Schedule) -> &str| rows.iter().map(|r| text(r).len()).max().unwrap_or(0);
    let (names, crons) = (width(|r| &r.name), width(|r| &r.cron));
    let line = |r: &Schedule| {
        let role = r.role.as_ref().map_or(String::new(), |role| format!(" {role}"));
        let off = if r.enabled { "" } else { " (off)" };
        format!("{:names$}  {:crons$}  {}{role}{off}", r.name, r.cron, r.model)
    };
    Ok(rows.iter().map(line).collect::<Vec<_>>().join("\n"))
}

pub fn show(name: &str) -> Result<String, String> {
    let mut rows = Table::from_env().load()?;
    serde_json::to_string_pretty(find(&mut rows, name)?).map_err(|e| e.to_string())
}

/// Have the service fire it now, whatever its cron, its budget and whether it is enabled.
pub fn fire(name: &str) -> Result<String, String> {
    let table = Table::from_env();
    if !crate::alarms::NAMES.contains(&name) {
        find(&mut table.load()?, name)?;
    }
    ask(&table.asks(), name, ASK_WAIT)
}

/// How long a request waits for the service, which looks every few seconds; an older one is dropped.
pub const ASK_WAIT: Duration = Duration::from_secs(15);

/// Leave a request for the service as `<dir>/<name>.ask` and wait for its `<name>.answer`. The
/// service takes a request by removing it, so that it is either fired once or given up here.
pub fn ask(
    dir: &Path,
    name: &str,
    wait: Duration,
) -> Result<String, String> {
    let [request, answer] = ["ask", "answer"].map(|kind| dir.join(format!("{name}.{kind}")));
    let failed = |e: std::io::Error| format!("{}: {e}", dir.display());
    std::fs::create_dir_all(dir).map_err(failed)?;
    match std::fs::remove_file(&answer) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(failed(e)),
        _ => {}
    }
    // renamed into place: a link that lies there is replaced, not followed
    crate::session::write_atomic_mode(&request, "", 0o666).map_err(failed)?;
    let mut until = Instant::now() + wait;
    let mut taken = false;
    loop {
        if let Ok(text) = std::fs::read_to_string(&answer) {
            return if text.starts_with("not fired") { Err(text) } else { Ok(text) };
        }
        if Instant::now() >= until {
            if taken {
                return Err(format!("the service scheduler took the request for {name} and did not answer"));
            }
            if std::fs::remove_file(&request).is_ok() {
                return Err(format!("nobody took it, {name} is not fired: is the service scheduler up?"));
            }
            taken = true;
            until += wait;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

#[cfg(test)]
mod test {
    use super::*;

    fn table(tag: &str) -> Table {
        Table {
            path: crate::session::safe::tests::scratch(tag).join("sched/schedules.json"),
        }
    }

    fn row(name: &str) -> Schedule {
        serde_json::from_value(json!({"name": name, "cron": "0 9 * * *", "prompt": "p"})).unwrap()
    }

    #[test]
    fn a_change_is_written_and_a_failed_one_is_not() {
        let t = table("schedules-change");
        t.change(|rows| {
            rows.push(row("a"));
            Ok(())
        })
        .unwrap();
        let before = std::fs::read_to_string(&t.path).unwrap();
        assert!(t.change(|rows| find(rows, "b").map(|_| ())).is_err());
        assert_eq!(std::fs::read_to_string(&t.path).unwrap(), before);
        let rows = t.load().unwrap();
        assert_eq!((rows[0].name.as_str(), rows[0].model.as_str(), rows[0].enabled), ("a", "haiku", true));
    }

    #[test]
    fn no_file_is_an_empty_table_and_a_broken_one_an_error() {
        let t = table("schedules-broken");
        assert!(t.load().unwrap().is_empty());
        std::fs::create_dir_all(t.path.parent().unwrap()).unwrap();
        std::fs::write(&t.path, "[").unwrap();
        assert!(t.load().is_err());
    }

    #[test]
    fn words_are_checked() {
        assert!(name("nightly-2").is_ok());
        for bad in ["", "Nightly", "a--b", "-a", "a b"] {
            assert!(name(bad).is_err(), "{bad:?}");
        }
        assert_eq!(cron(" 0  9 * * 1-5 ").unwrap(), "0 9 * * 1-5");
        assert!(cron("0 9 * *").is_err());
        assert!(cron("60 9 * * *").is_err());
    }
}
