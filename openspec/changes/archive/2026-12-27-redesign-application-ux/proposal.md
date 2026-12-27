# Proposal

## Why

Every MVP epic is complete (F-01..H-07), but the presentation layer is still bare Rails scaffold: the default layout has no navigation shell, `app/assets/stylesheets/application.css` is the untouched 10-line default manifest (no Tailwind pipeline exists, despite the plan's own UI constraint "Rails views + Hotwire + Stimulus + Tailwind"), tables and definition dumps render as unstyled HTML and `<pre>` JSON, flash messages are inline `style="color:red"` divs copy-pasted across 16 views, Turbo is unused (no frames or streams anywhere), and there are no loading, empty, or error states beyond plain paragraphs. For a self-service BI product positioned against Power BI and Metabase, the UI is the product — now that the feature set is stable and seeded demo data (SD-02) exists for realistic verification, this is the moment to build the presentation layer properly instead of accumulating ad-hoc styling per screen.

## What Changes

- **Styling foundation**: add the `tailwindcss-rails` gem (Tailwind v4, standalone CLI — no Node toolchain, Propshaft and importmap untouched). Design tokens live CSS-first in `@theme`: light content theme with a dark application shell, spacing/density scale, focus-ring and motion tokens aligned with a WCAG 2.2 AA floor. The system font stack is retained (no webfont download).
- **Application shell**: replace the bare `<body><%= yield %></body>` layout with a persistent shell — fixed dark sidebar with grouped navigation (Overview; Data — Data sources, Data tables, Syncs; Modeling — Datasets; Insights — Reports, Dashboards; Members), active-section highlighting, current-user account menu with sign-out, and a mobile drawer/top-bar variant. Public pages (sign-in, registration, password reset/edit) move to a centered auth layout with the same visual language. Skip link and landmark structure included from day one.
- **Component vocabulary**: status badges (connection status, sync/batch status, dataset/report status, visibility, membership role), page headers with primary actions, summary cards, button hierarchy, styled forms with inline validation and visible focus, data tables (sticky headers, row hover, responsive collapse), empty states with next actions, and toast-style flash feedback replacing the 16 copy-pasted inline flash divs.
- **BI-specific data presentation**: query/report/dashboard definition `<pre>` dumps become readable definition panels (structured field lists, not raw JSON); dataset preview, schema browsing, and results tables get the shared table treatment; chart surfaces (report visualization, dashboard widgets) get consistent card framing with loading skeletons and designed empty/error states — the `chart_controller` no-JS fallback and the `Visualization::ChartDataBuilder` option contract are preserved unchanged.
- **Async interaction (Turbo pass)**:
  - Dataset detail sections (Dimensions, Metrics, Relationships, Preview, Validation) switch via Turbo Frames with loading/skeleton states instead of one long stacked page.
  - Sync/batch status surfaces refresh via Turbo Streams instead of manual reload.
  - Forms submit through Turbo with inline validation errors; successful creates/updates stream updates in place where a list is on screen.
  - Destructive actions (delete dashboard/report/dataset/data source, remove member) use accessible confirm dialogs.
  - Detail content (e.g., a report's definition, a batch's counters) opens in an accessible side panel where a full page adds no value.
- **Tooltips**: accessible tooltips for icon-only actions and truncated/status values; never the sole carrier of meaning.
- **Cleanup**: delete the unused `hello_controller.js` stub.
- **Docs**: update `README.md` (Tailwind build step) and record the UI evidence per the project convention; end-user-facing manual sections (SD-09/SD-10) can embed the new UI when they land.

## Capabilities

### New Capabilities

- `application-ui-experience`: the durable boundary for the main application's presentation layer — application shell and navigation, visual language and component vocabulary, accessibility (keyboard, focus, reduced motion, tooltips), responsive behavior, async interaction patterns (Turbo Frames/Streams, inline validation, side panels, toasts, confirms), and BI data-display presentation. (The project has no existing specs; this change creates the first one rather than duplicating a near-identical capability from another project.)

### Modified Capabilities

<!-- None: openspec/specs/ is empty; application-ui-experience is introduced new. -->

## Impact

- **Layers**: presentation only — `app/views/**`, `app/layouts`, `app/assets/stylesheets`, `app/assets/tailwind`, `app/javascript`, plus small controller adjustments to serve Turbo Frame/stream responses for sectioned content and form flows. Models, services, jobs, policies, and the query/ingestion engines are untouched.
- **Completed items whose contracts this change touches** (presentation surfaces only — none are altered): D-05/D-06 (data source status and schema/table selection UI), I-10 (sync operations UI), S-05 (modeling UI + preview/validate), R-02 (report builder UI), R-03/R-04 (chart layer — `chart_controller` keeps consuming `ChartDataBuilder` option JSON; no new chart types), R-06/R-07 (dashboard builder, read mode, global filters), T-03 (member management UI). All routes (§15 conventions), params, Pundit authorization, tenant scoping, and server-side behaviors are preserved; only markup, styles, and response formats for frame/stream requests are added.
- **Affected users**: all signed-in roles (owner, admin, analyst, viewer) on every screen; anonymous visitors on sign-in/registration/password pages (re-skinned, same behavior). Role-gated actions remain hidden in the UI and denied server-side (T-03 AC 3 unchanged).
- **Consumers outside the web UI**: none — no API or endpoint contract changes; the redesign is view-layer only. Q-06 endpoints used by the report builder's live preview are consumed as today.
- **Dependencies**: adds `tailwindcss-rails` (bundles the Tailwind standalone executable per platform); removes nothing. Importmap, Hotwire, Propshaft, and ECharts (vendored `echarts.min.js`) stay; no new JavaScript framework.
- **Out of scope**: any `/api` or route contract change; changes to the connector contract (§8), operator allowlist (§11.3), aggregation set (§10.3), or `ChartDataBuilder` output; new visualization types; dark mode toggle (tokens make it cheap later, not now); ViewComponent or any component framework; i18n; PWA manifest activation; SD-03..SD-10 demo-data/manual items (they follow their own build order and will capture the new UI in their evidence).
- **Rollback plan**: application axis — the change is additive and reversible: revert the view/layout/CSS/JS commits and remove the gem from the Gemfile (`bundle install`) to restore the current scaffold UI from git history. Data axis — none: no migrations, no seeds changes, no data changes; routes, authorization, and tenant boundaries are preserved, so no contract rollback is needed.
