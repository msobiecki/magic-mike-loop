---
name: "Magic Mike Loop"
description: "Installs the Loop autonomous build orchestrator into any repository: copies the generic template, generates loop/config.json from the repo, and checks the install. Use when the user says 'install loop', 'magic mike loop' or asks to set up Loop in a new project."
tools:
  - read
  - write
  - edit
  - glob
  - grep
  - shell
---

# Magic Mike Loop — Loop generator

This skill does not write the orchestration from scratch. It copies the generic `loop.sh` template and fills in `config.json` and the PRD for a specific repository. The gate logic stays identical across projects.

## Template source

The template lives in the `template/` directory next to this skill (in the `magic-mike-loop` repository):
- `template/loop/loop.sh` — the orchestration; it reads `loop/config.json`,
- `template/loop/README.md` — the description for humans,
- `template/.opencode/skill/loop.md` — the skill that runs the loop in the target repository.

Before copying, check that the template does not contain hard-coded project or task names (`grep -n "One More Order\|T1\." template/`). If it does, stop and report it instead of copying.

## Installation procedure

1. **Identify the target repository.** Check: the root directory (`git rev-parse --show-toplevel`), whether `.opencode/agent` or `.opencode/agents` exists, the verification command (`scripts/run_tests.sh`, `make test`, `npm test` or the equivalent from the README/Makefile), where the PRD lives, and whether `jq` is installed.
2. **Ask only for what is missing.** Do not ask about things you can find in the repo. Needed: project name, stack (engine, language), PRD path, verification command, rules the agents must respect (e.g. `AGENTS.md`, `GATES.md`), paths the developer must not touch.
3. **Copy the template** to `loop/` and `.opencode/skill/loop.md` in the target repository. Do not overwrite an existing `loop/`; if one exists, show it and ask first.
4. **Generate `loop/config.json`.** Run `loop/loop.sh init` to create the skeleton, then replace every `CHANGE_ME` with real values. The final file looks like this:
   ```json
   {
     "project_name": "<name>",
     "engine": "<e.g. Godot 4.x, GDScript>",
     "prd": "loop/<file>.json",
     "verify_cmd": "<e.g. bash scripts/run_tests.sh>",
     "agents": { "developer": "developer", "tester": "tester", "reviewer": "architect" },
     "rules": ["<e.g. AGENTS.md>", "<e.g. GATES.md>"],
     "forbidden_paths": ["<directories and files the developer must not touch>"],
     "max_retries": 3,
     "opencode_bin": "opencode"
   }
   ```
   The fields `rules`, `forbidden_paths`, `max_retries`, `opencode_bin` and `agents` are optional; the template has default values for them.
5. **Check the PRD.** Task format: `phases[].tasks[]`, where an element is either `"T1.1"` or `{"id": "T1.1", "title": "..."}`. Task order = phase order and position within the PRD. If tasks are only identifiers, add titles, but only with the user's consent (without titles the loop will show just the ID).
6. **Add working files to `.gitignore`:** `.loop-state.json`, `.loop-feedback.md`, `.loop-checks.log`, `BLOCKED.md`. Add only the lines that are missing.
7. **Verify the installation:**
   - `bash -n loop/loop.sh`,
   - `jq -e . loop/config.json`,
   - `loop/loop.sh status` finishes without error,
   - the file from `prd` exists and the command from `verify_cmd` works.
   Only then report "done". Do not run the loop yourself, because it consumes tokens and changes the project.

## Rules

- Do not copy anything into a repository without confirmation if `loop/` already exists.
- Do not change the gate logic during installation. Differences between projects go only into `config.json` and the PRD. If the template is not sufficient, fix the template in the `magic-mike-loop` repository, not the copy in the project.
- Do not add any files to the repository other than `loop/`, the skill, and the `.gitignore` lines from step 6.
