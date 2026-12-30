# Evidence Report — fix-qa-report-findings

- **Change:** `fix-qa-report-findings` (BUG-1..5 + zero-table sync guard)
- **Date:** 2026-12-30 · **App:** http://localhost:3000 (local dev, PostgreSQL + Redis + Sidekiq up)
- **Identities used:** Owner (`owner@bi.local`, Dev Organization), Viewer (`viewer@bi.local`, same org), Other-org owner (`other@bi.local`, Other Organization)
- **Data:** pre-existing seeded demo data (SD-02 sales CSV pipeline) + QA-session artifacts; local connector fixture available but not needed for this change's surfaces. No external systems touched.
- **Method:** Playwright MCP at 1280×800; DOM-level assertions (not CSS-hidden checks); console monitored across all surfaces.

## Per-surface evidence

### Home / Overview — Owner
- Screenshot: `qa-fix__members__owner__1280x800__20261230-2023.png` (members), dashboard read below.
- Checks: role-gated cards render for Owner; current organization visible; no console errors.
- Findings: none.

### Members — Owner (BUG-2/BUG-3 surfaces)
- Checks: Add-member form submits nested `membership[...]` params (verified in DOM input names); row appends in place with toast; last-owner demotion refused with the stable message "the organization must keep at least one active owner" (alert captured; membership verified unchanged in DB); member removal confirm → row removed in place + toast "Member removed."
- Findings: none. (The confirm dialog now completes the action — BUG-1 fix verified on this surface too.)

### Dashboard read mode — Owner
- Screenshot: `qa-fix__dashboard-read__owner__1280x800__20261230-2023.png`
- Checks: 3 ECharts canvases render; KPI widget shows 480,037.74 (all-region total, matching the report's data); no credential material anywhere in the DOM (`secretLeak: false`); global filter form present.
- Findings: none.

### Report show — Viewer
- Screenshot: `qa-fix__report-show__viewer__1280x800__20261230-2024.png`
- Checks (DOM absence, not CSS): `Run report` button absent, `Export CSV` absent, Edit link absent, Delete button absent. Home for Viewer: no Members link, no "New data source" link.
- Findings: none — role gating is server-enforced (request specs) and the DOM carries no gated controls.

### Dashboards index — Other-organization identity
- Screenshot: `qa-fix__dashboards-index__other-org__1280x800__20261230-2024.png`
- Checks: list scoped to Other Organization (proper empty state "No dashboards yet"); zero leakage of Dev Organization records (`Sales overview` absent); direct URL `/dashboards/1` (Dev Org record) → **404** (tenant-scoped lookup, record untouched).
- Findings: none.

### Console (all surfaces, whole session)
- 7 resource-load errors, **all accounted for**: 3× 422 (deliberate negative-case validations), 2× 400 (the pre-fix BUG-2 reproductions), 1× 500 (the newly-discovered pre-existing data-source-delete FK defect, below), 1× 404 (deliberate cross-tenant probe). **Zero JavaScript/Stimulus errors; no secrets or tokens in any console output.**

## Findings table

| ID | Surface | Identity | Severity | Evidence | Why it is wrong (domain) | Contradicts |
|---|---|---|---|---|---|---|
| NEW-1 | Data source delete | Owner | **Major** | `PG::ForeignKeyViolation … ingestion_batches … Key (id)=(9)` → 500 page (console: `500 @ /data_sources/12`) | Deleting a source with ingestion history destroys the record's operational history path with an unhandled 500 instead of a domain-honest refusal or a defined cascade; an org owner deleting a connected source must never see a raw framework error | Handoff §1.4 (safe failure surfaces); plan §21.1 (ingestion history is an audited lifecycle) |
| OBS-1 | Sync history | Owner | Observation | Job 15/16 rows show `Failed` with "unknown table" after a same-source re-upload with a different file name | CSV adapter couples discovered tables to the current uploaded file; old tables become un-syncable. Honest (error surfaced safely) but surprising in a demo | — |
| OBS-2 | Demo data | Owner | Observation | Seeded demo report "Diego" (kpi) was deleted during confirm-matrix verification | Not a defect; note for the demo script (recreate or ignore) | — |

NEW-1 **predates this change** (the API path always had it; it became reachable in the UI only because BUG-1 previously made the button dead). It is outside the change's declared scope and needs a product decision on ingestion-history cascade semantics.

## Verdict

**PASS WITH NOTES.** Every fix behaves as specified under all three identities: the confirm dialog completes and aborts correctly, member management works end-to-end with last-owner protection, dashboard saves survive mapped-widget removal, no-org users are guided into the product, and the sync trigger refuses empty selections without false feedback. Tenant isolation and role gating hold at the DOM and server level; no secrets appear anywhere. The single Major finding (NEW-1) is a pre-existing defect outside this change's scope, surfaced by the fixes working, and should be resolved (or the demo script steered around it) before archiving.
