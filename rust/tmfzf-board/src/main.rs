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
use std::io::{self, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crossterm::event::{self, Event, KeyCode, KeyEventKind};
use ratatui::backend::CrosstermBackend;
use ratatui::layout::{Alignment, Constraint, Direction, Layout};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Borders, List, ListItem, ListState, Paragraph};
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

/// Read the bash contract; `None` when the producer could not run at all.
fn fetch() -> Option<Vec<Agent>> {
    let dir = plugin_dir();
    let out = Command::new(format!("{dir}/scripts/.pane-render")).arg("agents").output().ok()?;
    let mut v = Vec::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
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
                .constraints([Constraint::Length(3), Constraint::Min(1)])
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
        })?;
    }

    crossterm::execute!(term.backend_mut(), crossterm::terminal::LeaveAlternateScreen)?;
    crossterm::terminal::disable_raw_mode()?;
    Ok(())
}