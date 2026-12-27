# Tasks

## 1. Styling foundation

- [x] 1.1 Add `tailwindcss-rails` to the Gemfile, run `bundle install`, and verify `bin/rails tailwindcss:build` produces a compiled stylesheet that `stylesheet_link_tag :app` serves (spec: none needed; verify by build output and asset presence)
- [x] 1.2 Create `app/assets/tailwind/application.tailwind.css` with the `@theme` token set from design D2 (colors, typography stack, spacing, focus ring, motion) and verify the build emits the tokens (verify: `bin/rails tailwindcss:build` succeeds and compiled CSS contains the token variables)
- [x] 1.3 Verify the full test suite and `bundle exec rubocop` stay green after the gem addition (verify: `bundle exec rspec` and `bundle exec rubocop` exit 0)

## 2. Application shell

- [x] 2.1 Add a system spec for the shell: signed-in user sees the sidebar with grouped navigation, active-section highlighting, account menu, and skip link (spec scenario "User moves between refreshed application sections"); run it failing first
- [x] 2.2 Build the thin shell layout: `layouts/_sidebar.html.erb`, `layouts/_mobile_nav.html.erb`, `NavigationHelper` active-section logic, and the `navigation_controller` Stimulus controller (drawer toggle, focus trap, escape-to-close, `aria-expanded`); make the 2.1 spec pass
- [x] 2.3 Add `layouts/auth.html.erb` (centered entry card, same tokens) and route sign-in, registration, and password pages through it; verify with a system spec for the public entry scenario ("Visitor opens a public entry page")
- [x] 2.4 Verify the shell works without JavaScript on desktop (sidebar links navigate, sign-out works) and at 390px width the drawer is the only JS-dependent control (verify: system specs plus a manual no-JS check recorded in evidence)

## 3. Component vocabulary and toasts

- [x] 3.1 Add a system spec asserting flash feedback renders as a dismissible toast in an `aria-live` region instead of inline styled divs (spec scenario "Operation completes while the user works"); run it failing first
- [x] 3.2 Create the shared UI partials and helpers under `app/views/shared/ui/` (`ui_badge`, `ui_button`, `ui_page_header`, card, table shell, empty state, form field with errors, toast) and the centralized status-badge mapping from design D4; make the 3.1 spec pass
- [x] 3.3 Replace the 16 copy-pasted flash divs with the toast partial across all views and verify no `tag.div(flash` remains (verify: `grep -r "tag.div(flash" app/views` returns nothing; full system suite green)

## 4. Data sources, data tables, and syncs pages

- [x] 4.1 Add/extend system specs for the data source index and show: styled table, connection-status badges with text, empty state with next action, and role-gated action visibility (spec scenarios "User scans a list of records" and "Role-gated actions stay hidden for restricted roles"); run failing first
- [x] 4.2 Migrate data source and data table views to the shared vocabulary (page headers, tables, badges, empty states, forms with inline error markup) without changing routes, params, or controller behavior; make the 4.1 specs pass
- [x] 4.3 Migrate sync jobs and sync configuration views to the shared vocabulary with sync/batch status badges (text + tone); verify with the existing `sync_operations_spec.rb` plus a badge-text assertion (spec scenario "Application status is displayed")

## 5. Dataset sections as Turbo Frames

- [x] 5.1 Add a system spec for section switching: activating a dataset section updates content in place, shows a loading state, and a deep link with `?section=` renders that section (spec scenarios "User switches dataset detail sections" and "User deep-links or navigates back to a section"); run failing first
- [x] 5.2 Convert dataset show sections (dimensions, metrics, relationships, preview, validation) to `turbo_frame_tag` panels with the `section` param driving controller responses; default section inline, others lazy with skeletons; make the 5.1 spec pass
- [x] 5.3 Style the preview and definition surfaces: structured definition panel replacing the raw JSON `<pre>`, preview/results tables using the shared table treatment (spec scenario "User reads a report or dataset definition"); verify no SQL internals are exposed and `dataset_modeling_spec.rb` stays green
- [x] 5.4 Add frame error handling: a failed frame load shows readable error text with a retry action (spec scenario "Section content fails to load"); verify with a system spec stubbing the failure

## 6. Sync status updates in place

- [x] 6.1 Add a system spec: while a sync/batch is in progress the status surface updates in place without manual reload, and with no in-progress operations no polling occurs (spec scenarios "User watches a sync operation progress" and "JavaScript is unavailable"); run failing first
- [x] 6.2 Implement the Turbo Frame status surface with `auto_refresh_controller` (interval reload only while in-progress operations exist) per design D5; make the 6.1 spec pass and keep `sync_operations_spec.rb` green

## 7. Reports

- [x] 7.1 Add/extend system specs for the report index and show: styled tables, status badges, structured definition panel, and chart card states (spec scenarios "User reads a report or dataset definition" and "User views a chart surface"); run failing first
- [x] 7.2 Migrate report views to the shared vocabulary and convert the query definition `<pre>` into a structured definition panel; make the 7.1 specs pass and keep `report_export_spec.rb` green
- [x] 7.3 Style the chart layer without touching `chart_controller.js` logic or the `ChartDataBuilder` contract: card framing, loading skeleton, empty/error states, and the `report-results` class styled for both the JS-rendered DOM and the server fallback (spec scenario "User views a chart surface"); verify `report_visualization_spec.rb` stays green
- [x] 7.4 Migrate the report builder form markup (labels, fields, builder buttons, error presentation) while preserving every no-JS round-trip button and the Stimulus live-preview behavior; verify `report_builder_spec.rb` passes unchanged in expectations (selectors updated only)

## 8. Dashboards

- [x] 8.1 Add/extend system specs for dashboard index, builder, and read mode: styled tables and forms, widget cards, global filter form presentation (spec scenarios "User scans a list of records", "User views a chart surface"); run failing first
- [x] 8.2 Migrate dashboard views to the shared vocabulary, keeping the §13.2 grid positioning, per-widget safe failure states, and the filter controller's auto-submit plus no-JS submit button; make the 8.1 specs pass and keep `dashboard_builder_spec.rb`, `dashboard_global_filters_spec.rb` green

## 9. Members, forms, confirms, and side panels

- [x] 9.1 Add system specs for inline form validation: invalid submission re-renders inline near fields with focus on the first error; valid submission updates content in place with a toast (spec scenarios "User submits a form with validation errors" and "User submits a valid form"); run failing first
- [x] 9.2 Wire Turbo form responses in the affected controllers (frame/stream responses for management forms) and migrate memberships plus remaining forms to inline error markup; make the 9.1 specs pass and keep `mvp_acceptance_spec.rb` green
- [x] 9.3 Add a system spec for destructive actions: accessible confirm dialog stating the consequence, keyboard operable, dismissible (spec scenario "User triggers a destructive action"); implement `data-turbo-confirm` with the styled native `<dialog>` per design D5; make the spec pass
- [x] 9.4 Add a system spec for side panels: detail content opens over the page as a dialog, escape/close returns focus (spec scenarios "User opens detail content from a list" and "User closes the side panel"); implement `side_panel_controller` with a Turbo Frame inside the dialog; make the spec pass

## 10. Tooltips and accessibility pass

- [x] 10.1 Add a system spec for tooltips on icon-only actions and truncated values: present, keyboard-reachable, dismissible, and never the sole carrier of meaning (spec scenario "User encounters an icon-only action or truncated value"); run failing first
- [x] 10.2 Implement the Popover-API tooltip pattern with `aria-describedby` and apply it where icon-only actions exist; make the 10.1 spec pass
- [x] 10.3 Run the accessibility sweep: keyboard-only pass over every migrated screen (visible focus, escape closes drawer/dialogs/panels), reduced-motion check, and status-meaning-as-text check (spec scenarios "User navigates a form using the keyboard", "User prefers reduced motion", "Application status is displayed"); record results in evidence

## 11. Cleanup, docs, and final verification

- [x] 11.1 Delete the unused `hello_controller.js` stub and verify the import map and suite stay green (verify: `bundle exec rspec spec/system` exit 0)
- [x] 11.2 Update `README.md` with the Tailwind build step and record implementation evidence in `docs/evidence.md` (what changed, files, validation commands with exit codes, manual-check steps, deviations)
- [x] 11.3 Run the full verification battery and compare against the last green commit: `bundle exec rspec`, `bundle exec rubocop`, `bundle exec brakeman`, `bundle exec bundler-audit` (verify: all exit 0 with no new failures)
- [x] 11.4 Run the `evidence-evaluator` skill across every screen under Owner, Viewer, and cross-organization identities at 1280px and 390px, leaving its report in `openspec/evidence/redesign-application-ux/`; resolve Blocker/Major findings (verify: evidence report exists with no unresolved Blocker/Major findings)

## Workflow follow-up

- Archive the change with `openspec-archive-change` after implementation and evidence are complete; the archive step applies the `application-ui-experience` spec delta to `openspec/specs/` and confirms `docs/evidence.md` completeness.
- SD-09/SD-10 (user manual) and SD-04..SD-08 (chart/feature evidence) can now embed the redesigned UI when they run, per their own build order.
