# Evidence report — why `data_sources/:id/data_tables` was missed by the UX redesign

**Slug:** adhoc / ux-gap-table-selection
**Date:** 2026-12-28
**App URL:** http://localhost:3000 (local services, seeded dev data)
**Identities used:** Owner (`owner@bi.local`, "Dev Organization")
**Data:** pre-existing seeded sample data (SD-02/SD-03: "Sample Sales CSV", source id 9)
**Read-only run:** no destructive interactions; no code changed by this evaluation.

## Question

Why was the table-selection screen (`/data_sources/9/data_tables`, D-06's
"Browse tables and select for ingestion") not restyled by the application UX
redesign (archived change `2026-12-27-redesign-application-ux`, commit
`8d519f1`), when every other surface was?

## Root cause (three gates all missed it)

1. **The task was checked without its substance.** Redesign task 4.2 says
   "Migrate data source **and data table** views to the shared vocabulary"
   and is marked `[x]`. But the commit's diff for
   `app/views/data_tables/index.html.erb` is exactly **2 deletions**: the two
   inline flash divs removed by the global toast migration (task 3.3's
   `grep -r "tag.div(flash" app/views` sweep). No Tailwind classes, no shared
   partials, no badges ever reached this file. Its sibling second-level page,
   `sync_configurations/edit.html.erb` (reached from this screen's
   "Configure" link), got a 106-line restyle in the same commit — so the
   omission is specific to this one view, not a section that was skipped.

2. **The task's verification couldn't catch it.** Task 4.2's verify condition
   was "make the 4.1 specs pass". The 4.1 spec (`spec/system/data_sources_ui_spec.rb`)
   asserts styling only on the data source **index and show** pages; for the
   data-tables screen it asserts just that the link
   "Browse tables and select for ingestion" exists on the show page. Nothing
   asserts the data-tables page itself renders the shared vocabulary, so a
   bare page passes.

3. **The evidence run's surface enumeration skipped the screen.** The
   evidence report's per-surface table (17 surfaces) covers data sources
   index, datasets, reports, dashboards, members, sync history, confirm
   dialog, side panel… but has **no row for the table-selection screen**.
   The screen is a second-level page reachable only through a link inside the
   "Discovered tables" card of the source show page — not a sidebar
   destination — and the enumeration walked the top-level destinations. With
   no screenshot, nothing flagged the raw page, and the change was archived
   as `PASS WITH NOTES`.

## Live evaluation of the current screen (owner, 1280×800)

Evidence: `ux-gap__table-selection__owner__1280x800__20261228-2140.png`
(contrast: `ux-gap__data-source-show__owner__1280x800__20261228-2141.png`).
Console on the page: 0 errors, 0 warnings.

| ID | Severity | Finding (domain terms) |
|---|---|---|
| G-1 | **Major** | The screen renders with none of the shared vocabulary: bare `<h1>`, raw `<table>` without the card/table shell, no page header with context action, no badges. Every sibling surface (source show, sync history, sync configuration edit) uses the redesigned components — an analyst moving from the source page into table selection visibly leaves the styled product. Contradicts archived spec section 4 ("data source and data table views … shared vocabulary"). |
| G-2 | **Major** | The "Selected for ingestion" state renders as raw text `yes`/`no` — un-humanized enum-style values where the redesign's badge mapping (text + tone) is the established pattern (source show renders the same state as a "Selected" badge). |
| G-3 | **Major** | The `Columns` cell dumps the full column metadata as one comma-joined string (`order_id (integer), order_date (date), …`), producing a very tall row and no truncation/tooltip treatment — exactly the "truncated value" case the redesign's tooltip pattern (task 10) was built for and applied everywhere else. |
| G-4 | **Minor** | Inline `style="color:red"` error rendering (discovery error, per-row validation errors) instead of the inline form-error markup and toast/live-region patterns migrated in tasks 3.1/9.2. |
| G-5 | **Minor** | The per-row inline form (display name + checkbox + Save) is unstyled and cramped inside a table cell; the styled surfaces give forms the shared field markup with visible focus states. Keyboard reachability itself is intact (native controls), so this is presentation, not an a11y blocker. |
| G-6 | **Observation** | The empty state ("No tables discovered yet.") is a bare paragraph; the redesign's empty-state component (next-action panel) is used on reports/dashboards/datasets. |

No tenant-isolation, credential, or authorization findings on this screen:
the table shown belongs to the resolved organization, no secret material is
rendered, and the role-gated controls (Configure/Sync) are policy-gated.

## Verdict

**FAIL (for this screen within the redesign's own scope).** The redesign
claimed (task 4.2, checked) and its spec delta covers data-table views, but
the screen was never migrated, its styling was untested, and the evidence
enumeration never captured it — three independent gates each had a hole, and
the holes lined up. The fix is a single-surface migration to the existing
shared vocabulary (page header, card/table shell, badge mapping for
selected/strategy states, truncated column metadata with tooltip, inline
error markup, empty-state component) plus one styling assertion in
`data_sources_ui_spec.rb` (or a dedicated `data_table_selection_ui_spec.rb`)
and a captured screenshot so the gap cannot recur.

## Resolution (2026-12-28)

The fix was applied and re-evaluated:

- `app/views/data_tables/index.html.erb` migrated to the shared vocabulary:
  page header with context + back action, styled danger alert for the
  discovery error, the shared table shell, mono table names, the inline
  row form with the shared input/button treatment (unique per-row ids
  preserved: `display_name_<id>`, `selected_<id>`), `Selected`/`Not
  selected` badges (text + tone) replacing `yes`/`no`, the column detail as
  an "N columns" trigger with the accessible popover (tooltip pattern),
  strategy + Configure + Sync in the shared action row, inline error text,
  and the empty-state component with the role-gated next action.
- The missing gate closed: `spec/system/data_sources_ui_spec.rb` now
  asserts the screen's shared vocabulary (header, mono cell, badge, no bare
  yes/no, column-count trigger + popover content) and the styled empty
  state.
- Re-evaluation: `ux-gap__table-selection-fixed__owner__1280x800__20261228-2145.png`
  — the screen now matches the design system; the popover opens and shows
  the full column list (verified in the live browser); console clean.
- Validation: focused specs (`data_sources_ui_spec`,
  `data_table_selection_spec`, `data_table_sync_configuration_spec`,
  `tooltips_spec`, `mvp_acceptance_spec`) → 14 examples, 0 failures; full
  suite → 1496 examples, 28 failures, **all 28 the known environmental
  MySQL-service-down set** (local MySQL stopped since the 2026-12-24 run;
  unrelated to this change — a view and a spec file only); rubocop full run
  → the same 9 pre-existing offenses, 0 new; brakeman/bundler-audit → no
  new findings.

**Verdict after resolution: PASS** for this screen.

## Follow-up (2026-12-28): Export CSV had the same Turbo defect

Validating the sibling action found the identical bug class: the Export CSV
POST answered with `send_data` (200, `text/csv`, attachment), which Turbo
Drive's fetch also rejects and discards — no download, console error
`Form responses must redirect to another location`, page unchanged. Same
blind spot: the rack_test specs have no Turbo layer.

Fix: the export form is marked `data: { turbo: false }` so the browser
submits it natively — the inline CSV downloads, and the large-export path
(first click queues + redirects with a notice, repeat click downloads)
keeps working since a native submission follows the redirect.

Live verification: clicking Export CSV downloads
`sales-by-region-and-category-table-2.csv` (header + 12 rows, coherent with
the run's 12 rows), console clean. Evidence:
`run-report-in-place__owner__1280x800__20261228-2150.png` (the run surface)
and the downloaded file asserted in the session. Focused export/run specs
(64 examples) and the full suite (1497 examples) stay green apart from the
known environmental MySQL-service-down set.

## Why it happened (process note)

The screen is the only content page that is neither a sidebar destination nor
a form opened from one — it hangs off a link inside a card. Surface
enumerations that walk the navigation tree will systematically miss pages of
this shape; the enumeration for a UI pass should be generated from the route
list (`rails routes`), not from the nav.
