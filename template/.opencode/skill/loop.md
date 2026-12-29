---
name: "Loop"
description: "Starts, initialises, checks or resets the autonomous build loop for this project. Use when the user says 'loop init', 'loop start', 'loop status' or 'loop reset'. Runs loop/loop.sh so the user never has to type the shell command."
tools:
  - shell
  - read
---

# Loop

This skill runs the autonomous build loop for the project. The logic lives in `loop/loop.sh`, the configuration in `loop/config.json`. Do not implement tasks yourself — the script delegates them to agents.

## Command mapping

| User says | Command (from the repository root) |
|---|---|
| "loop init" | `loop/loop.sh init` |
| "loop start" | `loop/loop.sh start` |
| "loop status" | `loop/loop.sh status` |
| "loop reset" | `loop/loop.sh reset` |

## Procedure for "loop start"

1. Start the command through `shell` with `background: true`. The loop runs for a long time (many agent calls per task), so do not wait for it and do not poll it.
2. Tell the user in one sentence that the loop has started and the result will arrive when it finishes. Say where to look for state: `.loop-state.json`, and `BLOCKED.md` on escalation.
3. When the background result arrives, summarise: which tasks are completed (from `.loop-state.json`), whether `BLOCKED.md` exists, and what comes next.

## When the script returns a startup error

Messages about a missing `jq`, OpenCode, `config.json` or PRD mean a missing requirement. Tell the user exactly what is missing and do not run the loop again until it is fixed.

## Rules

- Do not change the script, the configuration or the PRD while the loop runs, unless the user asks.
- Do not delete `.loop-state.json` without an explicit request. `reset` only on request.
- The loop works in the same repository. Before starting, do not make other changes to the project code.
