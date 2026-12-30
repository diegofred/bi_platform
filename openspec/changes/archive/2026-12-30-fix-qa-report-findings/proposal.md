# Proposal: fix-qa-report-findings

## Why

The 2026-12-30 QA execution of `qa/QA_PLAN.md` (`qa/QA_REPORT.md`) found 5 defects, two of them
Critical demo blockers: the shared destructive-action confirm dialog never confirms (every
Delete/Remove button in the app is inert), and the Add-member form always fails with 400 because
its field names don't match the controller's strong params. Three further defects (last-owner
demotion, widget removal breaking dashboard save, new-user onboarding dead end) plus one
misleading empty-sync behavior undermine trust in the MVP's core flows.

## What Changes

- Fix the shared Turbo confirm dialog (`Turbo.config.forms.confirm` +
  `layouts/_confirm_dialog.html.erb`) so that clicking **Confirm** closes the dialog, resolves the
  promise as confirmed, and the pending destructive request is actually submitted. Cancel and
  Escape keep aborting the action.
- Fix the Add-member form (`memberships/index.html.erb`) so its fields post nested
  `membership[email_address]` / `membership[role]` params that `MembershipsController#membership_params`
  requires; the Turbo Stream append + toast path works again.
- Add a last-owner protection: the final active owner of an organization cannot be demoted or
  removed; the attempt is rejected with a clear, stable message (UI and API).
- Fix dashboard widget removal so that removing a widget mapped by a global filter succeeds: the
  save drops the removed widget's filter mappings instead of failing validation with
  `filter "…" maps an unknown widget`.
- Fix post-signup onboarding: a new user with no organization lands on a surface that offers
  creating (or joining) an organization instead of a Pundit denial loop that dumps them back on
  the registration form with "You are not allowed to perform this action."
- Guard the sync trigger: syncing a source with zero selected tables presents a clear message and
  does not enqueue a job that ends as an unexplained `Cancelled` row (the toast no longer says
  "Sync started" when nothing will be synced).

**Out of scope:** CSV uploaded-file lifecycle redesign (token expiry, orphaned tables after
re-upload with a different name), the two-click large-CSV-export UX, typed CSV ingestion/staging
rejection, the no-JavaScript full pass, performance work, and any change to routes, permissions,
connector contracts, the operator/aggregation allowlists, or tenant-resolution rules.

## Capabilities

### New Capabilities
- `member-management`: member invitation and role management behavior — the Add-member form
  contract (nested params, Turbo Stream row append + toast) and last-owner protection for role
  changes and member removal.
- `dashboard-composition`: dashboard builder save behavior — widget removal interacts correctly
  with global-filter mappings (mappings of destroyed widgets are dropped, not rejected).
- `user-onboarding`: the signed-in user with no organization is guided to create an organization
  instead of being denied by policy on stale return URLs.
- `data-source-operations`: sync trigger validation — a sync request scoped to zero selected
  tables is refused with actionable feedback rather than enqueueing a doomed job.

### Modified Capabilities
- `application-ui-experience`: the destructive-action confirmation requirement is tightened —
  confirming the dialog MUST complete the pending action (dialog closes and the request is
  submitted), and management forms MUST submit parameter names their controllers require (the
  Add-member 400). No other requirement of that spec changes.

## Impact

- **Code:** `app/javascript/controllers/application.js` and `app/views/layouts/_confirm_dialog.html.erb`
  (BUG-1); `app/views/memberships/index.html.erb` + `app/controllers/memberships_controller.rb`
  (BUG-2, BUG-3); `app/models/membership.rb` or `MembershipPolicy` (BUG-3 guard);
  `app/models/dashboard.rb` / `app/controllers/dashboards_controller.rb` (BUG-4);
  `app/controllers/registrations_controller.rb`, `app/controllers/home_controller.rb`,
  `app/views/home/show.html.erb` or a new onboarding redirect (BUG-5);
  `app/controllers/sync_jobs_controller.rb` / `app/views/data_sources/show.html.erb` /
  `app/views/data_tables/index.html.erb` (zero-table sync guard).
- **Tests:** `spec/requests`/`spec/system` for memberships, dashboards, registrations/onboarding,
  sync trigger; `spec/javascript` or system specs for the confirm dialog.
- **Contracts touched (none altered):** T-03 (member management — behavior completed, not
  changed), R-06/R-07 (dashboard builder/filters — save semantics completed), F-03 (post-auth
  destination — completed for the no-org case), I-10 (sync operations — trigger validation added,
  route and job contract unchanged). All previously completed items keep their interfaces,
  permissions and behavior; every fix is defect-compliance with the plan's existing contracts.
- **Rollback:** application axis — each fix is an independent small commit; revert the commit(s)
  to restore prior behavior (the confirm-dialog and Add-member fixes restore intended behavior, so
  rollback only matters if a fix regresses something else). Data axis — no migrations and no data
  transformation are involved; the last-owner guard and mapping-drop change no stored data. A
  rollback of the onboarding redirect is a pure controller/view revert. No backup/restore
  procedure is triggered by this change.
