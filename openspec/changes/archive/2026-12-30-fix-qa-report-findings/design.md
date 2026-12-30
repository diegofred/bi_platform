# Design

## Context

The QA run (`qa/QA_REPORT.md`) produced five defects with known root causes; each was reproduced
with server logs and DB evidence, so the design below starts from verified causes, not hypotheses.
Constraints that shape the approach: Rails 8 modular monolith with Hotwire/Stimulus (no SPA
patterns), Pundit authorization on every endpoint, tenant resolution only server-side, and the
plan's fixed contracts (routes §15, connector §8, operator §11.3) must not change. No schema
migrations are needed for any fix.

## Goals / Non-Goals

**Goals:**
- Make every rendered control do what it visibly promises (confirm completes; Add-member submits).
- Protect the organization from owner lockout at the model layer, so UI, API and console paths are
  all covered.
- Keep dashboard saves valid when widgets are removed; keep filter declarations consistent with
  surviving widgets.
- Give a no-organization user a working path into the product.
- Stop reporting "sync started" when nothing can be synced.

**Non-Goals:**
- Redesigning the CSV uploaded-file lifecycle, the large-export two-click UX, or CSV typing.
- Changing any route, permission boundary, or the confirm dialog's visual design.
- A full no-JavaScript regression pass (separate concern).

## Decisions

1. **Confirm dialog: native `<form method="dialog">` semantics** (BUG-1).
   Wrap the dialog's Cancel/Confirm buttons in `<form method="dialog">` inside the `<dialog>`.
   Native behavior then sets `dialog.returnValue` to the submitted button's value and closes the
   dialog, which is exactly what `Turbo.config.forms.confirm`
   (`app/javascript/controllers/application.js`) already awaits — no JavaScript change required.
   *Alternative considered:* a Stimulus click handler calling `dialog.close(value)` — rejected as
   more moving parts for the same result; the native form also keeps the buttons keyboard-operable
   and the Escape path untouched.

2. **Add-member form: declare the scope explicitly** (BUG-2).
   In `app/views/memberships/index.html.erb`, build the form with `form_with scope: :membership,
   url: memberships_path` (and the same for the per-row role form if needed) so fields post as
   `membership[email_address]` / `membership[role]`. The controller's
   `params.require(:membership)` then works unchanged — the fix stays in the view and the
   controller's contract is untouched. *Alternative:* loosen the controller to accept top-level
   params — rejected: it weakens the strong-params contract for every caller.

3. **Last-owner guard: model-level validation on Membership** (BUG-3).
   Add to `app/models/membership.rb`: on update, if the role changes away from `owner` (or status
   changes away from active) for an active owner, and no *other* active owner exists in the
   organization, add a validation error ("the organization must keep at least one active owner");
   on destroy, the same check via a `before_destroy` validation. This covers UI, API and console
   paths with one rule and one stable message. *Alternative:* Pundit/controller check — rejected:
   bypassable via the API path and duplicated in two controllers. Ownership transfer keeps working
   because granting owner to another member happens first, leaving ≥1 owner at every accepted
   state (matches the spec scenario).

4. **Widget removal: drop doomed mappings at save-assembly time** (BUG-4).
   In `DashboardsController#build_filters_configuration`, exclude mapping keys whose widget id is
   submitted with `_destroy=1` in the same request (the ids are already in
   `dashboard_params[:dashboard_widgets_attributes]`). The model's existing
   "maps an unknown widget" validation then passes without weakening: mappings for widgets that
   survive are still validated as before. A filter left with zero mappings persists as an empty
   mapping set (read mode already applies nothing when unmapped). *Alternative:* auto-removing
   filters with no surviving mappings — rejected: silently destroying a user's filter declaration
   is worse than an inert-but-visible filter; the spec keeps the filter with empty mappings.

5. **Onboarding: decide the destination in the authentication concern** (BUG-5).
   In `Authentication#after_authentication_url`, when the just-authenticated user has no active
   membership, return `new_organization_path` regardless of the stored return URL (the stale-URL
   trap). Additionally, `home#show` renders a visible "Create an organization" call-to-action when
   `Current.organization` is nil, so a user who lands on the overview is never in a dead end. The
   existing `organizations/new` page already grants the creator an owner membership and writes the
   tenant cookie. *Alternative:* a dedicated onboarding controller — rejected: the existing page
   plus a destination rule covers the behavior with no new routes.

6. **Zero-table sync guard: refuse before enqueueing** (observation fix).
   In `SyncJobsController#create`, resolve the effective table set first (explicit
   `data_table_ids` ∩ the source's selected tables, tenant-scoped); when it is empty, redirect
   back with an alert ("No tables are selected for ingestion — select tables from the source's
   tables page.") and enqueue nothing. The success toast then only ever appears when a job was
   actually created. *Alternative:* keep enqueueing and improve the Cancelled row's message —
   rejected: the spec requires no doomed job and no false "started" feedback.

## Risks / Trade-offs

- [Confirm-dialog change touches every destructive action] → Re-run the QA confirm matrix
  (accept on a disposable record, cancel on a keeper, Escape) across source/dataset/report/
  dashboard/member deletes as part of tasks.md.
- [Model-level last-owner guard could surprise legitimate flows] → The guard only fires when zero
  *other* active owners would remain; transfer-then-demote stays valid. Seeds and fixtures that
  demote sole owners must be updated if any exist.
- [Mapping-drop depends on matching submitted widget ids to mapping keys] → Both come from the
  same form submission; ids are strings in both places, so normalize with `to_s` before comparing.
  Widgets destroyed in a *previous* request already have their mappings rejected by the existing
  validation — unchanged behavior.
- [Onboarding redirect changes `after_authentication_url` for all users] → The branch only fires
  for users with zero active memberships; existing users with memberships keep the exact previous
  behavior (return URL or root).
- [Sync guard adds a rejection path to a previously always-enqueue action] → The alert copy must
  name the next step; verify both trigger surfaces (source page button, tables-page per-row Sync
  with explicit ids).

## Migration Plan

No database migrations; no data transformation. Deploy is a normal application-axis deploy of a
handful of small commits. Rollback: revert the offending commit(s); the only stateful effect of
any fix is membership rows that would have been created by Add-member (already creatable via the
API path) — no backfill needed. The backup/restore procedures in `docs/operations.md` are not
triggered by this change.

## Open Questions

None — every root cause was verified during the QA run; the remaining unknowns (exact view
markup, controller line numbers) are implementation details resolved by tasks.md inspection steps.
