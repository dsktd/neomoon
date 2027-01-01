//! The tracker file as lines: a top-level heading per repo, an entry per issue under it
//! (`** STATE [#P] title  :tags:`, a `:PROPERTIES:` drawer with ID and CREATED, notes in the
//! LOGBOOK drawer), sub-issues as child headings. Every edit changes only the lines it
//! needs; the rest of the file stays byte for byte as it was.

use std::fmt::Write;

use anyhow::Result;
use anyhow::anyhow;

/// Column the tags of a heading end at when an edit sets them (Org's default).
const TAGS_COLUMN: usize = 77;
/// The place of a NEXT entry with no ORDER: after every other.
const UNORDERED: i64 = 1_000_000;
/// What a tracker file that does not exist yet, or its archive, starts with.
pub const HEADER: &str =
    "#+TODO: TODO NEXT DOING WAIT | DONE DROP\n#+STARTUP: overview logdrawer\n";

pub struct Doc {
    lines: Vec<String>,
    final_newline: bool,
    keywords: Vec<String>,
    done: Vec<String>,
}

/// The parts of a heading line, as byte ranges of it.
struct Head {
    keyword: Option<(usize, usize)>,
    priority: Option<(usize, usize)>,
    title: (usize, usize),
    tags: Vec<String>,
}

/// Where the planning line and the property drawer of an entry are.
struct Meta {
    plan: Option<usize>,
    props: Option<(usize, usize)>,
    /// The first line after both.
    after: usize,
}

fn level(line: &str) -> Option<usize> {
    let stars = line.bytes().take_while(|b| *b == b'*').count();
    (stars > 0 && line.as_bytes().get(stars) == Some(&b' ')).then_some(stars)
}

fn indent(level: usize) -> String {
    " ".repeat(level + 1)
}

fn skip_blanks(
    line: &str,
    from: usize,
) -> usize {
    from + line[from..].len() - line[from..].trim_start_matches([' ', '\t']).len()
}

/// Lisp's `string-to-number` for the integers the file holds.
fn number(text: &str) -> i64 {
    let text = text.trim_start();
    let end = text
        .char_indices()
        .find(|(i, c)| !(c.is_ascii_digit() || (*i == 0 && (*c == '-' || *c == '+'))))
        .map_or(text.len(), |(i, _)| i);
    text[..end].parse().unwrap_or(0)
}

fn is_planning(line: &str) -> bool {
    let line = line.trim_start();
    ["SCHEDULED:", "DEADLINE:", "CLOSED:"]
        .iter()
        .any(|p| line.starts_with(p))
}

/// `(key, value, where the value starts)` of a property line.
fn property(line: &str) -> Option<(&str, &str, usize)> {
    let rest = line.trim_start().strip_prefix(':')?;
    let colon = rest.find(':')?;
    let key = &rest[..colon];
    let value = &rest[colon + 1..];
    if key.is_empty()
        || key.contains(char::is_whitespace)
        || !(value.is_empty() || value.starts_with([' ', '\t']))
    {
        return None;
    }
    let value = value.trim_start();
    Some((key, value.trim_end(), line.len() - value.len()))
}

/// Org's `org-remove-indentation`: the smallest indentation of the text off every line.
fn dedent(text: &str) -> String {
    let least = text
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| l.len() - l.trim_start_matches([' ', '\t']).len())
        .min()
        .unwrap_or(0);
    let lines: Vec<&str> = text
        .split('\n')
        .map(|l| {
            let blanks = l.len() - l.trim_start_matches([' ', '\t']).len();
            &l[blanks.min(least)..]
        })
        .collect();
    lines.join("\n")
}

fn trim(text: &str) -> &str {
    text.trim_matches([' ', '\t', '\n', '\r'])
}

fn json(text: &str) -> String {
    let mut out = String::from("\"");
    for c in text.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\t' => out.push_str("\\t"),
            '\r' => out.push_str("\\r"),
            '\x08' => out.push_str("\\b"),
            '\x0c' => out.push_str("\\f"),
            c if c < ' ' => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn json_or_null(text: &Option<String>) -> String {
    text.as_deref().map_or("null".into(), json)
}

fn json_list(items: &[String]) -> String {
    format!("[{}]", items.join(","))
}

/// `2026-10-20 08:29` of `[2026-10-20 Tue 08:29]`: stamps in this form sort by time.
fn stamp_key(stamp: &str) -> Option<String> {
    let mut parts = stamp.trim_matches(['[', ']', '<', '>']).split_whitespace();
    let date = parts.next()?;
    let time = parts.find(|p| p.contains(':')).unwrap_or("00:00");
    Some(format!("{date} {time}"))
}

impl Doc {
    pub fn parse(text: &str) -> Doc {
        let final_newline = text.ends_with('\n');
        let mut lines: Vec<String> = text.split('\n').map(str::to_owned).collect();
        if final_newline || text.is_empty() {
            lines.pop();
        }
        let (mut keywords, mut done) = (Vec::new(), Vec::new());
        for line in &lines {
            let Some(rest) = line.strip_prefix("#+TODO:") else {
                continue;
            };
            let mut closed = false;
            for word in rest.split_whitespace() {
                if word == "|" {
                    closed = true;
                    continue;
                }
                let word = word.split('(').next().unwrap_or(word).to_owned();
                keywords.push(word.clone());
                if closed {
                    done.push(word);
                }
            }
            if !closed && let Some(last) = keywords.last() {
                done.push(last.clone());
            }
        }
        if keywords.is_empty() {
            keywords = vec!["TODO".into(), "DONE".into()];
            done = vec!["DONE".into()];
        }
        Doc {
            lines,
            final_newline,
            keywords,
            done,
        }
    }

    pub fn text(&self) -> String {
        let mut text = self.lines.join("\n");
        if self.final_newline && !self.lines.is_empty() {
            text.push('\n');
        }
        text
    }

    /// Insert LINES before line AT; the file ends in a newline then if they go last.
    fn insert(
        &mut self,
        at: usize,
        lines: Vec<String>,
    ) {
        if at >= self.lines.len() {
            self.final_newline = true;
        }
        self.lines.splice(at..at, lines);
    }

    // The shape of the file

    fn headings(&self) -> impl Iterator<Item = usize> + '_ {
        (0..self.lines.len()).filter(|i| level(&self.lines[*i]).is_some())
    }

    fn level(
        &self,
        i: usize,
    ) -> usize {
        level(&self.lines[i]).unwrap_or(0)
    }

    /// The line of the next heading of any level, or the end.
    fn entry_end(
        &self,
        i: usize,
    ) -> usize {
        (i + 1..self.lines.len())
            .find(|j| level(&self.lines[*j]).is_some())
            .unwrap_or(self.lines.len())
    }

    /// The line of the next heading that is not below the one at I, or the end.
    fn subtree_end(
        &self,
        i: usize,
    ) -> usize {
        let own = self.level(i);
        (i + 1..self.lines.len())
            .find(|j| level(&self.lines[*j]).is_some_and(|l| l <= own))
            .unwrap_or(self.lines.len())
    }

    fn parent(
        &self,
        i: usize,
    ) -> Option<usize> {
        let own = self.level(i);
        (0..i)
            .rev()
            .find(|j| level(&self.lines[*j]).is_some_and(|l| l < own))
    }

    fn top(
        &self,
        mut i: usize,
    ) -> usize {
        while let Some(parent) = self.parent(i) {
            i = parent;
        }
        i
    }

    fn head(
        &self,
        i: usize,
    ) -> Head {
        let line = &self.lines[i];
        let level = self.level(i);
        let mut at = skip_blanks(line, level);
        let word_end = line[at..].find([' ', '\t']).map_or(line.len(), |n| at + n);
        let mut keyword = None;
        if at < word_end && self.keywords.iter().any(|k| *k == line[at..word_end]) {
            keyword = Some((at, word_end));
            at = skip_blanks(line, word_end);
        }
        let bytes = line.as_bytes();
        let mut priority = None;
        if line[at..].starts_with("[#")
            && bytes.len() >= at + 4
            && bytes[at + 2].is_ascii_uppercase()
            && bytes[at + 3] == b']'
            && (bytes.len() == at + 4 || bytes[at + 4] == b' ')
        {
            priority = Some((at, at + 4));
            at = skip_blanks(line, at + 4);
        }
        let end = line.trim_end().len().max(at);
        let tail = &line[at..end];
        let word = tail.rfind([' ', '\t']).map_or(0, |n| n + 1);
        let token = &tail[word..];
        let mut tags = Vec::new();
        let mut title_end = end;
        if token.len() >= 3 && token.starts_with(':') && token.ends_with(':') {
            let names: Vec<&str> = token[1..token.len() - 1].split(':').collect();
            if names.iter().all(|n| {
                !n.is_empty() && n.chars().all(|c| c.is_alphanumeric() || "_@#%".contains(c))
            }) {
                tags = names.iter().map(|n| (*n).to_owned()).collect();
                title_end = line[..at + word].trim_end().len().max(at);
            }
        }
        Head {
            keyword,
            priority,
            title: (at, title_end),
            tags,
        }
    }

    fn state(
        &self,
        i: usize,
    ) -> Option<String> {
        let head = self.head(i);
        head.keyword.map(|(a, b)| self.lines[i][a..b].to_owned())
    }

    fn title(
        &self,
        i: usize,
    ) -> String {
        let (a, b) = self.head(i).title;
        self.lines[i][a..b].to_owned()
    }

    fn is_done(
        &self,
        i: usize,
    ) -> bool {
        self.state(i).is_some_and(|s| self.done.contains(&s))
    }

    fn meta(
        &self,
        i: usize,
    ) -> Meta {
        let end = self.entry_end(i);
        let mut after = i + 1;
        let mut plan = None;
        let mut props = None;
        if after < end && is_planning(&self.lines[after]) {
            plan = Some(after);
            after += 1;
        }
        if after < end
            && self.lines[after].trim() == ":PROPERTIES:"
            && let Some(last) = (after + 1..end).find(|j| self.lines[*j].trim() == ":END:")
        {
            props = Some((after, last));
            after = last + 1;
        }
        Meta { plan, props, after }
    }

    // Properties

    fn prop(
        &self,
        i: usize,
        key: &str,
    ) -> Option<String> {
        let (open, close) = self.meta(i).props?;
        self.lines[open + 1..close].iter().find_map(|line| {
            property(line)
                .filter(|(k, ..)| k.eq_ignore_ascii_case(key))
                .map(|(_, value, _)| value.to_owned())
        })
    }

    fn set_prop(
        &mut self,
        i: usize,
        key: &str,
        value: &str,
    ) -> Result<()> {
        if key.is_empty() || key.contains(|c: char| c.is_whitespace() || c == ':') {
            return Err(anyhow!("Not a property name: {key}"));
        }
        let meta = self.meta(i);
        let pad = indent(self.level(i));
        let (open, close) = match meta.props {
            Some(range) => range,
            None => {
                let drawer = vec![format!("{pad}:PROPERTIES:"), format!("{pad}:END:")];
                self.insert(meta.after, drawer);
                (meta.after, meta.after + 1)
            }
        };
        let found = (open + 1..close)
            .find(|j| property(&self.lines[*j]).is_some_and(|(k, ..)| k.eq_ignore_ascii_case(key)));
        match found {
            Some(j) => {
                let line = &self.lines[j];
                let (_, _, at) = property(line).unwrap();
                let mut prefix = line[..at].to_owned();
                if prefix.ends_with(':') {
                    prefix.push(' ');
                }
                self.lines[j] = format!("{prefix}{value}");
            }
            None => {
                let name = format!(":{}:", key.to_uppercase());
                self.insert(close, vec![format!("{pad}{name:<10} {value}")]);
            }
        }
        Ok(())
    }

    fn del_prop(
        &mut self,
        i: usize,
        key: &str,
    ) {
        if let Some((open, close)) = self.meta(i).props
            && let Some(j) = (open + 1..close).find(|j| {
                property(&self.lines[*j]).is_some_and(|(k, ..)| k.eq_ignore_ascii_case(key))
            })
        {
            self.lines.remove(j);
        }
    }

    fn closed(
        &self,
        i: usize,
    ) -> Option<String> {
        let line = &self.lines[self.meta(i).plan?];
        let from = line.find("CLOSED: ")? + "CLOSED: ".len();
        let len = line[from..].find(']')? + 1;
        Some(line[from..from + len].to_owned())
    }

    fn id_of(
        &self,
        i: usize,
    ) -> Option<u64> {
        self.prop(i, "ID").map(|id| number(&id).max(0) as u64)
    }

    fn find(
        &self,
        id: u64,
    ) -> Result<usize> {
        let id = id.to_string();
        self.headings()
            .find(|i| self.prop(*i, "ID").is_some_and(|v| v == id))
            .ok_or(anyhow!("No entry with id {id}"))
    }

    // Reading

    /// The entries with an ID, as heading lines, in file order.
    fn entries(&self) -> impl Iterator<Item = usize> + '_ {
        self.headings().filter(|i| self.prop(*i, "ID").is_some())
    }

    fn order(
        &self,
        i: usize,
    ) -> Option<i64> {
        self.prop(i, "ORDER").map(|o| number(&o))
    }

    pub fn list_json(
        &self,
        state: Option<&str>,
        tag: Option<&str>,
        repo: Option<&str>,
        id: Option<u64>,
    ) -> String {
        let items: Vec<String> = self
            .entries()
            .filter(|i| match state {
                None | Some("all") => true,
                Some("open") => !self.is_done(*i),
                Some("closed") => self.is_done(*i),
                Some(keyword) => self.state(*i).as_deref() == Some(&keyword.to_uppercase()),
            })
            .filter(|i| tag.is_none_or(|t| self.head(*i).tags.iter().any(|x| x == t)))
            .filter(|i| repo.is_none_or(|r| self.title(self.top(*i)) == r))
            .filter(|i| id.is_none_or(|id| self.id_of(*i) == Some(id)))
            .map(|i| self.json(i))
            .collect();
        json_list(&items)
    }

    /// The text after the entry's drawers up to its first child.
    fn body(
        &self,
        i: usize,
    ) -> String {
        let end = self.entry_end(i);
        let mut at = self.meta(i).after.min(end);
        while at < end {
            let line = self.lines[at].trim();
            if line.is_empty() || line.starts_with("CLOCK:") {
                at += 1;
            } else if line == ":LOGBOOK:" {
                match (at + 1..end).find(|j| self.lines[*j].trim() == ":END:") {
                    Some(last) => at = last + 1,
                    None => return String::new(),
                }
            } else {
                break;
            }
        }
        trim(&dedent(&self.lines[at..end].join("\n"))).to_owned()
    }

    /// The LOGBOOK notes of the entry, newest first as written: (time, text).
    fn notes(
        &self,
        i: usize,
    ) -> Vec<(String, String)> {
        let end = self.entry_end(i);
        let Some(open) = (i + 1..end).find(|j| self.lines[*j].trim() == ":LOGBOOK:") else {
            return Vec::new();
        };
        let close = (open + 1..end)
            .find(|j| self.lines[*j].trim() == ":END:")
            .unwrap_or(end);
        let mut notes = Vec::new();
        let mut at = open + 1;
        while at < close {
            let head = self.lines[at]
                .trim_start()
                .strip_prefix("- Note taken on ")
                .and_then(|r| r.strip_suffix(" \\\\"))
                .filter(|t| t.starts_with('[') && t.ends_with(']') && t.len() > 2);
            let Some(time) = head else {
                at += 1;
                continue;
            };
            let stop = (at + 1..close)
                .find(|j| self.lines[*j].trim_start().starts_with("- "))
                .unwrap_or(close);
            let text = self.lines[at + 1..stop].join("\n");
            notes.push((
                time.to_owned(),
                dedent(text.trim_end_matches([' ', '\t', '\n', '\r'])),
            ));
            at = stop;
        }
        notes
    }

    pub fn show_json(
        &self,
        id: u64,
    ) -> Result<String> {
        let i = self.find(id)?;
        let level = self.level(i);
        let notes: Vec<String> = self
            .notes(i)
            .iter()
            .map(|(time, text)| format!("{{\"time\":{},\"text\":{}}}", json(time), json(text)))
            .collect();
        let children: Vec<String> = (i + 1..self.subtree_end(i))
            .filter(|j| self.level(*j) == level + 1)
            .map(|j| self.json(j))
            .collect();
        let mut out = self.json(i);
        out.pop();
        Ok(format!(
            "{out},\"body\":{},\"notes\":{},\"children\":{}}}",
            json(&self.body(i)),
            json_list(&notes),
            json_list(&children)
        ))
    }

    /// Project bare-clone name (the :REPO: of the top-level heading, else its title), title and
    /// workspace of entry ID.
    pub fn link(
        &self,
        id: u64,
    ) -> Result<(String, String, String)> {
        let i = self.find(id)?;
        let top = self.top(i);
        Ok((
            self.prop(top, "REPO").unwrap_or_else(|| self.title(top)),
            self.title(i),
            self.prop(i, "WORKSPACE").unwrap_or_default(),
        ))
    }

    // The NEXT queue

    /// The NEXT entries in queue order.
    fn queue(&self) -> Vec<usize> {
        let mut queue: Vec<usize> = self
            .entries()
            .filter(|i| self.state(*i).as_deref() == Some("NEXT"))
            .collect();
        queue.sort_by_key(|i| (self.order(*i).unwrap_or(UNORDERED), self.id_of(*i)));
        queue
    }

    fn last_order(&self) -> i64 {
        self.headings()
            .filter(|i| self.state(*i).as_deref() == Some("NEXT"))
            .filter_map(|i| self.order(i))
            .fold(0, i64::max)
    }

    /// The manager's NEXT entries in queue order, each with its brief resolved to the text of
    /// the file the BRIEF property names (the brief itself otherwise).
    pub fn next_json(&self) -> String {
        let items: Vec<String> = self
            .queue()
            .into_iter()
            .filter(|i| self.prop(*i, "OWNER").is_none_or(|o| o == "manager"))
            .map(|i| {
                let file = self
                    .prop(i, "BRIEF")
                    .filter(|b| !b.contains('\n'))
                    .map(|b| expand(&b))
                    .and_then(|f| std::fs::read_to_string(&f).ok().map(|t| (f, t)));
                self.json_with(i, file)
            })
            .collect();
        json_list(&items)
    }

    // Writing

    pub fn max_id(&self) -> u64 {
        self.headings()
            .filter_map(|i| self.id_of(i))
            .max()
            .unwrap_or(0)
    }

    /// The index to insert at when the repo's subtree grows, the repo made when missing.
    fn repo_end(
        &mut self,
        repo: &str,
    ) -> usize {
        let heading = format!("* {repo}");
        match self.lines.iter().position(|l| l.trim_end() == heading) {
            Some(i) => self.subtree_end(i),
            None => {
                self.final_newline = true;
                self.lines.push(heading);
                self.lines.len()
            }
        }
    }

    /// Add a TODO entry under REPO, or under entry PARENT; its id. ABOVE is the highest id
    /// elsewhere (the archive).
    #[allow(clippy::too_many_arguments)]
    pub fn add(
        &mut self,
        above: u64,
        repo: &str,
        title: &str,
        body: Option<&str>,
        priority: Option<&str>,
        tags: &[String],
        parent: Option<u64>,
        stamp: &str,
    ) -> Result<u64> {
        let priority = priority.map(letter).transpose()?;
        check_tags(tags)?;
        let id = self.max_id().max(above) + 1;
        let (level, at) = match parent {
            Some(parent) => {
                let p = self.find(parent)?;
                (self.level(p) + 1, self.subtree_end(p))
            }
            None => (2, self.repo_end(repo)),
        };
        let mut heading = format!("{} TODO ", "*".repeat(level));
        if let Some(priority) = priority {
            let _ = write!(heading, "[#{priority}] ");
        }
        heading.push_str(title);
        let pad = indent(level);
        let mut block = vec![
            align(&heading, tags),
            format!("{pad}:PROPERTIES:"),
            format!("{pad}{:<10} {id}", ":ID:"),
            format!("{pad}{:<10} {}", ":CREATED:", stamp),
            format!("{pad}:END:"),
        ];
        for line in body.map_or(Vec::new(), |b| b.split('\n').collect()) {
            block.push(if line.is_empty() {
                String::new()
            } else {
                format!("{pad}{line}")
            });
        }
        self.insert(at, block);
        Ok(id)
    }

    pub fn set_state(
        &mut self,
        id: u64,
        state: &str,
        stamp: &str,
    ) -> Result<()> {
        let i = self.find(id)?;
        let state = state.to_uppercase();
        if !self.keywords.contains(&state) {
            return Err(anyhow!(
                "No state {state}; the file has {}",
                self.keywords.join(" ")
            ));
        }
        let was = self.is_done(i);
        let head = self.head(i);
        let line = &self.lines[i];
        self.lines[i] = match head.keyword {
            Some((a, b)) => format!("{}{state}{}", &line[..a], &line[b..]),
            None => {
                let at = head.priority.map_or(head.title.0, |p| p.0);
                format!("{}{state} {}", &line[..at], &line[at..])
            }
        };
        let now = self.done.contains(&state);
        if now && !was {
            self.add_closed(i, &stamp);
        } else if !now && was {
            self.remove_closed(i);
        }
        // The queue's place: a new NEXT entry goes last, any other state leaves it
        if state == "NEXT" {
            if self.prop(i, "ORDER").is_none() {
                let last = self.last_order() + 1;
                self.set_prop(i, "ORDER", &last.to_string())?;
            }
        } else {
            self.del_prop(i, "ORDER");
        }
        Ok(())
    }

    fn add_closed(
        &mut self,
        i: usize,
        stamp: &str,
    ) {
        let pad = indent(self.level(i));
        match self.meta(i).plan {
            Some(j) => {
                let rest = self.lines[j].trim_start().to_owned();
                self.lines[j] = format!("{pad}CLOSED: {stamp} {rest}");
            }
            None => self.lines.insert(i + 1, format!("{pad}CLOSED: {stamp}")),
        }
    }

    fn remove_closed(
        &mut self,
        i: usize,
    ) {
        let Some(j) = self.meta(i).plan else { return };
        let line = &self.lines[j];
        let Some(from) = line.find("CLOSED: ") else {
            return;
        };
        let to = line[from..]
            .find(']')
            .map_or(line.len(), |n| skip_blanks(line, from + n + 1));
        let rest = format!("{}{}", &line[..from], &line[to..]);
        if rest.trim().is_empty() {
            self.lines.remove(j);
        } else {
            self.lines[j] = rest.trim_end().to_owned();
        }
    }

    pub fn note(
        &mut self,
        id: u64,
        text: &str,
        stamp: &str,
    ) -> Result<()> {
        let i = self.find(id)?;
        let end = self.entry_end(i);
        let after = self.meta(i).after;
        let pad = indent(self.level(i));
        let at = match (after..end).find(|j| self.lines[*j].trim() == ":LOGBOOK:") {
            Some(open) => open + 1,
            None => {
                self.insert(
                    after,
                    vec![format!("{pad}:LOGBOOK:"), format!("{pad}:END:")],
                );
                after + 1
            }
        };
        let line = &self.lines[at];
        let pad = " ".repeat(line.len() - line.trim_start().len());
        let mut block = vec![format!("{pad}- Note taken on {} \\\\", stamp)];
        for line in text.split('\n') {
            block.push(if line.is_empty() {
                String::new()
            } else {
                format!("{pad}  {line}")
            });
        }
        self.insert(at, block);
        Ok(())
    }

    /// Set PROPERTY of entry ID to VALUE; PRIORITY and TITLE set those.
    pub fn set(
        &mut self,
        id: u64,
        property: &str,
        value: &str,
    ) -> Result<()> {
        let i = self.find(id)?;
        match property.to_uppercase().as_str() {
            "PRIORITY" => {
                let letter = letter(value)?;
                let head = self.head(i);
                let line = &self.lines[i];
                self.lines[i] = match head.priority {
                    Some((a, b)) => format!("{}[#{letter}]{}", &line[..a], &line[b..]),
                    None => format!(
                        "{}[#{letter}] {}",
                        &line[..head.title.0],
                        &line[head.title.0..]
                    ),
                };
            }
            "TITLE" => {
                let (a, b) = self.head(i).title;
                let line = &self.lines[i];
                self.lines[i] = format!("{}{value}{}", &line[..a], &line[b..]);
            }
            name => self.set_prop(i, name, value)?,
        }
        Ok(())
    }

    /// Add or remove TAG on entry ID; ACTION is "add" or "del".
    pub fn tag(
        &mut self,
        id: u64,
        action: &str,
        tag: &str,
    ) -> Result<()> {
        let i = self.find(id)?;
        let mut tags = self.head(i).tags;
        match action {
            "add" => {
                tags.retain(|t| t != tag);
                tags.insert(0, tag.to_owned());
            }
            "del" => tags.retain(|t| t != tag),
            _ => return Err(anyhow!("No tag action {action}")),
        }
        check_tags(&tags)?;
        let (_, end) = self.head(i).title;
        let line = &self.lines[i];
        self.lines[i] = align(&line[..end], &tags);
        Ok(())
    }

    /// Move NEXT entry ID in the queue; the whole queue is numbered 1..n again.
    pub fn move_to(
        &mut self,
        id: u64,
        place: &str,
    ) -> Result<()> {
        let ids: Vec<u64> = self
            .queue()
            .into_iter()
            .filter_map(|i| self.id_of(i))
            .collect();
        let at = ids
            .iter()
            .position(|x| *x == id)
            .ok_or(anyhow!("Entry {id} is not NEXT"))?;
        let rest: Vec<u64> = ids.iter().copied().filter(|x| *x != id).collect();
        let to = match place {
            "up" => at.saturating_sub(1),
            "down" => (at + 1).min(rest.len()),
            "top" => 0,
            "bottom" => rest.len(),
            _ => return Err(anyhow!("No move {place}")),
        };
        let order = rest[..to].iter().chain([&id]).chain(&rest[to..]);
        for (n, one) in order.enumerate() {
            let i = self.find(*one)?;
            self.set_prop(i, "ORDER", &(n + 1).to_string())?;
        }
        Ok(())
    }

    /// Cut the closed level-2 entries closed before CUTOFF (`2026-12-01 15:00`): (id, repo, subtree lines).
    pub fn archive(
        &mut self,
        cutoff: &str,
    ) -> Vec<(Option<u64>, String, Vec<String>)> {
        let old: Vec<usize> = self
            .headings()
            .filter(|i| {
                self.level(*i) == 2
                    && self.is_done(*i)
                    && self
                        .closed(*i)
                        .and_then(|c| stamp_key(&c))
                        .is_some_and(|t| t.as_str() < cutoff)
            })
            .collect();
        let mut moved = Vec::new();
        for i in old.into_iter().rev() {
            let repo = self.parent(i).map_or(String::new(), |p| self.title(p));
            let id = self.id_of(i);
            let end = self.subtree_end(i);
            moved.push((id, repo, self.lines.drain(i..end).collect()));
        }
        moved.reverse();
        moved
    }

    /// Paste the entries `archive` cut, each at the end of its repo.
    pub fn paste(
        &mut self,
        moved: Vec<(Option<u64>, String, Vec<String>)>,
    ) {
        for (_, repo, lines) in moved {
            let at = self.repo_end(&repo);
            self.insert(at, lines);
        }
    }
}

/// A priority letter, A to C.
fn letter(text: &str) -> Result<char> {
    let c = text.chars().next().map_or('\0', |c| c.to_ascii_uppercase());
    if ('A'..='C').contains(&c) {
        Ok(c)
    } else {
        Err(anyhow!("Priority must be between `A' and `C'"))
    }
}

fn check_tags(tags: &[String]) -> Result<()> {
    match tags
        .iter()
        .find(|t| t.is_empty() || !t.chars().all(|c| c.is_alphanumeric() || "_@#%".contains(c)))
    {
        Some(tag) => Err(anyhow!("Not a tag: {tag:?}")),
        None => Ok(()),
    }
}

/// HEADING with TAGS right-aligned to column 77 (one space at least).
fn align(
    heading: &str,
    tags: &[String],
) -> String {
    let heading = heading.trim_end();
    if tags.is_empty() {
        return heading.to_owned();
    }
    let tags = format!(":{}:", tags.join(":"));
    let gap = TAGS_COLUMN
        .saturating_sub(heading.chars().count() + tags.chars().count())
        .max(1);
    format!("{heading}{}{tags}", " ".repeat(gap))
}

/// A path with a leading `~` made the home directory.
fn expand(path: &str) -> String {
    match path.strip_prefix('~') {
        Some(rest) if rest.is_empty() || rest.starts_with('/') => {
            format!("{}{rest}", std::env::var("HOME").unwrap_or_default())
        }
        _ => path.to_owned(),
    }
}

impl Doc {
    /// The JSON object of the entry at line I.
    fn json(
        &self,
        i: usize,
    ) -> String {
        self.json_with(i, None)
    }

    /// The entry's JSON; with a FILE and its text the brief is the text and `brief-file` the name.
    fn json_with(
        &self,
        i: usize,
        file: Option<(String, String)>,
    ) -> String {
        let head = self.head(i);
        let text = |key| json_or_null(&self.prop(i, key));
        let number = |n: Option<u64>| n.map_or("null".into(), |n| n.to_string());
        let priority = head
            .priority
            .map(|(a, _)| json(&self.lines[i][a + 2..a + 3]));
        let tags: Vec<String> = head.tags.iter().map(|t| json(t)).collect();
        let (brief_file, brief) = match &file {
            Some((name, text)) => (Some(json(name)), json(trim(text))),
            None => (None, text("BRIEF")),
        };
        let mut fields = Vec::new();
        fields.extend(brief_file.map(|f| ("brief-file", f)));
        fields.extend([
            ("id", number(self.id_of(i))),
            ("state", json_or_null(&self.state(i))),
            ("priority", priority.unwrap_or("null".into())),
            ("title", json(&self.title(i))),
            ("repo", json(&self.title(self.top(i)))),
            ("parent", number(self.parent(i).and_then(|p| self.id_of(p)))),
            ("tags", json_list(&tags)),
            ("owner", text("OWNER")),
            ("queue", text("QUEUE")),
            ("workspace", text("WORKSPACE")),
            ("milestone", text("MILESTONE")),
            (
                "order",
                self.order(i).map_or("null".into(), |n| n.to_string()),
            ),
            ("agent", text("AGENT")),
            ("brief", brief),
            ("model", text("MODEL")),
            ("go", self.prop(i, "GO").is_some().to_string()),
            ("created", text("CREATED")),
            ("closed", json_or_null(&self.closed(i))),
        ]);
        let fields: Vec<String> = fields.iter().map(|(k, v)| format!("\"{k}\":{v}")).collect();
        format!("{{{}}}", fields.join(","))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "\
#+TODO: TODO NEXT DOING WAIT | DONE DROP
#+STARTUP: overview logdrawer
* repoa
** DONE [#C] Old thing  :x:
   CLOSED: [2026-01-02 Fri 10:00]
   :PROPERTIES:
   :ID:       1
   :CREATED:  [2026-01-01 Thu 09:00]
   :END:
   :LOGBOOK:
   - Note taken on [2026-01-02 Fri 10:00] \\\\
     closed it
     - sub bullet
   - Note taken on [2026-01-01 Thu 12:00] \\\\
     first
   :END:
   Body line one.

   Body line two.
*** TODO child
    :PROPERTIES:
    :ID:       3
    :END:
** TODO Second
   :PROPERTIES:
   :ID:       2
   :OWNER:    manager
   :END:
   text
* repob
** NEXT [#A] Queue one
   :PROPERTIES:
   :ID:       5
   :ORDER:    1
   :END:
";

    const STAMP: &str = "[2026-12-12 Sat 15:00]";

    fn doc() -> Doc {
        Doc::parse(SAMPLE)
    }

    #[test]
    fn untouched_text_round_trips() {
        assert_eq!(doc().text(), SAMPLE);
        let bare = SAMPLE.trim_end();
        assert_eq!(Doc::parse(bare).text(), bare);
    }

    #[test]
    fn list_filters_and_names_every_field() {
        let d = doc();
        let ids = |s| {
            let list = d.list_json(s, None, None, None);
            list.split("{\"id\":")
                .skip(1)
                .map(|e| e.split(',').next().unwrap().to_owned())
                .collect::<Vec<_>>()
        };
        assert_eq!(ids(None), ["1", "3", "2", "5"]);
        assert_eq!(ids(Some("open")), ["3", "2", "5"]);
        assert_eq!(ids(Some("closed")), ["1"]);
        assert_eq!(ids(Some("next")), ["5"]);
        assert_eq!(
            d.list_json(None, Some("x"), None, None)
                .matches("\"id\"")
                .count(),
            1
        );
        assert_eq!(
            d.list_json(None, None, Some("repob"), None)
                .matches("\"id\"")
                .count(),
            1
        );
        assert_eq!(
            d.list_json(None, None, None, Some(1)),
            "[{\"id\":1,\"state\":\"DONE\",\"priority\":\"C\",\"title\":\"Old thing\",\"repo\":\"repoa\",\
             \"parent\":null,\"tags\":[\"x\"],\"owner\":null,\"queue\":null,\"workspace\":null,\
             \"milestone\":null,\"order\":null,\"agent\":null,\"brief\":null,\"model\":null,\
             \"go\":false,\"created\":\"[2026-01-01 Thu 09:00]\",\"closed\":\"[2026-01-02 Fri 10:00]\"}]"
        );
        let child = d.list_json(None, None, None, Some(3));
        assert!(
            child.contains("\"repo\":\"repoa\",\"parent\":1,"),
            "{child}"
        );
    }

    #[test]
    fn show_has_body_notes_and_children() {
        let shown = doc().show_json(1).unwrap();
        assert!(
            shown.contains("\"body\":\"Body line one.\\n\\nBody line two.\""),
            "{shown}"
        );
        // A note ends at the next bullet, a sub bullet included
        assert!(shown.contains(
            "\"notes\":[{\"time\":\"[2026-01-02 Fri 10:00]\",\"text\":\"closed it\"},\
             {\"time\":\"[2026-01-01 Thu 12:00]\",\"text\":\"first\"}]"
        ));
        assert!(shown.contains("\"children\":[{\"id\":3,"));
        assert!(doc().show_json(2).unwrap().contains("\"body\":\"text\""));
        assert!(doc().show_json(9).is_err());
    }

    #[test]
    fn add_goes_last_under_its_repo() {
        let mut d = doc();
        let tags = vec!["a".to_owned(), "b".to_owned()];
        let id = d
            .add(
                7,
                "repoa",
                "New one",
                Some("one\n\ntwo"),
                Some("b"),
                &tags,
                None,
                STAMP,
            )
            .unwrap();
        assert_eq!(id, 8);
        let block = "** TODO [#B] New one {}:a:b:
   :PROPERTIES:
   :ID:       8
   :CREATED:  [2026-12-12 Sat 15:00]
   :END:
   one

   two
"
        .replace("{}", &" ".repeat(51));
        assert_eq!(
            d.text(),
            SAMPLE.replace("* repob\n", &format!("{block}* repob\n"))
        );
        assert_eq!(block.lines().next().unwrap().len(), 77);
        // A sub-issue goes into its parent's subtree, one level down; a new repo ends the file
        let sub = d
            .add(0, "", "Sub", None, None, &[], Some(2), STAMP)
            .unwrap();
        assert!(
            d.text()
                .contains("text\n*** TODO Sub\n    :PROPERTIES:\n    :ID:       9\n"),
            "{sub}"
        );
        d.add(0, "repoc", "T", None, None, &[], None, STAMP)
            .unwrap();
        assert!(d.text().ends_with("* repoc\n** TODO T\n   :PROPERTIES:\n   :ID:       10\n   :CREATED:  [2026-12-12 Sat 15:00]\n   :END:\n"));
        assert!(
            d.add(0, "repoa", "T", None, Some("z"), &[], None, STAMP)
                .is_err()
        );
    }

    #[test]
    fn state_closes_opens_and_queues() {
        let mut d = doc();
        d.set_state(2, "done", STAMP).unwrap();
        assert_eq!(
            d.text(),
            SAMPLE.replace(
                "** TODO Second\n",
                "** DONE Second\n   CLOSED: [2026-12-12 Sat 15:00]\n"
            )
        );
        d.set_state(2, "next", STAMP).unwrap();
        assert_eq!(
            d.text(),
            SAMPLE
                .replace("** TODO Second\n", "** NEXT Second\n")
                .replace(
                    "   :OWNER:    manager\n",
                    "   :OWNER:    manager\n   :ORDER:    2\n"
                )
        );
        // Reopening a closed entry drops its CLOSED line
        d.set_state(1, "doing", STAMP).unwrap();
        assert!(
            d.text()
                .contains("** DOING [#C] Old thing  :x:\n   :PROPERTIES:")
        );
        // Leaving NEXT drops the ORDER
        d.set_state(5, "wait", STAMP).unwrap();
        assert!(
            d.text()
                .ends_with("** WAIT [#A] Queue one\n   :PROPERTIES:\n   :ID:       5\n   :END:\n")
        );
        assert!(d.set_state(2, "bogus", STAMP).is_err());
    }

    #[test]
    fn note_goes_first_in_the_logbook_or_makes_one() {
        let mut d = doc();
        d.note(1, "two\n\nlines", STAMP).unwrap();
        assert!(d.text().contains(
            "   :LOGBOOK:\n   - Note taken on [2026-12-12 Sat 15:00] \\\\\n     two\n\n     lines\n   - Note taken on [2026-01-02"
        ));
        d.note(2, "hello", STAMP).unwrap();
        assert!(d.text().contains(
            "   :END:\n   :LOGBOOK:\n   - Note taken on [2026-12-12 Sat 15:00] \\\\\n     hello\n   :END:\n   text\n"
        ));
        assert_eq!(d.notes(d.find(2).unwrap())[0].1, "hello");
    }

    #[test]
    fn set_and_tag_change_one_line() {
        let mut d = doc();
        d.set(2, "workspace", "2-second").unwrap();
        d.set(2, "owner", "bolt").unwrap();
        d.set(2, "title", "Renamed").unwrap();
        d.set(2, "priority", "a").unwrap();
        assert_eq!(
            d.text(),
            SAMPLE
                .replace("** TODO Second\n", "** TODO [#A] Renamed\n")
                .replace(
                    "   :OWNER:    manager\n",
                    "   :OWNER:    bolt\n   :WORKSPACE: 2-second\n"
                )
        );
        d.set(1, "priority", "b").unwrap();
        d.set(1, "title", "Older").unwrap();
        assert!(d.text().contains("** DONE [#B] Older  :x:\n"));
        d.tag(2, "add", "q").unwrap();
        d.tag(2, "add", "r").unwrap();
        d.tag(1, "del", "x").unwrap();
        let text = d.text();
        assert!(text.contains("** DONE [#B] Older\n"));
        assert!(
            text.contains(":r:q:\n")
                && text
                    .lines()
                    .any(|l| l.starts_with("** TODO [#A] Renamed") && l.len() == 77)
        );
        assert!(d.set(2, "priority", "x").is_err() && d.tag(2, "flip", "q").is_err());
    }

    #[test]
    fn move_renumbers_the_queue() {
        let mut d = doc();
        d.set_state(2, "next", STAMP).unwrap();
        d.set_state(3, "next", STAMP).unwrap();
        let order = |d: &Doc| {
            d.queue()
                .into_iter()
                .filter_map(|i| d.id_of(i))
                .collect::<Vec<_>>()
        };
        assert_eq!(order(&d), [5, 2, 3]);
        d.move_to(3, "top").unwrap();
        assert_eq!(order(&d), [3, 5, 2]);
        d.move_to(3, "down").unwrap();
        d.move_to(2, "up").unwrap();
        assert_eq!(order(&d), [5, 2, 3]);
        d.move_to(5, "bottom").unwrap();
        assert_eq!(order(&d), [2, 3, 5]);
        let orders: Vec<_> = d.queue().into_iter().filter_map(|i| d.order(i)).collect();
        assert_eq!(orders, [1, 2, 3]);
        assert!(d.move_to(1, "up").is_err() && d.move_to(2, "sideways").is_err());
        // The manager's queue leaves out another role's entries
        d.set(2, "owner", "bolt").unwrap();
        let next = d.next_json();
        assert!(!next.contains("\"id\":2,") && next.contains("\"id\":3,"));
    }

    #[test]
    fn archive_cuts_old_closed_subtrees_into_their_repo() {
        let mut d = doc();
        let moved = d.archive("2026-11-28 15:00");
        assert_eq!(moved.len(), 1);
        assert_eq!((moved[0].0, moved[0].1.as_str()), (Some(1), "repoa"));
        let cut = SAMPLE.find("** DONE").unwrap()..SAMPLE.find("** TODO Second").unwrap();
        assert_eq!(
            d.text(),
            format!("{}{}", &SAMPLE[..cut.start], &SAMPLE[cut.end..])
        );
        let mut archive = Doc::parse(HEADER);
        archive.paste(moved);
        assert_eq!(archive.text(), format!("{HEADER}* repoa\n{}", &SAMPLE[cut]));
        assert_eq!(archive.max_id(), 3);
        // Closed less than 14 days ago stays
        assert!(doc().archive("2025-12-27 00:00").is_empty());
    }

    #[test]
    fn link_names_the_project() {
        assert_eq!(
            doc().link(3).unwrap(),
            ("repoa".into(), "child".into(), String::new())
        );
    }
}
