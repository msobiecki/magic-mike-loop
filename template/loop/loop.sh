#!/bin/bash
# Loop - autonomous development orchestrator.
# Generic template: all project configuration lives in loop/config.json, tasks in the PRD.
# Usage: loop/loop.sh [init|start|status|reset]   (default: start)
#
# Loop per task:
#   1. Developer implements the task (agent from config.agents.developer)
#   2. Scripted verification (config.verify_cmd) -> blocking
#   3. Tester gate                               -> PASS/FAIL (blocking)
#   4. Review gate                               -> APPROVED/NEEDS CHANGES (blocking)
#   All PASS  -> task DONE, next task (PRD order)
#   Any FAIL  -> repair loop (max_retries), then BLOCKED.md
#
# When all PRD tasks are DONE:
#   - the next phase goal (phase_goals[] with planned=false) is planned into tasks (architect agent),
#   - when no goal is left, one new phase goal may be proposed from docs/ (scope growth),
#     up to config.max_phases in total.

set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG_FILE="loop/config.json"
MODE="${1:-start}"
STATE_FILE=".loop-state.json"
FEEDBACK_FILE=".loop-feedback.md"
CHECKS_LOG=".loop-checks.log"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log()   { echo -e "${BLUE}[LOOP]${NC} $*"; }
pass()  { echo -e "${GREEN}[PASS]${NC} $*"; }
fail()  { echo -e "${RED}[FAIL]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }

# ---------------------------------------------------------------------------
# Configuration (loop/config.json)
# ---------------------------------------------------------------------------
check_jq() {
    command -v jq >/dev/null 2>&1 || { fail "jq not found in PATH (required for JSON handling)"; exit 1; }
}

check_config() {
    [[ -f "$CONFIG_FILE" ]] || { fail "Missing $CONFIG_FILE (run: loop/loop.sh init)"; exit 1; }
    jq -e . "$CONFIG_FILE" >/dev/null || { fail "$CONFIG_FILE is not valid JSON"; exit 1; }
}

load_config() {
    PROJECT_NAME=$(jq -r '.project_name' "$CONFIG_FILE")
    ENGINE=$(jq -r '.engine // "unspecified"' "$CONFIG_FILE")
    PRD_FILE=$(jq -r '.prd' "$CONFIG_FILE")
    VERIFY_CMD=$(jq -r '.verify_cmd' "$CONFIG_FILE")
    MAX_RETRIES=$(jq -r '.max_retries // 3' "$CONFIG_FILE")
    MAX_PHASES=$(jq -r '.max_phases // 12' "$CONFIG_FILE")
    MAX_TASKS=$(jq -r '.max_tasks_per_phase // 8' "$CONFIG_FILE")
    OPENCODE_BIN=$(jq -r '.opencode_bin // "opencode"' "$CONFIG_FILE")
    DEV_AGENT=$(jq -r '.agents.developer // "developer"' "$CONFIG_FILE")
    TESTER_AGENT=$(jq -r '.agents.tester // "tester"' "$CONFIG_FILE")
    REVIEWER_AGENT=$(jq -r '.agents.reviewer // "architect"' "$CONFIG_FILE")
    RULES=$(jq -r '(.rules // []) | join(", ")' "$CONFIG_FILE")
    FORBIDDEN="loop/, $STATE_FILE, $FEEDBACK_FILE, $CHECKS_LOG, $(jq -r '(.forbidden_paths // []) | join(", ")' "$CONFIG_FILE")"

    [[ -f "$PRD_FILE" ]] || { fail "PRD not found: $PRD_FILE"; exit 1; }
    command -v "$OPENCODE_BIN" >/dev/null 2>&1 || { fail "OpenCode not found in PATH ($OPENCODE_BIN)"; exit 1; }
    refresh_tasks
}

init_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        check_config
        log "$CONFIG_FILE already exists and is valid JSON"
        return
    fi
    mkdir -p loop
    cat > "$CONFIG_FILE" <<'EOF'
{
  "project_name": "CHANGE_ME",
  "engine": "CHANGE_ME",
  "prd": "loop/CHANGE_ME.json",
  "verify_cmd": "CHANGE_ME",
  "agents": { "developer": "developer", "tester": "tester", "reviewer": "architect" },
  "rules": [],
  "forbidden_paths": [],
  "max_retries": 3,
  "max_phases": 12,
  "max_tasks_per_phase": 8,
  "opencode_bin": "opencode"
}
EOF
    log "Created $CONFIG_FILE. Replace the CHANGE_ME placeholders, then run: loop/loop.sh start"
}

# ---------------------------------------------------------------------------
# Loop state (.loop-state.json)
# ---------------------------------------------------------------------------
load_state() {
    if [[ -f "$STATE_FILE" ]]; then
        cat "$STATE_FILE"
    else
        local started
        started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        jq -n --arg s "$started" '{"completed":[],"started_at":$s,"last_update":$s}'
    fi
}

save_state() {
    echo "$1" > "$STATE_FILE"
}

# ---------------------------------------------------------------------------
# Tasks from the PRD (phases[].tasks[]: an ID string or {id, title})
# ---------------------------------------------------------------------------
refresh_tasks() {
    ALL_TASKS=$(jq -c '[.phases[].tasks[] | if type == "string" then {id: ., title: .} else {id: .id, title: (.title // .id)} end]' "$PRD_FILE")
}

task_title() {
    echo "$ALL_TASKS" | jq -r --arg id "$1" '.[] | select(.id == $id) | .title'
}

task_acceptance() {
    jq -r --arg id "$1" '.phases[].tasks[] | select(type == "object" and .id == $id) | .acceptance[]? | "- " + .' "$PRD_FILE"
}

# First task from the PRD (phase order) not in completed; "DONE" when none is left.
get_next_task() {
    local completed
    completed=$(echo "$1" | jq -c '.completed // []')
    jq -rn --argjson done "$completed" --argjson all "$ALL_TASKS" \
        '([$all[].id] - $done) | .[0] // "DONE"'
}

# ---------------------------------------------------------------------------
# Planning: phase goals -> tasks, and scope growth
# ---------------------------------------------------------------------------
next_unplanned_phase() {
    jq -r '[.phase_goals[]? | select(.planned | not)][0].phase // empty' "$PRD_FILE"
}

# Returns the JSON object from the first ```json fenced block of the agent output.
extract_json_block() {
    printf '%s\n' "$1" | awk '/^```json[[:space:]]*$/{f=1;next} /^```[[:space:]]*$/{if(f){f=0;exit}} f'
}

run_planner() {
    "$OPENCODE_BIN" run --agent "$REVIEWER_AGENT" --auto "$1" || true
}

validate_plan() {
    local phase="$1" json="$2"
    echo "$json" | jq -e --arg p "$phase" --argjson max "$MAX_TASKS" '
        (.tasks | type == "array") and (.tasks | length >= 1) and (.tasks | length <= $max)
        and all(.tasks[]; (.id | type == "string" and test("^T" + $p + "\\.[0-9]+$"))
            and ((.title // "") | length > 0)
            and ((.acceptance // []) | length >= 2))
        and (([.tasks[].id] | unique | length) == (.tasks | length))
    ' >/dev/null
}

apply_plan() {
    local phase="$1" json="$2" name tasks
    name=$(jq -r --argjson p "$phase" '.phase_goals[] | select(.phase == $p) | .name' "$PRD_FILE")
    tasks=$(echo "$json" | jq -c '.tasks')
    jq --argjson p "$phase" --arg name "$name" --argjson tasks "$tasks" '
        .phases += [{"phase": $p, "name": $name, "week": $p, "tasks": $tasks}]
        | .phase_goals = [.phase_goals[] | if .phase == $p then .planned = true else . end]
    ' "$PRD_FILE" > "$PRD_FILE.tmp" && mv "$PRD_FILE.tmp" "$PRD_FILE"
}

plan_phase() {
    local phase="$1" goal source existing prompt out json attempt
    goal=$(jq -r --argjson p "$phase" '.phase_goals[] | select(.phase == $p) | .goal' "$PRD_FILE")
    source=$(jq -r --argjson p "$phase" '.phase_goals[] | select(.phase == $p) | .source' "$PRD_FILE")
    existing=$(jq -r '[.phases[].tasks[] | if type == "string" then . else .id end] | join(", ")' "$PRD_FILE")
    prompt="Zaplanuj zadania dla fazy $phase projektu $PROJECT_NAME ($ENGINE). Cel fazy: $goal. Źródło designu: $source (przeczytaj te pliki w docs/). Istniejące zadania, nie powtarzaj ich: $existing. \
Zwróć od 1 do $MAX_TASKS zadań. Każde zadanie musi być sprawdzalne testem headless (test w res://tests/) i mieć id w formacie T$phase.N, tytuł oraz co najmniej 2 kryteria akceptacji. \
Odpowiedz wyłącznie blokiem \`\`\`json w postaci {\"tasks\":[{\"id\":\"T$phase.1\",\"title\":\"...\",\"acceptance\":[\"...\",\"...\"]}]} bez innego tekstu poza blokiem."
    for attempt in 1 2; do
        log "Planowanie fazy $phase (próba $attempt): $goal"
        out=$(run_planner "$prompt")
        json=$(extract_json_block "$out")
        if [[ -n "$json" ]] && validate_plan "$phase" "$json"; then
            apply_plan "$phase" "$json"
            pass "Faza $phase zaplanowana: $(echo "$json" | jq -r '.tasks | length') zadań"
            return 0
        fi
        warn "Plan fazy $phase nieprawidłowy (próba $attempt)"
    done
    return 1
}

# Proposes one new phase goal from docs/ when every planned phase is done.
# Returns 0 if a goal was added, 2 if the limit is reached or nothing valid was proposed.
expand_scope() {
    local count existing_goals prompt out json next_phase
    count=$(jq '.phase_goals | length' "$PRD_FILE")
    if (( count >= MAX_PHASES )); then
        log "Zakres osiągnął limit max_phases=$MAX_PHASES. Koniec planowania."
        return 2
    fi
    existing_goals=$(jq -r '[.phase_goals[].name] | join("; ")' "$PRD_FILE")
    prompt="Wszystkie zaplanowane fazy projektu $PROJECT_NAME są zakończone. Przeczytaj docs/README.md i dokumenty w docs/. Zaproponuj JEDEN kolejny cel rozwoju gry zgodny z designem, który nie dubluje istniejących celów: $existing_goals. \
Odpowiedz wyłącznie blokiem \`\`\`json w postaci {\"name\":\"...\",\"goal\":\"...\",\"source\":\"docs/...\"}."
    log "Rozszerzanie zakresu: propozycja kolejnego celu fazy"
    out=$(run_planner "$prompt")
    json=$(extract_json_block "$out")
    if [[ -z "$json" ]] || ! echo "$json" | jq -e '(.name // "" | length > 0) and (.goal // "" | length > 0) and ((.source // "") | startswith("docs/"))' >/dev/null; then
        warn "Nie udało się zaproponować poprawnego celu fazy. Koniec planowania."
        return 2
    fi
    next_phase=$(jq '[.phase_goals[].phase] | max + 1' "$PRD_FILE")
    jq --argjson p "$next_phase" --argjson g "$json" '
        .phase_goals += [{"phase": $p, "name": $g.name, "goal": $g.goal, "source": $g.source, "planned": false}]
    ' "$PRD_FILE" > "$PRD_FILE.tmp" && mv "$PRD_FILE.tmp" "$PRD_FILE"
    pass "Dodano cel fazy $next_phase: $(echo "$json" | jq -r '.name')"
    return 0
}

# ---------------------------------------------------------------------------
# Delegation to OpenCode agents
# ---------------------------------------------------------------------------
feedback_block() {
    [[ -s "$FEEDBACK_FILE" ]] || return 0
    echo " The previous attempt did NOT pass the gate. Fix the following problems: $(cat "$FEEDBACK_FILE")"
}

run_developer() {
    local task_id="$1" desc="$2"
    log "Delegating to Developer (subagent $DEV_AGENT): $task_id — $desc"
    "$OPENCODE_BIN" run --agent "$DEV_AGENT" --auto \
        "Implement task $task_id ($desc) according to the acceptance criteria in the PRD ($PRD_FILE). \
Acceptance criteria of THIS task only:
$(task_acceptance "$task_id")
Project: $PROJECT_NAME, stack: $ENGINE. \
Rules to follow: ${RULES:-none beyond the task}. \
FORBIDDEN: do not move, delete or overwrite files outside the scope of task $task_id; do not touch: $FORBIDDEN; do not delete directories. \
Change only the files the task directly requires. \
Verification: '$VERIFY_CMD' must exit with code 0. \
Output: a list of created/modified files and confirmation of execution.$(feedback_block)" || true
}

run_tester() {
    local task_id="$1"
    log "Tester gate (subagent $TESTER_AGENT): $task_id"
    "$OPENCODE_BIN" run --agent "$TESTER_AGENT" --auto \
        "Map the acceptance criteria of task $task_id from PRD $PRD_FILE to the project's tests \
and to the result of '$VERIFY_CMD' saved in $CHECKS_LOG. Judge only this task; files of later tasks are out of scope. \
Do not rerun the full verification if the logs are up to date. \
At the end of your answer, give exactly one line: VERDICT: PASS or VERDICT: FAIL."
}

run_review() {
    local task_id="$1"
    log "Review gate (subagent $REVIEWER_AGENT): $task_id"
    "$OPENCODE_BIN" run --agent "$REVIEWER_AGENT" --auto \
        "Review task $task_id from PRD $PRD_FILE according to the project rules (${RULES:-none beyond the task}). Judge only this task: files belonging to later tasks are out of scope and must not cause NEEDS CHANGES. \
First check compliance with the architecture rules. Then score 1–5 on 5 dimensions \
(correctness 30%, performance 20%, security 20%, maintainability 20%, best practices 10%). \
APPROVED only if all architecture points are met, the weighted average is ≥ 4.0 and no dimension is < 3. \
At the end of your answer, give exactly one line: VERDICT: APPROVED or VERDICT: NEEDS CHANGES. \
For NEEDS CHANGES, list concrete problems (file, line, problem, exact fix)."
}

# Objective gate: the command from config.verify_cmd.
run_scripted_checks() {
    local task_id="$1"
    log "Scripted verification ($VERIFY_CMD): $task_id"
    if bash -c "$VERIFY_CMD" > "$CHECKS_LOG" 2>&1; then
        return 0
    fi
    { echo "Script '$VERIFY_CMD' failed. Last lines of the log:"; tail -40 "$CHECKS_LOG"; } > "$FEEDBACK_FILE"
    return 1
}

# Verdict from the explicit "VERDICT: <result>" line (the last such line).
gate_ok() {
    local result="$1" expected="$2" gate="$3" task_id="$4"
    local verdict
    verdict=$(echo "$result" | grep -E "^VERDICT: (PASS|FAIL|APPROVED|NEEDS CHANGES)$" | tail -1 | sed -E 's/^VERDICT: //' || true)
    if [[ "$verdict" == "$expected" ]]; then
        pass "Gate $gate: $expected for $task_id"
        rm -f "$FEEDBACK_FILE"
        return 0
    else
        fail "Gate $gate: ${verdict:-no verdict} (expected $expected) for $task_id"
        printf "Gate %s did not pass (verdict: %s). Agent output:\n%s\n" "$gate" "${verdict:-none}" "$(echo "$result" | tail -60)" > "$FEEDBACK_FILE"
        return 1
    fi
}

finish_task() {
    local state="$1" task="$2"
    local now
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    echo "$state" | jq --arg t "$task" --arg now "$now" \
        '.completed = ((.completed // []) + [$t] | unique) | .current_task = $t | .last_update = $now'
}

escalate() {
    local task_id="$1" gate="$2" attempts="$3"
    fail "Attempts exhausted ($attempts / $((MAX_RETRIES + 1))) for $task_id (gate: $gate)"
    cat > BLOCKED.md <<EOF
# BLOCKED — loop escalation

**Project:** $PROJECT_NAME
**Task:** $task_id — $(task_title "$task_id")
**Gate:** $gate
**Attempts:** $attempts / $((MAX_RETRIES + 1)) (1 attempt + $MAX_RETRIES retries)
**Date:** $(date -u +%Y-%m-%dT%H:%M:%SZ)
**PRD:** $PRD_FILE

The task does not pass the $gate gate after its attempts.
Human intervention required: analyse the logs, fix the code and run again:
  loop/loop.sh start
EOF
    warn "BLOCKED.md written. The next run starts from $task_id after the fix."
    return 1
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    check_jq

    case "$MODE" in
        init)
            init_config
            return
            ;;
        status)
            check_config
            load_config
            echo "Loop state for $PROJECT_NAME ($PRD_FILE):"
            if [[ -f "$STATE_FILE" ]]; then jq . "$STATE_FILE"; else echo "no state (not started yet)"; fi
            return
            ;;
        reset)
            check_config
            rm -f "$STATE_FILE" BLOCKED.md "$FEEDBACK_FILE"
            log "State reset. The next start begins with the first task in the PRD"
            return
            ;;
        start)
            ;;
        *)
            fail "Unknown command: $MODE (allowed: init, start, status, reset)"
            exit 1
            ;;
    esac

    check_config
    load_config

    log "Starting autonomous build — $PROJECT_NAME"
    log "PRD: $PRD_FILE"

    local state task
    state=$(load_state)

    while true; do
        refresh_tasks
        task=$(get_next_task "$state")

        if [[ "$task" == "DONE" ]]; then
            local phase
            phase=$(next_unplanned_phase)
            if [[ -n "$phase" ]]; then
                if ! plan_phase "$phase"; then
                    escalate "PHASE-$phase" "Planning" "2"
                    return 1
                fi
                continue
            fi
            if expand_scope; then
                continue
            fi
            break
        fi

        local desc
        desc=$(task_title "$task")
        log "Current task: $task — $desc"
        rm -f "$FEEDBACK_FILE"

        local retries=0
        while true; do
            run_developer "$task" "$desc"

            if ! run_scripted_checks "$task"; then
                fail "Scripted verification failed for $task"
                retries=$((retries + 1))
                if (( retries > MAX_RETRIES )); then escalate "$task" "Script" "$((retries))"; return 1; fi
                warn "Repair loop retry $retries/$MAX_RETRIES for $task"
                continue
            fi

            local test_result
            test_result=$(run_tester "$task") || true
            if ! gate_ok "$test_result" "PASS" "Tester" "$task"; then
                retries=$((retries + 1))
                if (( retries > MAX_RETRIES )); then escalate "$task" "Tester" "$((retries))"; return 1; fi
                warn "Repair loop retry $retries/$MAX_RETRIES for $task"
                continue
            fi

            local review_result
            review_result=$(run_review "$task") || true
            if ! gate_ok "$review_result" "APPROVED" "Review" "$task"; then
                retries=$((retries + 1))
                if (( retries > MAX_RETRIES )); then escalate "$task" "Review" "$((retries))"; return 1; fi
                warn "Repair loop retry $retries/$MAX_RETRIES for $task"
                continue
            fi

            break
        done

        pass "Task $task DONE"
        state=$(finish_task "$state" "$task")
        save_state "$state"
        rm -f "$FEEDBACK_FILE"
    done

    pass "All PRD tasks and planned phases completed."
}

main "$@"
