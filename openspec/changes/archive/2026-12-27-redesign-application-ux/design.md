# Design

## Context

See proposal.md — Why. Current state relevant to implementation:

- Rails 8.1 with Propshaft + importmap; `turbo-rails` and `stimulus-rails` are installed but Turbo is unused (no `turbo_frame`/`turbo_stream` in any view or controller; only `sync_jobs/index.html.erb` mentions neither — grep confirms zero matches).
- `app/assets/stylesheets/application.css` is the untouched 10-line default manifest; there is no Tailwind pipeline, no tokens, no component CSS. Every view is scaffold-grade HTML.
- 16 views copy-paste `tag.div(flash[:alert], style: "color:red")` flash divs; there is no shared flash partial.
- `app/views/layouts/application.html.erb` is the bare default (`<body><%= yield %></body>`); no navigation, no landmarks, no skip link.
- Dataset `show` stacks five sections (dimensions, metrics, relationships, preview, validation) on one long page; preview renders via a `button_to` full round trip.
- Report builder (`reports/_form.html.erb`, 201 lines) deliberately works without JavaScript — every builder button is a plain form round trip, with `report_builder_controller.js` replacing round trips client-side and a live preview through the Q-06 endpoint. This no-JS contract must survive the redesign.
- `chart_controller.js` renders tables/KPIs as DOM and ECharts from the server-built option payload; the server-rendered markup inside the mount target is the no-JS fallback. ECharts options come only from `Visualization::ChartDataBuilder` (plan-fixed contract).
- Dashboard read mode positions widgets on the §13.2 grid (12 columns default); widget failures render their own safe state.
- Roles are `owner / admin / analyst / viewer` (Pundit-gated; UI hides unauthorized actions, server denies regardless — T-03 AC 3).
- System specs (11 files under `spec/system`, including `mvp_acceptance_spec.rb`) assert the current DOM.
- `db:seed` provides a realistic dev tenant (`owner@bi.local`); `hello_controller.js` is an unused stub.
- Quality gates: `bundle exec rubocop`, `brakeman`, `bundler-audit`; evidence recorded in `docs/evidence.md`; UI changes validated with system specs plus the `evidence-evaluator` skill per `openspec/config.yaml`.

## Goals / Non-Goals

**Goals**
- One styling pipeline (Tailwind v4, compiled locally, no Node) with design tokens in `@theme`.
- Sidebar shell + centered auth layout, mobile drawer, active-section state, account menu.
- Shared component vocabulary (badges, cards, buttons, tables, forms, empty states, toasts) enforced in one place.
- BI-specific presentation upgrades: structured definition panels, styled preview/results tables, chart cards with loading/empty/error states.
- Safe Turbo adoption: frames for dataset sections, in-place status updates for sync surfaces, inline form validation, confirm dialogs, side panels, toasts, tooltips.
- Preserve every route, param, form operation, authorization and tenant boundary; keep existing system specs passing (updated where the DOM changes).

**Non-Goals**
- Any `/api`, Q-06 endpoint, or route contract change; no changes to the connector contract (§8), operator allowlist (§11.3), aggregation set (§10.3), or `ChartDataBuilder` output.
- New visualization types; dark-mode toggle (tokens make it cheap later); i18n; PWA manifest activation.
- ViewComponent or any component framework; no new JavaScript framework; no Node toolchain.
- Changes to models, policies, jobs, seeds, or the SD-03..SD-10 items.

## Decisions

### D1. Tailwind v4 via `tailwindcss-rails` (standalone CLI, no Node)
The gem bundles the platform Tailwind executable; builds run with `bin/rails tailwindcss:build` (watch variant in dev). Propshaft serves the compiled stylesheet through the existing `stylesheet_link_tag :app`; importmap and CI shape are unaffected.
- *Alternative considered*: evolving hand-rolled vanilla CSS — rejected; the plan's own UI constraint names Tailwind, and ~30 views of unstyled HTML need a token system, not per-view CSS.

### D2. Tokens and theme: light content on a dark shell, CSS-first
`app/assets/tailwind/application.tailwind.css` defines `@theme` tokens: color scale (light surfaces for content, dark palette for the shell), typography (keep the system font stack — no webfont download), spacing/density scale, focus-ring token, and motion durations. Shell-vs-content theming uses semantic token names (`--color-shell-*`, `--color-surface-*`) rather than dark-mode variants. Status colors always pair with text labels (accessibility requirement).
- *Assumption recorded*: light content + dark shell follows the direction already chosen for the sibling project's UI redesign; a dark content theme can be added later purely with tokens.

### D3. Shell structure: layout partials + one Stimulus controller
`application.html.erb` becomes a thin shell: `layouts/_sidebar.html.erb` (brand, grouped nav: Overview; Data — Data sources, Data tables, Syncs; Modeling — Datasets; Insights — Reports, Dashboards; Members; account menu with sign-out), `layouts/_mobile_nav.html.erb` (drawer + top bar), `layouts/_toasts.html.erb`. A `NavigationHelper` computes the active section from `current_page?`. Public pages render through `layouts/auth.html.erb` (same tokens, centered card). The drawer and account menu share one `navigation_controller` (toggle, focus trap, escape-to-close, `aria-expanded`); a skip link and landmark structure are included from day one.
- *Alternative considered*: ViewComponent — rejected; the codebase convention is ERB partials + helpers.

### D4. Component vocabulary lives in partials plus a few helpers
Repeated patterns become small partials under `app/views/shared/ui/` (badge, page header, card, table shell, empty state, form field with errors, toast) plus helpers (`ui_badge`, `ui_button`, `ui_page_header`). A single status-badge mapping centralizes how connection, sync/batch, dataset, report, visibility, and role values are presented (text + tone). The 16 copy-pasted flash divs are replaced by the toast partial in one pass.

### D5. Turbo strategy per interaction type
- **Dataset detail sections**: each section becomes a `turbo_frame_tag` (`loading: "lazy"` for non-default sections, skeleton placeholder). Section links target the frame; a `section` param keeps driving controller behavior so deep links, back/forward, and shared URLs work unchanged. Controllers need only `respond_to` frame requests with the section partial; the preview `button_to` round trip is preserved inside its frame.
- **Sync/batch status**: the status surface renders inside a Turbo Frame; a small `auto_refresh_controller` reloads the frame on an interval only while an in-progress operation is present, and stops otherwise. No-JS path: the server-rendered frame content plus manual reload remains.
- **Forms**: `form_with` already submits via Turbo; the work is controller responses — invalid submissions re-render the form with inline error markup and `autofocus` on the first error; valid creates/updates respond with a Turbo Stream that updates the affected list/record and appends a toast. Builders keep their no-JS round-trip buttons; only the surrounding markup and error presentation change.
- **Destructive actions**: `data-turbo-confirm` with a small `Turbo.setConfirmMethod` customization rendering a styled native `<dialog>` — no custom dialog framework.
- **Side panels**: native `<dialog>` + a `side_panel_controller` (open/close, focus trap, escape, focus return); panel content loads through a Turbo Frame inside the dialog so it stays server-rendered.
- **Toasts**: flash renders into an `aria-live="polite"` region via `layouts/_toasts.html.erb`; a `toast_controller` handles auto-dismiss and manual close; Turbo Stream responses append toasts for async operations.
- **Tooltips**: native Popover API + CSS, wired with `aria-describedby`; triggers are focusable elements. No tooltip library.

### D6. Progressive enhancement and failure modes
Every async surface degrades gracefully: frames show readable error text with retry on failure (`frame_error_controller` handling `turbo:frame-load` errors); forms fall back to normal HTML submission; the sidebar works without JS (the mobile drawer toggle is the only hard JS dependency on narrow viewports); chart cards keep the server-rendered fallback markup that `chart_controller` replaces.

### D7. Verification
- System specs (RSpec + Capybara) updated/added for: shell navigation and active state, section frame switching with deep links, inline form validation, confirm dialogs, side panel focus behavior, toasts, tooltips presence, and role-gated action visibility per role.
- After the last UI task: run the `evidence-evaluator` skill (Playwright BI-domain-expert pass over every screen under Owner, Viewer, and cross-organization identities) with its report left in `openspec/evidence/redesign-application-ux/`; resolve Blocker/Major findings before archiving. Manual/agent visual loop covers 1280px and 390px widths, a keyboard-only pass (visible focus, escape closes panels/dialogs), and a reduced-motion check.

## Risks / Trade-offs

- [Tailwind build missing in CI or fresh checkouts] → the gem bundles the binary per platform; the gem's default integration runs the build before asset precompilation; README gains the build step.
- [Turbo-ifying forms/sections changes DOM that existing system specs assert on] → run the full suite after each slice; update selectors, not behavior expectations; keep the `section` param contract so request specs are untouched.
- [Report builder's no-JS contract] → builder buttons remain plain form round trips; only surrounding markup and error presentation change; `report_builder_controller.js` behavior is preserved.
- [Chart cards must style both JS-rendered DOM and the server fallback] → keep the existing class names (e.g. `report-results`) and style them in the design system; `chart_controller` logic is untouched.
- [Frame lazy-loading doubles requests for first visit to a section] → acceptable; skeleton states keep it perceived-fast; the default section renders inline.
- [Status polling adds load] → the auto-refresh controller polls only while an in-progress operation exists, at a modest interval, and stops otherwise.
- [Native Popover API browser support] → tooltips are supplementary by spec; a no-popover browser loses only the hint, never the meaning.
- [Large diff across ~30 views] → migrate page-by-page with the suite green between slices; keep each implementation change small per the project's diff-size convention.
- [Coverage floor] → controller changes (frame/stream responses) get request specs so coverage does not regress.

## Migration Plan

1. Branch → add gem, token stylesheet, shell swap (sidebar + auth layout + toasts) in one slice so the app is never half-shelled.
2. Migrate in slices, suite green between each: shared components + flash→toasts → index/show pages (data sources, data tables, syncs) → datasets (sections → frames) → reports (builder, results, definition panels) → dashboards (builder, read mode, filters) → members → forms/confirm/side panels → cleanup commit (delete `hello_controller.js`).
3. Docs: README build step; evidence in `docs/evidence.md`; `evidence-evaluator` report under `openspec/evidence/`.
4. Rollback: revert the view/layout/CSS/JS commits and `bundle install` without the gem; no migrations or data changes are involved.

## Open Questions

<!-- None: theme direction follows the recorded sibling-project decision (light
     content + dark shell) and is recorded as an assumption in D2; all other
     choices are constrained by the plan's fixed contracts. -->
