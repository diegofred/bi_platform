# Tasks

## 1. Confirm dialog completes destructive actions (BUG-1, Critical)

- [x] 1.1 In `app/views/layouts/_confirm_dialog.html.erb`, wrap the Cancel/Confirm buttons in `<form method="dialog">` so native dialog submission sets `returnValue` and closes the dialog; verify the rendered dialog has `button.form` non-null and `Turbo.config.forms.confirm` (`app/javascript/controllers/application.js`) needs no change
- [x] 1.2 Add a system spec exercising the confirm path: activate a destructive action (e.g. delete a disposable dataset), click Confirm, and assert the record is destroyed, the row/page updates, and the toast appears; assert Cancel and Escape submit nothing and the record survives — verify with `bundle exec rspec spec/system` (new spec green, existing suite green)

## 2. Add-member form posts nested params (BUG-2, Critical)

- [x] 2.1 In `app/views/memberships/index.html.erb`, change the Add-member form to `form_with scope: :membership, url: memberships_path` so fields submit as `membership[email_address]` / `membership[role]`; verify the rendered input names in the page source and that `MembershipsController#membership_params` is unchanged
- [x] 2.2 Add request specs for `POST /memberships` as owner: unknown email → user created + invited membership + Turbo Stream row append and toast; existing email → active membership; duplicate/invalid → validation message and no appended row — verify with `bundle exec rspec spec/requests/memberships` green
- [x] 2.3 Cover tenant isolation in the same specs: a non-member POSTing/GETing another organization's membership gets 404 — verify the negative assertions pass

## 3. Last-owner protection (BUG-3, High)

- [x] 3.1 In `app/models/membership.rb`, add validation that refuses changing an active owner's role/status away from owner, or destroying an active owner, when no other active owner exists in the organization, with the stable message "the organization must keep at least one active owner"; verify a unit spec asserts refusal for demote and destroy, and success for transfer-then-demote (grant owner to another member first)
- [x] 3.2 Add request specs: owner demoting themselves as the sole owner via `PATCH /memberships/:id` is rejected with the stable message (UI shows it via the existing alert path) and the membership stays owner; repeat for `DELETE /memberships/:id` — verify `bundle exec rspec spec/requests/memberships` green
- [x] 3.3 Check seeds/fixtures for any flow that demotes or removes a sole owner and update if found; verify `bin/rails db:seed` still runs idempotently

## 4. Widget removal keeps the dashboard saveable (BUG-4, Medium)

- [x] 4.1 In `DashboardsController#build_filters_configuration` (with the submitted `dashboard_widgets_attributes` available), drop mapping entries whose widget id is submitted with `_destroy=1` (string-compare ids); verify a unit/request spec where removing a mapped widget saves successfully, the filter keeps the other widgets' mappings, and the derived layout reflects the remaining widgets
- [x] 4.2 Add request specs for the edge cases: removing the only mapped widget leaves the filter with an empty mapping set and the save succeeds; removing an unmapped widget behaves as before; a mapping referencing a widget destroyed in a previous request is still rejected by the existing validation — verify `bundle exec rspec spec/requests/dashboards` green

## 5. No-organization onboarding (BUG-5, Medium)

- [x] 5.1 In the `Authentication` concern's `after_authentication_url`, return `new_organization_path` when the just-authenticated user has no active membership (regardless of the stored return URL); verify a request/system spec: register a new user after visiting a protected page → lands on the organization-creation surface, not a policy denial
- [x] 5.2 In `home#show`/`app/views/home/show.html.erb`, render a visible "Create an organization" call-to-action when `Current.organization` is nil; verify a system spec: a signed-in no-org user opening `/` sees the action, clicks it, creates an organization, and the overview shows the new org name with role-gated cards
- [x] 5.3 Verify users with memberships are unaffected: sign in as the seeded owner → destination and overview identical to current behavior — verify with the existing auth specs plus one new assertion

## 6. Zero-selected-tables sync guard (observation fix)

- [x] 6.1 In `SyncJobsController#create`, resolve the effective table set (explicit `data_table_ids` ∩ the source's selected tables, tenant-scoped) before enqueueing; when empty, redirect back with the alert "No tables are selected for ingestion — select tables from the source's tables page." and create no job; verify a request spec asserts no `SyncJob` row is created and the alert text is rendered
- [x] 6.2 Verify the happy paths are unchanged: sync with selected tables (source-page button) and per-table Sync (explicit ids) still enqueue exactly the qualifying tables and toast "Sync started…" — verify with existing sync request specs plus new assertions

## 7. Integration verification

- [x] 7.1 Run the full suite `bundle exec rspec` and confirm green (no previously passing spec regressed)
- [x] 7.2 Re-run the QA confirm matrix manually against `localhost:3000` (web + Sidekiq up): accept-delete on a disposable record, cancel and Escape on a keeper, across data source, dataset, report, dashboard, and member removal; confirm each Confirm submits and each Cancel/Escape aborts
- [x] 7.3 Re-run the affected QA flows from `qa/QA_PLAN.md` (FLOW-018 zero-table sync, FLOW-035 mapped-widget removal, FLOW-039 add member, FLOW-040 last-owner, FLOW-003/006 onboarding) and append the results to `qa/QA_REPORT.md`

## Workflow follow-up

- Archive the change with the OpenSpec archive workflow after implementation and verification are complete.
- Update `docs/report-charts-manual.md` only if any user-facing copy changed in a way the manual describes (not expected).
