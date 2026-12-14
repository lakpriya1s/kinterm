# Antigravity (`agy`) status for KinTerm

Shows what Antigravity CLI (`agy`) is doing as a face on the KinTerm tab, and
sends a notification when it finishes or asks you a question while you're in
another tab.

| Antigravity event | Tab face |
| --- | --- |
| `SessionStart` | Idle (gray, sleeping) |
| `PreInvocation` | Working (blue, with your prompt or "Thinking") |
| `PreToolUse` | Working, with the tool in hover; waiting (amber) for `ask_question` |
| `PostToolUse` | Working |
| `Stop` | Done (green, until you look); idle on `USER_CANCELED`; error (red) on failure |

Antigravity doesn't have a separate hook event for tool permission prompts, so
only `ask_question` prompts show as waiting.

## Install

KinTerm installs it: **Setup Assistant › Connect Your Agents**. It:

- copies `kinterm-agy-status` to `~/.config/kinterm/agents/agy/`;
- adds a `"kinterm-status"` hook entry to `~/.gemini/config/hooks.json` for
  the events above (first copying any existing file to
  `hooks.json.before-kinterm`).

Restart running `agy` sessions to pick it up.

## How it works

Antigravity CLI natively reports live status over
[OSC 7501](https://www.superlogical.com/rex/docs/build/program-status) with
`app=antigravity` (including tool permission prompts, questions, auth prompts,
and background subagents). This hook sends matching `app=antigravity` reports
with `account=agy`, context window percentage, and the last reply so KinTerm
merges them with Antigravity's native reports—and falls back to hook states
for non-interactive (`agy -p`) runs. It prints a valid JSON response on stdout
so Antigravity's strict protojson hook parser accepts it, and does nothing
outside KinTerm (`TERM_PROGRAM` must be `ghostty`).

## Resuming after a restart

Like the Claude Code and Codex hooks, it records the conversation for KinTerm's
tab in `~/.config/kinterm/sessions/<KINTERM_SURFACE_ID>`, so a tab KinTerm
reopens after a restart or a crash runs `agy --resume <id>`. Exiting `agy`
normally clears the record when the shell returns to its prompt.
