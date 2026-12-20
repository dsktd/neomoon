//! Alarm replay: the week of the 2026 fall-back (28 Oct to 4 Nov, a US eastern-time DST zone) of the
//! scheduler's table fires exactly as it was logged.

use neomoond::sched::fires;
use serde_json::Value;

fn fixture() -> Value {
    let text = include_str!("fixtures/sched-week.json");
    serde_json::from_str(text).unwrap()
}

fn run_new() -> Vec<(i64, String)> {
    let f = fixture();
    let (from, to) = (f["from"].as_i64().unwrap(), f["to"].as_i64().unwrap());
    fires(&f["table"], from, to).unwrap()
}

#[test]
fn the_week_matches_its_log() {
    let log: Vec<(i64, String)> = fixture()["log"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| (e[0].as_i64().unwrap(), e[1].as_str().unwrap().to_owned()))
        .collect();
    assert_eq!(run_new(), log);
}
