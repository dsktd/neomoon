//! The scheduler service against a stand-in world: delivery, forecast alarms, catchup, reload,
//! and the forecast alarms.

use std::path::Path;
use std::path::PathBuf;
use std::time::Duration;

use neomoond::alarms::ResetAlarms;
use neomoond::alarms::allowed;
use neomoond::alarms::message;
use neomoond::schedd::Ledger;
use neomoond::schedd::Scheduler;
use neomoond::schedd::World;
use neomoond::schedules::ask;
use serde_json::Value;
use serde_json::json;

struct Fake {
    table: Value,
    forecast: Value,
    state: &'static str,
}

impl World for Fake {
    fn table(&mut self) -> Result<Value, String> {
        Ok(self.table.clone())
    }
    fn forecast(&mut self) -> Result<Value, String> {
        Ok(self.forecast.clone())
    }
    fn role_state(
        &mut self,
        _: &str,
    ) -> String {
        self.state.into()
    }
    fn heartbeat(&mut self) -> (Option<i64>, bool) {
        (Some(5), false)
    }
}

fn dir(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("neomoond-sched-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn make(
    tag: &str,
    table: Value,
    forecast: Value,
) -> (Scheduler<Fake>, PathBuf) {
    let d = dir(tag);
    (over(&d, table, forecast), d)
}

/// The service started over what another run of it left in `d`.
fn over(
    d: &Path,
    table: Value,
    forecast: Value,
) -> Scheduler<Fake> {
    let ledger = Ledger {
        dir: d.into(),
        live: false,
    };
    let world = Fake {
        table,
        forecast,
        state: "ok",
    };
    Scheduler::new(world, ledger, d.join("state.json"))
}

fn history(d: &Path) -> Vec<Value> {
    let text = std::fs::read_to_string(d.join("history.jsonl")).unwrap_or_default();
    text.lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect()
}

fn forecast(reset: i64) -> Value {
    json!({"seven_day": {"resets_at": reset, "used": 20, "projected_at_reset": 60},
        "slots": 2, "burn": {"points": 5, "slots": 2}})
}

#[test]
fn a_due_row_fires_once_and_is_logged() {
    let table = json!([{"name": "tick", "cron": "* * * * *", "prompt": "go"}]);
    let (mut s, d) = make("due", table, forecast(1_000_000));
    s.reload(1000);
    s.run_due(1010);
    assert!(history(&d).is_empty(), "nothing before the next minute");
    s.run_due(1081);
    s.run_due(1082);
    let h = history(&d);
    assert_eq!(h.len(), 1);
    assert_eq!(h[0]["name"], "tick");
    assert_eq!(h[0]["msg"], "[schedule tick] go");
}

#[test]
fn a_quiet_role_and_a_disabled_row_stay_silent() {
    let table = json!([
        {"name": "a", "cron": "* * * * *", "prompt": "x", "role": "bot"},
        {"name": "b", "cron": "* * * * *", "prompt": "y", "enabled": false}]);
    let (mut s, d) = make("quiet", table, forecast(1_000_000));
    s.world.state = "quiet";
    s.reload(1000);
    s.run_due(1100);
    assert!(history(&d).is_empty());
}

#[test]
fn catchup_once_replays_one_fire_and_skip_none() {
    let d = dir("catch");
    std::fs::write(d.join("state.json"), r#"{"seen": 1000, "resets": {}}"#).unwrap();
    let table = json!([
        {"name": "once", "cron": "* * * * *", "prompt": "x", "catchup": "once"},
        {"name": "skip", "cron": "*/30 * * * *", "prompt": "y"}]);
    let mut s = over(&d, table, forecast(1_000_000));
    s.reload(5000);
    s.run_due(5000);
    let names: Vec<_> = history(&d)
        .iter()
        .map(|r| r["name"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(names, ["once"]);
}

#[test]
fn a_handover_neither_loses_nor_doubles_a_fire() {
    let d = dir("handover");
    let table = json!([
        {"name": "once", "cron": "* * * * *", "prompt": "x", "catchup": "once"},
        {"name": "skip", "cron": "* * * * *", "prompt": "y"}]);
    let start = |now| {
        let mut s = over(&d, table.clone(), forecast(1_000_000));
        s.reload(now);
        s.run_due(now);
        s
    };
    let mut first = start(1070);
    first.run_due(1080); // killed right after
    let mut second = start(1085);
    assert_eq!(history(&d).len(), 2, "the minute 1080 once each");
    second.run_due(1139); // nothing to save
    start(1150);
    assert_eq!(history(&d).len(), 4, "the minute 1140, due while none ran");
}

#[test]
fn after_a_long_stop_a_fire_under_ten_minutes_late_still_comes() {
    let d = dir("long-stop");
    std::fs::write(d.join("state.json"), r#"{"seen": 1000, "resets": {}}"#).unwrap();
    let table = json!([{"name": "skip", "cron": "*/30 * * * *", "prompt": "y"}]);
    // due at 3600, the start is 60 s after it and far more than ten minutes after 1000
    let mut s = over(&d, table, forecast(1_000_000));
    s.reload(3660);
    s.run_due(3660);
    assert_eq!(history(&d).len(), 1);
}

#[test]
fn a_table_unreadable_at_the_start_loses_no_fire() {
    let d = dir("unread");
    std::fs::write(d.join("state.json"), r#"{"seen": 1000, "resets": {}}"#).unwrap();
    let table = json!([{"name": "once", "cron": "*/30 * * * *", "prompt": "x", "catchup": "once"}]);
    let mut s = over(&d, table, forecast(1_000_000));
    s.run_due(5000); // no table yet: nothing was dealt with
    let state = std::fs::read_to_string(d.join("state.json")).unwrap();
    assert_eq!(serde_json::from_str::<Value>(&state).unwrap()["seen"], 1000);
    s.reload(5005);
    s.run_due(5005);
    assert_eq!(history(&d).len(), 1);
}

#[test]
fn reload_keeps_a_row_whose_cron_did_not_change() {
    let table = json!([{"name": "tick", "cron": "* * * * *", "prompt": "go"}]);
    let (mut s, d) = make("reload", table, forecast(1_000_000));
    s.reload(1000);
    s.run_due(1001);
    s.reload(1050); // same cron: handled stays at 1001, so the 1020 minute is still due
    s.run_due(1081);
    assert_eq!(history(&d).len(), 1);
    s.world.table = json!([{"name": "tick", "cron": "*/5 * * * *", "prompt": "go"}]);
    s.reload(1100); // a changed cron starts now
    s.run_due(1101);
    assert_eq!(history(&d).len(), 1);
}

#[test]
fn burn_7d_fires_at_its_time_and_a_late_one_is_dropped() {
    let reset = 100_000;
    let (mut s, d) = make("alarms", json!([]), forecast(reset));
    s.reload(reset - 7200);
    s.run_due(reset - 7200); // sees the reset: burn-7d at -4500
    s.run_due(reset - 4500);
    let h = history(&d);
    assert_eq!(h.len(), 1);
    assert_eq!(h[0]["name"], "burn-7d");
    assert!(
        h[0]["msg"]
            .as_str()
            .unwrap()
            .contains("within 5 points and 2 slots")
    );
    let state: Value =
        serde_json::from_str(&std::fs::read_to_string(d.join("state.json")).unwrap()).unwrap();
    assert_eq!(state["resets"][reset.to_string()]["burn-7d"], Value::Null);
    let (mut s, d) = make("late", json!([]), forecast(reset));
    s.reload(reset - 7200);
    s.run_due(reset - 7200);
    s.run_due(reset - 4500 + 700); // found 700 s late: dropped
    assert!(history(&d).is_empty());
}

#[test]
fn messages_and_conditions_match_the_old_ones() {
    let fc = forecast(1);
    assert_eq!(
        message(&fc),
        "burn-7d: about 75 minutes to the 7d reset: pick items from \
         `tracker list tag burn` by their properties, within 5 points and 2 slots"
    );
    assert!(allowed(&fc));
    assert!(!allowed(
        &json!({"burn": {"points": 5}, "seven_day": {"projected_at_reset": 97}})
    ));
    assert_eq!(message(&json!({})).matches('?').count(), 2);
}

#[test]
fn retired_alarm_names_in_a_saved_state_are_dropped() {
    let saved = json!({"5": {"burn-5h": 1, "window-open": null, "burn-7d": 2}});
    assert_eq!(
        ResetAlarms::from_json(Some(&saved)).to_json(),
        json!({"5": {"burn-7d": 2}})
    );
}

#[test]
fn a_fire_asked_for_by_file_happens_once_and_is_answered() {
    let table = json!([{"name": "tick", "cron": "0 0 1 1 *", "prompt": "go"}]);
    let (mut s, d) = make("ask", table, forecast(1_000_000));
    s.reload(1000);
    let asks = d.join("fire");
    let asked = std::thread::spawn({
        let asks = asks.clone();
        move || ask(&asks, "tick", Duration::from_secs(5))
    });
    while !asks.join("tick.ask").exists() {
        std::thread::sleep(Duration::from_millis(10));
    }
    s.answer_asks(&asks, 1000);
    s.answer_asks(&asks, 1000);
    assert_eq!(asked.join().unwrap(), Ok("fired tick".into()));
    assert_eq!(history(&d).len(), 1);
    assert_eq!(history(&d)[0]["manual"], true);
    assert!(ask(&asks, "tick", Duration::ZERO).unwrap_err().contains("nobody"));
    assert!(!asks.join("tick.ask").exists(), "a request given up must not fire later");
}
