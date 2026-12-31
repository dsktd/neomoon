//! The scheduler as a running service (what `Scheduler`, `Table`, `Ledger` and `main` of
//! container/services/schedules/serve.py do): reload the table, fire what is due, keep the
//! forecast alarms, record each fire in a ledger. The org files and the HTTP page stay in serve.py.

use std::collections::HashMap;
use std::io::Read;
use std::io::Write;
use std::net::TcpStream;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::time::Duration;
use std::time::SystemTime;

use serde_json::Value;
use serde_json::json;

use crate::alarms;
use crate::alarms::ResetAlarms;
use crate::clock::secs as epoch;
use crate::sched::Cron;
use crate::schedules::Table;
use crate::session::write_atomic_mode;

const STALE: i64 = 180; // a listener heartbeat older than this is stale
const TICK: i64 = 5; // longest sleep: the table file and the forecast are looked at this often
const SAVE_EVERY: i64 = 60; // a pass saves the state at least this often, and whenever it changed

fn log(text: &str) {
    println!("scheduler: {text}");
}

pub struct Entry {
    pub name: String,
    pub expr: String,
    pub cron: Cron,
    pub prompt: String,
    pub target: String,
    pub model: String,
    pub budget: Option<i64>,
    pub role: Option<String>,
    pub catchup: String,
    pub enabled: bool,
}

impl Entry {
    fn parse(row: &Value) -> Result<Self, String> {
        let text = |k: &str| row.get(k).and_then(Value::as_str).map(str::to_owned);
        let (Some(name), Some(expr), Some(prompt)) = (text("name"), text("cron"), text("prompt"))
        else {
            return Err("name, cron and prompt are text".into());
        };
        let budget = match row.get("budget") {
            None | Some(Value::Null) => None,
            Some(b) => Some(b.as_i64().ok_or("budget is a number")?),
        };
        let or = |k: &str, d: &str| text(k).filter(|t| !t.is_empty()).unwrap_or(d.into());
        Ok(Self {
            cron: Cron::parse(&expr)?,
            name,
            expr,
            prompt,
            target: or("target", "auto"),
            model: or("model", "haiku"),
            budget,
            role: text("role"),
            catchup: or("catchup", "skip"),
            enabled: row.get("enabled") != Some(&Value::Bool(false)),
        })
    }

    pub fn message(&self) -> String {
        let head = format!("[schedule {}] ", self.name);
        if self.target == "headless" {
            return format!(
                "{head}(headless: start a background session, model {}, with this prompt) {}",
                self.model, self.prompt
            );
        }
        head + &self.prompt
    }
}

/// The valid rows of a table (a bad row is skipped with a log line).
pub fn entries(rows: &Value) -> Vec<Entry> {
    let mut found = Vec::new();
    for row in rows.as_array().into_iter().flatten() {
        match Entry::parse(row) {
            Ok(entry) => found.push(entry),
            Err(err) => log(&format!("skipping a table row: {err}")),
        }
    }
    found
}

/// Everything the scheduler reads from outside, so a test can stand in for it.
pub trait World {
    /// The table rows; Err when the file cannot be read (the old table stays).
    fn table(&mut self) -> Result<Value, String>;
    /// usage-db's forecast; Err when there is none to go by.
    fn forecast(&mut self) -> Result<Value, String>;
    /// The role's spend state (ok, quiet, over, n/a); ok when it cannot be read.
    fn role_state(
        &mut self,
        role: &str,
    ) -> String;
    /// Seconds since the listener's last touch (None without a file), and whether that is stale.
    fn heartbeat(&mut self) -> (Option<i64>, bool);
}

/// Where a fire is written: the history always; the bus, the event log and the usage database
/// only when `live` (tests write the history only).
pub struct Ledger {
    pub dir: PathBuf,
    pub live: bool,
    pub db: PathBuf,
}

/// The fire as an `alarm.fire` event on the Neomoon event log (key `<alarm>@<ts>`). A dual run beside
/// the history and the bus: a failure is logged once and never stops the fire.
fn emit_fire(
    ts: i64,
    alarm: &str,
    missed: bool,
    manual: bool,
) {
    static LOGGED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    let id = format!("{alarm}@{ts}");
    let data = json!({"alarm": alarm, "id": id, "missed": missed, "manual": manual});
    let sent = crate::events::Events::open(crate::events::dir())
        .and_then(|events| events.emit("scheduler", "alarm.fire", &id, data));
    if let Err(err) = sent
        && !LOGGED.swap(true, std::sync::atomic::Ordering::Relaxed)
    {
        log(&format!("event alarm.fire {id} not emitted: {err}"));
    }
}

impl Ledger {
    fn append(
        &self,
        file: &str,
        value: &Value,
    ) -> std::io::Result<()> {
        let line = format!("{value}\n");
        let mut f = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.dir.join(file))?;
        f.write_all(line.as_bytes()) // one write, O_APPEND
    }

    pub fn record(
        &self,
        ts: i64,
        alarm: &str,
        msg: &str,
        (missed, age, manual): (bool, Option<i64>, bool),
    ) {
        if self.live {
            self.bus(alarm, msg);
            emit_fire(ts, alarm, missed, manual);
        }
        let rec = json!({"ts": ts, "name": alarm, "msg": msg, "missed": missed,
            "listener_age_s": age, "manual": manual});
        if let Err(err) = self.append("history.jsonl", &rec) {
            // a lost record must not stop the pass
            log(&format!("history record not written: {err}"));
        }
        if self.live {
            self.row(ts, if missed { "missed" } else { "fire" }, alarm);
        }
    }

    fn bus(
        &self,
        alarm: &str,
        msg: &str,
    ) {
        // in this process: a child would get the signal of a stop too, and end before it wrote
        let sent = crate::msg::run(crate::msg::Cmd::Send {
            to: "manager".into(),
            alarm: alarm.into(),
            msg: msg.into(),
        });
        if sent != std::process::ExitCode::SUCCESS {
            log(&format!("bus send {alarm} failed"));
        }
    }

    /// The `events` row in usage.sqlite is a bonus on top of the history: its failure is logged.
    fn row(
        &self,
        ts: i64,
        kind: &str,
        detail: &str,
    ) {
        if !self.db.exists() {
            return log(&format!(
                "no usage db at {}, no events row",
                self.db.display()
            ));
        }
        let q = |s: &str| format!("'{}'", s.replace('\'', "''"));
        let sql = format!(
            "create table if not exists events (ts integer not null, source text, kind text, \
             detail text, session_id text); insert into events (ts, source, kind, detail, \
             session_id) values ({ts}, 'scheduler', {}, {}, null)",
            q(kind),
            q(detail)
        );
        let done = Command::new("sqlite3").arg(&self.db).arg(sql).output();
        if !done.is_ok_and(|o| o.status.success()) {
            log("events row not written");
        }
    }
}

struct Slot {
    entry: Entry,
    handled: i64, // the time up to which this entry's fires were dealt with
}

pub struct Scheduler<W: World> {
    pub world: W,
    pub ledger: Ledger,
    state_path: PathBuf,
    seen: Option<i64>, // the time the service was last running
    resets: ResetAlarms,
    slots: Vec<Slot>,
    first_load: bool,
    last_save: i64,
    saved: String, // the state as last written, without `seen`
}

impl<W: World> Scheduler<W> {
    pub fn new(
        world: W,
        ledger: Ledger,
        state_path: PathBuf,
    ) -> Self {
        let saved: Value = std::fs::read_to_string(&state_path)
            .ok()
            .and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or_default();
        Self {
            world,
            ledger,
            seen: saved.get("seen").and_then(Value::as_i64),
            resets: ResetAlarms::from_json(saved.get("resets")),
            state_path,
            slots: Vec::new(),
            first_load: true,
            last_save: 0,
            saved: String::new(),
        }
    }

    /// Re-read the table. Enabled entries with an unchanged cron keep their handled time; new,
    /// changed and just re-enabled ones start now (no replay of what a disabled entry missed). At the
    /// first load an entry starts at the time the service was last seen: a restart or a handover to
    /// another copy only delays a fire. After more than `LATE` that holds for catchup `once` alone.
    pub fn reload(
        &mut self,
        now: i64,
    ) -> bool {
        let fresh = match self.world.table() {
            Ok(rows) => entries(&rows),
            Err(err) => {
                log(&format!("table not read, keeping the old one: {err}"));
                return false;
            }
        };
        let mut old: HashMap<String, Slot> = std::mem::take(&mut self.slots)
            .into_iter()
            .map(|s| (s.entry.name.clone(), s))
            .collect();
        let count = fresh.len();
        for entry in fresh {
            let kept = old.remove(&entry.name);
            let handled = match (kept, self.seen.filter(|_| self.first_load)) {
                (Some(k), _) if k.entry.expr == entry.expr && k.entry.enabled => k.handled,
                (_, Some(seen)) if entry.catchup == "once" || now - seen <= alarms::LATE => {
                    seen.min(now)
                }
                (_, seen) => {
                    let missed = seen
                        .filter(|_| entry.enabled)
                        .and_then(|s| entry.cron.next_after(s))
                        .filter(|m| *m <= now);
                    if missed.is_some() {
                        log(&format!(
                            "schedule {} skipped: service was down at its fire time, catchup skip",
                            entry.name
                        ));
                    }
                    now
                }
            };
            self.slots.push(Slot { entry, handled });
        }
        self.first_load = false;
        log(&format!("table loaded: {count} schedules"));
        true
    }

    fn observe_forecast(
        &mut self,
        now: i64,
    ) {
        if let Ok(fc) = self.world.forecast() {
            // null before the first usage sample
            if let Some(reset) = fc["seven_day"]["resets_at"].as_f64() {
                self.resets.observe(reset as i64, now);
            }
        }
    }

    fn deliver(
        &mut self,
        now: i64,
        name: &str,
        msg: &str,
        manual: bool,
    ) {
        let (age, missed) = self.world.heartbeat();
        self.ledger.record(now, name, msg, (missed, age, manual));
        let (flag, how) = (
            if missed { "MISSED " } else { "" },
            if manual { " (manual)" } else { "" },
        );
        log(&format!("{flag}fired {name}{how}: {msg}"));
    }

    fn within_budget(
        &mut self,
        budget: Option<i64>,
    ) -> bool {
        let Some(budget) = budget else {
            return true;
        };
        let used = self
            .world
            .forecast()
            .ok()
            .and_then(|fc| fc["seven_day"]["used"].as_f64());
        used.is_none_or(|used| 100.0 - used >= budget as f64)
    }

    /// The message of a due forecast alarm; None when it must not be sent.
    fn due_message(&mut self) -> Option<String> {
        let fc = self.world.forecast().unwrap_or_else(|_| json!({}));
        alarms::allowed(&fc).then(|| alarms::message(&fc))
    }

    /// Fire everything due at `now`, however late (a table entry once, whatever it missed).
    pub fn run_due(
        &mut self,
        now: i64,
    ) {
        self.observe_forecast(now);
        for i in 0..self.slots.len() {
            let slot = &self.slots[i];
            let due = slot.entry.enabled
                && slot
                    .entry
                    .cron
                    .next_after(slot.handled)
                    .is_some_and(|n| n <= now);
            if !due {
                continue;
            }
            self.slots[i].handled = now;
            self.last_save = 0; // the next copy starts at `seen`: not before this fire
            let (name, role, budget, msg) = {
                let e = &self.slots[i].entry;
                (e.name.clone(), e.role.clone(), e.budget, e.message())
            };
            let state = role
                .as_deref()
                .map_or("ok".into(), |r| self.world.role_state(r));
            if state == "quiet" || state == "over" {
                let role = role.unwrap_or_default();
                log(&format!(
                    "schedule {name} skipped: role {role} is {state} on its daily budget"
                ));
            } else if self.within_budget(budget) {
                self.deliver(now, &name, &msg, false);
            } else {
                log(&format!(
                    "schedule {name} skipped: over its budget limit {}",
                    budget.unwrap_or(0)
                ));
            }
        }
        for (name, at, reset) in self.resets.pending() {
            if at > now {
                break;
            }
            self.resets.finish(&name, reset);
            let msg = if now - at > alarms::LATE {
                None
            } else {
                self.due_message()
            };
            match msg {
                Some(msg) => self.deliver(now, &name, &msg, false),
                None => log(&format!("{name} for reset {reset} not sent")),
            }
        }
        self.save(now);
    }

    fn save(
        &mut self,
        now: i64,
    ) {
        self.seen = Some(now);
        let resets = self.resets.to_json().to_string();
        if resets == self.saved && now - self.last_save < SAVE_EVERY {
            return;
        }
        let state = json!({"seen": now, "resets": self.resets.to_json()});
        self.saved = resets;
        if let Err(err) = write_atomic_mode(&self.state_path, &state.to_string(), 0o666) {
            log(&format!("state not saved: {err}"));
        }
        self.last_save = now;
    }

    /// Seconds until the nearest fire, at most TICK.
    pub fn sleep_seconds(
        &self,
        now: i64,
    ) -> i64 {
        let table = self
            .slots
            .iter()
            .filter(|s| s.entry.enabled)
            .filter_map(|s| s.entry.cron.next_after(s.handled));
        let resets = self.resets.pending().into_iter().map(|(_, at, _)| at);
        table
            .chain(resets)
            .min()
            .map_or(TICK, |t| (t - now).clamp(0, TICK))
    }
}

/// The real world: nu for the table and the budgets, usage-db's forecast file, a file's mtime.
pub struct Host {
    pub table: Table,
    pub forecast_file: PathBuf,
    pub heartbeat: PathBuf,
}

/// The launcher's tree: the tools checkout under HOME's `claude`, else its read-only mount on a
/// fresh install (`mount`: $NEOMOON_LAUNCHER). The rule of Emacs's `neomoon-launcher-dir`.
fn launcher(home: &Path, mount: Option<String>) -> PathBuf {
    let checkout = home.join("claude/_tools/neomoon");
    if checkout.is_dir() {
        checkout
    } else {
        PathBuf::from(mount.unwrap_or_else(|| "/opt/neomoon-launcher".into()))
    }
}

fn usage(args: &[&str]) -> Option<String> {
    let script = std::env::var("CLAUDE_USAGE").unwrap_or_else(|_| {
        let home = PathBuf::from(std::env::var("HOME").unwrap_or_default());
        launcher(&home, std::env::var("NEOMOON_LAUNCHER").ok())
            .join("bin/claude-usage")
            .display()
            .to_string()
    });
    let out = Command::new("nu")
        .arg(script)
        .args(["db", "budgets"])
        .args(args)
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).trim().to_owned())
}

/// The forecast file is this old only when usage-db no longer writes it.
const FORECAST_OLD: i64 = 600;

fn read_forecast(
    file: &Path,
    now: i64,
) -> Result<Value, String> {
    let text = std::fs::read_to_string(file).map_err(|e| e.to_string())?;
    let fc: Value = serde_json::from_str(&text).map_err(|e| e.to_string())?;
    fc["seven_day"]
        .get("resets_at")
        .ok_or("no seven_day.resets_at")?;
    let age = now - fc["now"].as_i64().ok_or("no now")?;
    if age > FORECAST_OLD {
        return Err(format!("the forecast is {age} s old: is usage-db running?"));
    }
    Ok(fc)
}

/// The body of a bare HTTP/1.0 request to an address on this machine; `headers` end with CRLF each.
pub(crate) fn http(
    method: &str,
    url: &str,
    headers: &str,
) -> Result<String, String> {
    let rest = url
        .strip_prefix("http://")
        .ok_or("only http:// urls")?;
    let (host, path) = rest.split_once('/').map_or((rest, ""), |(h, p)| (h, p));
    let timeout = Some(Duration::from_secs(3));
    let addr = host
        .parse()
        .map_err(|_| "the host must be an ip:port".to_owned())?;
    let mut s =
        TcpStream::connect_timeout(&addr, Duration::from_secs(3)).map_err(|e| e.to_string())?;
    s.set_read_timeout(timeout).map_err(|e| e.to_string())?;
    write!(s, "{method} /{path} HTTP/1.0\r\nHost: {host}\r\n{headers}\r\n").map_err(|e| e.to_string())?;
    let mut reply = String::new();
    s.read_to_string(&mut reply).map_err(|e| e.to_string())?;
    let (head, body) = reply.split_once("\r\n\r\n").ok_or("no http reply")?;
    if !head.starts_with("HTTP/1.0 200") && !head.starts_with("HTTP/1.1 200") {
        return Err(format!("{} {}", head.lines().next().unwrap_or(""), body.trim()));
    }
    Ok(body.to_owned())
}

impl World for Host {
    fn table(&mut self) -> Result<Value, String> {
        self.table.rows()
    }

    fn forecast(&mut self) -> Result<Value, String> {
        read_forecast(&self.forecast_file, epoch())
    }

    fn role_state(
        &mut self,
        role: &str,
    ) -> String {
        let rows: Value = usage(&["json"])
            .and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or_default();
        rows.as_array()
            .into_iter()
            .flatten()
            .find(|r| r["role"] == role)
            .and_then(|r| r["state"].as_str())
            .unwrap_or("ok")
            .to_owned()
    }

    fn heartbeat(&mut self) -> (Option<i64>, bool) {
        let age = std::fs::metadata(&self.heartbeat)
            .and_then(|m| m.modified())
            .ok()
            .map(|t| {
                SystemTime::now()
                    .duration_since(t)
                    .map_or(0, |d| d.as_secs() as i64)
            });
        (age, age.is_none_or(|a| a > STALE))
    }
}

fn env_path(
    key: &str,
    fallback: impl FnOnce() -> PathBuf,
) -> PathBuf {
    std::env::var_os(key)
        .filter(|v| !v.is_empty())
        .map_or_else(fallback, PathBuf::from)
}

/// The service loop; never returns.
pub fn serve() -> Result<(), String> {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let services = env_path("CLAUDE_SERVICES_DIR", || home.join("claude/.services"));
    let dir = env_path("SCHEDULER_DIR", || services.join("scheduler"));
    std::fs::create_dir_all(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let host = Host {
        table: Table::from_env(),
        forecast_file: services.join("usage-db/forecast.json"),
        heartbeat: env_path("SCHEDULER_HEARTBEAT", || {
            "/dev/shm/claude-scheduler/listener".into()
        }),
    };
    let ledger = Ledger {
        dir: dir.clone(),
        live: true,
        db: env_path("SCHEDULER_DB", || services.join("usage-db/usage.sqlite")),
    };
    let mut sched = Scheduler::new(host, ledger, dir.join("state.json"));
    log(&format!("state in {}", dir.display()));
    let mtime = |p: &Path| std::fs::metadata(p).and_then(|m| m.modified()).ok();
    let table = sched.world.table.path.clone();
    let mut loaded = None;
    loop {
        let now = epoch();
        let stamp = mtime(&table);
        if loaded != Some(stamp) && sched.reload(now) {
            loaded = Some(stamp);
        }
        sched.run_due(now);
        std::thread::sleep(Duration::from_secs(
            sched.sleep_seconds(epoch()).max(1) as u64
        ));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn launcher_is_the_checkout_else_the_mount() {
        let home = std::env::temp_dir().join(format!("schedd-launcher-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        let co = home.join("claude/_tools/neomoon");
        assert_eq!(launcher(&home, Some("/mnt/l".into())), PathBuf::from("/mnt/l"));
        std::fs::create_dir_all(&co).unwrap();
        assert_eq!(launcher(&home, Some("/mnt/l".into())), co);
        std::fs::remove_dir_all(&home).unwrap();
    }

    #[test]
    fn the_forecast_file_unless_it_is_broken_or_old() {
        let file = std::env::temp_dir().join(format!("schedd-forecast-{}.json", std::process::id()));
        let _ = std::fs::remove_file(&file);
        assert!(read_forecast(&file, 1000).is_err());
        std::fs::write(&file, r#"{"now": 1000, "se"#).unwrap();
        assert!(read_forecast(&file, 1000).is_err());
        std::fs::write(&file, r#"{"now": 1000, "seven_day": {"resets_at": 5}}"#).unwrap();
        assert_eq!(read_forecast(&file, 1600).unwrap()["seven_day"]["resets_at"], 5);
        assert!(read_forecast(&file, 1601).unwrap_err().contains("old"));
        std::fs::remove_file(&file).unwrap();
    }
}
