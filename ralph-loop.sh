#!/bin/bash
set -e

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <iterations>"
  exit 1
fi

if ! [[ "$1" =~ ^[0-9]+$ ]] || [[ "$1" -lt 1 ]]; then
  echo "Iterations must be a positive integer"
  exit 1
fi

PROMISE_FILE="I_PROMISE_ALL_TASKS_IN_THE_PRD_ARE_DONE_I_AM_NOT_LYING_I_SWEAR"

mkdir -p .logs
rm -f "$PROMISE_FILE"

for ((i = 1; i <= $1; i++)); do
  export BASE_REF
  BASE_REF="$(git rev-parse HEAD)"

  codex --dangerously-bypass-approvals-and-sandbox exec <<'EOF' 2>&1 | tee -a ".logs/iterations.log"
BASE_REF is set in the environment to the git SHA at the start of this iteration. Use it as the compare base for $code-review.

1. Find the highest-priority task based on PRD.md and progress.txt, and implement it. ONLY WORK ON A SINGLE TASK.
2. Run your tests and type checks (and fix any issues caused by your change).
3. Update PRD.md with what was done (only the parts affected).
4. Append your progress to progress.txt.
5. Update AGENTS.md with only durable, high-signal notes you learned while doing this work that would help the next agent (build/test tooling, setup quirks, commands, repo conventions). Keep it short (prefer bullets, include exact commands) and do not restate PRD content. If you learned nothing new, leave AGENTS.md unchanged.
6. Use the $code-simplifier skill on your diff to improve clarity without changing behavior.
7. Use the $code-review skill against BASE_REF, address the feedback (prioritize blockers/high-signal), then re-run relevant tests/type checks.
8. ONLY THEN commit your changes.

REMEMBER, ONLY WORK ON A SINGLE TASK.

If the PRD is complete, and there are NO tasks left, then and only then touch a file named I_PROMISE_ALL_TASKS_IN_THE_PRD_ARE_DONE_I_AM_NOT_LYING_I_SWEAR. Otherwise respond with a brief summary of changes/progress.
EOF

  if [[ -f "$PROMISE_FILE" ]]; then
    echo "PRD complete after $i iterations."
    exit 0
  fi
done

echo "PRD not complete after $1 iterations."
exit 1
