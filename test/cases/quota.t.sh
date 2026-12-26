#!/usr/bin/env bash
# quota — Claude's OAuth usage endpoint with the token Claude Code stores,
# and Codex's app-server rate limits; read-only lines per limit window.
# Stubbed curl and codex: the network is never touched.
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

export STUB_TMUX_LOG="$SANDBOX/tmux.log"
export HOME="$SANDBOX"

stub_fzf_pick "$SANDBOX/fzf-dump" 1

mkdir -p "$HOME/.claude"
cat > "$HOME/.claude/.credentials.json" <<'CREDS'
{"claudeAiOauth":{"accessToken":"sk-ant-oat-test","subscriptionType":"max"}}
CREDS

# Claude usage, limits[] shape (tmux-agent-plane's own fixture)
cat > "$SANDBOX/claude-usage.json" <<'USAGE'
{"five_hour":{"utilization":42.0,"resets_at":"2026-12-25T18:40:00.512000+00:00"},
 "limits":[{"kind":"session","group":"session","percent":3,"resets_at":"2026-12-25T18:40:00.512000+00:00","scope":null},
           {"kind":"weekly","group":"weekly","percent":20.5,"resets_at":null},
           {"kind":"weekly_model","group":"weekly","percent":41,"resets_at":"2026-12-27T09:00:00+00:00","scope":{"model":{"id":"claude-opus-4","display_name":"Opus"}}}],
 "extra_usage":{"is_enabled":false}}
USAGE

cat > "$STUB_BIN/curl" <<CURL
#!/usr/bin/env bash
printf '%s\n%s\n' "\$(cat "$SANDBOX/claude-usage.json")" "\${STUB_CURL_CODE:-200}"
CURL
chmod +x "$STUB_BIN/curl"

# Codex app-server: answers the three requests, then exits on stdin EOF
cat > "$STUB_BIN/codex" <<'CODEX'
#!/usr/bin/env bash
cat > /dev/null
printf '%s\n' '{"id":1,"result":{}}'
printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt"}}}'
printf '%s\n' '{"id":3,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1762620000},"secondary":{"usedPercent":17,"windowDurationMins":10080,"resetsAt":1763000000},"planType":"pro"}}}'
CODEX
chmod +x "$STUB_BIN/codex"

# both providers in one run
"$REPO_ROOT/scripts/quota.sh" >/dev/null 2>&1
dump=$(cat "$SANDBOX/fzf-dump")
assert_contains "claude reports the session window" "claude — max session 3%" "$dump"
assert_contains "claude reports the weekly window" "claude — max weekly 20.5%" "$dump"
assert_contains "claude names the model window" "weekly_model · Opus 41%" "$dump"
assert_contains "codex reports the 5h window" "codex — pro 5h 12%" "$dump"
assert_contains "codex reports the week window" "codex — pro week 17%" "$dump"

# no limits[]: the fixed five_hour / seven_day fields
cat > "$SANDBOX/claude-usage.json" <<'USAGE'
{"five_hour":{"utilization":42.0,"resets_at":"2026-12-25T18:40:00+00:00"},
 "seven_day":{"utilization":8.0,"resets_at":"2026-12-27T09:00:00+00:00"}}
USAGE
"$REPO_ROOT/scripts/quota.sh" >/dev/null 2>&1
dump=$(cat "$SANDBOX/fzf-dump")
assert_contains "the fixed five_hour field renders" "claude — max 5h 42.0%" "$dump"
assert_contains "the fixed seven_day field renders" "claude — max week 8.0%" "$dump"

# an expired login says so
STUB_CURL_CODE=401 "$REPO_ROOT/scripts/quota.sh" >/dev/null 2>&1
assert_contains "an expired login is reported" "claude — login expired" "$(cat "$SANDBOX/fzf-dump")"

# no credentials at all
rm "$HOME/.claude/.credentials.json"
"$REPO_ROOT/scripts/quota.sh" >/dev/null 2>&1
dump=$(cat "$SANDBOX/fzf-dump")
assert_contains "a missing login is reported" "claude — not logged in" "$dump"
assert_contains "the other provider still reports" "codex — pro 5h 12%" "$dump"

# the rust orchestration and the awk/curl fallback agree byte for byte on the
# same fixtures — report, expired login, and the codex not-logged-in path
mkdir -p "$HOME/.claude"
cat > "$HOME/.claude/.credentials.json" <<'CREDS'
{"claudeAiOauth":{"accessToken":"sk-ant-oat-test","subscriptionType":"max"}}
CREDS
a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/quota.sh" --report 2>/dev/null)"
b="$("$REPO_ROOT/scripts/quota.sh" --report 2>/dev/null)"
assert_eq "quota report parity rust vs awk" "$a" "$b"
case "$b" in
    *"claude — max 5h 42.0%"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "the rust report carries the windows" "1" "$ok"

a="$(TMUX_FZF_NO_RUST=1 STUB_CURL_CODE=401 "$REPO_ROOT/scripts/quota.sh" --report 2>/dev/null)"
b="$(STUB_CURL_CODE=401 "$REPO_ROOT/scripts/quota.sh" --report 2>/dev/null)"
assert_eq "expired-login parity" "$a" "$b"
case "$b" in
    *"claude — login expired"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "expired login reported by both halves" "1" "$ok"

cat > "$STUB_BIN/codex" <<'CODEX'
#!/usr/bin/env bash
cat > /dev/null
printf '%s\n' '{"id":1,"result":{}}'
printf '%s\n' '{"id":2,"result":{"account":null}}'
CODEX
chmod +x "$STUB_BIN/codex"
a="$(TMUX_FZF_NO_RUST=1 "$REPO_ROOT/scripts/quota.sh" --report 2>/dev/null)"
b="$("$REPO_ROOT/scripts/quota.sh" --report 2>/dev/null)"
assert_eq "codex-not-logged-in parity" "$a" "$b"
case "$b" in
    *"codex — not logged in"*) ok=1 ;;
    *) ok= ;;
esac
assert_eq "codex not-logged-in reported by both halves" "1" "$ok"

finish "quota.t.sh"