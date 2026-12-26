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
// `agent-hub.sh sidebar open` launches the board when this binary has been
// built, and falls back to the bash watch loop otherwise.
use std::io;
use std::process::Command;
use std::time::{Duration, Instant};

use crossterm::event::{self, Event, KeyCode, KeyEventKind};
use ratatui::backend::CrosstermBackend;
use ratatui::layout::{Alignment, Constraint, Direction, Layout};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Borders, List, ListItem, ListState, Paragraph};
use ratatui::Terminal;

const SPIN: [&str; 8] = ["⣽", "⣾", "⣻", "⣟", "⣏", "⣧", "⣦", "⣤"];
const REFRESH: Duration = Duration::from_secs(2);
const FRAME: Duration = Duration::from_millis(100);

struct Agent {
    target: String,
    path: String,
    kind: String,
    state: String,
}

/// Read the bash contract; `None` when the producer could not run at all.
fn fetch() -> Option<Vec<Agent>> {
    let home = std::env::var("HOME").unwrap_or_else(|_| "/root".into());
    let dir = std::env::var("TMUX_FZF_DIR").unwrap_or_else(|_| format!("{home}/.tmux/plugins/tmux-fzf"));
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
         board   live agent board (default): j/k move, Enter switch, r refresh, q quit\n\
         status  one-shot state summary in plain text\n\
         \n\
         reads the bash contract `$TMUX_FZF_DIR/scripts/.pane-render agents`; the\n\
         plugin's agent detection and state inference stay in bash."
    );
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
        } else {
            tick += 1;
            if last.elapsed() >= REFRESH {
                if let Some(fresh) = fetch() {
                    agents = fresh;
                }
                last = Instant::now();
            }
        }

        term.draw(|f| {
            let chunks = Layout::default()
                .direction(Direction::Vertical)
                .constraints([Constraint::Length(3), Constraint::Min(1)])
                .split(f.area());
            let c = counts(&agents);
            let header = Paragraph::new(Line::from(vec![
                Span::styled(
                    " tmux-fzf board ",
                    Style::default().fg(Color::Cyan).add_modifier(Modifier::BOLD),
                ),
                Span::styled(
                    format!(
                        "{} running  {} asking  {} idle   j/k move  Enter switch  r refresh  q quit",
                        c[0], c[1], c[2]
                    ),
                    Style::default().fg(Color::DarkGray),
                ),
            ]))
            .block(
                Block::default()
                    .borders(Borders::ALL)
                    .border_style(Style::default().fg(Color::DarkGray)),
            )
            .alignment(Alignment::Left);
            f.render_widget(header, chunks[0]);

            let items: Vec<ListItem> = agents
                .iter()
                .map(|a| {
                    let (g, st) = state_style(&a.state, tick);
                    ListItem::new(Line::from(vec![
                        Span::styled(format!(" {} ", a.kind), st.add_modifier(Modifier::BOLD)),
                        Span::styled(g, st),
                        Span::styled(format!(" {} ", a.target), st),
                        Span::styled(
                            a.path.clone(),
                            Style::default().fg(Color::DarkGray),
                        ),
                    ]))
                })
                .collect();
            let list = List::new(items)
                .block(
                    Block::default()
                        .borders(Borders::ALL)
                        .border_style(Style::default().fg(Color::DarkGray)),
                )
                .highlight_style(
                    Style::default()
                        .bg(Color::DarkGray)
                        .add_modifier(Modifier::BOLD),
                )
                .highlight_symbol("▸ ");
            f.render_stateful_widget(list, chunks[1], &mut sel);
        })?;
    }

    crossterm::execute!(term.backend_mut(), crossterm::terminal::LeaveAlternateScreen)?;
    crossterm::terminal::disable_raw_mode()?;
    Ok(())
}