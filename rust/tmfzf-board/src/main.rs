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
        });
    }
    Some(v)
}

fn plugin_dir() -> String {
    let home = std::env::var("HOME").unwrap_or_else(|_| "/root".into());
    std::env::var("TMUX_FZF_DIR").unwrap_or_else(|_| format!("{home}/.tmux/plugins/tmux-fzf"))
}

fn counts(agents: &[Agent]) -> [usize; 3] {
    agents.iter().fold([0usize; 3], |mut c, a| {
        match a.state.as_str() {
            "running" => c[0] += 1,
            "ask" => c[1] += 1,
            "idle" => c[2] += 1,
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
        "ask" => {
            let lit = (tick / 4) % 2 == 0;
            (
                "❓".into(),
                Style::default().fg(Color::Red)
                    .add_modifier(if lit { Modifier::BOLD } else { Modifier::DIM }),
            )
        }
        "done" => ("✓".into(), Style::default().fg(Color::Green).add_modifier(Modifier::BOLD)),
        "idle" => ("○".into(), Style::default().fg(Color::Green)),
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
    let agents = fetch().unwrap_or_default();
    let mut n: [usize; 7] = [0; 7];
    for a in &agents {
        match a.state.as_str() {
            "running" => n[0] += 1,
            "done" => n[1] += 1,
            "idle" => n[2] += 1,
            "ask" => n[3] += 1,
            "wait" => n[4] += 1,
            "parked" => n[5] += 1,
            "dead" => n[6] += 1,
            _ => {}
        }
    }
    const STATES: [&str; 7] = ["RUNNING", "DONE", "IDLE", "ASK", "WAIT", "PARKED", "DEAD"];
    const DFLTC: [&str; 7] = ["1;33", "1;32", "32", "1;31", "36", "2", "2;31"];
    // G_RUN empty means "the live spinner frame", which the segment pins to ⣽.
    const DFLTG: [&str; 7] = ["\u{28fd}", "✓", "○", "❓", "⏳", "⏸", "✝"];
    let mut out = String::new();
    for (i, st) in STATES.iter().enumerate() {
        if n[i] == 0 {
            continue;
        }
        let glyph = env_glyph(st, DFLTG[i]);
        let glyph = if i == 0 && glyph.is_empty() { "\u{28fd}".to_string() } else { glyph };
        out.push_str(&env_style(st, DFLTC[i]));
        out.push_str(&glyph);
        out.push(' ');
        out.push_str(&n[i].to_string());
        out.push_str("\u{1b}[0m ");
    }
    out.truncate(out.trim_end().len());
    print!("{out}");
    Ok(())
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

fn parse_claude() -> io::Result<()> {
    let mut body = String::new();
    io::stdin().read_to_string(&mut body)?;
    if let Some(arr) = json_arr(&body, "limits") {
        for c in split_chunks(&arr) {
            let Some(pct) = json_num(&c, "percent") else { continue };
            let res = json_str(&c, "resets_at").unwrap_or_default();
            let mut label = json_str(&c, "kind").unwrap_or_default();
            let mdl = json_str(&c, "display_name").unwrap_or_default();
            if !mdl.is_empty() {
                label.push_str(" · ");
                label.push_str(&mdl);
            }
            println!("{label}\t{pct}\t{res}");
        }
        return Ok(());
    }
    for (key, lab) in [("five_hour", "5h"), ("seven_day", "week"), ("seven_day_opus", "week-opus")] {
        if let Some(v) = json_obj(&body, key) {
            if let Some(u) = json_num(&v, "utilization") {
                let r = json_str(&v, "resets_at").unwrap_or_default();
                println!("{lab}\t{u}\t{r}");
            }
        }
    }
    Ok(())
}

fn parse_codex() -> io::Result<()> {
    let mut line = String::new();
    io::stdin().read_line(&mut line)?;
    let plan = json_str(&line, "planType").unwrap_or_default();
    for slot in ["primary", "secondary"] {
        let Some(v) = json_obj(&line, slot) else { continue };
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
        println!("{label}\t{up}\t{ra}\t{plan}");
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
    println!("{} running  {} asking  {} idle", c[0], c[1], c[2]);
    for a in &agents {
        println!("{} {} {} {}", a.target, a.kind, a.state, a.path);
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
    hist_run.push_back(c0[0] as u64);
    hist_ask.push_back(c0[1] as u64);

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
                let c = counts(&agents);
                hist_run.push_back(c[0] as u64);
                hist_ask.push_back(c[1] as u64);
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
                None => Line::from(vec![
                    Span::styled(
                        " tmux-fzf board ",
                        Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD),
                    ),
                    Span::styled(
                        format!("{} running  {} asking  {} idle   {hints}", c[0], c[1], c[2]),
                        Style::default().fg(Color::DarkGray),
                    ),
                ]),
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
                            ListItem::new(Line::from(vec![
                                Span::styled(format!(" {} ", a.kind), st.add_modifier(Modifier::BOLD)),
                                Span::styled(g, st),
                                Span::styled(format!(" {} ", a.target), st),
                                Span::styled(a.path.clone(), Style::default().fg(Color::DarkGray)),
                            ]))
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
    fn env_style_prefers_override_and_parses_hex() {
        unsafe { std::env::set_var("TMUX_FZF_COLOR_IDLE", "#ff5500") };
        assert_eq!(env_style("IDLE", "32"), "\u{1b}[38;2;255;85;0m");
        unsafe { std::env::set_var("TMUX_FZF_COLOR_IDLE", "35") };
        assert_eq!(env_style("IDLE", "32"), "\u{1b}[35m");
        // a malformed hex falls back to the built-in default, like the awk
        unsafe { std::env::set_var("TMUX_FZF_COLOR_IDLE", "#zzz") };
        assert_eq!(env_style("IDLE", "32"), "\u{1b}[32m");
        unsafe { std::env::remove_var("TMUX_FZF_COLOR_IDLE") };
        assert_eq!(env_style("IDLE", "32"), "\u{1b}[32m");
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
    fn ask_blink_alternates_on_the_four_tick_phase() {
        let lit = state_style("ask", 0);
        let dim = state_style("ask", 4);
        assert_eq!(lit.0, "❓");
        assert_eq!(lit.1.fg, Some(ratatui::style::Color::Red));
        assert!(lit.1.add_modifier.contains(Modifier::BOLD));
        assert!(dim.1.add_modifier.contains(Modifier::DIM));
        assert!(!dim.1.add_modifier.contains(Modifier::BOLD));
    }
}
