//! The text helpers of a session: what a message says and how its end is cut.

use serde_json::Value;

pub(crate) fn tail(text: &str, n: usize) -> String {
    text.chars().skip(text.chars().count().saturating_sub(n)).collect()
}

/// The messages of a user message written to the FIFO, each as (text, device): its content is a
/// string, or a list of text blocks. Channel messages that reach claude in one turn are one or more
/// `<channel source="user" device=".." ts="..">text</channel>`, each unwrapped here into a message
/// of its own, so the transcript shows the words under the device that typed them. Anything else
/// is one message with no device. Never empty.
pub(crate) fn fifo_users(message: &Value) -> Vec<(String, String)> {
    let raw = match message.pointer("/message/content") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(items)) => items
            .iter()
            .filter_map(|i| i.get("text").and_then(Value::as_str))
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    };
    let raw = clean(&raw);
    let mut found = Vec::new();
    let mut rest = raw.trim();
    while let Some(tagged) = rest.strip_prefix("<channel ") {
        let (Some(open), Some(close)) = (tagged.find('>'), tagged.find("</channel>")) else { break };
        if close < open {
            break;
        }
        let device = tagged[..open].split("device=\"").nth(1).and_then(|d| d.split('"').next()).unwrap_or("");
        found.push((tagged[open + 1..close].to_owned(), device.to_owned()));
        rest = tagged[close + "</channel>".len()..].trim_start();
    }
    if found.is_empty() || !rest.is_empty() {
        return vec![(raw, String::new())];
    }
    found
}

/// The first message of `fifo_users`.
pub(crate) fn fifo_user(message: &Value) -> (String, String) {
    fifo_users(message).swap_remove(0)
}

/// `text` without terminal escape sequences and control characters (a newline and a tab stay):
/// the words reach claude's stdin and its screen as typed text, never as a command to a terminal.
pub(crate) fn clean(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\u{1b}' => match chars.next() {
                Some('[') => {
                    // CSI: parameters and intermediates, then one final byte
                    for n in chars.by_ref() {
                        if ('\u{40}'..='\u{7e}').contains(&n) {
                            break;
                        }
                    }
                }
                Some(']' | 'P' | 'X' | '^' | '_') => {
                    // OSC, DCS and the like: up to BEL or ST (ESC \)
                    while let Some(n) = chars.next() {
                        if n == '\u{7}' || n == '\u{9c}' {
                            break;
                        }
                        if n == '\u{1b}' {
                            chars.next_if_eq(&'\\');
                            break;
                        }
                    }
                }
                _ => {} // ESC and its one following character
            },
            '\n' | '\t' => out.push(c),
            c if c.is_control() => {}
            c => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn fifo_user_unwraps_a_forwarded_say() {
        let m = json!({"type": "user", "message": {"role": "user", "content": [{"type": "text",
            "text": "<channel source=\"user\" device=\"laptop\" ts=\"2026-12-05T16:16:56-05:00\">They show sending... then vanish</channel>"}]}});
        assert_eq!(fifo_user(&m), ("They show sending... then vanish".into(), "laptop".into()));
        let plain = json!({"type": "user", "message": {"content": "hi"}});
        assert_eq!(fifo_user(&plain), ("hi".into(), String::new()));
        let several = json!({"type": "user", "message": {"content":
            "<channel source=\"plugin:neomoon:user\" device=\"host\" ts=\"1\">\nmsg one\n</channel>\n<channel source=\"plugin:neomoon:user\" device=\"phone\" ts=\"2\">\nmsg two\n</channel>"}});
        assert_eq!(fifo_users(&several), vec![("\nmsg one\n".into(), "host".into()), ("\nmsg two\n".into(), "phone".into())]);
    }

    #[test]
    fn clean_strips_escape_sequences_and_control_characters() {
        assert_eq!(clean("a\u{1b}[31;1mb\u{1b}]0;title\u{7}c\u{1b}]8;;x\u{1b}\\d\u{1b}Me\u{0}f\r\u{7f}\u{85}g\th\ni"), "abcdefg\th\ni");
        assert_eq!(clean("plain ünïcode"), "plain ünïcode");
    }
}
