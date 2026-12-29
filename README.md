# Magic Mike Loop

A self-contained installer for Loop: an autonomous build loop (Developer → scripted verification → Tester → Review) for OpenCode projects.

The directory is self-contained so it can be moved to its own repository and added to projects as a git submodule.

## Contents

- `skill/magic-mike-loop.md` — OpenCode skill ("install loop", "magic mike loop"). Guides the installation step by step.
- `template/loop/` — the orchestration template (`loop.sh`, `README.md`). Generic; all project data lives in `config.json` and the PRD.
- `template/.opencode/skill/loop.md` — skill that runs the loop in the target repository.

## Commands in the installed project

```bash
loop/loop.sh init
loop/loop.sh start
loop/loop.sh status
loop/loop.sh reset
```

## Usage as a submodule

```bash
git submodule add <url-repo-magic-mike-loop> magic-mike-loop
```

Then ask the agent in the target repository to "install loop", and the skill will carry out the installation.
