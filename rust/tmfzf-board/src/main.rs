// tmfzf-board: the optional Rust/ratatui half of tmux-fzf.
//
// Data contract: the bash plugin's `scripts/.pane-render agents` — one line
// per agent pane, \x1f-separated: id, target, path, kind, state. Agent
// detection, sidecar resolution and state inference stay in bash; this binary
// renders, animates and navigates, so the two halves never disagree.
//
//   tmfzf-board            live board (ratatui TUI)
//   tmfzf-board status     one-shot state summary, plain text
//   tmfzf-board --help     usage
//
// Clipboard: `y` yanks the selected agent's visible pane content and `c`
// opens a tmux-buffer history; both copy through the user's own sink chain
// (~/.local/bin/clipcopy, else pbcopy/wl-copy/xclip/xsel) and always land in
// a tmux buffer too, so paste-buffer works even with no system clipboard.
//
// `agent-hub.sh sidebar open` launches the board when this binary has been
// built, and falls back to the bash watch loop otherwise.
use std::io::{self, Read, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crossterm::event::{self, Event, KeyCode, KeyEventKind};
use ratatui::backend::CrosstermBackend;
use ratatui::layout::{Alignment, Constraint, Direction, Layout, Margin};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Borders, Gauge, List, ListItem, ListState, Paragraph, Sparkline};
use ratatui::Terminal;

const SPIN: [&str; 8] = ["\u{28fd}", "\u{28fe}", "\u{28fb}", "\u{28df}", "\u{28cf}", "\u{28e7}", "\u{28e6}", "\u{28e4}"];
const REFRESH: Duration = Duration::from_secs(2);
const FRAME: Duration = Duration::from_millis(100);
const YANK_BUFFER: &str = "tmfzf-yank";

struct Agent {
    target: String,
    path: String,
    kind: String,
    state: String,
    detail: String,
}

struct Buf {
    name: String,
    size: String,
    preview: String,
}

// MRU state lives in the same per-namespace append-only logs the bash half
// writes: one key per line, newest last. record is a single O_APPEND write,
// top aggregates counts and recency from one read pass, prune dedupes keeping
// the newest occurrence and caps the log. The pane liveness filter stays on
// the bash side because it needs tmux; everything here is file-state only.
fn mru_dir() -> std::path::PathBuf {
    let base = std::env::var("XDG_CACHE_HOME")
        .ok()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var("HOME")
                .map(|h| std::path::PathBuf::from(h).join(".cache"))
                .unwrap_or_default()
        });
    base.join("tmux-fzf-mru")
}

fn mru_ns(ns: &str) -> String {
    ns.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

fn mru_path(ns: &str) -> std::path::PathBuf {
    mru_dir().join(mru_ns(ns))
}

fn mru_top_rows(text: &str) -> Vec<(u64, String)> {
    let mut map: std::collections::HashMap<String, (u64, usize)> = Default::default();
    let total = text.lines().count();
    for (i, line) in text.lines().enumerate() {
        let entry = map.entry(line.to_string()).or_insert((0, 0));
        entry.0 += 1;
        entry.1 = i;
    }
    let mut rows: Vec<(u64, usize, String)> = map
        .into_iter()
        .map(|(k, (c, last))| (c, total - 1 - last, k))
        .collect();
    // count desc, then recency, then key: the same order the awk/sort fallback
    // produces under LC_ALL=C
    rows.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)).then(a.2.cmp(&b.2)));
    rows.into_iter().map(|(c, _, k)| (c, k)).collect()
}

fn mru_cmd(args: Vec<String>) -> io::Result<()> {
    let sub = args.first().map(String::as_str).unwrap_or("");
    let ns = args.get(1).map(String::as_str).unwrap_or("pane");
    match sub {
        "record" => {
            let key = args.get(2).cloned().unwrap_or_default();
            if std::env::var("TMUX_FZF_MRU").as_deref() == Ok("0") || key.is_empty() {
                return Ok(());
            }
            std::fs::create_dir_all(mru_dir())?;
            use std::io::Write;
            let mut file = std::fs::OpenOptions::new()
                .append(true)
                .create(true)
                .open(mru_path(ns))?;
            writeln!(file, "{key}")?;
        }
        "last" => {
            let text = std::fs::read_to_string(mru_path(ns)).unwrap_or_default();
            if let Some(line) = text.lines().last() {
                println!("{line}");
            }
        }
        "top" => {
            let n: usize = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(0);
            let text = std::fs::read_to_string(mru_path(ns)).unwrap_or_default();
            let rows = mru_top_rows(&text);
            let rows = if n > 0 { &rows[..n.min(rows.len())] } else { &rows[..] };
            for (count, key) in rows {
                println!("{count}\x1f{key}");
            }
        }
        "footer" => {
            let text = std::fs::read_to_string(mru_path(ns)).unwrap_or_default();
            if let Some(line) = text.lines().last().filter(|l| !l.is_empty()) {
                // byte-for-byte the same prefix `cut -c1-48` would emit
                let bytes = line.as_bytes();
                let mut out: Vec<u8> = Vec::with_capacity(9 + bytes.len().min(48));
                out.extend_from_slice("★ last: ".as_bytes());
                out.extend_from_slice(&bytes[..bytes.len().min(48)]);
                io::stdout().write_all(&out)?;
            }
        }
        "prune" => {
            let cap: usize = if ns == "pane" { 200 } else { 500 };
            let text = std::fs::read_to_string(mru_path(ns)).unwrap_or_default();
            let lines: Vec<&str> = text.lines().collect();
            let mut seen: std::collections::HashSet<String> = Default::default();
            let mut keep: Vec<usize> = Vec::new();
            let mut i = lines.len();
            let mut n = 0;
            while i > 0 && n < cap {
                i -= 1;
                if seen.contains(lines[i]) {
                    continue;
                }
                seen.insert(lines[i].to_string());
                keep.push(i);
                n += 1;
            }
            keep.sort_unstable();
            let mut out = String::new();
            for i in keep {
                out.push_str(lines[i]);
                out.push('\n');
            }
            std::fs::write(mru_path(ns), out)?;
        }
        "file" => println!("{}", mru_path(ns).display()),
        other => {
            eprintln!("tmfzf-board mru: unknown subcommand '{other}'");
            std::process::exit(2);
        }
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// compute_snapshot port: the whole snapshot in one pass — tmux list-panes,
// the process-tree walk that finds agent panes, the tmux-agent-status
// sidecar resolution (including the wait-expiry cleanup and the status-file
// rewrite that mirrors their reader), and the per-directory git badge cache.
// Prints labeled blocks the bash half parses back into its globals, so the
// two halves cannot drift: same fields, same order, same side effects.
// ---------------------------------------------------------------------------
const AGENT_NAMES: [&str; 13] = [
    "claude", "codex", "gemini", "aider", "copilot", "cursor-agent", "opencode", "crush", "amp",
    "qwen", "droid", "omp", "pi",
];
const LAUNCHERS: [&str; 4] = ["env", "command", "exec", "nohup"];
// The foreground commands that read as "a shell at its prompt": a
// non-agent pane running one of these stays stateless, any other
// non-agent command reads busy (the native running state).
const SHELL_NAMES: [&str; 12] = [
    "zsh", "bash", "sh", "dash", "fish", "ksh", "mksh", "csh", "tcsh", "nu", "elvish", "xonsh",
];
const BUSY_MARKS: [&str; 41] = [
    // dots / dots2 / dots3, the plugin's own spinner frames, omp's 8-frame
    // set (the four frames after \u{2838} were missing and made an omp turn
    // read as not running for most of the cycle), stars, and the phrases
    "\u{280b}", "\u{2819}", "\u{2839}", "\u{2838}", "\u{283c}", "\u{2834}", "\u{2826}", "\u{2827}",
    "\u{2807}", "\u{280f}", "\u{28fe}", "\u{28fd}", "\u{28fb}", "\u{28ff}", "\u{28ef}", "\u{28f7}",
    "\u{28df}", "\u{2722}", "\u{2733}", "\u{2736}", "\u{273b}", "\u{273d}", "\u{2726}",
    "esc to interrupt", "Thinking",
    "\u{281a}", "\u{281e}", "\u{2816}", "\u{2832}", "\u{2833}", "\u{2813}",
    "\u{28bf}", "\u{287f}", "\u{28cf}", "\u{28e7}", "\u{28e6}", "\u{28e4}",
    "\u{2846}", "\u{28b0}", "\u{28c4}", "\u{28e0}",
];
/// The leftmost busy mark in a capture — the spinner token. Only the token
/// (the rotating frame) is compared across refreshes, so unrelated output
/// changing in the pane's last lines does not read as spinner rotation.
fn busy_sig(captured: &str) -> &'static str {
    let mut best: Option<(usize, &'static str)> = None;
    for &m in BUSY_MARKS.iter() {
        if let Some(p) = captured.find(m) {
            if best.map_or(true, |(bp, _)| p < bp) {
                best = Some((p, m));
            }
        }
    }
    best.map(|(_, m)| m).unwrap_or("")
}
/// The questions agents print while waiting for an answer. The question
/// scrolls out of the pane once it is answered, so this self-refreshes
/// where a sidecar file would stay pinned.
const ASK_MARKS: [&str; 13] = [
    "do you want", "Do you want", "yes/no", "Yes/no", "[y/N]", "[y/n]", "(y/n)",
    "allow this", "Allow this", "approve this", "Approve this",
    "press enter", "Press Enter",
];
/// Structural busy detection (recon's pane_status, src/session.rs:1176): a
/// line whose trimmed content starts with ⏺ (U+23FA, claude's activity
/// glyph) or · (U+00B7, the progress middle dot) and contains the ellipsis
/// … reads as working. Only the line-initial form counts — · is the detail
/// separator everywhere else, so a mid-line dot never reads busy. Returns
/// the glyph, which doubles as the busy token: mirroring the bash half's
/// busy_struct, a frozen line is demoted by the rotation check and a
/// rotating one reads running.
fn busy_struct(captured: &str) -> &'static str {
    for line in captured.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(first) = trimmed.chars().next() {
            if trimmed.contains('\u{2026}') {
                if first == '\u{23fa}' {
                    return "⏺";
                }
                if first == '\u{00b7}' {
                    return "·";
                }
            }
        }
    }
    ""
}
/// FNV-1a/32 over the captured screen's bytes: the compact fingerprint the
/// per-pane cap sample stores beside the busy token. Two refreshes that saw
/// the same token AND the same fingerprint saw the same screen — a frozen
/// remnant; a differing fingerprint means the screen is still changing even
/// when the spinner frame itself did not move. Mirrors the bash half's
/// cap_fingerprint: the same bytes, the same 32-bit FNV multiply-wrap.
fn cap_fingerprint(text: &str) -> u32 {
    let mut h: u32 = 2166136261;
    for &b in text.as_bytes() {
        h ^= b as u32;
        h = h.wrapping_mul(16777619);
    }
    h
}
/// Structural ask detection (recon's pane_status, src/session.rs:1143,1155):
/// a line whose trimmed content starts with ❯ (U+276F) followed by blanks,
/// digits and a period — a permission or plan-approval menu ("❯ 1. Yes",
/// "❯2. No") — or one containing "esc to cancel" in any case. Mirrors the
/// bash half's ask_struct.
fn ask_struct(captured: &str) -> bool {
    for line in captured.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix('\u{276f}') {
            let rest = rest.trim_start_matches(|c: char| c == ' ' || c == '\t');
            if let Some((digits, _)) = rest.split_once('.') {
                if !digits.is_empty() && digits.chars().all(|c| c.is_ascii_digit()) {
                    return true;
                }
            }
        }
        if trimmed.to_ascii_lowercase().contains("esc to cancel") {
            return true;
        }
    }
    false
}
/// The sidecar hint expires: a hook that stops firing must not pin ask or
/// running on a pane forever. Same default as the bash half's status_fresh.
const STATUS_TTL_SECS: u64 = 900;

/// A structured decision sidecar (P0-10A): the JSON shape
/// `{"id":"...","question":"...","options":[{"label":"...","send":"..."}],"risk":"low|medium|high"}`.
/// A tiny cursor walk (no serde): only the fields the decision layer reads.
#[allow(dead_code)]
struct Decision {
    id: String,
    question: String,
    risk: String,
    options: Vec<(String, String)>,
}

fn js_ws(s: &[char], i: &mut usize) {
    while *i < s.len() && matches!(s[*i], ' ' | '\t' | '\r' | '\n') {
        *i += 1;
    }
}

fn js_str(s: &[char], i: &mut usize) -> String {
    let mut out = String::new();
    if *i >= s.len() || s[*i] != '"' {
        return out;
    }
    *i += 1;
    while *i < s.len() {
        let c = s[*i];
        if c == '\\' {
            *i += 1;
            if *i >= s.len() {
                break;
            }
            let nc = s[*i];
            match nc {
                'n' | 'r' | 't' => out.push(' '),
                other => out.push(other),
            }
            *i += 1;
            continue;
        }
        if c == '"' {
            *i += 1;
            break;
        }
        out.push(c);
        *i += 1;
    }
    out
}

fn js_skip(s: &[char], i: &mut usize) {
    js_ws(s, i);
    if *i >= s.len() {
        return;
    }
    let c = s[*i];
    if c == '"' {
        let _ = js_str(s, i);
        return;
    }
    if c == '{' || c == '[' {
        let mut d = 0i32;
        while *i < s.len() {
            let c = s[*i];
            if c == '"' {
                let _ = js_str(s, i);
                continue;
            }
            if c == '{' || c == '[' {
                d += 1;
            } else if c == '}' || c == ']' {
                d -= 1;
                if d == 0 {
                    *i += 1;
                    return;
                }
            }
            *i += 1;
        }
        return;
    }
    while *i < s.len()
        && !matches!(s[*i], ' ' | '\t' | '\r' | '\n' | ',' | '}' | ']')
    {
        *i += 1;
    }
}

fn decision_parse(text: &str) -> Option<Decision> {
    let s: Vec<char> = text.chars().collect();
    let n = s.len();
    let mut i = s.iter().position(|&c| c == '{')?;
    i += 1;
    let (mut id, mut question, mut risk) = (String::new(), String::new(), String::new());
    let mut options: Vec<(String, String)> = Vec::new();
    while i < n {
        js_ws(&s, &mut i);
        if i >= n {
            break;
        }
        if s[i] == '}' {
            break;
        }
        if s[i] == ',' {
            i += 1;
            continue;
        }
        if s[i] != '"' {
            break;
        }
        let k = js_str(&s, &mut i);
        js_ws(&s, &mut i);
        if i < n && s[i] == ':' {
            i += 1;
        }
        js_ws(&s, &mut i);
        match k.as_str() {
            "id" => id = js_str(&s, &mut i),
            "question" => question = js_str(&s, &mut i),
            "risk" => risk = js_str(&s, &mut i),
            "options" => {
                if i < n && s[i] == '[' {
                    i += 1;
                    while i < n {
                        js_ws(&s, &mut i);
                        if i >= n {
                            break;
                        }
                        if s[i] == ']' {
                            i += 1;
                            break;
                        }
                        if s[i] == ',' {
                            i += 1;
                            continue;
                        }
                        if s[i] != '{' {
                            js_skip(&s, &mut i);
                            continue;
                        }
                        i += 1;
                        let (mut label, mut send) = (String::new(), String::new());
                        while i < n {
                            js_ws(&s, &mut i);
                            if i >= n {
                                break;
                            }
                            if s[i] == '}' {
                                i += 1;
                                break;
                            }
                            if s[i] == ',' {
                                i += 1;
                                continue;
                            }
                            if s[i] != '"' {
                                js_skip(&s, &mut i);
                                continue;
                            }
                            let ok = js_str(&s, &mut i);
                            js_ws(&s, &mut i);
                            if i < n && s[i] == ':' {
                                i += 1;
                            }
                            js_ws(&s, &mut i);
                            if ok == "label" {
                                label = js_str(&s, &mut i);
                            } else if ok == "send" {
                                send = js_str(&s, &mut i);
                            } else {
                                js_skip(&s, &mut i);
                            }
                        }
                        if !label.is_empty() {
                            if send.is_empty() {
                                send = label.clone();
                            }
                            options.push((label, send));
                        }
                    }
                } else {
                    js_skip(&s, &mut i);
                }
            }
            _ => js_skip(&s, &mut i),
        }
    }
    if question.is_empty() || options.is_empty() {
        return None;
    }
    if risk != "low" && risk != "high" {
        risk = "medium".to_string();
    }
    Some(Decision { id, question, risk, options })
}

fn file_mtime_epoch(path: &std::path::Path) -> Option<u64> {
    let md = std::fs::metadata(path).ok()?;
    let modified = md.modified().ok()?;
    modified.duration_since(std::time::UNIX_EPOCH).ok().map(|d| d.as_secs())
}

/// Seconds a finished turn keeps the done glyph before it reads ready.
/// Same knob and default as the bash half's TMUX_FZF_DONE_SECS.
fn done_secs() -> u64 {
    std::env::var("TMUX_FZF_DONE_SECS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(60)
}

/// The state a finished turn reads as: "done" while the finish is younger
/// than `ttl` seconds, "ready" afterwards. `finish_ts` is the sidecar file's
/// mtime or tmux's pane_last_output_time (a numeric epoch, 0 included — 0 is
/// long past, so ready); None means the tmux does not report it, so a marker
/// under the render cache remembers the first observation and the icon still
/// ages out instead of staying lit forever.
fn finished_state(
    pid: &str,
    finish_ts: Option<u64>,
    now: u64,
    ttl: u64,
    cache_dir: &std::path::Path,
) -> &'static str {
    let age = if let Some(ts) = finish_ts {
        now.saturating_sub(ts)
    } else {
        let marker = cache_dir.join("finished").join(pid);
        if let Some(m) = file_mtime_epoch(&marker) {
            now.saturating_sub(m)
        } else {
            let _ = std::fs::create_dir_all(cache_dir.join("finished"));
            let _ = std::fs::write(&marker, "");
            0
        }
    };
    if age <= ttl { "done" } else { "ready" }
}

// ---------------------------------------------------------------------------
// The omp transcript adapter: the published signal instead of the screen.
// This port and the bash half's omp_derive awk must agree record for record —
// the snapshot parity pin compares the two halves' snapshots byte for byte,
// and both resolve an omp pane's state through here.
// ---------------------------------------------------------------------------

/// The newest *.jsonl of a directory, or None — the bash `ls -t | head -1`.
fn newest_jsonl(dir: &std::path::Path) -> Option<std::path::PathBuf> {
    let mut newest: Option<(std::time::SystemTime, std::path::PathBuf)> = None;
    if let Ok(rd) = std::fs::read_dir(dir) {
        for entry in rd.flatten() {
            let p = entry.path();
            if p.extension().and_then(|x| x.to_str()) != Some("jsonl") {
                continue;
            }
            let mt = entry
                .metadata()
                .and_then(|m| m.modified())
                .unwrap_or(std::time::UNIX_EPOCH);
            if newest.as_ref().map(|(t, _)| mt > *t).unwrap_or(true) {
                newest = Some((mt, p));
            }
        }
    }
    newest.map(|(_, p)| p)
}

/// The session directory of a pane's path — the first candidate that exists
/// and holds a *.jsonl, in the order omp names them: the legacy direct form
/// (the path with every slash turned into a dash), the home form (a dash
/// plus the path relative to $HOME with slashes turned into dashes), and
/// the absolute form (double dashes around the absolute path with its
/// leading slash removed and every slash turned into a dash) — tried as
/// given and symlink-resolved alike, so a pane in /tmp finds --private-tmp--.
fn omp_session_dir(omp_sessions: &std::path::Path, path: &str) -> Option<std::path::PathBuf> {
    let home = format!("{}/", std::env::var("HOME").unwrap_or_default());
    let mut cands: Vec<std::path::PathBuf> = vec![omp_sessions.join(path.replace('/', "-"))];
    if let Some(rel) = path.strip_prefix(&home) {
        cands.push(omp_sessions.join(format!("-{}", rel.replace('/', "-"))));
    }
    if let Some(abs) = path.strip_prefix('/') {
        cands.push(omp_sessions.join(format!("--{}--", abs.replace('/', "-"))));
        // the symlink-resolved path: the bash half resolves it with
        // `cd -P` + `pwd`, this with canonicalize — the same answer
        if let Ok(resolved) = std::fs::canonicalize(path) {
            let r = resolved.to_string_lossy().into_owned();
            if r != path {
                let r = r.strip_prefix('/').unwrap_or(&r).replace('/', "-");
                cands.push(omp_sessions.join(format!("--{}--", r)));
            }
        }
    }
    cands
        .into_iter()
        .find(|d| d.is_dir() && newest_jsonl(d).is_some())
}

/// The newest session transcript of a pane's directory — the same discovery
/// agent_tasks_cmd already resolves: omp_session_dir picks the session
/// directory (the first candidate that holds a *.jsonl), and the newest
/// *.jsonl of it is the live session.
fn omp_transcript(path: &str) -> Option<std::path::PathBuf> {
    let omp_sessions = std::env::var("OMP_SESSION_DIR")
        .ok()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var("HOME")
                .map(|h| {
                    std::path::PathBuf::from(h)
                        .join(".omp")
                        .join("agent")
                        .join("sessions")
                })
                .unwrap_or_default()
        });
    if !omp_sessions.is_dir() {
        return None;
    }
    let dir = omp_session_dir(&omp_sessions, path)?;
    newest_jsonl(&dir)
}

/// The first `"key":"..."` value at or after `from`, up to the next quote —
/// the awk `"key":"[^"]*"` match, which needs the closing quote to match at
/// all.
fn awk_str_field(line: &str, from: usize, key: &str) -> Option<String> {
    let pat = format!("\"{key}\":\"");
    let at = line.get(from..)?.find(&pat)? + from;
    let start = at + pat.len();
    let rel = line.get(start..)?.find('"')?;
    Some(line[start..start + rel].to_string())
}

/// The text after the final `marker` in the line, or None when there is none
/// — the awk walk-to-the-last-occurrence loop.
fn awk_after_last<'a>(line: &'a str, marker: &str) -> Option<&'a str> {
    let mut rest = line;
    let mut n = 0;
    while let Some(p) = rest.find(marker) {
        rest = &rest[p + marker.len()..];
        n += 1;
    }
    if n == 0 {
        None
    } else {
        Some(rest)
    }
}

/// One todo toolResult's plan: the first in_progress task, and the done vs
/// total task counts across every phase — the awk scan of
/// `"content":"[^"]*","status":"[a-z_]*"` pairs, first occurrence wins.
fn todo_progress(line: &str) -> (Option<String>, usize, usize) {
    let cp = "\"content\":\"";
    let sep = "\",\"status\":\"";
    let mut doing: Option<String> = None;
    let mut done = 0usize;
    let mut total = 0usize;
    let mut rest = line;
    while let Some(p) = rest.find(cp) {
        let start = p + cp.len();
        let Some(q) = rest[start..].find('"') else { break };
        let content = &rest[start..start + q];
        let after = &rest[start + q..];
        // the awk regex requires the status field right behind the content
        if let Some(after_sep) = after.strip_prefix(sep) {
            total += 1;
            // the awk status run is [a-z_]*: it stops at the first character
            // outside that class, quotes included
            let status: String = after_sep
                .chars()
                .take_while(|c| c.is_ascii_lowercase() || *c == '_')
                .collect();
            if status == "done" {
                done += 1;
            } else if status == "in_progress" && doing.is_none() {
                doing = Some(content.to_string());
            }
            rest = after_sep;
        } else {
            rest = &rest[start..];
        }
    }
    (doing, done, total)
}

/// The omp transcript adapter: the same derivation as the bash half's awk —
/// the last assistant stopReason, the last ask call and whether a tool result
/// answered it, the in_progress task of the newest todo result, the last tool
/// call's name and intent, and the last assistant text. None when the
/// transcript holds no assistant message: an adapter that cannot read a
/// signal does not fire.
/// The omp derive state machine: every field the transcript line loop
/// mutates, kept serialisable so the incremental memo can resume a parse at
/// the byte offset an append left off at. Every mutation is an assignment or
/// an idempotent set — re-feeding a line changes nothing — so a torn tail
/// re-parses clean once the writer completes it.
#[derive(Clone)]
struct DeriveState {
    last_stop: String,
    last_text: String,
    saw_asst: bool,
    user_after: bool,
    ask_id: String,
    ask_i: String,
    asked: bool,
    answered: bool,
    doing: String,
    tdone: usize,
    ttotal: usize,
    last_name: String,
    last_intent: String,
}

impl DeriveState {
    fn new() -> Self {
        DeriveState {
            last_stop: String::new(),
            last_text: String::new(),
            saw_asst: false,
            user_after: false,
            ask_id: String::new(),
            ask_i: String::new(),
            asked: false,
            answered: false,
            doing: String::new(),
            tdone: 0,
            ttotal: 0,
            last_name: String::new(),
            last_intent: String::new(),
        }
    }

    /// One transcript line through the state machine — the loop body of the
    /// full parse, unchanged.
    fn feed_line(&mut self, line: &str) {
        if !line.contains("\"type\":\"message\"") {
            return;
        }
        if line.contains("\"role\":\"assistant\"") {
            // the awk pattern is [A-Za-z]+: the value is camelCase
            // ("toolUse"), so the run includes uppercase letters
            if let Some(at) = line.find("\"stopReason\":\"") {
                let start = at + 14;
                let b = line.as_bytes();
                let mut end = start;
                while end < b.len() && b[end].is_ascii_alphabetic() {
                    end += 1;
                }
                if end > start {
                    self.last_stop = line[start..end].to_string();
                }
            }
            // the last assistant text part: a finished turn ends with its
            // reply, and that reply is the done detail
            if let Some(rest) = awk_after_last(line, "\"type\":\"text\"") {
                if let Some(t) = awk_str_field(rest, 0, "text") {
                    if !t.is_empty() {
                        self.last_text = t;
                    }
                }
            }
            self.saw_asst = true;
            // an assistant message answers the user message that opened the
            // turn before it: the turn is closed, so a transcript that ends
            // on an assistant stop reads done, not working
            self.user_after = false;
        }
        // a user message after the last assistant message opens a new turn:
        // the agent owes a response, so the pane reads working
        if line.contains("\"role\":\"user\"") && self.saw_asst {
            self.user_after = true;
        }
        // the last tool call: its id, name and intent, read from after the
        // final marker so a message carrying several parts reports the part
        // that actually runs
        if let Some(rest) = awk_after_last(line, "\"type\":\"toolCall\"") {
            let tc_id = awk_str_field(rest, 0, "id").unwrap_or_default();
            let tc_name = awk_str_field(rest, 0, "name").unwrap_or_default();
            let tc_intent = awk_str_field(rest, 0, "intent").unwrap_or_default();
            self.last_name = tc_name.clone();
            self.last_intent = tc_intent.clone();
            // an ask tool call is the question the agent puts to you: it
            // stays pending until a tool result carries its id back
            if tc_name == "ask" {
                self.ask_id = tc_id;
                self.ask_i = tc_intent;
                self.asked = true;
                self.answered = false;
            }
        }
        if line.contains("\"role\":\"toolResult\"") {
            if let Some(rid) = awk_str_field(line, 0, "toolCallId") {
                if rid == self.ask_id {
                    self.answered = true;
                }
            }
            // the newest todo result carries the current list: its first
            // in_progress task is the work the agent is doing right now,
            // and the tasks across its phases are the plan the progress
            // bar counts (done vs total)
            if line.contains("\"toolName\":\"todo\"") {
                let (task, dn, tot) = todo_progress(line);
                self.doing = task.unwrap_or_default();
                self.tdone = dn;
                self.ttotal = tot;
            }
        }
    }

    /// The END block: the final state/detail pair, or None when the
    /// transcript holds no assistant message: an adapter that cannot read a
    /// signal does not fire.
    fn finalize(&self) -> Option<(String, String)> {
        if !self.saw_asst {
            return None;
        }
        let (state, mut d) = if self.asked && !self.answered {
            ("ask", self.ask_i.clone())
        } else if self.last_stop == "toolUse" || self.user_after {
            let d = if !self.doing.is_empty() {
                self.doing.clone()
            } else {
                let mut s = self.last_name.clone();
                if !self.last_intent.is_empty() {
                    if !s.is_empty() {
                        s.push_str(" · ");
                    }
                    s.push_str(&self.last_intent);
                }
                s
            };
            ("working", d)
        } else {
            let d = if self.last_text.is_empty() {
                "turn ended".to_string()
            } else {
                self.last_text.clone()
            };
            ("done", d)
        };
        // trim and clip like the awk END block
        d = d.trim_matches(|c| c == ' ' || c == '\t').to_string();
        // a working pane whose transcript carries a todo list states its plan
        // progress: the bar and the done/total counts ride in front of the
        // current task, inside the detail, so a v1/v2 reader that splits at
        // the first separator keeps working. No list, or no task text to hang
        // it on: no bar.
        if state == "working" && self.ttotal > 0 && !d.is_empty() {
            let filled = ((self.tdone as f64 * 4.0 / self.ttotal as f64) + 0.5) as usize;
            let mut bar = String::new();
            for bi in 0..4usize {
                bar.push_str(if bi < filled { "\u{25b0}" } else { "\u{25b1}" });
            }
            d = format!("{bar} {}/{} {}", self.tdone, self.ttotal, d);
        }
        if d.len() > 200 {
            let mut end = 200;
            while end > 0 && !d.is_char_boundary(end) {
                end -= 1;
            }
            d = d[..end].to_string();
        }
        Some((state.to_string(), d))
    }

    /// The memo line: every field, unit-separated. JSON string values cannot
    /// carry a raw unit separator or newline (control characters are escaped
    /// in JSON), so the split is unambiguous; a memo that splits wrong simply
    /// fails to parse and reparses in full.
    fn to_memo(&self) -> String {
        [
            self.last_stop.as_str(),
            self.last_text.as_str(),
            if self.saw_asst { "1" } else { "0" },
            if self.user_after { "1" } else { "0" },
            self.ask_id.as_str(),
            self.ask_i.as_str(),
            if self.asked { "1" } else { "0" },
            if self.answered { "1" } else { "0" },
            self.doing.as_str(),
            &self.tdone.to_string(),
            &self.ttotal.to_string(),
            self.last_name.as_str(),
            self.last_intent.as_str(),
        ]
        .join(SEPU.to_string().as_str())
    }

    fn from_memo(s: &str) -> Option<Self> {
        let f: Vec<&str> = s.split(SEPU).collect();
        if f.len() != 13 {
            return None;
        }
        let flag = |v: &str| v == "1";
        Some(DeriveState {
            last_stop: f[0].to_string(),
            last_text: f[1].to_string(),
            saw_asst: flag(f[2]),
            user_after: flag(f[3]),
            ask_id: f[4].to_string(),
            ask_i: f[5].to_string(),
            asked: flag(f[6]),
            answered: flag(f[7]),
            doing: f[8].to_string(),
            tdone: f[9].parse().unwrap_or(0),
            ttotal: f[10].parse().unwrap_or(0),
            last_name: f[11].to_string(),
            last_intent: f[12].to_string(),
        })
    }
}

/// Feed every newline-terminated line in `chunk` through the state machine,
/// returning the bytes consumed (the end of the last complete line). A
/// trailing partial line is left out: the writer is mid-append, and the next
/// refresh re-parses it from the same offset once it completes — feeding a
/// torn line would corrupt the accumulated state and skip the rest of it.
fn feed_complete_lines(st: &mut DeriveState, chunk: &str) -> usize {
    let mut consumed = 0;
    for line in chunk.split_inclusive('\n') {
        if !line.ends_with('\n') {
            break;
        }
        consumed += line.len();
        let l = line.strip_suffix('\n').unwrap_or(line);
        let l = l.strip_suffix('\r').unwrap_or(l);
        st.feed_line(l);
    }
    consumed
}
/// The full parse: every line of the transcript through the state machine.
/// The accumulated state rides out beside the pair (and the consumed byte
/// offset) so the caller can memo it for the incremental path; the pair alone
/// is the adapter's signal.
#[cfg(test)]
fn omp_derive_consumed(text: &str) -> Option<(DeriveState, (String, String), usize)> {
    let mut st = DeriveState::new();
    let consumed = feed_complete_lines(&mut st, text);
    st.finalize().map(|pair| (st, pair, consumed))
}
/// The pair-only wrapper the unit tests compare against.
#[cfg(test)]
fn omp_derive(text: &str) -> Option<(DeriveState, (String, String))> {
    omp_derive_consumed(text).map(|(st, pair, _)| (st, pair))
}

/// The default tail window for a cold transcript parse (PERF-3): 3 MiB.
/// The adapter reads only the last signals — the last assistant stop, the
/// last question, the newest todo result — and those live in the last
/// turns, far below this. A signal older than the window is covered by the
/// bounded marker scan inside `omp_derive_tail_at` (L2): a pending ask or
/// the newest todo progress found before the window is restored, within the
/// scan cap below. Override with `TMUX_FZF_TRANSCRIPT_TAIL_BYTES`.
const TRANSCRIPT_TAIL_DEFAULT: u64 = 3 * 1024 * 1024;

/// How far back from the tail window the cold parse scans for an ask or todo
/// marker the window alone cannot see (L2): 16 MiB. The scan is bounded — a
/// marker deeper than this stays invisible until a newer event arrives, the
/// same tradeoff the tail window itself makes.
const MARKER_SCAN_CAP: u64 = 16 * 1024 * 1024;

/// The tail window in bytes: `TMUX_FZF_TRANSCRIPT_TAIL_BYTES` when it is a
/// positive integer, the default otherwise.
fn transcript_tail_bytes() -> u64 {
    std::env::var("TMUX_FZF_TRANSCRIPT_TAIL_BYTES")
        .ok()
        .and_then(|v| v.trim().parse::<u64>().ok())
        .filter(|n| *n > 0)
        .unwrap_or(TRANSCRIPT_TAIL_DEFAULT)
}

/// The bounded cold parse (PERF-3): a memo miss or a rewritten transcript no
/// longer reads the whole 50-200 MB file. Seek to
/// `size - tail_bytes`, read the window, and — unless the byte before the
/// window is a newline (the window then starts at a line boundary) — drop
/// the partial first line, whose head lies before the window; feed the
/// complete lines through the same state machine the full parse uses.
///
/// The returned offsets are absolute file offsets, so the v4 incremental
/// memo resumes at the file end on the next append:
///
/// ```text
/// memo_off  = window_start + dropped_prefix + bytes_of_complete_lines_fed
///           = the file offset of the last complete line parsed
/// memo_size = window_start + window_bytes_read
///           = the file size, unless the file grew between the stat and the
///             read (a torn tail then rides in memo_size unconsumed, exactly
///             as the incremental path stores it)
/// ```
///
/// When the window carries no assistant signal and did not start at 0, the
/// signal may be older than the window: stream the whole file through a
/// BufReader instead — memory stays bounded, odd files stay correct — and
/// report the full parse's offsets.
///
/// When the window DID derive a verdict with no pending ask (L2), the older
/// ask or todo it masks may still sit before the window: a bounded scan
/// (`scan_older_signal`, capped at `MARKER_SCAN_CAP`) looks for the markers
/// the derive state machine loses there, and a marker found re-parses the
/// region it sits in — the region's verdict then stands, at absolute offsets
/// like the window's. No marker: the window result stands and nothing beyond
/// the bounded scan is read.
fn omp_derive_tail_at(
    path: &Path,
    tail_bytes: u64,
) -> Option<(DeriveState, (String, String), u64, u64)> {
    use std::io::{BufRead, BufReader, Seek, SeekFrom};
    let mut f = std::fs::File::open(path).ok()?;
    let size = f.metadata().map(|m| m.len()).unwrap_or(0);
    let base = size.saturating_sub(tail_bytes);
    // A newline right before the window means the window starts at a line
    // boundary and its first line is complete. Otherwise the first line is
    // partial — its head is lost before the window — so drop it through the
    // first newline.
    let aligned = base == 0 || {
        let mut b = [0u8; 1];
        f.seek(SeekFrom::Start(base - 1)).ok()?;
        matches!(f.read(&mut b), Ok(1) if b[0] == b'\n')
    };
    f.seek(SeekFrom::Start(base)).ok()?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf).ok()?;
    let (chunk, dropped): (&[u8], usize) = if aligned || buf.is_empty() {
        (&buf, 0)
    } else {
        match buf.iter().position(|&c| c == b'\n') {
            Some(p) => (&buf[p + 1..], p + 1),
            // the whole window is one partial line: nothing complete to feed
            None => (&[], buf.len()),
        }
    };
    let mut st = DeriveState::new();
    if let Ok(text) = std::str::from_utf8(chunk) {
        let consumed = feed_complete_lines(&mut st, text);
        if let Some(pair) = st.finalize() {
            // L2: a verdict with no pending ask can mask an older one — the
            // window may carry a newer assistant message while the question
            // the agent still waits on (or the newest todo progress) sits
            // before it. Scan the bounded pre-window bytes for the markers
            // the state machine loses there; a marker found re-parses the
            // region it sits in and that verdict stands. No marker: the
            // window result stands and nothing beyond the scan is read.
            if pair.0 != "ask" && base > 0 {
                if let Some((rst, rpair, roff)) =
                    scan_older_signal(path, base + dropped as u64)
                {
                    return Some((rst, rpair, roff, base + buf.len() as u64));
                }
            }
            return Some((
                st,
                pair,
                base + dropped as u64 + consumed as u64,
                base + buf.len() as u64,
            ));
        }
    }
    if base == 0 {
        // the window was the whole file: no assistant signal, period
        return None;
    }
    // No signal inside the window and the window is not the file start: the
    // signal may be older than the window — stream the whole file so an odd
    // file still derives.
    let mut g = std::fs::File::open(path).ok()?;
    let mut reader = BufReader::new(&mut g);
    let mut st = DeriveState::new();
    let mut consumed = 0u64;
    let mut trailing = 0u64;
    loop {
        let mut line = Vec::new();
        match reader.read_until(b'\n', &mut line) {
            Ok(0) => break,
            Ok(_) => {}
            Err(_) => break,
        }
        if line.ends_with(b"\n") {
            consumed += line.len() as u64;
            let l = line.strip_suffix(b"\n").unwrap_or(&line);
            st.feed_line(std::str::from_utf8(l).ok()?);
        } else {
            // a torn tail stays unconsumed, as in feed_complete_lines
            trailing = line.len() as u64;
        }
    }
    st
        .finalize()
        .map(|pair| (st, pair, consumed, consumed + trailing))
}

/// The bounded marker scan + region re-parse (L2 fix): a cold parse whose
/// window derived a verdict with no pending ask may be masking an older
/// unanswered question — or the newest todo progress — that sits before the
/// window. Scan up to `MARKER_SCAN_CAP` bytes before the window for the
/// first line carrying `"name":"ask"` or `"toolName":"todo"`, the two
/// markers the derive state machine loses when the signal is older than the
/// window, and re-parse from that line to the file end with a fresh state:
/// the region holds every ask and todo at or after the marker, so its state
/// carries the older signal alike — and the region is a superset of the
/// window, so its verdict is never less complete than the window's.
///
/// Returns the region's state, pair, and the absolute offset the region
/// parse consumed through. None when the scan region holds no marker (the
/// fast path: the caller keeps the window result and reads nothing beyond
/// the bounded scan) or the region holds no signal.
fn scan_older_signal(
    path: &Path,
    window_start: u64,
) -> Option<(DeriveState, (String, String), u64)> {
    use std::io::{BufRead, BufReader, Seek, SeekFrom};
    let mut f = std::fs::File::open(path).ok()?;
    // The scan region: up to MARKER_SCAN_CAP bytes before the window start.
    let scan_start = window_start.saturating_sub(MARKER_SCAN_CAP);
    // A newline right before the region means it starts at a line boundary;
    // otherwise its first record is a partial line the scan skips, exactly
    // as the window parse drops its own partial first line.
    let aligned = scan_start == 0 || {
        let mut b = [0u8; 1];
        f.seek(SeekFrom::Start(scan_start - 1)).ok()?;
        matches!(f.read(&mut b), Ok(1) if b[0] == b'\n')
    };
    f.seek(SeekFrom::Start(scan_start)).ok()?;
    let mut reader = BufReader::new(&mut f);
    let mut off = scan_start;
    let mut first = true;
    let mut floor: Option<u64> = None;
    loop {
        if off >= window_start {
            break;
        }
        let mut line = Vec::new();
        match reader.read_until(b'\n', &mut line) {
            Ok(0) => break,
            Ok(_) => {}
            Err(_) => break,
        }
        if !line.ends_with(b"\n") {
            // the region ends at a line boundary, so this only happens when
            // the file changed underneath: stop, keep the window result
            break;
        }
        let is_first = first;
        first = false;
        if is_first && !aligned {
            // the partial first record: skip it, its head is before the scan
            off += line.len() as u64;
            continue;
        }
        if let Ok(text) = std::str::from_utf8(&line) {
            if text.contains("\"name\":\"ask\"") || text.contains("\"toolName\":\"todo\"") {
                floor = Some(off);
                break;
            }
        }
        off += line.len() as u64;
    }
    let floor = floor?;
    // Re-parse from the marker line to the file end. The region's verdict
    // stands: it carries the older ask or todo and the window's own signals
    // alike. The offset is absolute, so the v4 memo resumes an append at
    // the stored point exactly as the window parse's does.
    f.seek(SeekFrom::Start(floor)).ok()?;
    let mut reader = BufReader::new(&mut f);
    let mut st = DeriveState::new();
    let mut consumed = 0u64;
    loop {
        let mut line = Vec::new();
        match reader.read_until(b'\n', &mut line) {
            Ok(0) => break,
            Ok(_) => {}
            Err(_) => break,
        }
        if line.ends_with(b"\n") {
            consumed += line.len() as u64;
            let l = line.strip_suffix(b"\n").unwrap_or(&line);
            st.feed_line(std::str::from_utf8(l).ok()?);
        }
        // a torn tail stays unconsumed, as in feed_complete_lines
    }
    let pair = st.finalize()?;
    Some((st, pair, floor + consumed))
}

/// The cold parse with the configured window: `omp_derive_tail_at` at
/// `transcript_tail_bytes()`.
fn omp_derive_tail(path: &Path) -> Option<(DeriveState, (String, String), u64, u64)> {
    omp_derive_tail_at(path, transcript_tail_bytes())
}

fn base_name(s: &str) -> &str {
    match s.rfind('/') {
        Some(p) => &s[p + 1..],
        None => s,
    }
}

fn is_env_assignment(b: &str) -> bool {
    let mut it = b.chars();
    match it.next() {
        None => return false,
        Some(c) if !(c.is_ascii_alphabetic() || c == '_') => return false,
        _ => {}
    }
    match b.find('=') {
        None => false,
        Some(eq) => b[1..eq].chars().all(|c| c.is_ascii_alphanumeric() || c == '_'),
    }
}

fn is_interpreter(b: &str) -> bool {
    if matches!(b, "node" | "nodejs" | "bun" | "deno") {
        return true;
    }
    match b.strip_prefix("python") {
        Some(rest) => rest.chars().all(|c| c.is_ascii_digit() || c == '.'),
        None => false,
    }
}

fn agent_name(args: &str) -> String {
    let fields: Vec<&str> = args.split(' ').filter(|f| !f.is_empty()).collect();
    let mut i = 0;
    while i < fields.len() {
        let b = base_name(fields[i]);
        if LAUNCHERS.contains(&b) || is_env_assignment(b) {
            i += 1;
            continue;
        }
        break;
    }
    if i >= fields.len() {
        return String::new();
    }
    let b = base_name(fields[i]);
    if AGENT_NAMES.contains(&b) {
        return b.to_string();
    }
    if is_interpreter(b) {
        for f in &fields[i + 1..] {
            if f.starts_with('-') {
                continue;
            }
            let fb = base_name(f);
            if AGENT_NAMES.contains(&fb) {
                return fb.to_string();
            }
            break;
        }
    }
    String::new()
}

struct Ps {
    children: std::collections::HashMap<String, Vec<String>>,
    args: std::collections::HashMap<String, String>,
}

fn ps_parse(text: &str) -> Ps {
    let mut ps = Ps {
        children: Default::default(),
        args: Default::default(),
    };
    for line in text.lines() {
        // ps aligns columns; collapse runs of blanks like the awk does
        let collapsed: String = line
            .split([' ', '\t'])
            .filter(|f| !f.is_empty())
            .collect::<Vec<_>>()
            .join(" ");
        // pid ppid STAT command — the command may itself carry spaces and
        // stays one piece, like the awk substr arithmetic does
        let mut it = collapsed.splitn(4, ' ');
        let pid = match it.next() {
            Some(p) if !p.is_empty() => p,
            _ => continue,
        };
        let ppid = match it.next() {
            Some(p) if !p.is_empty() => p,
            _ => continue,
        };
        let stat = match it.next() {
            Some(s) if !s.is_empty() => s,
            _ => continue,
        };
        let cmd = match it.next() {
            Some(c) if !c.is_empty() => c.to_string(),
            // a STAT-only line keeps the stat as its args, like the awk
            _ => stat.to_string(),
        };
        ps.children
            .entry(ppid.to_string())
            .or_default()
            .push(pid.to_string());
        ps.args.insert(pid.to_string(), cmd);
    }
    ps
}

/// The agent process under a pane root, iterative BFS like the awk subtree
/// walk: first process whose args name an agent, as (pid, name).
fn subtree_agent(root: &str, ps: &Ps) -> Option<(String, String)> {
    let mut q: Vec<String> = vec![root.to_string()];
    let mut qi = 0;
    while qi < q.len() {
        let cur = q[qi].clone();
        qi += 1;
        if let Some(a) = ps.args.get(&cur) {
            let name = agent_name(a);
            if !name.is_empty() {
                return Some((cur, name));
            }
        }
        if let Some(kids) = ps.children.get(&cur) {
            for k in kids {
                q.push(k.clone());
            }
        }
    }
    None
}

/// The first process under (and including) a pane root whose command
/// basename is ssh — the same BFS order the bash find_ssh uses.
fn subtree_ssh(root: &str, ps: &Ps) -> Option<String> {
    let mut q: Vec<String> = vec![root.to_string()];
    let mut qi = 0;
    while qi < q.len() {
        let cur = q[qi].clone();
        qi += 1;
        if let Some(a) = ps.args.get(&cur) {
            // basename of argv[0] only: the entry is the whole command line
            // ("ssh macbook"), not just the executable
            let exe = a.split_whitespace().next().unwrap_or("");
            if base_name(exe) == "ssh" {
                return Some(cur);
            }
        }
        if let Some(kids) = ps.children.get(&cur) {
            for k in kids {
                q.push(k.clone());
            }
        }
    }
    None
}

/// The destination of an ssh command line: the first non-option argument.
/// Value-taking options skip theirs, "--" ends the options, and a bare
/// "ssh" has none. Mirrors ssh_host in the bash snapshot rewrite.
fn ssh_destination(args: &str) -> Option<String> {
    const VALOPT: [&str; 20] = [
        "-b", "-c", "-D", "-E", "-e", "-F", "-I", "-i", "-J", "-L", "-l", "-m", "-O", "-o",
        "-p", "-Q", "-R", "-S", "-W", "-w",
    ];
    let fields: Vec<&str> = args.split(' ').filter(|f| !f.is_empty()).collect();
    let mut i = 1; // the program name is not a destination
    while i < fields.len() {
        let f = fields[i];
        if f == "--" {
            return fields.get(i + 1).map(|s| s.to_string());
        }
        if f.starts_with('-') {
            i += if VALOPT.contains(&f) { 2 } else { 1 };
            continue;
        }
        return Some(f.to_string());
    }
    None
}

/// True when a non-agent pane's foreground command reads as busy: the
/// basename (a leading login-shell dash stripped) that is neither a shell
/// nor empty. Mirrors the bash state loop's native check.
fn native_busy(pcmd: &str) -> bool {
    let b = pcmd.strip_prefix('-').unwrap_or(pcmd);
    let b = base_name(b);
    if b.is_empty() {
        return false;
    }
    !SHELL_NAMES.contains(&b.to_ascii_lowercase().as_str())
}

fn tmux_cmd(args: &[&str]) -> Option<String> {
    let out = std::process::Command::new("tmux").args(args).output().ok()?;
    Some(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Cumulative CPU seconds of one `ps -o time=` line: "mm:ss.cc" or
/// "d-hh:mm:ss"; a day prefix folds into seconds.
fn parse_cpu_time(s: &str) -> f64 {
    let s = s.trim();
    let (days, rest) = match s.find('-') {
        Some(i) if i > 0 && s[..i].chars().all(|c| c.is_ascii_digit()) => {
            (s[..i].parse::<f64>().unwrap_or(0.0), &s[i + 1..])
        }
        _ => (0.0, s),
    };
    let parts: Vec<&str> = rest.split(':').collect();
    let secs = match parts.len() {
        3 => parts[0].parse::<f64>().unwrap_or(0.0) * 3600.0
            + parts[1].parse::<f64>().unwrap_or(0.0) * 60.0
            + parts[2].parse::<f64>().unwrap_or(0.0),
        2 => parts[0].parse::<f64>().unwrap_or(0.0) * 60.0 + parts[1].parse::<f64>().unwrap_or(0.0),
        _ => rest.parse::<f64>().unwrap_or(0.0),
    };
    days * 86400.0 + secs
}

/// PERF-4: one ps for every pid a batched stuck check needs — "pid time"
/// lines the caller sums per agent subtree. None when the ps itself failed:
/// the per-agent path answered that by dropping the sample and reading
/// alive, and the batched judge does the same for every candidate.
fn cpu_seconds_batch(pids: &[String]) -> Option<std::collections::HashMap<String, i64>> {
    let out = std::process::Command::new("ps")
        .arg("-o")
        .arg("pid=")
        .arg("-o")
        .arg("time=")
        .arg("-p")
        .args(pids)
        .output()
        .ok()?;
    let mut map = std::collections::HashMap::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        let mut it = line.split_whitespace();
        if let (Some(p), Some(t)) = (it.next(), it.next()) {
            map.insert(p.to_string(), parse_cpu_time(t) as i64);
        }
    }
    Some(map)
}

/// The plant/compare half of the stuck check: given the current CPU total,
/// decide whether the tree has been still for `thr` seconds and keep the
/// two-sample cache current. True while the agent's cumulative CPU time has
/// not moved for `thr` seconds: a rotating spinner only means progress while
/// the process behind it burns CPU. Two samples in a persistent cache decide
/// it — the first render plants one, every later render compares. Mirrors
/// cpu_judge in the bash half: same cache file, same format, same decision.
fn cpu_idle_judge(pid: &str, thr: u64, now: u64, cur: i64, stuck_dir: &std::path::Path) -> bool {
    let f = stuck_dir.join(pid);
    if std::env::var("TMUX_FZF_DBG_STUCK").is_ok() {
        eprintln!("DBG rust cpu_idle_long enter pid={pid} thr={thr} now={now} f={:?}", f);
    }
    if let Ok(prev) = std::fs::read_to_string(&f) {
        let mut it = prev.split('\t');
        let pc = it.next().unwrap_or("").trim();
        let pt: u64 = it.next().unwrap_or("").trim().parse().unwrap_or(u64::MAX);
        if std::env::var("TMUX_FZF_DBG_STUCK").is_ok() {
            eprintln!("DBG rust pid={pid} cur={cur} pc={pc} pt={pt} now={now} thr={thr}");
        }
        if pc == cur.to_string() && pt <= now.saturating_sub(thr) {
            return true;
        }
    }
    let _ = std::fs::create_dir_all(&stuck_dir);
    let _ = std::fs::write(&f, format!("{cur}\t{now}\n"));
    if std::env::var("TMUX_FZF_DBG_STUCK").is_ok() {
        eprintln!("DBG rust cpu_idle_long planted pid={pid} cur={cur}");
    }
    false
}

fn now_epoch() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// One snapshot pass: the labeled blocks the bash half parses back into its
/// globals, plus the parsed state tables the status segment counts from —
/// the same source the bash render_status reads, so the two halves cannot
/// disagree about what a pane is doing.
struct Snapshot {
    text: String,
    /// (pane id, state) per pane that carries a state, in list order.
    statuses: Vec<(String, String)>,
    /// pane id -> published detail.
    details: std::collections::HashMap<String, String>,
    /// pane id -> session name: the transition push names the session in
    /// its message, the same slot the bash half reads from its panes rows.
    sessions: std::collections::HashMap<String, String>,
    /// pane ids whose running state came from the native process check: the
    /// status segment counts agent panes only, so they are skipped there
    nbusy: Vec<String>,
    /// pane ids of the snoozed sessions' panes: the status segment drops
    /// them from every count — the session is muted (P0-6)
    snoozed: Vec<String>,
    /// the sessions inside their snooze window: the notification check
    /// point silences their transitions
    snooze_sessions: Vec<String>,
    /// (pane id, real state) per pane that carries a state — the pre-pin
    /// state the notification diff reads
    notify_states: Vec<(String, String)>,
    /// pane id -> agent kind: the inbox recording (P0-8) names the agent
    /// kind in the entry it stores for a finished turn
    kinds: std::collections::HashMap<String, String>,
}

fn print_snapshot() -> io::Result<()> {
    print!("{}", build_snapshot()?.text);
    Ok(())
}

fn build_snapshot() -> io::Result<Snapshot> {
    let sep = '\x1f';
    let client: Vec<String> = std::env::var("TMUX_FZF_CLIENT_ARG")
        .unwrap_or_default()
        .split_whitespace()
        .map(String::from)
        .collect();
    let mut cur_cmd: Vec<&str> = vec!["display-message", "-p"];
    for a in &client {
        cur_cmd.push(a);
    }
    cur_cmd.push("#S:#{window_index}.#{pane_index}");
    let current_pane = tmux_cmd(&cur_cmd).unwrap_or_default();
    let mut last_cmd: Vec<&str> = vec!["display-message", "-p"];
    for a in &client {
        last_cmd.push(a);
    }
    last_cmd.extend_from_slice(&["-t", "{last}", "#{pane_id}"]);
    let tmux_last = tmux_cmd(&last_cmd).unwrap_or_default();

    // excl_current: per-entity override wins, else the global includes,
    // else excluded — the same precedence tmux_fzf_include_current has
    let include = |per: String, global: String| -> bool {
        if !per.is_empty() {
            per != "0"
        } else {
            !global.is_empty()
        }
    };
    let excl_current = if include(
        std::env::var("TMUX_FZF_SWITCH_CURRENT_PANE").unwrap_or_default(),
        std::env::var("TMUX_FZF_SWITCH_CURRENT").unwrap_or_default(),
    ) {
        0
    } else {
        1
    };

    let mru_off = std::env::var("TMUX_FZF_MRU").as_deref() == Ok("0");
    let mru_file = if mru_off {
        String::new()
    } else {
        let base = std::env::var("XDG_CACHE_HOME")
            .ok()
            .filter(|s| !s.is_empty())
            .map(std::path::PathBuf::from)
            .unwrap_or_else(|| {
                std::env::var("HOME")
                    .map(|h| std::path::PathBuf::from(h).join(".cache"))
                    .unwrap_or_default()
            });
        base.join("tmux-fzf-mru").join("pane").display().to_string()
    };

    let fmt = match std::env::var("TMUX_FZF_PANE_FORMAT") {
        Ok(f) if !f.is_empty() => f,
        _ => "#{pane_current_command} · #{pane_current_path}#{?pane_active, ●,}#{?window_zoomed_flag, 󰩨,}"
            .to_string(),
    };
    // Fields 11 and 12 carry the peer metadata the agents contract
    // publishes: the parent link spawn writes and the session's orchestrator
    // role, both plain tmux user options so they outlive every cache file.
    // field 13 is pane_last_output_time (epoch seconds; empty on tmux < 3.8)
    // — the finish instant that ages the done glyph out to ready; field 14
    // is pane_title — the fast state hint read before the capture heuristic
    // ("Action Required" → ask, a braille spinner frame at the start →
    // running). Both halves append the same fields, so the renderers get
    // byte-identical rows.
    let panes_fmt = format!(
        "#{{pane_id}}{s}#S:#{{window_index}}.#{{pane_index}}{s}#S{s}#{{window_index}}{s}#{{window_name}}{s}#{{pane_current_command}}{s}#{{pane_dead}}{s}{fmt}{s}#{{pane_current_path}}{s}#{{pane_pid}}{s}#{{@tmfzf-parent}}{s}#{{@tmfzf-orchestrator}}{s}#{{pane_last_output_time}}{s}#{{pane_title}}",
        s = sep,
        fmt = fmt
    );
    let mut panes_raw = tmux_cmd(&["list-panes", "-a", "-F", &panes_fmt]).unwrap_or_default();
    let mut rows: Vec<Vec<String>> = panes_raw
        .lines()
        .filter(|l| !l.is_empty())
        .map(|l| l.split(sep).map(String::from).collect())
        .collect();

    // process tree: one ps pass, children grouped by ppid
    let ps_out = std::process::Command::new("ps")
        .args(["-ww", "-axo", "pid=,ppid=,stat=,command="])
        .output();
    let ps_ok = ps_out.is_ok();
    let ps_path = std::env::temp_dir().join(format!(
        "tmux-fzf-ps.{}.{}.tmp",
        std::process::id(),
        now_epoch()
    ));
    let ps = match ps_out {
        Ok(out) => {
            let text = String::from_utf8_lossy(&out.stdout).into_owned();
            std::fs::write(&ps_path, &text).ok();
            ps_parse(&text)
        }
        Err(_) => Ps {
            children: Default::default(),
            args: Default::default(),
        },
    };
    // ssh destination label: a pane whose foreground command is ssh shows
    // "ssh <host>" — the destination parsed from the ssh process under the
    // pane's root pid in the same ps snapshot. Field 6 carries the label and
    // the detail's "ssh · " prefix becomes "ssh <host> · ", so every
    // renderer displays it and never duplicates it. No ssh process or no
    // destination in its argv keeps the plain "ssh". The PANES block is
    // rebuilt from the mutated rows so both halves hand out identical rows.
    {
        let sep_s = sep.to_string();
        let mut rewritten = false;
        for row in &mut rows {
            if row.len() < 10 {
                continue;
            }
            let bare = row[5].strip_prefix('-').unwrap_or(&row[5]);
            if base_name(bare) != "ssh" {
                continue;
            }
            let sp = match subtree_ssh(&row[9], &ps) {
                Some(sp) => sp,
                None => continue,
            };
            let host = match ps.args.get(&sp).and_then(|a| ssh_destination(a)) {
                Some(h) => h,
                None => continue,
            };
            let lab = format!("ssh {host}");
            row[5] = lab.clone();
            if let Some(rest) = row[7].strip_prefix("ssh · ") {
                row[7] = format!("{lab} · {rest}");
            }
            rewritten = true;
        }
        if rewritten {
            let mut raw = String::new();
            for row in &rows {
                raw.push_str(&row.join(&sep_s));
                raw.push('\n');
            }
            panes_raw = raw;
        }
    }
    // pane id -> session name for the notification push: field 3 of the
    // panes rows, the same slot the bash half reads
    let mut sessions: std::collections::HashMap<String, String> = Default::default();
    for row in &rows {
        if row.len() >= 3 {
            sessions.insert(row[0].clone(), row[2].clone());
        }
    }
    let mut agent_rows: Vec<String> = Vec::new();
    let mut agent_roots: std::collections::HashSet<String> = Default::default();
    // root -> agent pid and kind: the stuck check asks the process tree
    // whether a rotating spinner is backed by CPU, and the transcript adapter
    // fires only for the kind that keeps its store on disk (omp)
    let mut agent_pids: std::collections::HashMap<String, String> = Default::default();
    let mut agent_kinds: std::collections::HashMap<String, String> = Default::default();
    for row in &rows {
        if row.len() < 10 {
            continue;
        }
        if let Some((pid, name)) = subtree_agent(&row[9], &ps) {
            agent_roots.insert(row[9].clone());
            agent_pids.insert(row[9].clone(), pid.clone());
            agent_kinds.insert(row[9].clone(), name.clone());
            agent_rows.push(format!("{}{}{}{}{}", row[9], sep, pid, sep, name));
        }
    }

    // agent status: sidecar exact first, inference otherwise
    let mut tas_dir = std::env::var("HOME")
        .map(|h| std::path::PathBuf::from(h).join(".cache").join("tmux-agent-status"))
        .unwrap_or_default();
    if !tas_dir.is_dir() {
        tas_dir = std::path::PathBuf::new();
    }
    let tas_now = now_epoch();
    let dsecs = done_secs();
    // Per-session snooze (P0-6): one read of snoozes.json per snapshot.
    // The active sessions pin their panes to parked below and drop out of
    // the segment counts; the pin rule is the bash half's, one rule in two
    // languages. Expired entries never get this far — snooze_active drops
    // them, and the next bash-side write prunes them from the file.
    let snooze_active_entries = snooze_active(tas_now);
    let snooze_sessions: std::collections::HashSet<String> =
        snooze_active_entries.iter().map(|(s, _)| s.clone()).collect();
    let mut snoozed_pids: Vec<String> = Vec::new();
    // the render cache (markers, git badges): needed by the state loop for
    // the tmux < 3.8 finish marker below
    let cache_dir = std::env::var("TMUX_FZF_PANE_CACHE")
        .ok()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::env::temp_dir().join(format!("tmux-fzf-snap-cache.{}", std::process::id()))
        });
    let mut pane_statuses: Vec<String> = Vec::new();
    // the pre-pin states for the notification diff: a snoozed pane's real
    // state, so its transitions are judged against what it really is
    let mut pane_statuses_real: Vec<String> = Vec::new();
    // pane id -> agent kind: the inbox recording (P0-8) names the kind in
    // the entry it stores for a finished turn
    let mut kinds: std::collections::HashMap<String, String> = Default::default();
    let mut pane_details: Vec<String> = Vec::new();
    // the pane ids whose running state came from the native process check:
    // the agents contract stays agent-only and skips them
    let mut nbusy: Vec<String> = Vec::new();
    // Per-pane acknowledgement cache (P0-7): one file per pane under
    // tmux-fzf/ack holding the epoch of the last look — the
    // after-select-pane hook and agent-hub ack write it. A pane whose ask
    // or done evidence predates its ack reads ready; the rule is the bash
    // half's, one rule in two languages.
    let ack_dir = cache_home().join("tmux-fzf").join("ack");
    let _ = std::fs::create_dir_all(&ack_dir);
    // PERF-4 two-phase state loop: phase A runs every layer that precedes
    // the capture — the structured decision, the transcript adapter, the
    // fresh sidecar, the title hint, the native-process check — and records
    // the panes still unresolved; phase B captures those panes
    // concurrently; phase C feeds the capture texts through the busy/ask
    // logic and the finish/ack/snooze tail in the original row order, so
    // every published block keeps its bytes.
    struct PaneFacts {
        /// the state the pre-capture layers settled on (empty = unresolved)
        state: String,
        finish_ts: Option<u64>,
        ack_evid: Option<u64>,
        /// the pane went through the agent branch: the done window and the
        /// ack check are agent-branch code, and the tail keeps them there
        agent_branch: bool,
        /// an agent pid whose CPU stuck check the batched sample must answer
        /// (a title-hint running defers its check like a capture-busy one)
        stuck_pid: Option<String>,
    }
    let mut facts: Vec<Option<PaneFacts>> = (0..rows.len()).map(|_| None).collect();
    // (row index, pane id) per pane the capture heuristic must judge
    let mut cap_jobs: Vec<(usize, String)> = Vec::new();
    for (row_idx, row) in rows.iter().enumerate() {
        if row.len() < 10 {
            continue;
        }
        let pid = &row[0];
        // field 14: the pane title — the fast state hint. No trim: the bash
        // half's read keeps the field verbatim and both halves must agree.
        let title = row.get(13).map(String::as_str).unwrap_or("");
        let target = &row[1];
        let sess = &row[2];
        let _win = &row[3];
        let _winname = &row[4];
        let pcmd = &row[5];
        let dead = &row[6];
        let _detail = &row[7];
        let path = &row[8];
        let root = &row[9];
        // pane id -> agent kind for the inbox recording (P0-8): the root
        // pid keys the process-tree agent detection; a pane the tree does
        // not carry an agent for stays kindless and the readers print "?"
        if let Some(k) = agent_kinds.get(root.as_str()) {
            kinds.insert(pid.clone(), k.clone());
        }
        let _ = (&target, &sess);
        let mut state = String::new();
        let mut finish_ts: Option<u64> = None;
        // the evidence timestamp of the current ask when it comes from the
        // sidecar or the transcript adapter (P0-7 ack); the capture-inferred
        // states fall back to last_out at the comparison
        let mut ack_evid: Option<u64> = None;
        // an agent pid whose CPU stuck check defers to the batched sample
        let mut stuck_pid: Option<String> = None;
        if dead == "1" {
            state = "dead".into();
        } else if agent_roots.contains(root)
            || (tas_dir.as_os_str() != ""
                && tas_dir.join("panes").join(format!("{sess}_{pid}.agent")).is_file())
        {
            if tas_dir.as_os_str() != "" {
                let panes = tas_dir.join("panes");
                if tas_dir.join("parked").join(format!("{sess}_{pid}.parked")).is_file() {
                    state = "parked".into();
                } else {
                    let wait_file = tas_dir.join("wait").join(format!("{sess}_{pid}.wait"));
                    if wait_file.is_file() {
                        let expiry = std::fs::read_to_string(&wait_file)
                            .unwrap_or_default()
                            .trim()
                            .to_string();
                        if expiry.chars().all(|c| c.is_ascii_digit())
                            && !expiry.is_empty()
                            && expiry.parse::<u64>().unwrap_or(0) > tas_now
                        {
                            state = "wait".into();
                        } else {
                            // expired: clean up exactly like their reader does
                            std::fs::remove_file(&wait_file).ok();
                            let status_file = panes.join(format!("{pid}_?"));
                            let _ = status_file;
                            let status_file =
                                tas_dir.join("panes").join(format!("{sess}_{pid}.status"));
                            // a v2 sidecar carries state<US>detail; the word
                            // before the separator is the state (v1 has none)
                            let status = std::fs::read_to_string(&status_file)
                                .unwrap_or_default()
                                .split(SEPU)
                                .next()
                                .unwrap_or_default()
                                .trim()
                                .to_string();
                            if status == "wait" {
                                std::fs::write(&status_file, "done\n").ok();
                            }
                        }
                    }
                }
            }
            // Structured decisions (P0-10A): a fresh `.decision` sidecar is
            // the agent explicitly asking a question with options — it
            // outranks the transcript adapter, the status sidecar, the title
            // hint and the capture heuristic; the later snooze pin still
            // wins, and the file mtime is the attention evidence timestamp
            // for the ack comparison.
            if state.is_empty() && tas_dir.as_os_str() != "" {
                let df = tas_dir.join("panes").join(format!("{sess}_{pid}.decision"));
                if let Some(dm) = file_mtime_epoch(&df) {
                    if tas_now.saturating_sub(dm) <= STATUS_TTL_SECS {
                        if let Ok(text) = std::fs::read_to_string(&df) {
                            if let Some(dec) = decision_parse(&text) {
                                state = "ask".into();
                                ack_evid = Some(dm);
                                pane_details.push(format!(
                                    "{pid}{sep}{}",
                                    trunc_detail(&dec.question, DETAIL_W)
                                ));
                            }
                        }
                    }
                }
            }
            if state.is_empty()
                && agent_kinds.get(root).map(|s| s == "omp").unwrap_or(false)
            {
                // The transcript adapter fires where the agent keeps its
                // store on disk: the transcript's own last state beats the
                // hook sidecar and the capture alike, and the derived pair is
                // published as the v2 sidecar so every consumer reads one
                // contract. No transcript, or no signal in it yet: the adapter
                // does not fire and the path below owns the pane, as before.
                if let Some(tr) = omp_transcript(path) {
                    if let Some(tmt) = file_mtime_epoch(&tr) {
                        // The persistent cache is a memo keyed by the
                        // transcript mtime and size: an unmoved transcript
                        // is never reparsed while the agent sits at its
                        // prompt. The v4 memo additionally carries the byte
                        // offset the accumulated state was parsed through:
                        // an appended transcript — the live-turn case, where
                        // mtime and size move on every write — resumes the
                        // state machine at the stored offset and parses only
                        // the new bytes, instead of rereading a multi-hundred
                        // megabyte file on every refresh. A shrunk file, or
                        // one that moved at an unchanged size (a rewrite),
                        // reparses in full.
                        let cf = cache_home().join("tmux-fzf").join("omp").join(pid);
                        let tsize = std::fs::metadata(&tr).map(|m| m.len()).unwrap_or(0);
                        let mut derived: Option<(String, String)> = None;
                        // the state to memo once a parse produced one, and the
                        // byte offset consumed / file size it was parsed at
                        let mut memo_state: Option<DeriveState> = None;
                        let mut memo_off: u64 = 0;
                        let mut memo_size: u64 = 0;
                        if let Ok(text) = std::fs::read_to_string(&cf) {
                            let mut it = text.lines();
                            let cm = it.next().unwrap_or("").trim().to_string();
                            if let Some(k) = cm.strip_prefix("v4 ") {
                                let mut kp = k.split(' ');
                                let mm = kp.next().and_then(|s| s.parse::<u64>().ok());
                                let ms = kp.next().and_then(|s| s.parse::<u64>().ok());
                                let mo = kp.next().and_then(|s| s.parse::<u64>().ok());
                                if let (Some(mm), Some(ms), Some(mo)) = (mm, ms, mo) {
                                    if let Some(st) =
                                        DeriveState::from_memo(it.next().unwrap_or(""))
                                    {
                                        if ms == tsize && mm == tmt {
                                            // unmoved: the memo IS the parse
                                            derived = st.finalize();
                                        } else if tsize > ms {
                                            // appended: continue the state
                                            // machine from the stored offset
                                            let mut f =
                                                std::fs::File::open(&tr).and_then(|mut f| {
                                                    use std::io::Seek;
                                                    f.seek(std::io::SeekFrom::Start(mo))
                                                        .map(|_| f)
                                                });
                                            if let Ok(f) = f.as_mut() {
                                                use std::io::Read;
                                                let mut buf = String::new();
                                                if f.read_to_string(&mut buf).is_ok() {
                                                    let mut nst = st.clone();
                                                    // only complete lines are
                                                    // fed; a torn tail stays
                                                    // unconsumed and is parsed
                                                    // again on the next refresh
                                                    let consumed =
                                                        feed_complete_lines(&mut nst, &buf);
                                                    derived = nst.finalize();
                                                    memo_off = mo + consumed as u64;
                                                    memo_size = mo + buf.len() as u64;
                                                    memo_state = Some(nst);
                                                }
                                            }
                                        }
                                        // shrunk, or moved at an unchanged
                                        // size: a rewrite — the full parse
                                        // below owns it
                                    }
                                }
                            }
                        }
                        if derived.is_none() {
                            // The cold parse (PERF-3) reads a bounded tail
                            // instead of the whole file: a memo miss or a
                            // rewritten transcript no longer reads 50-200 MB.
                            // The stored offsets are absolute file offsets,
                            // so the incremental path above resumes an append
                            // at the file end exactly as before.
                            if let Some((st, pair, off, sz)) = omp_derive_tail(&tr) {
                                derived = Some(pair);
                                memo_off = off;
                                memo_size = sz;
                                memo_state = Some(st);
                            }
                        }
                        if derived.is_some() {
                            if let Some(st) = &memo_state {
                                if let Some(parent) = cf.parent() {
                                    let _ = std::fs::create_dir_all(parent);
                                }
                                let _ = std::fs::write(
                                    &cf,
                                    format!(
                                        "v4 {tmt} {memo_size} {memo_off}\n{}\n",
                                        st.to_memo()
                                    ),
                                );
                            }
                        }
                        if let Some((st, de)) = derived {
                            // publish the v2 sidecar when the signal changed
                            let ad_dir = std::env::var("HOME")
                                .map(|h| {
                                    std::path::PathBuf::from(h)
                                        .join(".cache")
                                        .join("tmux-agent-status")
                                        .join("panes")
                                })
                                .unwrap_or_default();
                            let ad_file = ad_dir.join(format!("{sess}_{pid}.status"));
                            let want = format!("{st}{SEPU}{de}\n");
                            if std::fs::read_to_string(&ad_file).unwrap_or_default() != want {
                                let _ = std::fs::create_dir_all(&ad_dir);
                                let _ = std::fs::write(&ad_file, &want);
                            }
                            // the derived word is the sidecar vocabulary;
                            // the renderer's state vocabulary names the busy
                            // state running (an unmapped word falls through
                            // to the sidecar read below)
                            state = match st.as_str() {
                                "working" => "running".to_string(),
                                "ask" | "wait" | "done" => st.clone(),
                                _ => String::new(),
                            };
                            // the derived detail rides to the lists with
                            // the state it describes: one v2 contract
                            if !state.is_empty() && !de.is_empty() {
                                pane_details.push(format!(
                                    "{pid}{sep}{}",
                                    trunc_detail(&de, DETAIL_W)
                                ));
                            }
                            // the transcript's last write is the finish
                            // instant: a done pair ages out on its own
                            if state == "done" {
                                finish_ts = Some(tmt);
                            }
                            // Ack on view (P0-7): the transcript's own mtime
                            // is the evidence of an ask
                            if state == "ask" {
                                ack_evid = Some(tmt);
                            }
                        }
                    }
                }
            }
            if state.is_empty() {
                // A fresh sidecar is an exact lifecycle report and beats the
                // capture: the pane's last lines can still hold spinner
                // remnants from a turn that already finished, and a finished
                // turn must not read as working. A stale one says nothing —
                // then what the pane shows wins.
                if !tas_dir.is_empty() {
                    let status_file =
                        tas_dir.join("panes").join(format!("{sess}_{pid}.status"));
                    // a v2 sidecar carries state<US>detail; the word before
                    // the separator is the state (a v1 word has none), and
                    // the detail rides to the lists with it
                    let status_text = std::fs::read_to_string(&status_file)
                        .unwrap_or_default();
                    let status = status_text
                        .split(SEPU)
                        .next()
                        .unwrap_or_default()
                        .trim()
                        .to_string();
                    // The sidecar's own mtime is the evidence of an ask or a
                    // done — the ack comparison (P0-7) and the done window
                    // both read it — so one stat serves the freshness check
                    // and both; a second stat would re-read the same file.
                    let smtime = file_mtime_epoch(&status_file);
                    let sfresh = match smtime {
                        Some(m) => now_epoch().saturating_sub(m) <= STATUS_TTL_SECS,
                        None => false,
                    };
                    if !status.is_empty() && sfresh {
                        match status.as_str() {
                            "working" => state = "running".into(),
                            "ask" => {
                                state = "ask".into();
                                ack_evid = smtime;
                            }
                            "wait" => state = "wait".into(),
                            "done" => {
                                // the file's mtime is the hook's Stop instant
                                finish_ts = smtime;
                                state = "done".into();
                            }
                            _ => {}
                        }
                        if !state.is_empty() {
                            if let Some(pos) = status_text.find(SEPU) {
                                // command substitution strips the trailing
                                // newlines on the bash side; match that
                                let det =
                                    status_text[pos + SEPU.len_utf8()..].trim_end_matches('\n');
                                if !det.is_empty() {
                                    pane_details.push(format!(
                                        "{pid}{sep}{}",
                                        trunc_detail(det, DETAIL_W)
                                    ));
                                }
                            }
                        }
                    }
                }
                if state.is_empty() {
                    // Title hint (fleet's title rules, fast path): the pane
                    // title is read before the capture heuristic — a title
                    // containing "Action Required" reads ask, a title that
                    // starts with a braille spinner frame followed by a space
                    // reads running. The hint publishes no detail, and a
                    // frozen title still reads running: the rotation check is
                    // a capture test, while the stuck check still applies to
                    // a title-derived running exactly as it does to a
                    // capture-derived one.
                    let title_braille =
                        matches!(title.chars().next(), Some('\u{2800}'..='\u{28FF}'));
                    if title.contains("Action Required") {
                        state = "ask".into();
                    } else if title_braille && title.chars().nth(1) == Some(' ') {
                        state = "running".into();
                        // PERF-4: the CPU stuck check defers to the batched
                        // sample — one ps answers every deferred check, and
                        // the verdict lands in phase C before the tail
                        if let Some(apid) = agent_pids.get(&row[9]) {
                            stuck_pid = Some(apid.clone());
                        }
                    }
                }
                if state.is_empty() {
                    // PERF-4 phase A ends at the capture boundary: the pane
                    // joins the concurrent capture pool, and its busy/ask
                    // logic plus the finish/ack/snooze tail wait for phase C
                    // in the original row order.
                    facts[row_idx] = Some(PaneFacts {
                        state: String::new(),
                        finish_ts: None,
                        ack_evid: None,
                        agent_branch: true,
                        stuck_pid,
                    });
                    cap_jobs.push((row_idx, pid.clone()));
                    continue;
                }
            }
            // The agent branch settled on a state before the capture
            // boundary; phase C runs this pane's tail in row order.
            facts[row_idx] = Some(PaneFacts {
                state,
                finish_ts,
                ack_evid,
                agent_branch: true,
                stuck_pid,
            });
            continue;
        } else {
            // Native process state: a pane with no agent whose foreground
            // command is neither a shell nor empty is busy — ruby, ssh,
            // nvim, top, less … — and shows the same spinner an agent runs
            // on. A shell at its prompt stays stateless, as before. The
            // nbusy list keeps these panes out of the agents contract.
            if native_busy(pcmd) {
                state = "running".into();
                nbusy.push(pid.clone());
            }
            facts[row_idx] = Some(PaneFacts {
                state,
                finish_ts: None,
                ack_evid: None,
                agent_branch: false,
                stuck_pid: None,
            });
            continue;
        }
        // Dead panes carry their state straight from tmux's dead flag.
        facts[row_idx] = Some(PaneFacts {
            state,
            finish_ts: None,
            ack_evid: None,
            agent_branch: false,
            stuck_pid: None,
        });
    }

    // PERF-4 phase B: the unresolved panes capture concurrently — a bounded
    // pool of threads, eight at a time, so a refresh with several ambiguous
    // panes pays one capture latency instead of one per pane. A failed
    // capture reads as an empty screen, exactly like the serial tmux_cmd
    // fallback did.
    let mut cap_texts: Vec<Option<String>> = vec![None; rows.len()];
    const CAP_POOL: usize = 8;
    for chunk in cap_jobs.chunks(CAP_POOL) {
        let mut results: Vec<(usize, String)> = Vec::with_capacity(chunk.len());
        std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(chunk.len());
            for (row_idx, pid) in chunk {
                let pid = pid.clone();
                handles.push(scope.spawn(move || {
                    (
                        *row_idx,
                        tmux_cmd(&["capture-pane", "-p", "-t", &pid, "-S", "-5"])
                            .unwrap_or_default(),
                    )
                }));
            }
            for h in handles {
                if let Ok(r) = h.join() {
                    results.push(r);
                }
            }
        });
        for (row_idx, text) in results {
            cap_texts[row_idx] = Some(text);
        }
    }

    // PERF-4 phase C, first half: every capture text through the busy /
    // ask / done logic in row order. The CPU stuck check is the one part
    // that needs a subprocess, so its candidates are collected here and
    // judged from one batched ps sample below. The cap sample keeps its
    // three-line form and its per-pane file, written as before.
    let mut stuck_await: std::collections::HashMap<usize, String> = Default::default();
    for (row_idx, f) in facts.iter().enumerate() {
        if let Some(apid) = f.as_ref().and_then(|f| f.stuck_pid.as_ref()) {
            stuck_await.insert(row_idx, apid.clone());
        }
    }
    // L1: the (row index, pane id) of every busy pane whose verdict has
    // no trusted cap sample, with the first capture's fingerprint: the
    // one-shot re-capture batch below judges them and writes their
    // samples.
    let mut resample: Vec<(usize, String)> = Vec::new();
    let mut resample_fp: std::collections::HashMap<usize, String> = Default::default();
    for (row_idx, _pid) in &cap_jobs {
        let row = &rows[*row_idx];
        let pid = &row[0];
        let captured = std::mem::take(&mut cap_texts[*row_idx]).unwrap_or_default();
        let fr = facts[*row_idx]
            .as_mut()
            .expect("phase A recorded every capture row");
        let mut busy_tok = busy_sig(&captured);
        if busy_tok.is_empty() {
            // the vocabulary missed: the structural activity
            // glyphs (⏺, a line-leading ·, with …) still read busy
            busy_tok = busy_struct(&captured);
        }
        if !busy_tok.is_empty() {
            // A spinner that is not moving is a remnant of a turn
            // that already finished. The persistent per-pane
            // sample — timestamp, busy token, and a fingerprint
            // of the captured screen (the same file the bash half
            // reads and writes) — decides without a re-sample
            // sleep: the token rotating between refreshes, or the
            // screen fingerprint changing, proves the pane is
            // still working; an identical sample is a frozen
            // remnant and falls through to done. A missing, stale
            // or malformed sample (including the legacy two-line
            // form) reads running provisionally for this pass: the
            // pane joins the one-shot re-capture batch below,
            // which applies the old in-snapshot rule — an
            // identical re-capture is the frozen remnant (done), a
            // different screen still spinning reads running, a
            // spinner that is gone reads done — and writes the
            // fresh three-line sample then, so the next refresh
            // judges the pane without a re-sample.
            let cap_cf = cache_home().join("tmux-fzf").join("cap").join(pid);
            // The bash half hashes the capture as its shell holds
            // it — command substitution strips the trailing
            // newlines — so the fingerprint hashes the same shape.
            let cap_fp = cap_fingerprint(captured.trim_end_matches('\n'));
            let mut trusted = false;
            let mut frozen = false;
            if let Ok(text) = std::fs::read_to_string(&cap_cf) {
                let lines: Vec<&str> = text.lines().collect();
                if lines.len() == 3 {
                    if let Ok(ts) = lines[0].trim().parse::<u64>() {
                        if tas_now.saturating_sub(ts) <= 30 {
                            trusted = true;
                            frozen = lines[1] == busy_tok
                                && lines[2].trim() == cap_fp.to_string();
                        }
                    }
                }
            }
            if !trusted {
                // provisional: the re-capture batch below judges
                // this pane and writes the fresh sample
                fr.state = "running".into();
                resample.push((*row_idx, pid.clone()));
                resample_fp.insert(*row_idx, cap_fp.to_string());
            } else if !frozen {
                // rotating or the screen still changing: running
                fr.state = "running".into();
            }
            if fr.state == "running" {
                // A rotating spinner only means progress while
                // the agent's process burns CPU: a hung tool
                // call keeps the TUI animating over an idle tree.
                // PERF-4: the check defers to the batched sample.
                if std::env::var("TMUX_FZF_DBG_STUCK").is_ok() {
                    eprintln!("DBG rust busy row={:?} apids={:?}", row[9], agent_pids);
                }
                if let Some(apid) = agent_pids.get(&row[9]) {
                    stuck_await.insert(*row_idx, apid.clone());
                }
            }
            if trusted {
                // this refresh's token and screen fingerprint feed
                // the next refresh's check (the re-captured panes
                // write theirs after their second capture)
                if let Some(parent) = cap_cf.parent() {
                    let _ = std::fs::create_dir_all(parent);
                }
                let cap_tmp = cap_cf.with_extension("tmp");
                if std::fs::write(&cap_tmp, format!("{}\n{}\n{}\n", tas_now, busy_tok, cap_fp)).is_ok() {
                    let _ = std::fs::rename(&cap_tmp, &cap_cf);
                }
            }
        } else if ASK_MARKS.iter().any(|m| captured.contains(m))
            || ask_struct(&captured)
        {
            fr.state = "ask".into();
        }
        // no sign of a running turn: the turn is over (or the agent
        // sits at its prompt); the tail below picks done or ready
        if fr.state.is_empty() {
            fr.state = "done".into();
        }
    }

    // L1: the panes whose busy verdict had no trusted cap sample get ONE
    // bounded second-capture batch after a single 350 ms sleep — the old
    // in-snapshot re-sample, batched through the same capture pool shape
    // as phase B rather than a serial sleep per pane. The old verdict
    // applies to those panes alone: an identical re-capture is the frozen
    // remnant (done), a different screen still carrying a busy token
    // reads running, a spinner that is gone reads done. The re-captured
    // token and screen feed the next refresh's sample, so it stays
    // trusted from there. When no pane needs it, the snapshot pays no
    // sleep and no second capture.
    if !resample.is_empty() {
        std::thread::sleep(Duration::from_millis(350));
        for chunk in resample.chunks(CAP_POOL) {
            let mut results: Vec<(usize, String)> = Vec::with_capacity(chunk.len());
            std::thread::scope(|scope| {
                let mut handles = Vec::with_capacity(chunk.len());
                for (row_idx, pid) in chunk {
                    let pid = pid.clone();
                    handles.push(scope.spawn(move || {
                        (
                            *row_idx,
                            tmux_cmd(&["capture-pane", "-p", "-t", &pid, "-S", "-5"])
                                .unwrap_or_default(),
                        )
                    }));
                }
                for h in handles {
                    if let Ok(r) = h.join() {
                        results.push(r);
                    }
                }
            });
            for (row_idx, captured) in results {
                let pid = &rows[row_idx][0];
                let fr = facts[row_idx]
                    .as_mut()
                    .expect("phase A recorded every capture row");
                let first_fp = resample_fp.get(&row_idx).cloned().unwrap_or_default();
                // The bash half hashes the capture as its shell holds
                // it — command substitution strips the trailing
                // newlines — so the fingerprint hashes the same shape.
                let cap_fp = cap_fingerprint(captured.trim_end_matches('\n'));
                let mut busy_tok = busy_sig(&captured);
                if busy_tok.is_empty() {
                    busy_tok = busy_struct(&captured);
                }
                if cap_fp.to_string() == first_fp {
                    // the re-capture never moved: the frozen remnant
                    fr.state = "done".into();
                } else if !busy_tok.is_empty() {
                    // still busy on a different screen: the spinner rotates
                    fr.state = "running".into();
                } else {
                    fr.state = "done".into();
                }
                // the re-captured token and screen feed the next
                // refresh's check
                let cap_cf = cache_home().join("tmux-fzf").join("cap").join(pid);
                if let Some(parent) = cap_cf.parent() {
                    let _ = std::fs::create_dir_all(parent);
                }
                let cap_tmp = cap_cf.with_extension("tmp");
                if std::fs::write(&cap_tmp, format!("{}\n{}\n{}\n", tas_now, busy_tok, cap_fp)).is_ok() {
                    let _ = std::fs::rename(&cap_tmp, &cap_cf);
                }
            }
        }
    }

    // The batched CPU sample: one ps for every agent pid the deferred
    // stuck checks may need — title-hint deferrals and capture-busy panes
    // alike — children included from the process tree this snapshot
    // already parsed. The per-agent `ps -o time=` spawns this replaces
    // were one spawn per busy agent per refresh.
    let stuck_dir = cache_home().join("tmux-fzf").join("stuck");
    let cpu_batch: Option<std::collections::HashMap<String, i64>> = if stuck_await.is_empty() {
        None
    } else {
        let mut pids: Vec<String> = Vec::new();
        for apid in stuck_await.values() {
            pids.push(apid.clone());
            if let Some(kids) = ps.children.get(apid) {
                pids.extend(kids.iter().cloned());
            }
        }
        cpu_seconds_batch(&pids)
    };

    // PERF-4 phase C, second half: the deferred CPU verdicts and the
    // finish/ack/snooze tail, in the original row order — every published
    // block keeps its bytes.
    for (row_idx, row) in rows.iter().enumerate() {
        if row.len() < 10 {
            continue;
        }
        let pid = &row[0];
        let last_out = row.get(12).map(String::as_str).unwrap_or("").trim();
        let sess = &row[2];
        let f = match facts[row_idx].as_ref() {
            Some(f) => f,
            None => continue,
        };
        let mut state = f.state.clone();
        let finish_ts = f.finish_ts;
        let ack_evid = f.ack_evid;
        // The deferred CPU stuck checks, in row order: the batched sample
        // answers them exactly as the per-agent ps answered them. A failed
        // batch drops the sample and reads alive, like the old path. Only
        // a pane still reading running is judged — a pane the re-capture
        // batch resolved to done keeps its done, exactly as the bash
        // half's tail pass guards on the state.
        if state == "running" {
            if let Some(apid) = stuck_await.get(&row_idx) {
                let thr: u64 = std::env::var("TMUX_FZF_STUCK_SECS")
                    .ok()
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(600);
                match &cpu_batch {
                    None => {
                        let _ = std::fs::remove_file(stuck_dir.join(apid));
                    }
                    Some(map) => {
                        let mut cur = map.get(apid).copied().unwrap_or(0);
                        if let Some(kids) = ps.children.get(apid) {
                            for k in kids {
                                cur += map.get(k).copied().unwrap_or(0);
                            }
                        }
                        if cpu_idle_judge(apid, thr, tas_now, cur, &stuck_dir) {
                            state = "stuck".into();
                        }
                    }
                }
            }
        }
        if f.agent_branch {
            // finished panes: done (✓) for done_secs after the finish, ready
            // afterwards; an active state clears a stale first-observation
            // marker
            if state == "done" {
                let ts = finish_ts.or_else(|| last_out.parse::<u64>().ok());
                state = finished_state(pid, ts, tas_now, dsecs, &cache_dir).into();
            } else if matches!(state.as_str(), "running" | "stuck" | "ask") {
                let _ = std::fs::remove_file(cache_dir.join("finished").join(pid));
            }
            // Ack on view (P0-7): looking at a pane acknowledges its
            // attention. An ask or a done whose evidence predates the ack —
            // the sidecar's or the transcript's mtime (ack_evid), else the
            // pane's last output — downgrades to ready with the published
            // detail dropped; evidence newer than the ack keeps the state,
            // and an unavailable evidence timestamp fails open. Every other
            // state is untouched, and a pane with no ack file behaves
            // exactly as before. The snooze pin below still outranks this
            // (P0-6).
            if (state == "ask" || state == "done") && ack_dir.join(pid).is_file() {
                if let Ok(text) = std::fs::read_to_string(ack_dir.join(pid)) {
                    if let Ok(ack_a) = text.trim().parse::<u64>() {
                        let evid = if state == "done" {
                            finish_ts.or_else(|| last_out.parse::<u64>().ok())
                        } else {
                            ack_evid.or_else(|| last_out.parse::<u64>().ok())
                        };
                        if let Some(e) = evid {
                            if e <= ack_a {
                                state = "ready".into();
                                // the pin publishes no detail: the published
                                // lines of this pane are dropped again
                                let head = format!("{pid}{sep}");
                                pane_details.retain(|d| !d.starts_with(&head));
                            }
                        }
                    }
                }
            }
        }
        // Per-session snooze (P0-6): a session inside its snooze window is
        // muted — every pane that carries a state (agent or native busy)
        // reads parked with no published detail; plain prompt shells stay
        // stateless, dead panes stay dead, and an already-parked pane stays
        // parked. The pre-pin state rides along for the notification diff,
        // which judges what the pane really is, not what the snooze made
        // it look — so a transition during the snooze is recorded and does
        // not re-fire when the snooze ends.
        let real_state = state.clone();
        if !state.is_empty()
            && state != "parked"
            && state != "dead"
            && snooze_sessions.contains(sess.as_str())
        {
            state = "parked".into();
            snoozed_pids.push(pid.clone());
            // the pin publishes no detail: the published lines of this
            // pane are dropped again
            let head = format!("{pid}{sep}");
            pane_details.retain(|d| !d.starts_with(&head));
        }
        if !real_state.is_empty() {
            pane_statuses_real.push(format!("{pid}{sep}{real_state}"));
        }
        if !state.is_empty() {
            pane_statuses.push(format!("{pid}{sep}{state}"));
        }
    }

    // git badges: one cached "git status -b --untracked-files=no" per
    // distinct directory, 30 s, negative results cached the same way. The
    // cache lives in the persistent user cache dir, not the per-picker temp
    // dir: a second picker open within the window pays zero git calls. Every
    // stale query is spawned before any is waited on, so a cold refresh pays
    // one git call's latency, not one per repo.
    let mut paths: Vec<String> = rows.iter().filter(|r| r.len() >= 9).map(|r| r[8].clone()).collect();
    paths.sort();
    paths.dedup();
    paths.retain(|p| !p.is_empty());
    let gnow = now_epoch();
    let git_dir = cache_home().join("tmux-fzf").join("git");
    let git_sanitize = |p: &str| -> String {
        p.chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-' {
                    c
                } else {
                    '_'
                }
            })
            .collect()
    };
    // (directory, cache path, child) per stale query, in sorted-path order
    let mut git_pending: Vec<(String, std::path::PathBuf, std::process::Child)> = Vec::new();
    for gpath in &paths {
        let gcache = git_dir.join(git_sanitize(gpath));
        let mut fresh = false;
        if let Ok(text) = std::fs::read_to_string(&gcache) {
            let lines: Vec<&str> = text.lines().collect();
            if lines.len() == 3 {
                if let Ok(epoch) = lines[0].parse::<u64>() {
                    if gnow.saturating_sub(epoch) <= 30 {
                        fresh = true;
                    }
                }
            }
        }
        if !fresh {
            match std::process::Command::new("git")
                .args(["-C", gpath, "status", "--porcelain=v1", "-b", "--untracked-files=no"])
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::null())
                .spawn()
            {
                Ok(child) => git_pending.push((gpath.clone(), gcache, child)),
                Err(_) => {
                    // spawn failed: cache the negative result like an empty
                    // answer would, so the retry storm stays off
                    let _ = std::fs::create_dir_all(&git_dir);
                    let tmp = gcache.with_extension("tmp");
                    let _ = std::fs::write(&tmp, format!("{gnow}\n\n0\n"));
                    let _ = std::fs::rename(&tmp, &gcache);
                }
            }
        }
    }
    if !git_pending.is_empty() {
        let _ = std::fs::create_dir_all(&git_dir);
    }
    // wait in spawn order — the sorted-path order — so the badge list comes
    // out ordered alike; each result lands in its cache row for the ordered
    // pass below
    for (_gpath, gcache, child) in git_pending {
        let (gbr, gdirty) = match child.wait_with_output() {
            Ok(out) => {
                // command substitution strips trailing newlines on the bash
                // side; the dirty test is "there is a second line", not "a
                // newline exists"
                let gout =
                    String::from_utf8_lossy(&out.stdout).trim_end_matches('\n').to_string();
                let mut gbr = String::new();
                let mut gdirty = 0u8;
                if let Some(first) = gout.lines().next() {
                    if let Some(stripped) = first.strip_prefix("## ") {
                        gbr = stripped.to_string();
                        // the branch stops at the first "...": the tracking
                        // and ahead/behind suffix is not part of the badge
                        if let Some(p) = gbr.find("...") {
                            gbr.truncate(p);
                        }
                    }
                }
                if gout.contains('\n') {
                    gdirty = 1;
                }
                (gbr, gdirty)
            }
            Err(_) => (String::new(), 0u8),
        };
        let _ = std::fs::create_dir_all(&git_dir);
        let tmp = gcache.with_extension("tmp");
        let _ = std::fs::write(&tmp, format!("{gnow}\n{gbr}\n{gdirty}\n"));
        let _ = std::fs::rename(&tmp, &gcache);
    }
    // every directory now carries a cache row — fresh ones from an earlier
    // refresh, stale ones from the spawns above — and the badge list is
    // built in the sorted-path order the renderers index it in
    let mut git_badges: Vec<String> = Vec::new();
    for gpath in &paths {
        let gcache = git_dir.join(git_sanitize(gpath));
        if let Ok(text) = std::fs::read_to_string(&gcache) {
            let lines: Vec<&str> = text.lines().collect();
            if lines.len() == 3 {
                if let Ok(epoch) = lines[0].parse::<u64>() {
                    if gnow.saturating_sub(epoch) <= 30 && !lines[1].is_empty() {
                        git_badges.push(format!("{}{sep}{}{sep}{}", gpath, lines[1], lines[2]));
                    }
                }
            }
        }
    }

    let mut out = String::new();
    out.push_str(&format!("CUR {}\n", current_pane.trim_end_matches('\n')));
    out.push_str(&format!(
        "LAST {}\n",
        if tmux_last.is_empty() { "-".into() } else { tmux_last.trim_end().to_string() }
    ));
    out.push_str(&format!("EXCL {}\n", excl_current));
    out.push_str(&format!(
        "MRU {}\n",
        if mru_file.is_empty() { "-".into() } else { mru_file }
    ));
    out.push_str(&format!(
        "PS {}\n",
        if ps_ok { ps_path.display().to_string() } else { "-".into() }
    ));
    for (marker, items) in [
        ("PANES", &panes_raw_lines(&panes_raw)),
        ("AGENTS", &agent_rows),
        ("STATUS", &pane_statuses),
        ("DETAIL", &pane_details),
        ("GIT", &git_badges),
        ("NBUSY", &nbusy),
        ("SNOOZE", &snoozed_pids),
        ("RSTATUS", &pane_statuses_real),
    ] {
        if items.is_empty() {
            continue;
        }
        out.push_str(marker);
        out.push('\n');
        for item in items {
            out.push_str(item);
            out.push('\n');
        }
    }
    // the parsed state tables the status segment counts from
    let statuses: Vec<(String, String)> = pane_statuses
        .iter()
        .filter_map(|s| {
            let p = s.find(sep)?;
            Some((s[..p].to_string(), s[p + sep.len_utf8()..].to_string()))
        })
        .collect();
    let details: std::collections::HashMap<String, String> = pane_details
        .iter()
        .filter_map(|s| {
            let p = s.find(sep)?;
            Some((s[..p].to_string(), s[p + sep.len_utf8()..].to_string()))
        })
        .collect();
    Ok(Snapshot {
        text: out,
        statuses,
        details,
        sessions,
        nbusy,
        snoozed: snoozed_pids,
        snooze_sessions: snooze_sessions.iter().cloned().collect(),
        notify_states: pane_statuses_real
            .iter()
            .filter_map(|s| {
                let p = s.find(sep)?;
                Some((s[..p].to_string(), s[p + sep.len_utf8()..].to_string()))
            })
            .collect(),
        kinds,
    })
}

// The preview window is narrower than the pane it shows, so a raw capture
// clips its right edge. The previewer wraps instead: SGR sequences are
// carried across a break (re-emitted at the start of the continuation so
// the style does not leak into the next line), words fold at spaces, and a
// word longer than the window hard-splits. Nothing is ever clipped away.
fn wrap_line(line: &str, width: usize) -> String {
    let width = width.max(1);
    // split into (style, text) chunks, dropping non-SGR escape sequences
    let mut chunks: Vec<(String, String)> = Vec::new();
    let mut style = String::new();
    let mut cur = String::new();
    let chars: Vec<char> = line.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '\x1b' {
            let mut j = i + 1;
            if j < chars.len() && chars[j] == '[' {
                j += 1;
                while j < chars.len() && !('@'..='~').contains(&chars[j]) {
                    j += 1;
                }
                if j < chars.len() {
                    j += 1;
                }
                let seq: String = chars[i..j].iter().collect();
                if !cur.is_empty() {
                    chunks.push((style.clone(), cur.clone()));
                    cur.clear();
                }
                if seq.ends_with('m') {
                    style = seq;
                }
                i = j;
                continue;
            }
            i += 1;
            continue;
        }
        cur.push(chars[i]);
        i += 1;
    }
    if !cur.is_empty() {
        chunks.push((style, cur));
    }

    let mut lines: Vec<String> = vec![chunks.first().map(|c| c.0.clone()).unwrap_or_default()];
    let mut col = 0usize;
    for (sty, text) in chunks {
        let active = sty;
        if lines.last().map(|l| l.is_empty()).unwrap_or(true) && col == 0 {
            // a fresh line carries the style its content will wear
            let last = lines.len() - 1;
            if lines[last].is_empty() {
                lines[last] = active.clone();
            }
        }
        let tc: Vec<char> = text.chars().collect();
        let mut k = 0;
        while k < tc.len() {
            let mut e = k;
            while e < tc.len() && tc[e] != ' ' {
                e += 1;
            }
            let wlen = e - k;
            let mut sp = 0usize;
            let mut t = e;
            while t < tc.len() && tc[t] == ' ' {
                sp += 1;
                t += 1;
            }
            if col + wlen > width && col > 0 {
                lines.push(active.clone());
                col = 0;
                sp = 0; // the spaces before a fold are not content
            }
            let mut wi = 0;
            while wi < wlen {
                let room = width - col;
                let take = if room == 0 { width.min(wlen - wi) } else { room.min(wlen - wi) };
                let seg: String = tc[k + wi..k + wi + take].iter().collect();
                let last = lines.len() - 1;
                lines[last].push_str(&seg);
                col += take;
                wi += take;
                if wi < wlen {
                    lines.push(active.clone());
                    col = 0;
                }
            }
            if sp > 0 && col + sp <= width {
                let last = lines.len() - 1;
                lines[last].push_str(&" ".repeat(sp));
                col += sp;
            }
            k = t;
        }
    }
    let mut out = String::new();
    for l in lines {
        out.push_str(l.trim_end_matches(' '));
        out.push('\n');
    }
    out
}

fn print_preview(target: &str) -> io::Result<()> {
    let captured =
        tmux_cmd(&["capture-pane", "-ep", "-t", target]).unwrap_or_default();
    let width: usize = std::env::var("TMUX_FZF_PREVIEW_WIDTH")
        .ok()
        .and_then(|s| s.parse().ok())
        .filter(|w| *w > 0)
        .unwrap_or(80);
    let mut out = String::new();
    for line in captured.lines() {
        out.push_str(&wrap_line(line, width));
    }
    print!("{out}");
    Ok(())
}

// Quota orchestration: credentials check, the curl call with its timeout,
// the codex app-server spawn with its bounded wait, and the reset-time
// formatting. The JSON shapes stay with parse-claude/parse-codex so the awk
// fallback and the binary cannot disagree about what a limit window is; only
// the plumbing moves here.
fn quota_fmt_reset(ts: &str) -> String {
    // date(1) differs between GNU and BSD and the plugin has to match the
    // host's local time, so the reset formatting stays on date(1) — the
    // GNU/BSD probe happens once per run, exactly like the bash half.
    if ts.is_empty() {
        return String::new();
    }
    let gnu = std::process::Command::new("date")
        .args(["-d", "@0", "+%s"])
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
    let out = if gnu {
        if ts.chars().all(|c| c.is_ascii_digit()) {
            std::process::Command::new("date")
                .args(["-d", &format!("@{ts}"), "+%H:%M"])
                .output()
        } else {
            // GNU date understands the RFC 3339 offset itself; stripping it
            // here would read the instant as local time, four hours off
            std::process::Command::new("date")
                .args(["-d", ts, "+%H:%M"])
                .output()
        }
    } else if ts.chars().all(|c| c.is_ascii_digit()) {
        std::process::Command::new("date").args(["-r", ts, "+%H:%M"]).output()
    } else {
        let cut: String = ts.chars().take_while(|c| *c != '+' && *c != '.').collect();
        std::process::Command::new("date")
            .args(["-j", "-f", "%Y-%m-%dT%H:%M:%S", &cut, "+%H:%M"])
            .output()
    };
    match out {
        Ok(o) if o.status.success() => {
            let s = String::from_utf8_lossy(&o.stdout).trim().to_string();
            if s.is_empty() {
                String::new()
            } else {
                format!(" resets {s}")
            }
        }
        _ => String::new(),
    }
}

fn quota_lines(timeout: &str) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    // --- claude: the OAuth usage endpoint with Claude Code's token ---
    let config_dir = std::env::var("CLAUDE_CONFIG_DIR")
        .unwrap_or_else(|_| {
            std::env::var("HOME")
                .map(|h| format!("{h}/.claude"))
                .unwrap_or_else(|_| ".claude".into())
        });
    let creds = format!("{config_dir}/.credentials.json");
    let creds_text = std::fs::read_to_string(&creds).unwrap_or_default();
    if creds_text.is_empty() && !std::path::Path::new(&creds).exists() {
        lines.push(format!("claude — not logged in (no {creds})"));
    } else {
        let token = json_str(&creds_text, "accessToken").unwrap_or_default();
        let plan = json_str(&creds_text, "subscriptionType").unwrap_or_default();
        if token.is_empty() {
            lines.push(format!("claude — login unreadable in {creds}"));
        } else {
            let psuffix = if plan.is_empty() {
                String::new()
            } else {
                format!(" — {plan}")
            };
            let resp = std::process::Command::new("curl")
                .args([
                    "-s",
                    "-m",
                    timeout,
                    "-w",
                    "\n%{http_code}",
                    "-H",
                    &format!("authorization: Bearer {token}"),
                    "-H",
                    "anthropic-beta: oauth-2025-04-20",
                    "-H",
                    "user-agent: claude-code/2.1.202",
                    "-H",
                    "accept: application/json",
                    "https://api.anthropic.com/api/oauth/usage",
                ])
                .output();
            match resp {
                Ok(o) => {
                    // command substitution strips trailing newlines on the
                    // bash side; the status code is the last line, not the
                    // empty string after one
                    let text = String::from_utf8_lossy(&o.stdout)
                        .trim_end_matches('\n')
                        .to_string();
                    let mut it = text.rsplit_once('\n');
                    let code = match it.take() {
                        Some((_, c)) => c.trim().to_string(),
                        None => String::new(),
                    };
                    let body = match it {
                        Some((b, _)) => b.to_string(),
                        None => text,
                    };
                    match code.as_str() {
                        c if c.len() == 3 && c.starts_with('2') => {
                            for row in parse_claude_rows(&body) {
                                let f: Vec<&str> = row.split('\t').collect();
                                let (label, pct, res) = (f[0], f[1], f[2]);
                                lines.push(format!(
                                    "claude{psuffix} {label} {pct}%{}",
                                    quota_fmt_reset(res)
                                ));
                            }
                        }
                        "401" => lines
                            .push("claude — login expired (open Claude Code to renew)".into()),
                        "" => lines.push("claude — no response (network?)".into()),
                        c => lines.push(format!("claude — unexpected HTTP {c}")),
                    }
                }
                Err(_) => lines.push("claude — no response (network?)".into()),
            }
        }
    }
    // --- codex: its own app-server, JSON-RPC over stdio ---
    let codex = std::process::Command::new("sh").arg("-c").arg("command -v codex").output();
    if !codex.map(|o| o.status.success()).unwrap_or(false) {
        lines.push("codex — not installed".into());
        return lines;
    }
    let mut child = match std::process::Command::new("codex")
        .args(["-s", "read-only", "-a", "never", "app-server"])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(_) => {
            lines.push("codex — not installed".into());
            return lines;
        }
    };
    {
        use std::io::Write;
        let mut sink = child.stdin.take();
        let reqs = "{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"tmux-fzf\",\"version\":\"1.0\"}}}\n\
                    {\"id\":2,\"method\":\"account/read\",\"params\":{}}\n\
                    {\"id\":3,\"method\":\"account/rateLimits/read\",\"params\":{}}\n";
        if let Some(s) = sink.as_mut() {
            let _ = s.write_all(reqs.as_bytes());
        }
    } // stdin dropped here: the app-server answers and exits on EOF
    // the app-server answers and exits on stdin EOF; never wait forever — a
    // reader thread drains stdout while the main thread bounds the wait the
    // way the bash kill loop does, then kills what is left
    let stdout = child.stdout.take();
    let reader = std::thread::spawn(move || {
        use std::io::Read;
        let mut buf = Vec::new();
        if let Some(mut out) = stdout {
            let _ = out.read_to_end(&mut buf);
        }
        String::from_utf8_lossy(&buf).into_owned()
    });
    let mut waited = 0;
    while waited < 150 {
        match child.try_wait() {
            Ok(Some(_)) => break,
            _ => {
                std::thread::sleep(std::time::Duration::from_millis(100));
                waited += 1;
            }
        }
    }
    let _ = child.kill();
    let _ = child.wait();
    let text = reader.join().unwrap_or_default();
    // not logged in: "account":null, or the nested account/read envelope
    let account_null = text.match_indices("\"account\"").any(|(i, _)| {
        let rest = &text[i + 9..];
        let rest = rest.trim_start_matches([' ', '\t']);
        if let Some(r) = rest.strip_prefix(':') {
            let r = r.trim_start_matches([' ', '\t']);
            if r.starts_with("null") {
                return true;
            }
            if let Some(r) = r.strip_prefix('{') {
                let r = r.trim_start_matches([' ', '\t']);
                if r.starts_with("\"account\"") {
                    let r = r[9..].trim_start_matches([' ', '\t']);
                    return r.starts_with(':') && r[1..].trim_start().starts_with("null");
                }
            }
        }
        false
    });
    if account_null {
        lines.push("codex — not logged in (run codex login)".into());
        return lines;
    }
    let rate_line = text
        .lines()
        .find(|l| {
            let c = l.replace(' ', "");
            c.contains("\"id\":3")
        })
        .unwrap_or("");
    if rate_line.is_empty() {
        lines.push("codex — app-server did not answer (is codex logged in?)".into());
        return lines;
    }
    for row in parse_codex_rows(rate_line) {
        let f: Vec<&str> = row.split('\t').collect();
        let (label, pct, res, plan) = (f[0], f[1], f[2], f[3]);
        let psuffix = if plan.is_empty() {
            String::new()
        } else {
            format!(" — {plan}")
        };
        lines.push(format!(
            "codex{psuffix} {label} {pct}%{}",
            quota_fmt_reset(res)
        ));
    }
    lines
}

fn quota_cmd(_report: bool) -> io::Result<()> {
    let timeout = std::env::var("TMUX_FZF_QUOTA_TIMEOUT").unwrap_or_else(|_| "15".into());
    let mut out = String::new();
    for line in quota_lines(&timeout) {
        if line.trim().is_empty() {
            continue;
        }
        out.push_str(&line);
        out.push('\n');
    }
    print!("{out}");
    Ok(())
}

fn panes_raw_lines(raw: &str) -> Vec<String> {
    raw.lines().filter(|l| !l.is_empty()).map(String::from).collect()
}

/// Read the bash contract; `None` when the producer could not run at all.
fn fetch() -> Option<Vec<Agent>> {
    // TMUX_FZF_AGENTS_SNAPSHOT reads a captured snapshot instead of asking the
    // plugin for a live one — the migration tests pin counts to one snapshot
    // while the state inference can still flip between calls.
    if let Ok(path) = std::env::var("TMUX_FZF_AGENTS_SNAPSHOT") {
        if let Ok(text) = std::fs::read_to_string(&path) {
            return parse_agents(&text);
        }
    }
    let dir = plugin_dir();
    let out = Command::new(format!("{dir}/scripts/.pane-render")).arg("agents").output().ok()?;
    parse_agents(&String::from_utf8_lossy(&out.stdout))
}

fn parse_agents(text: &str) -> Option<Vec<Agent>> {
    let mut v = Vec::new();
    for line in text.lines() {
        let f: Vec<&str> = line.split('\x1f').collect();
        if f.len() < 5 {
            continue;
        }
        v.push(Agent {
            target: f[1].into(),
            path: f[2].into(),
            kind: f[3].into(),
            state: f[4].into(),
            // the published detail is the ninth field, empty when the pane
            // has none; an older contract line simply has none
            detail: f.get(8).copied().unwrap_or("").into(),
        });
    }
    Some(v)
}

fn plugin_dir() -> String {
    let home = std::env::var("HOME").unwrap_or_else(|_| "/root".into());
    std::env::var("TMUX_FZF_DIR").unwrap_or_else(|_| format!("{home}/.tmux/plugins/tmux-fzf"))
}

fn counts(agents: &[Agent]) -> [usize; 4] {
    agents.iter().fold([0usize; 4], |mut c, a| {
        match a.state.as_str() {
            "stuck" => c[0] += 1,
            "running" => c[1] += 1,
            "ask" => c[2] += 1,
            "ready" => c[3] += 1,
            _ => {}
        }
        c
    })
}

/// The bash indicator vocabulary, animated locally at FRAME cadence: spinner
/// frames for running, a 4-tick bold/dim blink for ask.
fn state_style(state: &str, tick: u64) -> (String, Style) {
    match state {
        "running" => (
            SPIN[(tick as usize) % SPIN.len()].to_string(),
            Style::default().fg(Color::Yellow).add_modifier(Modifier::BOLD),
        ),
        "stuck" => (
            "\u{26a0}".into(),
            Style::default().fg(Color::Red).add_modifier(Modifier::BOLD),
        ),
        "ask" => {
            let lit = (tick / 4) % 2 == 0;
            (
                "\u{f1822}".into(),
                Style::default().fg(Color::Red)
                    .add_modifier(if lit { Modifier::BOLD } else { Modifier::DIM }),
            )
        }
        "done" => ("✓".into(), Style::default().fg(Color::Green).add_modifier(Modifier::BOLD)),
        "ready" => ("\u{f0e83}".into(), Style::default().fg(Color::Green)),
        "wait" => ("⏳".into(), Style::default().fg(Color::Cyan)),
        "parked" => ("⏸".into(), Style::default().fg(Color::DarkGray)),
        "dead" => (
            "✝".into(),
            Style::default().fg(Color::Red).add_modifier(Modifier::DIM),
        ),
        _ => (" ".into(), Style::default().fg(Color::DarkGray)),
    }
}

// ---------------------------------------------------------------- clipboard

/// The shared segment pulse counter: both halves bump it on every segment
/// render, so the ask glyph alternates bold and dim at the status cadence
/// no matter which half wrote the bar last.
fn seg_spin_parity() -> u64 {
    let path = cache_home().join("tmux-fzf").join("seg-spin");
    let mut n: u64 = std::fs::read_to_string(&path)
        .ok()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0);
    n += 1;
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let _ = std::fs::write(&path, format!("{n}\n"));
    n % 2
}

/// The user's sink chain, reusing their own clipcopy when present so there is
/// one source of truth for platform detection; else the documented fallbacks.
fn clipboard_tool() -> Option<(String, Vec<String>)> {
    // X11/Wayland sinks need a display in *this* process's env; the tmux
    // server env often has none, and xclip would then fork, fail in the
    // background and still exit 0 — probe first so the board reports the
    // truth instead of claiming a copy that never landed.
    if !cfg!(target_os = "macos")
        && std::env::var_os("DISPLAY").is_none()
        && std::env::var_os("WAYLAND_DISPLAY").is_none()
    {
        return None;
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| "/root".into());
    let clipcopy = format!("{home}/.local/bin/clipcopy");
    if Path::new(&clipcopy).is_file() {
        return Some((clipcopy, Vec::new()));
    }
    for (tool, args) in [
        ("pbcopy", vec![]),
        ("wl-copy", vec![]),
        ("xclip", vec!["-selection".to_string(), "clipboard".to_string()]),
        ("xsel", vec!["--clipboard".to_string(), "--input".to_string()]),
    ] {
        let probe = Command::new(tool)
            .args(&args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
        if probe.map(|s| s.success()).unwrap_or(false) {
            return Some((tool.to_string(), args));
        }
    }
    None
}

fn write_clipboard(tool: &(String, Vec<String>), text: &str) -> io::Result<()> {
    let mut child = Command::new(&tool.0)
        .args(&tool.1)
        .stdin(Stdio::piped())
        .spawn()?;
    child
        .stdin
        .as_mut()
        .expect("piped stdin")
        .write_all(text.as_bytes())?;
    // A sink that cannot reach the display (no DISPLAY/WAYLAND_DISPLAY in the
    // tmux server env) exits non-zero after draining or failing; report that
    // instead of claiming a copy that never landed.
    let status = child.wait()?;
    if !status.success() {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            format!("{} exited with {status}", tool.0),
        ));
    }
    Ok(())
}

fn set_tmux_buffer(text: &str) {
    let _ = Command::new("tmux")
        .args(["set-buffer", "-b", YANK_BUFFER, text])
        .status();
}

/// Yank one agent: its visible pane content into a tmux buffer and, when a
/// system clipboard tool exists, into that too. Returns the status message.
fn yank(agent: &Agent) -> String {
    let text = Command::new("tmux")
        .args(["capture-pane", "-p", "-t", &agent.target])
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim_end().to_string())
        .unwrap_or_default();
    set_tmux_buffer(&text);
    let bytes = text.len();
    match clipboard_tool() {
        Some(tool) => match write_clipboard(&tool, &text) {
            Ok(()) => format!("yanked {bytes} B → {} + tmux buffer", tool.0),
            Err(_) => format!("yanked {bytes} B → tmux buffer only (retrieve: tmux paste-buffer -b {YANK_BUFFER})"),
        },
        None => format!("yanked {bytes} B → tmux buffer only (retrieve: tmux paste-buffer -b {YANK_BUFFER})"),
    }
}

fn list_buffers() -> Vec<Buf> {
    let out = match Command::new("tmux")
        .args(["list-buffers", "-F", "#{buffer_name}\t#{buffer_size}"])
        .output()
    {
        Ok(o) if o.status.success() => o,
        _ => return Vec::new(),
    };
    let mut v = Vec::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        let mut f = line.splitn(2, '\t');
        let name = match f.next() {
            Some(n) if !n.is_empty() => n.to_string(),
            _ => continue,
        };
        let size = f.next().unwrap_or("").to_string();
        let preview = Command::new("tmux")
            .args(["show-buffer", "-b", &name])
            .output()
            .map(|o| {
                String::from_utf8_lossy(&o.stdout)
                    .lines()
                    .find(|l| !l.trim().is_empty())
                    .unwrap_or("")
                    .chars()
                    .take(70)
                    .collect::<String>()
            })
            .unwrap_or_default();
        v.push(Buf {
            name,
            size,
            preview,
        });
        if v.len() == 8 {
            break;
        }
    }
    v
}

fn buffer_text(name: &str) -> String {
    Command::new("tmux")
        .args(["show-buffer", "-b", name])
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim_end().to_string())
        .unwrap_or_default()
}

// ------------------------------------------------------------- status segment
//
// Port of `.pane-render render_status` + `resolve_styles`: the colored
// per-state totals of the status segment, byte-identical to the awk original
// (same order, same re-skinable table, same trailing-space trim, no trailing
// newline). The agent states come from the bash contract, so the two halves
// still cannot disagree.
fn env_style(state: &str, dflt: &str) -> String {
    let key = format!("TMUX_FZF_COLOR_{state}");
    let v = std::env::var(key).unwrap_or_default();
    let v = if v.is_empty() { dflt } else { &v };
    if let Some(hex) = v.strip_prefix('#') {
        let b = hex.as_bytes();
        if hex.len() == 6 && b.iter().all(|c| c.is_ascii_hexdigit()) {
            let r = u32::from_str_radix(&hex[0..2], 16).unwrap_or(0);
            let g = u32::from_str_radix(&hex[2..4], 16).unwrap_or(0);
            let bl = u32::from_str_radix(&hex[4..6], 16).unwrap_or(0);
            return format!("\u{1b}[38;2;{r};{g};{bl}m");
        }
        // a malformed hex is not a color code: the awk falls back to the
        // built-in default, and so do we
        return format!("\u{1b}[{dflt}m");
    }
    format!("\u{1b}[{v}m")
}

fn env_glyph(state: &str, dflt: &str) -> String {
    let v = std::env::var(format!("TMUX_FZF_GLYPH_{state}")).unwrap_or_default();
    if v.is_empty() {
        dflt.to_string()
    } else {
        v
    }
}

fn print_segment() -> io::Result<()> {
    // The segment counts the snapshot's own state table but stays agent-only:
    // a native foreground command (nvim, ssh, ruby …) shows its spinner on the
    // board, not in the status-bar agent counts.
    let snap = build_snapshot()?;
    let nbusy: std::collections::HashSet<&str> =
        snap.nbusy.iter().map(String::as_str).collect();
    // snoozed sessions are muted (P0-6): their panes drop out of every
    // count — the parked one included, because a parked agent still counts
    // while a snoozed session asked to be left alone
    let snoozed: std::collections::HashSet<&str> =
        snap.snoozed.iter().map(String::as_str).collect();
    let mut n: [usize; 8] = [0; 8];
    for (pid, st) in &snap.statuses {
        if nbusy.contains(pid.as_str()) || snoozed.contains(pid.as_str()) {
            continue;
        }
        match st.as_str() {
            "stuck" => n[0] += 1,
            "ask" => n[1] += 1,
            "running" => n[2] += 1,
            "done" => n[3] += 1,
            "ready" => n[4] += 1,
            "wait" => n[5] += 1,
            "parked" => n[6] += 1,
            "dead" => n[7] += 1,
            _ => {}
        }
    }
    // attention first: stuck and ask lead the segment
    const STATES: [&str; 8] = ["STUCK", "ASK", "RUNNING", "DONE", "READY", "WAIT", "PARKED", "DEAD"];
    const DFLTC: [&str; 8] = ["1;31", "1;31", "1;33", "1;32", "32", "36", "2", "2;31"];
    // G_RUN empty means "the live spinner frame", which the segment pins to ⣽.
    const DFLTG: [&str; 8] = ["\u{26a0}", "\u{f1822}", "\u{28fd}", "✓", "\u{f0e83}", "⏳", "⏸", "✝"];
    let mut out = String::new();
    let pulse = seg_spin_parity();
    for (i, st) in STATES.iter().enumerate() {
        if n[i] == 0 {
            continue;
        }
        let glyph = env_glyph(st, DFLTG[i]);
        let glyph = if i == 2 && glyph.is_empty() { "\u{28fd}".to_string() } else { glyph };
        // the attention state pulses: bold on one pulse, dim on the next,
        // so the needs-you glyph on the status bar never sits there lit forever
        let color = if i == 1 && pulse == 1 { "2;31" } else { DFLTC[i] };
        out.push_str(&env_style(st, color));
        out.push_str(&glyph);
        out.push(' ');
        out.push_str(&n[i].to_string());
        out.push_str("\u{1b}[0m ");
    }
    out.truncate(out.trim_end().len());
    // the detail of the most attention-worthy agent with one follows the
    // counts, dim: the status bar says what the agent you should look at
    // first actually needs — the same selection the awk renderer makes
    const PRIO: [&str; 8] = ["stuck", "ask", "running", "done", "ready", "wait", "parked", "dead"];
    let mut bestp = usize::MAX;
    let mut bestd = "";
    for (pid, st) in &snap.statuses {
        let det = match snap.details.get(pid) {
            Some(d) if !d.is_empty() => d,
            _ => continue,
        };
        let pr = PRIO.iter().position(|s| *s == st.as_str()).unwrap_or(8);
        if pr < bestp {
            bestp = pr;
            bestd = det;
        }
    }
    if !bestd.is_empty() {
        out.push_str(" \u{1b}[2m");
        out.push_str(bestd);
        out.push_str("\u{1b}[0m");
    }
    print!("{out}");
    // the unread-completion inbox (P0-8): records transitions into done on
    // this same tick — a side effect like the notifications below, and
    // independent of them: it runs with or without TMUX_FZF_NOTIFY
    inbox_record(&snap);
    // opt-in transition push: a side effect of this tick's snapshot — the
    // printed segment is untouched, and with TMUX_FZF_NOTIFY unset nothing
    // below runs at all
    if std::env::var("TMUX_FZF_NOTIFY").as_deref() == Ok("1") {
        notify_transitions(&snap);
    }
    Ok(())
}

// ------------------------------------------------------------- per-session snooze
//
// P0-6: ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/snoozes.json holds one JSON
// object {"<session>": <expiry-epoch-seconds>, …}. While a session is
// inside its snooze window every pane that carries a state reads parked
// (the pin build_snapshot applies), the segment drops the session from
// all counts, and its transitions fire no notification. The parser is the
// character-level walk the awk scanner uses: keys with backslash escapes
// resolved, the digit run after the colon as the value. Expired entries
// are ignored by every reader and pruned on the next bash-side write.

fn snooze_file() -> std::path::PathBuf {
    cache_home().join("tmux-fzf").join("snoozes.json")
}

/// Every entry of the snooze JSON as (session, expiry) pairs. Malformed
/// entries drop out; the time filter is the caller's (snooze_active_from).
fn snooze_scan(text: &str) -> Vec<(String, u64)> {
    let mut out = Vec::new();
    let s: Vec<char> = text.chars().collect();
    let n = s.len();
    let mut i = 0;
    while i < n {
        if s[i] != '"' {
            i += 1;
            continue;
        }
        i += 1;
        let mut key = String::new();
        while i < n {
            let c = s[i];
            if c == '\\' {
                let nc = if i + 1 < n { s[i + 1] } else { '\0' };
                match nc {
                    'n' => key.push('\n'),
                    't' => key.push('\t'),
                    _ => {
                        if nc != '\0' {
                            key.push(nc);
                        }
                    }
                }
                i += 2;
                continue;
            }
            if c == '"' {
                i += 1;
                break;
            }
            key.push(c);
            i += 1;
        }
        // the colon, then the digit run: the expiry
        while i < n && s[i] != ':' {
            i += 1;
        }
        i += 1;
        while i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n') {
            i += 1;
        }
        let mut num = String::new();
        while i < n && s[i].is_ascii_digit() {
            num.push(s[i]);
            i += 1;
        }
        if !key.is_empty() && !num.is_empty() {
            if let Ok(e) = num.parse::<u64>() {
                out.push((key, e));
            }
        }
    }
    out
}

/// The active snooze entries of one file: expiry strictly in the future.
/// A missing or unreadable file is an empty set.
fn snooze_active_from(path: &std::path::Path, now: u64) -> Vec<(String, u64)> {
    let text = std::fs::read_to_string(path).unwrap_or_default();
    snooze_scan(&text)
        .into_iter()
        .filter(|(_, e)| *e > now)
        .collect()
}

fn snooze_active(now: u64) -> Vec<(String, u64)> {
    snooze_active_from(&snooze_file(), now)
}

// ---------------------------------------------------- transition notifications
//
// Opt-in (TMUX_FZF_NOTIFY=1) transition push: the status tick diffs every
// pane's state against the notify-state cache and pushes the transitions
// into "needs you" (ask) and stuck to the desktop and phone channels. The
// check rides the snapshot print_segment just built — one tick, one
// snapshot — and the printed segment is untouched. The bash half
// (.pane-render notify_transitions) implements the same check on the same
// cache file, so the two halves cannot disagree.

/// The snooze check point (P0-6): a pane whose session is inside its
/// snooze window stays silent, exactly like parked — and the diff judges
/// the pane's real state (notify_states), so a transition that happens
/// during the snooze is recorded in the cache and does not re-fire when
/// the snooze ends.
fn notify_snoozed(snap: &Snapshot, pid: &str) -> bool {
    match snap.sessions.get(pid) {
        Some(sess) => snap.snooze_sessions.iter().any(|s| s == sess),
        None => false,
    }
}

/// Push one message to every configured channel. Each channel is optional:
/// it is silently skipped when its tool or environment variable is missing,
/// and a channel that fails never fails the status line. The sends are
/// detached — spawn and drop, with the pipes nulled so tmux's status pipe
/// closes with the parent — so a dead network or a hung notifier cannot
/// freeze the status line.
fn notify_fire(msg: &str) {
    // Desktop: osascript, else notify-send. A spawn failure (the tool is
    // absent) falls through to the next candidate; the AppleScript string
    // literal gets its backslashes and double quotes escaped first.
    let script = format!(
        "display notification \"{}\" with title \"tmux-fzf\"",
        msg.replace('\\', "\\\\").replace('"', "\\\"")
    );
    let desktop = std::process::Command::new("osascript")
        .args(["-e", &script])
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn();
    if desktop.is_err() {
        let _ = std::process::Command::new("notify-send")
            .args(["tmux-fzf", msg])
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
    }
    // Phone: an ntfy topic.
    if let Ok(topic) = std::env::var("TMUX_FZF_NTFY_TOPIC") {
        if !topic.is_empty() {
            let _ = std::process::Command::new("curl")
                .args([
                    "-s",
                    "--max-time",
                    "3",
                    "-d",
                    msg,
                    &format!("https://ntfy.sh/{topic}"),
                ])
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .spawn();
        }
    }
    // Phone: a Telegram bot.
    let token = std::env::var("TMUX_FZF_TELEGRAM_TOKEN").unwrap_or_default();
    let chat = std::env::var("TMUX_FZF_TELEGRAM_CHAT").unwrap_or_default();
    if !token.is_empty() && !chat.is_empty() {
        let _ = std::process::Command::new("curl")
            .args([
                "-s",
                "--max-time",
                "3",
                &format!("https://api.telegram.org/bot{token}/sendMessage"),
                "--data-urlencode",
                &format!("chat_id={chat}"),
                "--data-urlencode",
                &format!("text={msg}"),
            ])
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
    }
}

/// Diff the snapshot's states against the cache, push this tick's
/// transitions and rewrite the cache. The cache is
/// ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/notify-state, one
/// "<pane id><TAB><state>" row per pane the snapshot lists: ids that leave
/// the snapshot are pruned, a pane's first observation only seeds, and an
/// unchanged state stays silent. A pane currently shown to a client is
/// suppressed; a query that errors or finds no tmux suppresses nothing.
fn notify_transitions(snap: &Snapshot) {
    let cache_dir = cache_home().join("tmux-fzf");
    let cache_file = cache_dir.join("notify-state");
    // the previous state: "<pid><TAB><state>" rows; a missing file leaves
    // the map empty and every pane seeds silently
    let mut prev: std::collections::HashMap<String, String> = Default::default();
    if let Ok(text) = std::fs::read_to_string(&cache_file) {
        for line in text.lines() {
            if let Some(t) = line.find('\t') {
                if t > 0 {
                    prev.insert(line[..t].to_string(), line[t + 1..].to_string());
                }
            }
        }
    }
    // the pane each client shows right now — the suppression set
    let mut focused: std::collections::HashSet<String> = Default::default();
    if let Some(out) = tmux_cmd(&["list-clients", "-F", "#{client_tty}"]) {
        for tty in out.lines() {
            let tty = tty.trim();
            if tty.is_empty() {
                continue;
            }
            if let Some(pid) = tmux_cmd(&["display-message", "-p", "-t", tty, "#{pane_id}"]) {
                let pid = pid.trim();
                if !pid.is_empty() {
                    focused.insert(pid.to_string());
                }
            }
        }
    }
    let mut new: Vec<(String, String)> = Vec::new();
    let mut msgs: Vec<String> = Vec::new();
    // the diff judges the pre-pin states (P0-6): a snoozed pane's
    // transition is decided against what the pane really is, not against
    // the parked it reads as — and its real state rides to the cache
    // rewrite below, so leaving the snooze does not re-fire it
    for (pid, state) in &snap.notify_states {
        new.push((pid.clone(), state.clone()));
        // a pane on a client screen stays silent, cache row and all
        if focused.contains(pid.as_str()) || notify_snoozed(snap, pid) {
            continue;
        }
        // first observation seeds the cache silently; an unchanged state
        // stays silent
        match prev.get(pid.as_str()) {
            None => continue,
            Some(p) if p == state => continue,
            _ => {}
        }
        // only ask and stuck are worth a push; ask keeps its precedence —
        // a stuck pane that turns ask notifies once, as ask
        let label = match state.as_str() {
            "ask" => "needs you",
            "stuck" => "stuck",
            _ => continue,
        };
        let sess = snap
            .sessions
            .get(pid.as_str())
            .map(String::as_str)
            .unwrap_or("");
        let mut msg = format!("{label} in {sess}: {label}");
        if let Some(d) = snap.details.get(pid.as_str()) {
            if !d.is_empty() {
                let d: String = d
                    .chars()
                    .map(|c| if c == '\n' || c == '\t' { ' ' } else { c })
                    .collect();
                let d: String = if d.chars().count() > 80 {
                    let mut cut: String = d.chars().take(80).collect();
                    cut.push('\u{2026}');
                    cut
                } else {
                    d
                };
                msg.push_str(" \u{2014} ");
                msg.push_str(&d);
            }
        }
        msgs.push(msg);
    }
    // rewrite the cache: pruned to the panes the snapshot lists, sorted for
    // a deterministic file, written atomically through a temp file
    let mut lines: Vec<String> = new.iter().map(|(p, s)| format!("{p}\t{s}")).collect();
    lines.sort();
    let body = if lines.is_empty() {
        String::new()
    } else {
        lines.join("\n") + "\n"
    };
    let _ = std::fs::create_dir_all(&cache_dir);
    let tmp = cache_file.with_file_name("notify-state.tmp");
    if std::fs::write(&tmp, body).is_ok() {
        let _ = std::fs::rename(&tmp, &cache_file);
    }
    // then push this tick's transitions
    for m in &msgs {
        notify_fire(m);
    }
}

// ---------------------------------------------------- unread-completion inbox
//
// P0-8: the status tick records every transition INTO done — the same tick,
// the same snapshot, a side effect of print_segment — under
// ${XDG_CACHE_HOME:-~/.cache}/tmux-fzf/inbox, one
// "<pane id><US><epoch><US><session><US><kind><US><detail>" line per pane,
// diffed against the inbox-state cache that lives next to the notify-state
// one (never the notify file itself). The first tick seeds and records
// nothing, the same done again stays silent, and a new completion replaces
// the pane's old entry. The bash half (.pane-render inbox_record) implements
// the same check on the same files, and the recording runs with or without
// TMUX_FZF_NOTIFY.

/// Strip a detail for the inbox store: separators and newlines flattened to
/// spaces, capped at 80 characters with an ellipsis — the same clipping the
/// notification message applies.
fn inbox_clean_detail(d: &str) -> String {
    let d: String = d
        .chars()
        .map(|c| if c == '\n' || c == '\t' || c == '\u{1f}' { ' ' } else { c })
        .collect();
    if d.chars().count() > 80 {
        let mut cut: String = d.chars().take(80).collect();
        cut.push('\u{2026}');
        cut
    } else {
        d
    }
}

/// Diff the snapshot's states against the inbox-state cache and append this
/// tick's completions into the inbox store. The cache holds one
/// "<pane id><TAB><state>" row per pane the snapshot lists and is rewritten
/// atomically, pruned and sorted exactly like the notify-state one; the
/// store keeps one entry per pane and is written atomically too.
fn inbox_record(snap: &Snapshot) {
    let cache_dir = cache_home().join("tmux-fzf");
    let state_file = cache_dir.join("inbox-state");
    let inbox_file = cache_dir.join("inbox");
    let _ = std::fs::create_dir_all(&cache_dir);
    // the seed gate: the state cache absent means the first tick — every
    // pane seeds and nothing records, exactly like the notify diff
    let seeded = state_file.exists();
    let mut prev: std::collections::HashMap<String, String> = Default::default();
    if seeded {
        if let Ok(text) = std::fs::read_to_string(&state_file) {
            for line in text.lines() {
                if let Some(t) = line.find('\t') {
                    if t > 0 {
                        prev.insert(line[..t].to_string(), line[t + 1..].to_string());
                    }
                }
            }
        }
    }
    let now = now_epoch();
    let mut records: Vec<String> = Vec::new();
    let mut repl: Vec<String> = Vec::new();
    let mut new: Vec<(String, String)> = Vec::new();
    for (pid, state) in &snap.statuses {
        new.push((pid.clone(), state.clone()));
        if state != "done" {
            continue;
        }
        // the first tick seeds everything and records nothing, like the
        // notify diff; after that the same done again stays silent, and a
        // pane first seen done while the cache exists records
        if !seeded {
            continue;
        }
        match prev.get(pid.as_str()) {
            Some(p) if p == "done" => continue,
            _ => {}
        }
        let sess = snap.sessions.get(pid.as_str()).cloned().unwrap_or_default();
        let kind = snap
            .kinds
            .get(pid.as_str())
            .cloned()
            .unwrap_or_else(|| "?".to_string());
        let det = match snap.details.get(pid.as_str()) {
            Some(d) => inbox_clean_detail(d),
            None => String::new(),
        };
        records.push(format!("{pid}\u{1f}{now}\u{1f}{sess}\u{1f}{kind}\u{1f}{det}"));
        repl.push(pid.clone());
    }
    // rewrite the state cache: pruned to the panes the snapshot lists,
    // sorted for a deterministic file, written atomically through a temp file
    let mut lines: Vec<String> = new.iter().map(|(p, s)| format!("{p}\t{s}")).collect();
    lines.sort();
    let body = if lines.is_empty() {
        String::new()
    } else {
        lines.join("\n") + "\n"
    };
    let tmp = state_file.with_file_name("inbox-state.tmp");
    if std::fs::write(&tmp, &body).is_ok() {
        let _ = std::fs::rename(&tmp, &state_file);
    }
    if records.is_empty() {
        return;
    }
    // append the records: one entry per pane — the pane's old entry is
    // replaced — and write the store atomically through a temp file
    let mut keep: Vec<String> = Vec::new();
    if let Ok(text) = std::fs::read_to_string(&inbox_file) {
        for line in text.lines() {
            if line.is_empty() {
                continue;
            }
            let epl = line.split('\u{1f}').next().unwrap_or_default();
            if !repl.iter().any(|p| p == epl) {
                keep.push(line.to_string());
            }
        }
    }
    let mut out = keep.join("\n");
    if !out.is_empty() {
        out.push('\n');
    }
    for r in &records {
        out.push_str(r);
        out.push('\n');
    }
    let tmp = inbox_file.with_file_name("inbox.tmp");
    if std::fs::write(&tmp, out).is_ok() {
        let _ = std::fs::rename(&tmp, &inbox_file);
    }
}

/// The newest unread completion as one notice line, when there is one
/// (P0-8): the inbox store filtered by the ack cache (a look at or after
/// the completion marks the entry read) and by live panes, the newest
/// entry first. The bash half (agent-hub.sh hub_inbox_notice) applies the
/// same rule for the sidebar watch loop; the board header renders this
/// line until the completion is seen.
fn inbox_notice_line() -> Option<String> {
    let cache = cache_home().join("tmux-fzf");
    let text = std::fs::read_to_string(cache.join("inbox")).ok()?;
    // best-effort liveness: one query, and a failing query prunes nothing
    let alive: Option<std::collections::HashSet<String>> =
        tmux_cmd(&["list-panes", "-a", "-F", "#{pane_id}"]).map(|out| {
            out.lines().map(|l| l.trim().to_string()).collect()
        });
    let ack_dir = cache.join("ack");
    let now = now_epoch();
    let mut best: Option<(u64, String)> = None;
    for line in text.lines() {
        let f: Vec<&str> = line.split('\u{1f}').collect();
        if f.len() < 4 {
            continue;
        }
        let (pid, epoch_s, sess, kind) = (f[0], f[1], f[2], f[3]);
        let detail = f.get(4).copied().unwrap_or_default();
        let epoch: u64 = match epoch_s.parse() {
            Ok(e) => e,
            Err(_) => continue,
        };
        if let Some(set) = &alive {
            if !set.contains(pid) {
                continue;
            }
        }
        // the ack marks the entry read: a look at or after the completion
        if let Ok(ack) = std::fs::read_to_string(ack_dir.join(pid)) {
            if let Ok(a) = ack.trim().parse::<u64>() {
                if a >= epoch {
                    continue;
                }
            }
        }
        if best.as_ref().map(|(e, _)| epoch >= *e).unwrap_or(true) {
            let age = now.saturating_sub(epoch);
            let ago = if age < 60 {
                format!("{age}s")
            } else if age < 3600 {
                format!("{}m", age / 60)
            } else if age < 86400 {
                format!("{}h", age / 3600)
            } else {
                format!("{}d", age / 86400)
            };
            let det: String = if detail.chars().count() > 60 {
                let mut cut: String = detail.chars().take(60).collect();
                cut.push('\u{2026}');
                cut
            } else {
                detail.to_string()
            };
            let mut msg = format!("✓ {kind} in {sess} finished {ago}");
            if !det.is_empty() {
                msg.push_str(&format!(" — {det}"));
            }
            best = Some((epoch, msg));
        }
    }
    best.map(|(_, m)| m)
}

// ------------------------------------------------------------- quota parsers
//
// Ports of the awk shape-sniffers in scripts/quota.sh: fragile JSON sniffing
// in one language instead of two. Both read their raw JSON on stdin and print
// the same TSV the awk printed, so the bash orchestration (curl timeouts,
// codex app-server spawn, fmt_reset) is untouched.

fn s_ws(c: char) -> bool {
    c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

fn skip_ws(s: &str, mut i: usize) -> usize {
    while i < s.len() {
        match s[i..].chars().next() {
            Some(c) if c.is_ascii_whitespace() => i += c.len_utf8(),
            _ => break,
        }
    }
    i
}

/// Naive `"key"`-anchored scanners mirroring the awk jstr/jnum: awk matched
/// `"key"[ ]*:[ ]*"value"` / `-?[0-9.]+` with no escape handling either.
fn json_str(s: &str, key: &str) -> Option<String> {
    let pat = format!("\"{key}\"");
    let at = s.find(&pat)? + pat.len();
    let mut i = skip_ws(s, at);
    if s.len() <= i || !s[i..].starts_with(':') {
        return None;
    }
    i = skip_ws(s, i + 1);
    if s.len() <= i || !s[i..].starts_with('"') {
        return None;
    }
    let rest = &s[i + 1..];
    let end = rest.find('"').unwrap_or(rest.len());
    Some(rest[..end].to_string())
}

fn json_num(s: &str, key: &str) -> Option<String> {
    let pat = format!("\"{key}\"");
    let at = s.find(&pat)? + pat.len();
    let mut i = skip_ws(s, at);
    if s.len() <= i || !s[i..].starts_with(':') {
        return None;
    }
    i = skip_ws(s, i + 1);
    let neg = s.len() > i && s[i..].starts_with('-');
    if neg {
        i += 1;
    }
    // the minus is part of the number: awk's jnum matches `-?[0-9.]+` whole
    let start = if neg { i - 1 } else { i };
    while i < s.len() && s[i..].chars().next().is_some_and(|c| c.is_ascii_digit() || c == '.') {
        i += 1;
    }
    if start == i - usize::from(neg) {
        return None;
    }
    Some(s[start..i].to_string())
}

fn json_obj(s: &str, key: &str) -> Option<String> {
    let pat = format!("\"{key}\"");
    let at = s.find(&pat)? + pat.len();
    let mut i = skip_ws(s, at);
    if s.len() <= i || !s[i..].starts_with(':') {
        return None;
    }
    i = skip_ws(s, i + 1);
    if s.len() <= i || !s[i..].starts_with('{') {
        return None;
    }
    let end = s[i..].find('}')? + i;
    Some(s[i..end + 1].to_string())
}

fn json_arr(s: &str, key: &str) -> Option<String> {
    let pat = format!("\"{key}\"");
    let at = s.find(&pat)? + pat.len();
    let mut i = skip_ws(s, at);
    if s.len() <= i || !s[i..].starts_with(':') {
        return None;
    }
    i = skip_ws(s, i + 1);
    if s.len() <= i || !s[i..].starts_with('[') {
        return None;
    }
    let end = s[i..].find(']')? + i;
    Some(s[i + 1..end].to_string())
}

/// Split a limits[] body into object chunks on `},{` with optional spaces,
/// mirroring the awk `split(arr, chunks, /\},[ ]*\{/)`.
fn split_chunks(arr: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rest = arr.trim().to_string();
    loop {
        let mut cut = None;
        let bytes: Vec<char> = rest.chars().collect();
        let mut i = 0;
        while i + 1 < bytes.len() {
            // awk splits on /\},[ ]*\{/ over a newline-free body (it joins
            // lines); on raw stdin the separator may carry newlines, so skip
            // any whitespace after the comma.
            if bytes[i] == '}' && i + 1 < bytes.len() && bytes[i + 1] == ',' {
                let mut j = i + 2;
                while j < bytes.len() && s_ws(bytes[j]) {
                    j += 1;
                }
                if j < bytes.len() && bytes[j] == '{' {
                    cut = Some((i, j));
                    break;
                }
            }
            i += 1;
        }
        match cut {
            None => {
                out.push(rest);
                break;
            }
            Some((a, b)) => {
                out.push(bytes[..=a].iter().collect());
                rest = bytes[b..].iter().collect::<String>();
                rest = rest.trim_start().to_string();
            }
        }
    }
    out
}

fn parse_claude_rows(body: &str) -> Vec<String> {
    let mut rows: Vec<String> = Vec::new();
    if let Some(arr) = json_arr(body, "limits") {
        for c in split_chunks(&arr) {
            let Some(pct) = json_num(&c, "percent") else { continue };
            let res = json_str(&c, "resets_at").unwrap_or_default();
            let mut label = json_str(&c, "kind").unwrap_or_default();
            let mdl = json_str(&c, "display_name").unwrap_or_default();
            if !mdl.is_empty() {
                label.push_str(" · ");
                label.push_str(&mdl);
            }
            rows.push(format!("{label}\t{pct}\t{res}"));
        }
        return rows;
    }
    for (key, lab) in [("five_hour", "5h"), ("seven_day", "week"), ("seven_day_opus", "week-opus")] {
        if let Some(v) = json_obj(body, key) {
            if let Some(u) = json_num(&v, "utilization") {
                let r = json_str(&v, "resets_at").unwrap_or_default();
                rows.push(format!("{lab}\t{u}\t{r}"));
            }
        }
    }
    rows
}

fn parse_claude() -> io::Result<()> {
    let mut body = String::new();
    io::stdin().read_to_string(&mut body)?;
    for row in parse_claude_rows(&body) {
        println!("{row}");
    }
    Ok(())
}

fn parse_codex_rows(line: &str) -> Vec<String> {
    let mut rows: Vec<String> = Vec::new();
    let plan = json_str(line, "planType").unwrap_or_default();
    for slot in ["primary", "secondary"] {
        let Some(v) = json_obj(line, slot) else { continue };
        let Some(up) = json_num(&v, "usedPercent") else { continue };
        let ra = json_num(&v, "resetsAt").unwrap_or_default();
        let wm = json_num(&v, "windowDurationMins");
        let label = match wm.as_deref() {
            Some("300") => "5h".to_string(),
            Some("10080") => "week".to_string(),
            Some(w) => match w.parse::<f64>() {
                Ok(m) => format!("{}h", (m / 60.0) as i64),
                Err(_) => "?".to_string(),
            },
            None => "?".to_string(),
        };
        rows.push(format!("{label}\t{up}\t{ra}\t{plan}"));
    }
    rows
}

fn parse_codex() -> io::Result<()> {
    let mut line = String::new();
    io::stdin().read_line(&mut line)?;
    for row in parse_codex_rows(&line) {
        println!("{row}");
    }
    Ok(())
}

/// The quota report as (window label, percent) pairs, for the gauges. The
/// report lines are `provider — suffix label N% resets HH:MM`; the chart
/// category keeps the provider suffix stripped so the bars stay readable.
fn fetch_quota() -> Vec<(String, u64)> {
    let dir = plugin_dir();
    let out = match Command::new(format!("{dir}/scripts/quota.sh"))
        .arg("--report")
        .env("TMUX_FZF_QUOTA_TIMEOUT", "3")
        .output()
    {
        Ok(o) => o,
        Err(_) => return Vec::new(),
    };
    let mut v = Vec::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        let Some(pct_at) = line.find('%') else { continue };
        let mut ds = pct_at;
        while ds > 0 {
            let c = line.as_bytes()[ds - 1];
            if c.is_ascii_digit() || c == b'.' {
                ds -= 1;
            } else {
                break;
            }
        }
        let Ok(pct) = line[ds..pct_at].parse::<u64>() else {
            continue;
        };
        let mut label = line[..ds].trim().to_string();
        if let Some(i) = label.find(" — ") {
            label = label[i + 3..].to_string();
        }
        v.push((label, pct));
        if v.len() == 4 {
            break;
        }
    }
    v
}

fn pct_style(pct: u64) -> Style {
    let color = if pct >= 80 {
        Color::Red
    } else if pct >= 50 {
        Color::Yellow
    } else {
        Color::Green
    };
    Style::default().fg(color)
}

fn print_status() -> io::Result<()> {
    let agents = fetch().unwrap_or_default();
    let c = counts(&agents);
    println!("{} stuck  {} running  {} asking  {} ready", c[0], c[1], c[2], c[3]);
    for a in &agents {
        println!("{} {} {} {} {}", a.target, a.kind, a.state, a.detail, a.path);
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// Agent work, the task registry, the revive log and the agent cycle: the
// computation that used to live in bash moved here; each script keeps its
// former body as the TMUX_FZF_NO_RUST=1 fallback.
// ---------------------------------------------------------------------------

const SEPU: char = '\x1f';

/// The published detail is cut to this width before it reaches the lists —
/// the bash half cuts to the same width (detail_w) so both snapshots agree
/// byte for byte.
const DETAIL_W: usize = 40;

/// tmux_fzf_trunc, ported: cut to width characters and mark the cut with an
/// ellipsis, so a truncated row never passes for a whole one.
fn trunc_detail(s: &str, w: usize) -> String {
    if s.chars().count() > w {
        let mut out: String = s.chars().take(w).collect();
        out.push('…');
        out
    } else {
        s.to_string()
    }
}

fn cache_home() -> std::path::PathBuf {
    std::env::var("XDG_CACHE_HOME")
        .ok()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var("HOME")
                .map(|h| std::path::PathBuf::from(h).join(".cache"))
                .unwrap_or_default()
        })
}

/// Re-run our own snapshot and split it into its blocks. The agent-work and
/// cycle commands need exactly what the snapshot already computes — pane
/// rows, agent names, pane states — and re-deriving it here would be a
/// second source of truth.
fn self_snapshot() -> Option<Vec<(String, Vec<String>)>> {
    let exe = std::env::current_exe().ok()?;
    let out = std::process::Command::new(exe).arg("snapshot").output().ok()?;
    let text = String::from_utf8_lossy(&out.stdout).into_owned();
    let mut blocks: Vec<(String, Vec<String>)> = Vec::new();
    for line in text.lines() {
        if line == "PANES" || line == "AGENTS" || line == "STATUS" || line == "DETAIL" || line == "GIT" || line == "NBUSY" {
            blocks.push((line.to_string(), Vec::new()));
            continue;
        }
        if line.is_empty() {
            continue;
        }
        if let Some(last) = blocks.last_mut() {
            last.1.push(line.to_string());
        }
    }
    Some(blocks)
}

fn snap_block<'a>(blocks: &'a [(String, Vec<String>)], name: &str) -> &'a [String] {
    blocks
        .iter()
        .find(|(n, _)| n == name)
        .map(|(_, v)| v.as_slice())
        .unwrap_or(&[])
}

/// The agents contract: pane id, target, path and kind for every pane with a
/// non-empty, non-dead state, in server order — the same filter
/// `.pane-render agents` applies, read back from the snapshot's own blocks.
fn agents_contract(blocks: &[(String, Vec<String>)]) -> Vec<(String, String, String, String)> {
    let mut aname: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    for line in snap_block(blocks, "AGENTS") {
        let f: Vec<&str> = line.split(SEPU).collect();
        if f.len() >= 3 {
            aname.insert(f[0].to_string(), f[2].to_string());
        }
    }
    let mut st: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    for line in snap_block(blocks, "STATUS") {
        let f: Vec<&str> = line.split(SEPU).collect();
        if f.len() >= 2 {
            st.insert(f[0].to_string(), f[1].to_string());
        }
    }
    // native-busy panes carry a running state but no agent: the contract stays
    // agent-only, exactly like the bash `agents` mode skips them
    let mut nbusy: std::collections::HashSet<String> = Default::default();
    for line in snap_block(blocks, "NBUSY") {
        for id in line.split_whitespace() {
            nbusy.insert(id.to_string());
        }
    }
    let mut out = Vec::new();
    for line in snap_block(blocks, "PANES") {
        let f: Vec<&str> = line.split(SEPU).collect();
        if f.len() < 10 {
            continue;
        }
        if nbusy.contains(f[0]) {
            continue;
        }
        match st.get(f[0]) {
            Some(s) if !s.is_empty() && s != "dead" => {}
            _ => continue,
        }
        let kind = aname.get(f[9]).cloned().unwrap_or_else(|| "?".to_string());
        out.push((f[0].to_string(), f[1].to_string(), f[8].to_string(), kind));
    }
    out
}

/// Replay one omp transcript: the todo tool calls in order become the task
/// list. init/list replaces, append adds, done marks; later calls win — the
/// same semantics, trap for trap, as the awk replay this replaced: the text
/// map survives an init (only the order and the states reset), and a done
/// naming an unknown item marks nothing.
fn omp_replay(text: &str) -> Vec<(String, String)> {
    let mut order: Vec<String> = Vec::new();
    let mut state: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    let mut known: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    for line in text.lines() {
        if !line.contains("\"name\":\"todo\"") {
            continue;
        }
        // the awk op match is [a-z]+ and stops at the first non-lowercase
        let op = json_str(line, "op")
            .map(|o| {
                o.chars()
                    .take_while(|c| c.is_ascii_lowercase())
                    .collect::<String>()
            })
            .unwrap_or_default();
        let mut vals: Vec<String> = Vec::new();
        if let Some(items) = json_arr(line, "items") {
            // JSON array elements are separated by a bare quote-comma-quote
            for piece in items.split("\",\"") {
                let v = piece.trim_matches('"').to_string();
                if !v.is_empty() {
                    vals.push(v);
                }
            }
        }
        if op == "init" || op == "list" {
            order.clear();
            state.clear();
        } else if op == "done" {
            for v in &vals {
                if known.contains_key(v) {
                    state.insert(v.clone(), "done".to_string());
                }
            }
            continue;
        }
        for v in &vals {
            if state.contains_key(v) {
                continue;
            }
            if !order.contains(v) {
                order.push(v.clone());
            }
            known.insert(v.clone(), v.clone());
            state.insert(v.clone(), "todo".to_string());
        }
    }
    let mut out = Vec::new();
    for o in &order {
        let st = state.get(o).cloned().unwrap_or_default();
        out.push((st, o.clone()));
    }
    out
}

/// One line per contract line: state and text split on the unit separator,
/// the text left-trimmed; empty texts drop.
fn contract_tasks(text: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for line in text.lines() {
        let mut f = line.splitn(2, SEPU);
        let st = f.next().unwrap_or_default().to_string();
        let tx = f.next().unwrap_or_default().trim_start().to_string();
        if tx.is_empty() {
            continue;
        }
        out.push((st, tx));
    }
    out
}

fn agent_tasks_cmd() -> io::Result<()> {
    let blocks = match self_snapshot() {
        Some(b) => b,
        None => return Ok(()),
    };
    let tas_dir = cache_home().join("tmux-agent-status").join("panes");
    let omp_sessions = std::env::var("OMP_SESSION_DIR")
        .ok()
        .filter(|s| !s.is_empty())
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            std::env::var("HOME")
                .map(|h| {
                    std::path::PathBuf::from(h)
                        .join(".omp")
                        .join("agent")
                        .join("sessions")
                })
                .unwrap_or_default()
        });
    let mut out = String::new();
    for (pid, target, path, kind) in &agents_contract(&blocks) {
        let sess = target.split(':').next().unwrap_or_default();
        let mut file: Option<std::path::PathBuf> = None;
        let mut replay = false;
        // the sidecar keys by session and pane id, like the status files
        let sidecar = tas_dir.join(format!("{sess}_{pid}.tasks"));
        if sidecar.is_file() {
            file = Some(sidecar);
        } else if kind == "omp" && omp_sessions.is_dir() {
            if let Some(dir) = omp_session_dir(&omp_sessions, path) {
                if let Some(p) = newest_jsonl(&dir) {
                    file = Some(p);
                    replay = true;
                }
            }
        }
        let Some(file) = file else { continue };
        let tasks = match std::fs::read_to_string(&file) {
            Ok(t) if replay => omp_replay(&t),
            Ok(t) => contract_tasks(&t),
            Err(_) => Vec::new(),
        };
        let done = tasks.iter().filter(|(s, _)| s == "done").count();
        let total = tasks.len();
        if total == 0 {
            continue;
        }
        let label = format!("{} {}", kind, base_name(path));
        out.push_str(&format!("@{pid}{SEPU}{label}{SEPU}{done}/{total}\n"));
        for (st, tx) in &tasks {
            let g = match st.as_str() {
                "done" => "✔",
                "doing" => "▶",
                _ => "○",
            };
            out.push_str(&format!("#{pid}{SEPU}{st}{SEPU}{g} {tx}\n"));
        }
    }
    print!("{out}");
    Ok(())
}

/// The first TCP port the pane's process tree listens on, or nothing: the
/// pane pid plus its children through one ps pass, then lsof's LISTEN rows.
fn task_port(pane: &str) -> Option<String> {
    let pid = tmux_cmd(&["display-message", "-p", "-t", pane, "#{pane_pid}"])?.trim().to_string();
    if pid.is_empty() {
        return None;
    }
    let mut pids = vec![pid.clone()];
    if let Some(text) = tmux_cmd(&["ps", "-axo", "pid=,ppid="]) {
        for line in text.lines() {
            let mut f = line.split_whitespace();
            let (Some(p), Some(pp)) = (f.next(), f.next()) else { continue };
            if pp == pid.as_str() {
                pids.push(p.to_string());
            }
        }
    }
    let out = std::process::Command::new("lsof")
        .args(["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p"])
        .arg(pids.join(","))
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout).into_owned();
    for (i, line) in text.lines().enumerate() {
        if i == 0 {
            continue; // the header
        }
        let name = line.split_whitespace().nth(8)?;
        // the port follows the last colon of the NAME column
        let port = name.rsplit_once(':')?.1;
        if !port.is_empty() {
            return Some(port.to_string());
        }
    }
    None
}

fn tasks_cmd() -> io::Result<()> {
    let file = cache_home().join("tmux-fzf-tasks");
    let Ok(text) = std::fs::read_to_string(&file) else {
        return Ok(());
    };
    let live: std::collections::HashSet<String> =
        tmux_cmd(&["list-panes", "-a", "-F", "#{pane_id}"])
            .map(|t| t.lines().map(String::from).collect())
            .unwrap_or_default();
    let mut out = String::new();
    for line in text.lines() {
        let f: Vec<&str> = line.split('\t').collect();
        let id = f.first().copied().unwrap_or_default();
        if id.is_empty() {
            continue;
        }
        let pane = f.get(3).copied().unwrap_or_default();
        let mut state = "stopped".to_string();
        if !pane.is_empty() && live.contains(pane) {
            // the bash format is "running :8080", space and all
            state = match task_port(pane) {
                Some(port) => format!("running :{port}"),
                None => "running".to_string(),
            };
        }
        out.push_str(&format!(
            "{id}\t{state}\t{}\t{}\n",
            f.get(1).copied().unwrap_or_default(),
            f.get(2).copied().unwrap_or_default()
        ));
    }
    print!("{out}");
    Ok(())
}

fn revive_cmd() -> io::Result<()> {
    let file = cache_home().join("tmux-fzf-revive");
    let Ok(text) = std::fs::read_to_string(&file) else {
        return Ok(());
    };
    let now = now_epoch();
    let mut out = String::new();
    let mut idx = 0;
    for line in text.lines().rev().take(20) {
        let f: Vec<&str> = line.split('\t').collect();
        let (Some(ts), Some(pid), Some(ses), Some(widx), Some(path), Some(kind)) = (
            f.first(),
            f.get(1),
            f.get(2),
            f.get(3),
            f.get(4),
            f.get(5),
        ) else {
            continue;
        };
        if pid.is_empty() || kind.is_empty() {
            continue;
        }
        let age = now.saturating_sub(ts.parse::<u64>().unwrap_or(0));
        let ago = ago_str(age);
        idx += 1;
        out.push_str(&format!("{idx}\t{ago}\t{ses}:{widx}\t{kind}\t{path}\n"));
    }
    print!("{out}");
    Ok(())
}

/// The age bucket the revive log renders, the same thresholds and rounding
/// the bash half used.
fn ago_str(age: u64) -> String {
    if age < 60 {
        format!("{age}s ago")
    } else if age < 3600 {
        format!("{}m ago", age / 60)
    } else if age < 86400 {
        format!("{}h ago", age / 3600)
    } else {
        format!("{}d ago", age / 86400)
    }
}

/// The pane id the next/prev direction lands on from `cur`, wrapping at
/// either end; nothing when there are no agents or the pick is the pane
/// itself. The order is the server's own, dead panes already excluded.
fn cycle_target<'a>(ids: &[&'a str], direction: &str, cur: &str) -> Option<&'a str> {
    let n = ids.len();
    if n == 0 {
        return None;
    }
    let target = match ids.iter().position(|x| *x == cur) {
        None => {
            if direction == "prev" {
                ids[n - 1]
            } else {
                ids[0]
            }
        }
        Some(i) => {
            if direction == "prev" {
                ids[(i + n - 1) % n]
            } else {
                ids[(i + 1) % n]
            }
        }
    };
    if target == cur {
        None
    } else {
        Some(target)
    }
}

fn cycle_cmd(direction: String, cur: String) -> io::Result<()> {
    let blocks = match self_snapshot() {
        Some(b) => b,
        None => return Ok(()),
    };
    let agents = agents_contract(&blocks);
    let ids: Vec<&str> = agents.iter().map(|(id, _, _, _)| id.as_str()).collect();
    if let Some(target) = cycle_target(&ids, &direction, &cur) {
        println!("{target}");
    }
    Ok(())
}

fn usage() {
    println!(
        "tmfzf-board — live agent board for tmux-fzf (ratatui)\n\
         \n\
         usage: tmfzf-board [board|status|--help]\n\
         \n\
         board   live agent board (default):\n\
         \x20       j/k move, Enter switch, r refresh, q quit\n\
         \x20       y     yank the selected agent's pane content (clipboard + tmux buffer)\n\
         \x20       c     tmux-buffer history; Enter copies a buffer, c/q back\n\
         status  one-shot state summary in plain text\n\
         \x20       segment  colored status-segment line (status-bar contract)\n\
         \x20       parse-claude / parse-codex  quota JSON on stdin -> TSV lines\n\
         \x20       mru record|last|top|footer|prune|file [<ns>]  picker recency logs\n\
         \x20       snapshot  compute_snapshot port (blocks the bash half parses)\n\
         \x20       preview <target>  folded pane capture for the fzf preview window\n\
         \x20       agent-tasks / tasks / revive / cycle <dir> <pane>\n\
         \x20                 the agent work, registry, revive log and cycle\n\
         \x20                 computations the bash pickers delegate to\n\
         \n\
         reads the bash contract `$TMUX_FZF_DIR/scripts/.pane-render agents`; the\n\
         plugin's agent detection and state inference stay in bash."
    );
}

enum Mode {
    Board,
    History,
}

fn main() -> io::Result<()> {
    match std::env::args().nth(1).as_deref() {
        Some("status") => return print_status(),
        Some("segment") => return print_segment(),
        Some("parse-claude") => return parse_claude(),
        Some("parse-codex") => return parse_codex(),
        Some("mru") => {
            return mru_cmd(std::env::args().skip(2).collect::<Vec<String>>())
        }
        Some("snapshot") => return print_snapshot(),
        Some("agent-tasks") => return agent_tasks_cmd(),
        Some("tasks") => return tasks_cmd(),
        Some("revive") => return revive_cmd(),
        Some("cycle") => {
            return cycle_cmd(
                std::env::args().nth(2).unwrap_or_default(),
                std::env::args().nth(3).unwrap_or_default(),
            )
        }
        Some("quota") => {
            return quota_cmd(std::env::args().nth(2).map(|s| s == "--report").unwrap_or(false))
        }
        Some("preview") => {
            return print_preview(std::env::args().nth(2).unwrap_or_default().as_str())
        }
        Some("--help") | Some("-h") | Some("help") => {
            usage();
            return Ok(());
        }
        Some(other) => {
            eprintln!("tmfzf-board: unknown argument '{other}' (try --help)");
            std::process::exit(2);
        }
        None => {}
    }

    let mut agents = fetch().unwrap_or_default();
    // the off-screen notice (P0-8): the newest unread completion, refreshed
    // on the snapshot cadence — the header carries it until it is seen
    let mut inbox_note = inbox_notice_line();
    let mut last = Instant::now() - REFRESH;
    let mut tick: u64 = 0;
    let mut sel = ListState::default();
    sel.select(Some(0));
    let mut mode = Mode::Board;
    let mut buffers: Vec<Buf> = Vec::new();
    let mut hsel = ListState::default();
    hsel.select(Some(0));
    let mut flash: Option<(String, Instant)> = None;
    // Graphical panels: quota gauges refreshed on their own slow cadence, and
    // a 60-sample ring of the running/asking counts for the sparklines.
    let mut quota_cache: Option<(Instant, Vec<(String, u64)>)> =
        Some((Instant::now(), fetch_quota()));
    let mut hist_run: std::collections::VecDeque<u64> = std::collections::VecDeque::new();
    let mut hist_ask: std::collections::VecDeque<u64> = std::collections::VecDeque::new();
    let c0 = counts(&agents);
    hist_run.push_back(c0[1] as u64);
    hist_ask.push_back(c0[2] as u64);

    crossterm::terminal::enable_raw_mode()?;
    let mut stdout = io::stdout();
    crossterm::execute!(stdout, crossterm::terminal::EnterAlternateScreen)?;
    let backend = CrosstermBackend::new(stdout);
    let mut term = Terminal::new(backend)?;

    loop {
        // One frame per poll timeout; the snapshot refreshes on its own cadence.
        if event::poll(FRAME)? {
            if let Event::Key(key) = event::read()? {
                if key.kind != KeyEventKind::Press {
                    continue;
                }
                match mode {
                    Mode::Board => {
                        let n = agents.len();
                        match key.code {
                            KeyCode::Char('q') | KeyCode::Esc => break,
                            KeyCode::Char('r') => {
                                if let Some(fresh) = fetch() {
                                    agents = fresh;
                                }
                                inbox_note = inbox_notice_line();
                                last = Instant::now();
                            }
                            KeyCode::Char('j') | KeyCode::Down => sel.select(Some(if n == 0 {
                                0
                            } else {
                                (sel.selected().unwrap_or(0) + 1).min(n - 1)
                            })),
                            KeyCode::Char('k') | KeyCode::Up => {
                                sel.select(Some(sel.selected().unwrap_or(0).saturating_sub(1)))
                            }
                            KeyCode::Char('y') => {
                                if let Some(a) = sel.selected().and_then(|i| agents.get(i)) {
                                    flash = Some((yank(a), Instant::now()));
                                }
                            }
                            KeyCode::Char('c') => {
                                buffers = list_buffers();
                                hsel.select(Some(0));
                                mode = Mode::History;
                            }
                            KeyCode::Enter => {
                                if let Some(a) = sel.selected().and_then(|i| agents.get(i)) {
                                    let _ = Command::new("tmux")
                                        .args(["switch-client", "-t", &a.target])
                                        .status();
                                    break;
                                }
                            }
                            _ => {}
                        }
                    }
                    Mode::History => {
                        let n = buffers.len();
                        match key.code {
                            KeyCode::Char('q') | KeyCode::Esc | KeyCode::Char('c') => {
                                mode = Mode::Board;
                            }
                            KeyCode::Char('r') => {
                                buffers = list_buffers();
                                hsel.select(Some(0));
                            }
                            KeyCode::Char('j') | KeyCode::Down => {
                                hsel.select(Some(if n == 0 {
                                    0
                                } else {
                                    (hsel.selected().unwrap_or(0) + 1).min(n - 1)
                                }))
                            }
                            KeyCode::Char('k') | KeyCode::Up => {
                                hsel.select(Some(hsel.selected().unwrap_or(0).saturating_sub(1)))
                            }
                            KeyCode::Enter => {
                                if let Some(b) = hsel.selected().and_then(|i| buffers.get(i)) {
                                    let text = buffer_text(&b.name);
                                    set_tmux_buffer(&text);
                                    flash = Some((match clipboard_tool() {
                                        Some(tool) => match write_clipboard(&tool, &text) {
                                            Ok(()) => {
                                                format!("copied {} B from {} → clipboard + buffer", text.len(), b.name)
                                            }
                                            Err(_) => {
                                                format!("copied {} B from {} → tmux buffer only", text.len(), b.name)
                                            }
                                        },
                                        None => {
                                            format!("copied {} B from {} → tmux buffer only", text.len(), b.name)
                                        }
                                    }, Instant::now()));
                                }
                            }
                            _ => {}
                        }
                    }
                }
            }
        } else {
            tick += 1;
            if last.elapsed() >= REFRESH {
                if let Some(fresh) = fetch() {
                    agents = fresh;
                }
                inbox_note = inbox_notice_line();
                let c = counts(&agents);
                hist_run.push_back(c[1] as u64);
                hist_ask.push_back(c[2] as u64);
                while hist_run.len() > 60 {
                    hist_run.pop_front();
                }
                while hist_ask.len() > 60 {
                    hist_ask.pop_front();
                }
                match &quota_cache {
                    None => quota_cache = Some((Instant::now(), fetch_quota())),
                    Some((at, _)) if at.elapsed() >= Duration::from_secs(30) => {
                        quota_cache = Some((Instant::now(), fetch_quota()));
                    }
                    _ => {}
                }
                last = Instant::now();
            }
        }

        let flash_msg = match &flash {
            Some((m, at)) if at.elapsed() < Duration::from_secs(3) => Some(m.clone()),
            _ => None,
        };

        term.draw(|f| {
            let chunks = Layout::default()
                .direction(Direction::Vertical)
                .constraints([Constraint::Length(3), Constraint::Min(1), Constraint::Length(9)])
                .split(f.area());
            let c = counts(&agents);
            let hints = match mode {
                Mode::Board => "j/k move  y yank  c history  Enter switch  r refresh  q quit",
                Mode::History => "j/k move  Enter copy  c/q back  r refresh",
            };
            let head = match &flash_msg {
                Some(m) => Line::from(vec![
                    Span::styled(
                        " tmux-fzf board ",
                        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD),
                    ),
                    Span::styled(
                        format!("{m}   {hints}"),
                        Style::default().fg(Color::Green),
                    ),
                ]),
                None => {
                    let mut spans = vec![Span::styled(
                        " tmux-fzf board ",
                        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD),
                    )];
                    spans.push(Span::styled(
                        format!("{} stuck  {} running  {} asking  {} ready", c[0], c[1], c[2], c[3]),
                        Style::default().fg(Color::DarkGray),
                    ));
                    // the off-screen notice (P0-8): the newest unread
                    // completion rides the header in green until seen
                    if let Some(n) = &inbox_note {
                        spans.push(Span::styled(
                            format!("   {n}"),
                            Style::default().fg(Color::Green),
                        ));
                    }
                    spans.push(Span::styled(
                        format!("   {hints}"),
                        Style::default().fg(Color::DarkGray),
                    ));
                    Line::from(spans)
                }
            };
            let header = Paragraph::new(head)
                .block(
                    Block::default()
                        .borders(Borders::ALL)
                        .border_style(Style::default().fg(Color::DarkGray)),
                )
                .alignment(Alignment::Left);
            f.render_widget(header, chunks[0]);

            let (list, state) = match mode {
                Mode::Board => {
                    let items: Vec<ListItem> = agents
                        .iter()
                        .map(|a| {
                            let (g, st) = state_style(&a.state, tick);
                            let mut spans = vec![
                                Span::styled(format!(" {} ", a.kind), st.add_modifier(Modifier::BOLD)),
                                Span::styled(g, st),
                            ];
                            // the published detail rides after the glyph,
                            // dim: the board says what the agent needs
                            if !a.detail.is_empty() {
                                spans.push(Span::styled(
                                    format!(" {} ", a.detail),
                                    Style::default().add_modifier(Modifier::DIM),
                                ));
                            }
                            spans.push(Span::styled(format!(" {} ", a.target), st));
                            spans.push(Span::styled(a.path.clone(), Style::default().fg(Color::DarkGray)));
                            ListItem::new(Line::from(spans))
                        })
                        .collect();
                    (items, &mut sel)
                }
                Mode::History => {
                    let items: Vec<ListItem> = buffers
                        .iter()
                        .map(|b| {
                            ListItem::new(Line::from(vec![
                                Span::styled(
                                    format!(" {} ({}) ", b.name, b.size),
                                    Style::default().fg(Color::Yellow).add_modifier(Modifier::BOLD),
                                ),
                                Span::styled(b.preview.clone(), Style::default().fg(Color::DarkGray)),
                            ]))
                        })
                        .collect();
                    (items, &mut hsel)
                }
            };
            let list = List::new(list)
                .block(
                    Block::default()
                        .borders(Borders::ALL)
                        .title(match mode {
                            Mode::Board => " agents ",
                            Mode::History => " clipboard history (tmux buffers) ",
                        })
                        .border_style(Style::default().fg(Color::DarkGray)),
                )
                .highlight_style(
                    Style::default()
                        .bg(Color::DarkGray)
                        .add_modifier(Modifier::BOLD),
                )
                .highlight_symbol("▸ ");
            f.render_stateful_widget(list, chunks[1], state);

            // Bottom strip: quota gauges on the left, load sparklines right.
            let border = Style::default().fg(Color::DarkGray);
            let bottom = Layout::default()
                .direction(Direction::Horizontal)
                .constraints([Constraint::Percentage(55), Constraint::Min(24)])
                .split(chunks[2]);

            f.render_widget(
                Block::default()
                    .borders(Borders::ALL)
                    .border_style(border)
                    .title(" plan quota "),
                bottom[0],
            );
            match quota_cache.as_ref().map(|(_, q)| q) {
                Some(q) if !q.is_empty() => {
                    let areas = Layout::default()
                        .direction(Direction::Vertical)
                        .constraints(vec![Constraint::Length(1); q.len()])
                        .split(bottom[0].inner(Margin::default()));
                    for (i, (label, pct)) in q.iter().enumerate() {
                        let gauge = Gauge::default()
                            .block(
                                Block::default()
                                    .title(format!(" {label} {pct}% "))
                                    .title_style(pct_style(*pct)),
                            )
                            .gauge_style(pct_style(*pct))
                            .ratio((*pct as f64).clamp(0.0, 100.0) / 100.0);
                        f.render_widget(gauge, areas[i]);
                    }
                }
                _ => {
                    f.render_widget(
                        Paragraph::new("no provider reports limits")
                            .style(Style::default().fg(Color::DarkGray)),
                        bottom[0].inner(Margin::default()),
                    );
                }
            }

            let right = Layout::default()
                .direction(Direction::Vertical)
                .constraints([Constraint::Percentage(50), Constraint::Percentage(50)])
                .split(bottom[1]);
            let spark = |frame: &mut ratatui::Frame, area: ratatui::layout::Rect, title: &str, data: &[u64]| {
                frame.render_widget(
                    Block::default()
                        .borders(Borders::ALL)
                        .border_style(border)
                        .title(title),
                    area,
                );
                frame.render_widget(Sparkline::default().data(data.iter()).max(4), area.inner(Margin::default()));
            };
            spark(f, right[0], " running ", hist_run.make_contiguous());
            spark(f, right[1], " asking ", hist_ask.make_contiguous());
        })?;
    }

    crossterm::execute!(term.backend_mut(), crossterm::terminal::LeaveAlternateScreen)?;
    crossterm::terminal::disable_raw_mode()?;
    Ok(())
}
// Unit tests for the migrated shape-sniffing and styling logic: the same
// fixtures quota.t.sh and status.t.sh feed the awk path, checked against the
// Rust functions directly so a regression fails here before it fails in a
// suite run.
#[cfg(test)]
mod tests {
    use super::*;
    use ratatui::style::Modifier;

    /// The pair the adapter publishes: omp_derive also hands back the
    // accumulated state, which only the incremental memo consumes.
    fn derive(text: &str) -> Option<(String, String)> {
        omp_derive(text).map(|(_, pair)| pair)
    }

    #[test]
    fn native_busy_flags_non_shells_and_spares_shells() {
        // a shell at its prompt (and the empty command) stays stateless
        assert!(!native_busy("zsh"));
        assert!(!native_busy("-zsh"));
        assert!(!native_busy("bash"));
        assert!(!native_busy("/usr/bin/fish"));
        assert!(!native_busy(""));
        // any other foreground command reads busy
        assert!(native_busy("ruby"));
        assert!(native_busy("nvim"));
        assert!(native_busy("htop"));
        assert!(native_busy("ssh"));
        // a login-shell dash is stripped before the basename check
        assert!(native_busy("-ruby"));
        // the shell test is case-insensitive
        assert!(!native_busy("ZSH"));
        assert!(native_busy("Ruby"));
    }

    #[test]
    fn ssh_destination_reads_the_first_non_option() {
        assert_eq!(ssh_destination("ssh macbook").as_deref(), Some("macbook"));
        assert_eq!(ssh_destination("ssh -p 2222 user@host").as_deref(), Some("user@host"));
        // value-taking options skip their value; bare flags do not
        assert_eq!(ssh_destination("ssh -i key user@host").as_deref(), Some("user@host"));
        assert_eq!(ssh_destination("ssh -v host").as_deref(), Some("host"));
        // "--" ends the options; the next argument is the destination
        assert_eq!(ssh_destination("ssh -- host").as_deref(), Some("host"));
        // a bare ssh (or option-only) has no destination
        assert_eq!(ssh_destination("ssh"), None);
        assert_eq!(ssh_destination("ssh -v"), None);
    }

    #[test]
    fn snooze_scan_reads_keys_values_and_escapes() {
        // the canonical shape the bash writer emits
        let doc = "{\n  \"dev\": 1735000000,\n  \"ops\": 1735001800\n}\n";
        let pairs = snooze_scan(doc);
        assert_eq!(pairs.len(), 2);
        assert_eq!(pairs[0], ("dev".to_string(), 1735000000));
        assert_eq!(pairs[1], ("ops".to_string(), 1735001800));
        // escaped keys round-trip; an entry without digits drops out
        let doc = "{\"a\\\"b\": 5, \"c\\\\d\": 6, \"e\": }";
        let pairs = snooze_scan(doc);
        assert_eq!(pairs.len(), 2);
        assert_eq!(pairs[0], ("a\"b".to_string(), 5));
        assert_eq!(pairs[1], ("c\\d".to_string(), 6));
        // digits inside a key do not leak into the value
        assert_eq!(snooze_scan("{\"dev2\": 42}"), vec![("dev2".to_string(), 42)]);
        // whitespace layouts parse alike
        assert_eq!(snooze_scan("{\"x\":7}"), vec![("x".to_string(), 7)]);
        // an empty or absent document is an empty set
        assert!(snooze_scan("").is_empty());
        assert!(snooze_scan("{}").is_empty());
    }

    #[test]
    fn snooze_active_keeps_only_the_future() {
        let dir = std::env::temp_dir().join(format!("tmfzf-snooze-test-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("snoozes.json");
        std::fs::write(
            &path,
            "{\n  \"past\": 999,\n  \"edge\": 1000,\n  \"future\": 1001\n}\n",
        )
        .ok();
        let active = snooze_active_from(&path, 1000);
        assert_eq!(active.len(), 1);
        assert_eq!(active[0], ("future".to_string(), 1001));
        // a missing file is an empty set, not an error
        let missing = dir.join("nope.json");
        assert!(snooze_active_from(&missing, 0).is_empty());
        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_dir(&dir);
    }

    #[test]
    fn json_scanners_find_values_and_misses() {
        let s = r#"{"kind":"session","percent":3,"resets_at":null,"n":-1.5}"#;
        assert_eq!(json_str(s, "kind").as_deref(), Some("session"));
        assert_eq!(json_num(s, "percent").as_deref(), Some("3"));
        assert_eq!(json_num(s, "n").as_deref(), Some("-1.5"));
        assert_eq!(json_str(s, "resets_at"), None);
        assert_eq!(json_str(s, "missing"), None);
        assert_eq!(json_num(s, "missing"), None);
    }

    #[test]
    fn json_obj_and_arr_extract_bodies() {
        let s = r#"{"five_hour":{"utilization":42,"resets_at":"x"},"limits":[{"a":1},{"b":2}]}"#;
        assert_eq!(
            json_obj(s, "five_hour").as_deref(),
            Some(r#"{"utilization":42,"resets_at":"x"}"#)
        );
        assert_eq!(
            json_arr(s, "limits").as_deref(),
            Some(r#"{"a":1},{"b":2}"#)
        );
        assert!(json_obj(s, "absent").is_none());
    }

    #[test]
    fn chunk_split_matches_the_awk_separator() {
        let a = r#"{"kind":"session","percent":3},
           {"kind":"weekly","percent":20.5,"resets_at":null}"#;
        let c = split_chunks(a);
        assert_eq!(c.len(), 2);
        assert_eq!(json_str(&c[0], "kind").as_deref(), Some("session"));
        assert_eq!(json_num(&c[1], "percent").as_deref(), Some("20.5"));
        assert_eq!(json_str(&c[1], "resets_at"), None);
    }

    #[test]
    fn cpu_time_parses_mm_ss_and_day_prefixes() {
        assert!((parse_cpu_time("0:05.23") - 5.23).abs() < 1e-9);
        assert!((parse_cpu_time("1:02:03") - 3723.0).abs() < 1e-9);
        assert!((parse_cpu_time("2-03:04:05") - (2.0 * 86400.0 + 11045.0)).abs() < 1e-9);
    }

    #[test]
    fn the_stuck_check_needs_two_samples_and_a_still_tree() {
        // a sleeping child burns no CPU: the first judge plants the sample,
        // the second sees an unchanged cumulative time past the threshold —
        // judged from the batched ps sample the snapshot path feeds it
        let sleep = std::process::Command::new("sleep")
            .arg("30")
            .stdout(std::process::Stdio::null())
            .spawn()
            .expect("spawn sleep");
        let pid = sleep.id().to_string();
        // an own directory: XDG_CACHE_HOME is set_var'd by another test, and
        // unsafe set_var is not thread-safe against concurrent env reads
        let dir = std::env::temp_dir().join(format!("tmfzf-stuck-test.{}", std::process::id()));
        let pids = vec![pid.clone()];
        let map = cpu_seconds_batch(&pids).expect("ps answers");
        let cur = map.get(&pid).copied().unwrap_or(0);
        assert!(!cpu_idle_judge(&pid, 0, 1000, cur, &dir));
        assert!(cpu_idle_judge(&pid, 0, 1001, cur, &dir));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn env_style_prefers_override_and_parses_hex() {
        unsafe { std::env::set_var("TMUX_FZF_COLOR_READY", "#ff5500") };
        assert_eq!(env_style("READY", "32"), "\u{1b}[38;2;255;85;0m");
        unsafe { std::env::set_var("TMUX_FZF_COLOR_READY", "35") };
        assert_eq!(env_style("READY", "32"), "\u{1b}[35m");
        // a malformed hex falls back to the built-in default, like the awk
        unsafe { std::env::set_var("TMUX_FZF_COLOR_READY", "#zzz") };
        assert_eq!(env_style("READY", "32"), "\u{1b}[32m");
        unsafe { std::env::remove_var("TMUX_FZF_COLOR_READY") };
        assert_eq!(env_style("READY", "32"), "\u{1b}[32m");
    }

    #[test]
    fn busy_marks_cover_the_common_spinner_sets() {
        // omp's 8-frame braille cycle and the plugin's own spinner frames
        for ch in "⠇⠋⠙⠸⡆⢰⣄⣠⣽⣾⣻⣟⣏⣧⣦⣤⢿⡿⠚⠞⠖⠲⠳⠓".chars() {
            let s = ch.to_string();
            assert!(
                BUSY_MARKS.iter().any(|m| m.contains(&s)),
                "spinner frame {ch} missing from BUSY_MARKS"
            );
        }
    }

    #[test]
    fn structural_prompt_forms_are_detected() {
        // busy: a line-initial ⏺ or · carrying … reads working; the glyph
        // alone or a mid-line · (the detail separator) does not
        assert_eq!(busy_struct("⏺ Working…"), "⏺");
        assert_eq!(busy_struct("  · Thinking…\nmore output"), "·");
        assert_eq!(busy_struct("a · b\ntext without a glyph…"), "");
        assert_eq!(busy_struct("⏺ Working\n· idle"), "");
        // ask: ❯ + blanks + digits + period, in any spacing, and
        // "esc to cancel" in any case
        assert!(ask_struct("Select an action:\n❯ 1. Yes\n  2. No"));
        assert!(ask_struct("❯2. No"));
        assert!(ask_struct("\t❯  12. Approve plan"));
        assert!(ask_struct("Proceed? [ESC TO CANCEL]"));
        assert!(ask_struct("esc to cancel"));
        assert!(!ask_struct("hello world"));
        assert!(!ask_struct("1. Buy milk\n2. Eggs"));
        assert!(!ask_struct("❯ 1"));
        assert!(!ask_struct("❯ Version 1.0"));
    }

    #[test]
    fn ready_state_has_its_own_glyph_and_the_old_idle_name_is_gone() {
        assert_eq!(state_style("ready", 0).0, "\u{f0e83}");
        // the renamed state must not answer to the old name
        assert_eq!(state_style("idle", 0).0, " ");
        let agents = vec![
            Agent { target: "%1".into(), path: "/a".into(), kind: "claude".into(), state: "ready".into(), detail: String::new() },
            Agent { target: "%2".into(), path: "/b".into(), kind: "omp".into(), state: "done".into(), detail: String::new() },
        ];
        assert_eq!(counts(&agents), [0, 0, 0, 1]);
    }

    #[test]
    fn finished_state_ages_from_done_to_ready() {
        let dir = std::env::temp_dir().join(format!("tmfzf-finished-test.{}", std::process::id()));
        // inside the window the finished turn reads done, after it ready
        assert_eq!(finished_state("%9", Some(1000), 1060, 60, &dir), "done");
        assert_eq!(finished_state("%9", Some(1000), 1061, 60, &dir), "ready");
        // an older finish (or a shorter TTL) turns ready sooner
        assert_eq!(finished_state("%9", Some(1000), 1021, 20, &dir), "ready");
        // a numeric 0 is an epoch long past: ready, never a forever-lit done
        assert_eq!(finished_state("%8", Some(0), 2000, 60, &dir), "ready");
        // an unknown finish instant falls back to the observation marker:
        // the first observation reads done and plants the marker for later
        assert_eq!(finished_state("%6", None, 2000, 60, &dir), "done");
        assert!(dir.join("finished").join("%6").is_file());
        // a future finish timestamp degrades to age 0 instead of underflowing
        assert_eq!(finished_state("%7", Some(5000), 1000, 60, &dir), "done");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn mru_top_orders_by_count_then_recency() {
        let text = "a\nb\na\nc\na\n";
        let rows = mru_top_rows(text);
        assert_eq!(rows[0], (3, "a".to_string()));
        // tie on count: the more recent use wins (c after b)
        assert_eq!(rows[1], (1, "c".to_string()));
        assert_eq!(rows[2], (1, "b".to_string()));
    }

    #[test]
    fn mru_roundtrip_through_the_files() {
        let dir =
            std::env::temp_dir().join(format!("tmfzf-mru-test-{}", std::process::id()));
        unsafe { std::env::set_var("XDG_CACHE_HOME", &dir) };
        mru_cmd(vec!["record".into(), "unittest".into(), "alpha".into()]).ok();
        mru_cmd(vec!["record".into(), "unittest".into(), "beta".into()]).ok();
        mru_cmd(vec!["record".into(), "unittest".into(), "alpha".into()]).ok();
        let text = std::fs::read_to_string(mru_path("unittest")).unwrap();
        assert_eq!(text, "alpha\nbeta\nalpha\n");
        unsafe { std::env::remove_var("XDG_CACHE_HOME") };
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn omp_replay_semantics_match_the_awk() {
        let transcript = concat!(
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"init\",\"items\":[\"a\",\"b\"]}}\n",
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"done\",\"items\":[\"a\"]}}\n",
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"append\",\"items\":[\"c\"]}}\n",
        );
        assert_eq!(
            omp_replay(transcript),
            vec![
                ("done".to_string(), "a".to_string()),
                ("todo".to_string(), "b".to_string()),
                ("todo".to_string(), "c".to_string()),
            ]
        );
        // a second init replaces the list; the known-text map survives but
        // the states do not
        let replaced = concat!(
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"init\",\"items\":[\"x\"]}}\n",
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"init\",\"items\":[\"y\"]}}\n",
        );
        assert_eq!(
            omp_replay(replaced),
            vec![("todo".to_string(), "y".to_string())]
        );
        // a done naming an unknown item marks nothing
        let stray = concat!(
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"init\",\"items\":[\"x\"]}}\n",
            "{\"name\":\"todo\",\"arguments\":{\"op\":\"done\",\"items\":[\"ghost\"]}}\n",
        );
        assert_eq!(
            omp_replay(stray),
            vec![("todo".to_string(), "x".to_string())]
        );
    }

    #[test]
    fn omp_derive_reads_the_published_signal() {
        // an unanswered ask is the question the agent puts to you
        let ask_pending = concat!(
            "{\"type\":\"message\",\"id\":\"m1\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"push it\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"m2\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"call_q1\",\"name\":\"ask\",\"arguments\":{\"i\":\"Should I push?\"},\"intent\":\"Should I push?\"}]}}\n",
        );
        assert_eq!(
            derive(ask_pending),
            Some(("ask".to_string(), "Should I push?".to_string()))
        );
        // answered, an open turn whose todo list has a task in progress is
        // working, and the detail carries the task with the plan progress
        let working = concat!(
            "{\"type\":\"message\",\"id\":\"m3\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"call_q1\",\"toolName\":\"ask\",\"content\":[]}}\n",
            "{\"type\":\"message\",\"id\":\"m4\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"call_r1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"Running tests\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"m5\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"call_t1\",\"toolName\":\"todo\",\"details\":{\"op\":\"init\",\"phases\":[{\"name\":\"Verify\",\"tasks\":[{\"content\":\"Wire the adapter\",\"status\":\"in_progress\"},{\"content\":\"Write tests\",\"status\":\"pending\"}]}]},\"content\":[]}}\n",
        );
        assert_eq!(
            derive(working),
            Some(("working".to_string(), "▱▱▱▱ 0/2 Wire the adapter".to_string()))
        );
        // an open turn without a todo list names the tool that runs
        let tool_action = concat!(
            "{\"type\":\"message\",\"id\":\"m4\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"call_r1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"Running tests\"}]}}\n",
        );
        assert_eq!(
            derive(tool_action),
            Some(("working".to_string(), "bash · Running tests".to_string()))
        );
        // a finished turn reads done with its last reply as the detail
        let finished = concat!(
            "{\"type\":\"message\",\"id\":\"m6\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All tests pass.\"}]}}\n",
        );
        assert_eq!(
            derive(finished),
            Some(("done".to_string(), "All tests pass.".to_string()))
        );
        // a user message after the last assistant message reopens the turn
        let reopened = format!(
            "{finished}{{\"type\":\"message\",\"id\":\"m7\",\"message\":{{\"role\":\"user\",\"content\":[{{\"type\":\"text\",\"text\":\"now push\"}}]}}}}\n"
        );
        assert_eq!(
            derive(&reopened),
            Some(("working".to_string(), String::new()))
        );
        // a transcript with no assistant message says nothing: the adapter
        // does not fire and the capture heuristic owns the pane
        let empty = "{\"type\":\"session\",\"id\":\"t\"}\n";
        assert_eq!(derive(empty), None);
    }

    #[test]
    fn busy_sig_reads_the_leftmost_spinner_token() {
        assert_eq!(busy_sig("╭── ⣠ 12s │ proj\nπ >"), "⣠");
        assert_eq!(busy_sig("╭── ⡆ 2m │ cwd\nπ ⡆ title"), "⡆");
        assert_eq!(busy_sig("plain shell prompt"), "");
        assert_eq!(busy_sig("Thinking about it"), "Thinking");
        // the token changes as the frame turns: this is what the cap-sample
        // rotation shortcut compares, so unrelated output changing does not
        // read as a spinner turning
        assert_ne!(busy_sig("╭── ⣠ 12s │ proj"), busy_sig("╭── ⣄ 12s │ proj"));
        assert_eq!(busy_sig("╭── ⣠ 12s │ proj"), busy_sig("╭── ⣠ 13s │ other"));
    }

    #[test]
    fn cap_fingerprint_is_fnv1a32() {
        // the FNV-1a/32 reference vectors; the bash half's cap_fingerprint
        // (od byte values, 32-bit FNV multiply-wrap) computes the same values
        // over the same bytes, so both halves compare like for like
        assert_eq!(cap_fingerprint(""), 2166136261);
        assert_eq!(cap_fingerprint("a"), 3826002220);
        assert_eq!(cap_fingerprint("foobar"), 3214735720);
    }

    #[test]
    fn derive_state_memo_roundtrips_and_resumes_incrementally() {
        let first = concat!(
            "{\"type\":\"message\",\"id\":\"m1\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"go\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"m2\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"Run tests\"}]}}\n",
        );
        let second = concat!(
            "{\"type\":\"message\",\"id\":\"m3\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All green.\"}]}}\n",
        );
        let full = format!("{first}{second}");
        let (st_full, pair_full) = omp_derive(&full).unwrap();
        assert_eq!(pair_full, ("done".to_string(), "All green.".to_string()));
        // the memo carries every field: round-trip keeps state and answer
        let memo = st_full.to_memo();
        let back = DeriveState::from_memo(&memo).expect("memo must parse");
        assert_eq!(back.to_memo(), memo);
        assert_eq!(back.finalize(), Some(pair_full.clone()));
        // a memo that splits wrong fails closed and the caller reparses
        assert!(DeriveState::from_memo("too\u{1f}few").is_none());
        // incremental resume: parse the first chunk, memo, continue the
        // second chunk from the stored state — same pair as the full parse
        let mut st1 = DeriveState::new();
        let c1 = feed_complete_lines(&mut st1, first);
        assert_eq!(c1, first.len());
        assert_eq!(
            st1.finalize(),
            Some(("working".to_string(), "bash · Run tests".to_string()))
        );
        let mut st2 = DeriveState::from_memo(&st1.to_memo()).unwrap();
        let c2 = feed_complete_lines(&mut st2, second);
        assert_eq!(c2, second.len());
        assert_eq!(st2.finalize(), Some(pair_full.clone()));
        // a torn tail is not consumed and does not corrupt the state; once
        // the write completes, re-reading from the same offset matches the
        // full parse
        let mut torn_st = DeriveState::new();
        let torn = &full[..full.len() - 20];
        let c3 = feed_complete_lines(&mut torn_st, torn);
        assert_eq!(c3, first.len(), "only the complete line is consumed");
        let mut st4 = torn_st.clone();
        let c4 = feed_complete_lines(&mut st4, &full[c3..]);
        assert_eq!(c3 + c4, full.len());
        assert_eq!(st4.finalize(), Some(pair_full));
    }

    #[test]
    fn tail_parse_derives_the_same_pair_when_the_signal_is_recent() {
        // PERF-3: early noise larger than the window with the signal at the
        // end — the bounded tail parse derives the same pair as the full
        // parse, and the stored offsets are absolute file offsets: an append
        // after it resumes at the file end and matches the full parse.
        let dir = std::env::temp_dir().join(format!("tmfzf-tail-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("t.jsonl");
        let mut noise = String::new();
        for i in 0..4000 {
            // ~100 bytes a line: ~400 KB of early noise, far past the window
            noise.push_str(&format!(
                "{{\"type\":\"event\",\"seq\":{i},\"pad\":\"{}\"}}\n",
                "x".repeat(72)
            ));
        }
        let signal = "{\"type\":\"message\",\"id\":\"m9\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All tests pass.\"}]}}\n";
        let full_text = format!("{noise}{signal}");
        std::fs::write(&path, &full_text).unwrap();
        let full = derive(&full_text).expect("full parse derives");
        assert_eq!(full, ("done".to_string(), "All tests pass.".to_string()));
        let (st, pair, off, sz) =
            omp_derive_tail_at(&path, 64 * 1024).expect("tail parse derives");
        assert_eq!(pair, full, "the tail parse matches the full parse");
        assert_eq!(sz, full_text.len() as u64, "memo size is the file size");
        // the offsets are absolute: a complete file parses through its last
        // byte, so the next append resumes exactly at the file end
        assert_eq!(off, sz);
        assert_eq!(&full_text[off as usize..], "");
        // an append after the tail parse: resume the memoed state at the
        // stored offset and feed the new bytes — same pair as the full parse
        // of the extended file
        let append = "{\"type\":\"message\",\"id\":\"m10\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"now push\"}]}}\n";
        {
            use std::io::Write;
            let mut f = std::fs::OpenOptions::new()
                .append(true)
                .open(&path)
                .unwrap();
            f.write_all(append.as_bytes()).unwrap();
        }
        let mut f = std::fs::File::open(&path).unwrap();
        use std::io::{Read, Seek};
        f.seek(std::io::SeekFrom::Start(off)).unwrap();
        let mut buf = String::new();
        f.read_to_string(&mut buf).unwrap();
        assert_eq!(buf, append, "the stored offset resumes at the file end");
        let mut nst = DeriveState::from_memo(&st.to_memo()).unwrap();
        feed_complete_lines(&mut nst, &buf);
        let extended = format!("{full_text}{append}");
        assert_eq!(nst.finalize(), derive(&extended));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tail_parse_falls_back_when_the_signal_is_older_than_the_window() {
        // PERF-3: the only assistant message sits at the very start of a
        // file larger than the window — the window carries no signal, and
        // the full-parse fallback still derives the pair, with the full
        // parse's offsets.
        let dir = std::env::temp_dir().join(format!("tmfzf-tail2-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("t.jsonl");
        let signal = "{\"type\":\"message\",\"id\":\"m1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"early done\"}]}}\n";
        let mut noise = String::new();
        for i in 0..4000 {
            noise.push_str(&format!(
                "{{\"type\":\"event\",\"seq\":{i},\"pad\":\"{}\"}}\n",
                "x".repeat(72)
            ));
        }
        let full_text = format!("{signal}{noise}");
        std::fs::write(&path, &full_text).unwrap();
        let full = derive(&full_text).expect("full parse derives");
        assert_eq!(full, ("done".to_string(), "early done".to_string()));
        let (_, pair, off, sz) =
            omp_derive_tail_at(&path, 64 * 1024).expect("the fallback derives");
        assert_eq!(pair, full, "the fallback derives the older signal");
        // the fallback reports the full parse's offsets: consumed through
        // the last complete line, sized to the file
        assert_eq!(off, full_text.len() as u64);
        assert_eq!(sz, full_text.len() as u64);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tail_parse_restores_a_pending_ask_older_than_the_window() {
        // L2: an unanswered ask before the window with a newer assistant
        // message inside it — the window alone reads done, the old tail
        // parse lost the question forever. The marker scan finds the ask
        // and the region re-parse restores it, matching the full parse; an
        // answered ask does not resurrect.
        let dir = std::env::temp_dir().join(format!("tmfzf-l2-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("t.jsonl");
        let ask = "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"call_q1\",\"name\":\"ask\",\"arguments\":{\"i\":\"Should I push?\"},\"intent\":\"Should I push?\"}]}}\n";
        let answer = "{\"type\":\"message\",\"id\":\"r1\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"call_q1\",\"toolName\":\"ask\",\"content\":[{\"type\":\"text\",\"text\":\"yes\"}]}}\n";
        let newer = "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All tests pass.\"}]}}\n";
        let mut noise = String::new();
        for i in 0..4000 {
            noise.push_str(&format!(
                "{{\"type\":\"event\",\"seq\":{i},\"pad\":\"{}\"}}\n",
                "x".repeat(72)
            ));
        }
        // pending: the ask before the window, a newer stop inside it
        let full_text = format!("{ask}{noise}{newer}");
        std::fs::write(&path, &full_text).unwrap();
        let full = derive(&full_text).expect("full parse derives");
        assert_eq!(full, ("ask".to_string(), "Should I push?".to_string()));
        let (st, pair, off, sz) =
            omp_derive_tail_at(&path, 64 * 1024).expect("tail parse derives");
        assert_eq!(
            pair,
            ("ask".to_string(), "Should I push?".to_string()),
            "the marker scan restores the pending ask older than the window"
        );
        assert_eq!(sz, full_text.len() as u64);
        assert_eq!(off, sz, "the region parse consumes through the file end");
        // the memo state carries the ask: an append resuming at the stored
        // offset keeps it pending
        let back = DeriveState::from_memo(&st.to_memo()).expect("memo parses");
        assert!(back.asked && !back.answered);
        assert_eq!(back.finalize(), Some(pair));
        // answered: the same ask with a tool result behind it does not
        // resurrect — the window's done verdict stands
        let full_answered = format!("{ask}{answer}{noise}{newer}");
        std::fs::write(&path, &full_answered).unwrap();
        let full2 = derive(&full_answered).expect("full parse derives");
        assert_eq!(full2, ("done".to_string(), "All tests pass.".to_string()));
        let (_, pair2, _, _) =
            omp_derive_tail_at(&path, 64 * 1024).expect("tail parse derives");
        assert_eq!(pair2, full2, "an answered older ask does not resurrect");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tail_parse_preserves_todo_progress_older_than_the_window() {
        // L2: an in_progress todo result before the window with a newer
        // open tool call inside it — the full parse reads working with the
        // older task's progress bar; the window alone loses the bar, the
        // marker scan restores it.
        let dir =
            std::env::temp_dir().join(format!("tmfzf-l2-todo-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("t.jsonl");
        let todo = "{\"type\":\"message\",\"id\":\"t1\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"call_t1\",\"toolName\":\"todo\",\"details\":{\"op\":\"init\",\"phases\":[{\"name\":\"Verify\",\"tasks\":[{\"content\":\"Wire the adapter\",\"status\":\"in_progress\"},{\"content\":\"Write tests\",\"status\":\"pending\"}]}]},\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}}\n";
        let tooluse = "{\"type\":\"message\",\"id\":\"w1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"call_b1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"pushing\"}]}}\n";
        let mut noise = String::new();
        for i in 0..4000 {
            noise.push_str(&format!(
                "{{\"type\":\"event\",\"seq\":{i},\"pad\":\"{}\"}}\n",
                "x".repeat(72)
            ));
        }
        let full_text = format!("{todo}{noise}{tooluse}");
        std::fs::write(&path, &full_text).unwrap();
        let full = derive(&full_text).expect("full parse derives");
        assert_eq!(
            full,
            ("working".to_string(), "▱▱▱▱ 0/2 Wire the adapter".to_string())
        );
        let (_, pair, off, sz) =
            omp_derive_tail_at(&path, 64 * 1024).expect("tail parse derives");
        assert_eq!(
            pair, full,
            "the marker scan restores the todo progress older than the window"
        );
        assert_eq!(sz, full_text.len() as u64);
        assert_eq!(off, sz);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tail_parse_marker_scan_is_bounded_by_the_cap() {
        // L2: a marker deeper than MARKER_SCAN_CAP stays invisible — the
        // scan stops at the cap and the window verdict stands, even though
        // the full parse would have found the ask. The cap is what keeps a
        // cold parse off a 50-200 MB read when no marker is near.
        let dir =
            std::env::temp_dir().join(format!("tmfzf-l2-cap-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let path = dir.join("t.jsonl");
        let ask = "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"call_q1\",\"name\":\"ask\",\"arguments\":{\"i\":\"Should I push?\"},\"intent\":\"Should I push?\"}]}}\n";
        let newer = "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All tests pass.\"}]}}\n";
        // ~17 MB of noise pushes the ask past the 16 MiB cap
        let mut noise = String::new();
        for i in 0..170_000 {
            noise.push_str(&format!(
                "{{\"type\":\"event\",\"seq\":{i},\"pad\":\"{}\"}}\n",
                "x".repeat(72)
            ));
        }
        let full_text = format!("{ask}{noise}{newer}");
        std::fs::write(&path, &full_text).unwrap();
        let full = derive(&full_text).expect("full parse derives");
        assert_eq!(full, ("ask".to_string(), "Should I push?".to_string()));
        let (_, pair, _, sz) =
            omp_derive_tail_at(&path, 64 * 1024).expect("tail parse derives");
        assert_eq!(
            pair,
            ("done".to_string(), "All tests pass.".to_string()),
            "a marker deeper than the cap stays invisible"
        );
        assert!(sz > MARKER_SCAN_CAP + 64 * 1024, "the fixture exceeds cap+window");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_stop_closes_the_turn_a_user_message_opened() {
        // user → assistant(toolUse) → toolResult → assistant(stop): the stop
        // closes the turn the user message opened, so the transcript reads
        // done with the last reply — a user message before the assistant
        // work does not hold the turn open past it
        let closed = concat!(
            "{\"type\":\"message\",\"id\":\"u1\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"go\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"running\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"r1\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"c1\",\"toolName\":\"bash\",\"content\":[]}}\n",
            "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All done.\"}]}}\n",
        );
        assert_eq!(
            derive(closed),
            Some(("done".to_string(), "All done.".to_string()))
        );
        // a real multi-turn transcript: every user message between assistant
        // turns opens a turn, and the assistant stop that answers it closes
        // it again — the transcript that ends on a stop reads done
        let multi = concat!(
            "{\"type\":\"message\",\"id\":\"u1\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"go\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"first\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"u2\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"again\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"running\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"r1\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"c1\",\"toolName\":\"bash\",\"content\":[]}}\n",
            "{\"type\":\"message\",\"id\":\"a3\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"All done.\"}]}}\n",
        );
        assert_eq!(
            derive(multi),
            Some(("done".to_string(), "All done.".to_string()))
        );
        // the same transcript without the last stop: the trailing user
        // message holds the turn open, so the pane reads working
        let trailing = concat!(
            "{\"type\":\"message\",\"id\":\"u1\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"go\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"stop\",\"content\":[{\"type\":\"text\",\"text\":\"first\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"u2\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"again\"}]}}\n",
        );
        assert_eq!(
            derive(trailing),
            Some(("working".to_string(), String::new()))
        );
    }

    #[test]
    fn the_session_dir_lookup_matches_omp_naming() {
        let dir =
            std::env::temp_dir().join(format!("tmfzf-omp-dir-{}", std::process::id()));
        let sessions = dir.join("sessions");
        std::fs::create_dir_all(&sessions).unwrap();
        let home = std::env::var("HOME").unwrap_or_default();
        // the home form: a dash plus the home-relative path, slashes turned
        // into dashes — a nested path resolves through it
        let nested = sessions.join("-deep-nested-dir");
        std::fs::create_dir_all(&nested).unwrap();
        std::fs::write(nested.join("t.jsonl"), "{\"type\":\"session\"}\n").unwrap();
        assert_eq!(
            omp_session_dir(&sessions, &format!("{home}/deep/nested/dir")),
            Some(nested)
        );
        // the absolute form: double dashes around the absolute path with its
        // leading slash removed and every slash turned into a dash
        let abs = sessions.join("--Volumes-X-y-ComfyUI--");
        std::fs::create_dir_all(&abs).unwrap();
        std::fs::write(abs.join("t.jsonl"), "{\"type\":\"session\"}\n").unwrap();
        assert_eq!(
            omp_session_dir(&sessions, "/Volumes/X/y/ComfyUI"),
            Some(abs)
        );
        // a directory without a transcript is not a hit: the lookup reports
        // nothing when no candidate holds one
        std::fs::create_dir_all(sessions.join("-empty-dir")).unwrap();
        assert_eq!(
            omp_session_dir(&sessions, &format!("{home}/empty/dir")),
            None
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_progress_bar_counts_the_plan_across_phases() {
        // the counts span every phase of the newest todo result: two done
        // of five is a quarter-past-half bar in front of the doing task
        let multi = concat!(
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"todo\",\"arguments\":{}}]}}\n",
            "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"c1\",\"toolName\":\"todo\",\"details\":{\"op\":\"init\",\"phases\":[{\"name\":\"Plan\",\"tasks\":[{\"content\":\"Draft\",\"status\":\"done\"},{\"content\":\"Review\",\"status\":\"done\"},{\"content\":\"Wire the adapter\",\"status\":\"in_progress\"}]},{\"name\":\"Ship\",\"tasks\":[{\"content\":\"Write tests\",\"status\":\"pending\"},{\"content\":\"Push\",\"status\":\"pending\"}]}]},\"content\":[]}}\n",
        );
        assert_eq!(
            derive(multi),
            Some((
                "working".to_string(),
                "▰▰▱▱ 2/5 Wire the adapter".to_string()
            ))
        );
        // a list that is mostly done fills the bar accordingly
        let nearly = concat!(
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"todo\",\"arguments\":{}}]}}\n",
            "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"c1\",\"toolName\":\"todo\",\"details\":{\"op\":\"init\",\"phases\":[{\"name\":\"Ship\",\"tasks\":[{\"content\":\"Draft\",\"status\":\"done\"},{\"content\":\"Review\",\"status\":\"done\"},{\"content\":\"Ship\",\"status\":\"in_progress\"}]}]},\"content\":[]}}\n",
        );
        assert_eq!(
            derive(nearly),
            Some(("working".to_string(), "▰▰▰▱ 2/3 Ship".to_string()))
        );
        // an all-done list fills the bar; with no task in progress the
        // tool that runs names the work behind it
        let all_done = concat!(
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"Running tests\"}]}}\n",
            "{\"type\":\"message\",\"id\":\"a2\",\"message\":{\"role\":\"toolResult\",\"toolCallId\":\"c1\",\"toolName\":\"todo\",\"details\":{\"op\":\"init\",\"phases\":[{\"name\":\"Ship\",\"tasks\":[{\"content\":\"Draft\",\"status\":\"done\"},{\"content\":\"Review\",\"status\":\"done\"}]}]},\"content\":[]}}\n",
        );
        assert_eq!(
            derive(all_done),
            Some((
                "working".to_string(),
                "▰▰▰▰ 2/2 bash · Running tests".to_string()
            ))
        );
        // no todo list: no bar, the tool that runs names the work
        let no_todo = concat!(
            "{\"type\":\"message\",\"id\":\"a1\",\"message\":{\"role\":\"assistant\",\"stopReason\":\"toolUse\",\"content\":[{\"type\":\"toolCall\",\"id\":\"c1\",\"name\":\"bash\",\"arguments\":{},\"intent\":\"Running tests\"}]}}\n",
        );
        assert_eq!(
            derive(no_todo),
            Some(("working".to_string(), "bash · Running tests".to_string()))
        );
    }

    #[test]
    fn the_detail_cut_never_passes_for_a_whole_one() {
        assert_eq!(trunc_detail("hello", 40), "hello");
        let long: String = "x".repeat(60);
        assert_eq!(trunc_detail(&long, 40), format!("{}…", "x".repeat(40)));
        // character count, not bytes: a wide detail is cut by characters
        let wide = "問".repeat(50);
        assert_eq!(trunc_detail(&wide, 40), format!("{}…", "問".repeat(40)));
    }

    #[test]
    fn cycle_wraps_and_starts_from_the_ends() {
        let ids = ["%0", "%3", "%5"];
        assert_eq!(cycle_target(&ids, "next", "%3"), Some("%5"));
        assert_eq!(cycle_target(&ids, "next", "%5"), Some("%0"));
        assert_eq!(cycle_target(&ids, "prev", "%0"), Some("%5"));
        assert_eq!(cycle_target(&ids, "next", "%1"), Some("%0"));
        assert_eq!(cycle_target(&ids, "prev", "%1"), Some("%5"));
        assert_eq!(cycle_target(&ids, "next", "%0"), Some("%3"));
        assert_eq!(cycle_target(&ids, "prev", "%0"), Some("%5"));
        assert_eq!(cycle_target(&[], "next", "%0"), None);
    }

    #[test]
    fn ago_buckets_round_like_the_bash_formatting() {
        assert_eq!(ago_str(5), "5s ago");
        assert_eq!(ago_str(60), "1m ago");
        assert_eq!(ago_str(3599), "59m ago");
        assert_eq!(ago_str(3600), "1h ago");
        assert_eq!(ago_str(86399), "23h ago");
        assert_eq!(ago_str(86400), "1d ago");
    }

    #[test]
    fn contract_tasks_left_trims_and_drops_empties() {
        assert_eq!(
            contract_tasks("doing\x1f watch\nbogus\n"),
            vec![("doing".to_string(), "watch".to_string())]
        );
    }

    #[test]
    fn decision_parse_reads_options_and_defaults() {
        let d = decision_parse(
            r#"{"id":"d1","question":"Push to main?","risk":"high","options":[{"label":"Yes","send":"y"},{"label":"Open PR"}]}"#,
        )
        .expect("valid decision");
        assert_eq!(d.id, "d1");
        assert_eq!(d.question, "Push to main?");
        assert_eq!(d.risk, "high");
        assert_eq!(
            d.options,
            vec![
                ("Yes".to_string(), "y".to_string()),
                ("Open PR".to_string(), "Open PR".to_string())
            ]
        );
        // risk default / unknown -> medium; escapes resolved
        let d = decision_parse(
            r#"{"question":"Use \"quotes\"?","options":[{"label":"a\\b"}]}"#,
        )
        .expect("valid decision");
        assert_eq!(d.question, "Use \"quotes\"?");
        assert_eq!(d.risk, "medium");
        assert_eq!(d.options, vec![("a\\b".to_string(), "a\\b".to_string())]);
        // invalid shapes fail closed
        assert!(decision_parse("").is_none());
        assert!(decision_parse(r#"{"question":"","options":[{"label":"A"}]}"#).is_none());
        assert!(decision_parse(r#"{"question":"Q","options":[]}"#).is_none());
        assert!(decision_parse(r#"{"question":"Q","#).is_none());
    }

    #[test]
    fn ask_blink_alternates_on_the_four_tick_phase() {
        let lit = state_style("ask", 0);
        let dim = state_style("ask", 4);
        assert_eq!(lit.0, "\u{f1822}");
        assert_eq!(lit.1.fg, Some(ratatui::style::Color::Red));
        assert!(lit.1.add_modifier.contains(Modifier::BOLD));
        assert!(dim.1.add_modifier.contains(Modifier::DIM));
        assert!(!dim.1.add_modifier.contains(Modifier::BOLD));
    }
}
