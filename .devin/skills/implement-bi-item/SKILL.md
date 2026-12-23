---
name: implement-bi-item
description: Implement exactly one item from the BI platform implementation-items handoff per run — backend slices with behavior-preserving gates, UI slices with observable-state validation, evidence recording, and one local commit.
argument-hint: "[ITEM-ID(s)] or 'next'"
triggers:
  - user
  - model
---

Implement one item from `/home/diego/labs/bi-platform/implementation-items.md`
(the handoff) per run, against the authoritative spec
`/home/diego/labs/bi-platform/bi_platform_rails_plan.md`. The handoff's §3–6
item blocks are the binding contract for each item; §7 is the build order;
§1 is scope and guardrails. Where the handoff records a decision default
(I-03, I-07, I-08, S-04, H-02, H-03, H-05), that recorded default is
authoritative for batch runs — follow it, do not re-open the decision; if
implementation proves the default unworkable, stop and report instead of
deviating silently.

## 1. Establish the run contract

- Read the handoff (at minimum §1, the selected item's block in §3–6, and §7),
  the plan sections the item cites, and any `AGENTS.md` instructions.
- Verify the environment before editing:
  - the repository is a git repo with a clean working tree (if not, stop and
    report — never absorb unrelated changes);
  - the runtime is local services, not Docker (owner decision recorded in
    handoff §1.4): PostgreSQL must accept connections (`pg_isready`) and Redis
    must answer (`redis-cli ping`) before any item that touches the database,
    jobs, or cache. Items D-04 and any MySQL-path validation additionally
    require the local MySQL service to be reachable. If a required local
    service is down, stop and report; do not start containers and do not
    silently downgrade integration tests to stubs.
- Record: item ID, allowed/excluded files, prerequisites, acceptance criteria,
  validation commands, evidence location, commit policy.

## 2. Pick the work

- Exactly one item per run. With an ID argument, use it; with `next` or no
  argument, take the first unchecked `- [ ]` line in handoff §7, skipping
  items already complete in code or blocked (H-06 is blocked until the
  staging-platform decision is resolved — skip it with the reason).
- Before starting, verify the item is not already implemented in code; if it
  is, mark it complete in the checklist (§5) and move to the next item.
- Honor dependency direction: never start an item whose prerequisites are not
  complete in code, regardless of checklist state.
- Batch sibling items only when the user explicitly requests it, and state the
  combined scope before editing.

## 3. Classify the item and apply its contract style

| Item IDs | Style | Contract source |
|---|---|---|
| F-01..F-03, T-01..T-04, D-01..D-04, D-07, I-01..I-05, I-08, I-09, S-01..S-04, Q-01..Q-05, H-01..H-03, H-05 | Backend/domain | refactor rules (§3.1) |
| D-05, D-06, I-06, I-07, I-10, S-05, R-01..R-08, Q-06, H-04, H-07 | Mixed or UI-facing | UI rules (§3.2) for the view/JS portion, backend rules for the rest |

### 3.1 Backend/domain slices (refactor-style gates)

- Preserve the contracts the plan fixes: connector contract (§8), operator
  allowlist (§11.3), aggregation set (§10.3), route conventions (§15), tenant
  resolution rules (§6.3). An item may introduce a new interface only when its
  own contract declares it; it must not alter interfaces, permissions, or
  behavior of previously completed items.
- Do not combine the item with refactoring, renaming, or cleanup outside its
  allowed-files list. No drive-by fixes.
- Pin existing behavior first: before changing a seam that prior items own,
  confirm focused tests exist for it; if they pass before and fail after your
  change, the change is a regression — fix it or stop.
- New dependencies only via `bundle add`, only if the item's contract lists the
  gem, with the justification recorded in the commit body.
- Report in the evidence entry: interface changes (expected: only those the
  item declares), permission/security changes (expected 0 unless the item is
  the one adding them), dependency changes (expected: only declared gems).

### 3.2 UI-facing slices (UI-migration-style rules)

- Framework constraints are hard: Rails views + Hotwire + Stimulus + Tailwind;
  no React, no SPA patterns, no chart logic in JavaScript (ECharts options come
  only from `Visualization::ChartDataBuilder`), no SQL input anywhere in the
  UI.
- Acceptance criteria are observable outcomes: rendered text and data, state
  transitions, navigation, validation and error behavior. Cover loading,
  empty, error, disabled, and (where applicable) focus states — an item is not
  done if only the happy path renders.
- Verify with code and system tests (Capybara), not screenshots alone.
  Screenshots may supplement but never replace assertions.
- Do not weaken or delete existing system tests to make an item pass.
- Every UI item's evidence entry includes numbered manual-check steps with
  preconditions, actions, and expected results, so a human can reproduce the
  acceptance criteria without reading the code.

### 3.3 All slices

- Tenant isolation is non-negotiable: every new tenant-owned resource applies
  the T-04 shared isolation example; every job re-resolves organization
  server-side; every endpoint authorizes via Pundit. If an item cannot satisfy
  this without violating its contract, stop and report.
- Security guardrails from handoff §1.4 apply to every item (encrypted
  secrets, parameterized SQL, allowlists, no secrets in logs/responses).
- Stop and report rather than guessing when requirements conflict, a
  prerequisite is missing, or implementation would alter a prohibited contract.

## 4. Validate

Run in this order unless the item's contract defines a better minimum:

1. Focused tests for the touched area (`bundle exec rspec spec/<area>`).
2. The full suite (`bundle exec rspec`).
3. Lint and security gates: `bundle exec rubocop`, `bundle exec brakeman`,
   `bundle exec bundler-audit`.
4. Migrations: `bin/rails db:migrate` (and `db:rollback` then re-migrate for
   new migrations).
5. System/browser checks for UI-facing items (`bundle exec rspec
   spec/system`); manual checks per the item's evidence steps.
6. Diff review: changed files must be within the item's allowed-files list;
   list any deviation with a reason.

Separate pre-existing failures from failures introduced by the item. Compare
against the last commit (the previous item's green state) as the baseline.
Record exact commands, exit codes, and test counts in the evidence entry.

## 5. Record progress

- Toggle exactly one checklist line in handoff §7 from `- [ ]` to `- [x]` —
  the batch runner verifies exactly one checked line per session. Never check
  an item whose acceptance criteria are not met.
- Append an evidence entry to `docs/evidence.md` (create it on first use) with
  the item's ID and:
  - one-line description of what was implemented;
  - changed files and responsibility;
  - deviations from the contract and reasons;
  - validation commands with exit codes and test counts;
  - manual-check steps for UI items;
  - open items and follow-ups.
- Never create, comment in, or transition external tracking systems.

## 6. Commit and hand off

- Make exactly one local commit for the item. Stage only the item's allowed
  files plus the two progress artifacts (handoff checklist, evidence file).
  Commit message:

  ```
  ITEM-ID — Short title

  <one or two sentences: what and why>

  Refs: implementation-items.md §7
  ```

- Never push, never change branches, never rewrite history.
- Hand off with: selected item and final scope; changed files and key
  decisions; validation results; evidence paths; open items or blockers;
  manual-check steps; skipped items and reasons; the next item in §7 order.
