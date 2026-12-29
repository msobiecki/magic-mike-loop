# Loop

An autonomous build loop for the project. It reads the PRD, delegates each task to OpenCode agents, and does not move on until the gates are green.

## Files

- `loop.sh` — the whole loop logic (generic; do not change it per project).
- `config.json` — project configuration: name, stack, PRD, verification command, agents, rules, forbidden paths.
- `README.md` — this description.

The PRD (set in `config.json` → `prd`) is part of the loop. Project rules (e.g. `AGENTS.md`) stay in the repository.

## Commands

Run from any directory; paths are relative to the repository root.

```bash
loop/loop.sh init     # create a config.json skeleton if missing
loop/loop.sh start    # start from the first unfinished task (default)
loop/loop.sh status   # current state
loop/loop.sh reset    # clear the state, start from the first task
```

Requirements: `jq`, OpenCode in PATH (or set in `opencode_bin`), and the command from `verify_cmd` working inside the repository.

## Flow per task

1. Developer implements the task.
2. The `verify_cmd` command (no agent).
3. Tester gate.
4. Review gate.

Each failure starts a repair loop, at most `max_retries` times. After that `BLOCKED.md` is written and the loop waits for a human.

## Working files (add to `.gitignore`)

- `.loop-state.json` — completed tasks.
- `.loop-feedback.md` — notes from the last failed gate.
- `.loop-checks.log` — log of the last verification run.
