# application-ui-experience Specification

## Purpose

Define the presentation-layer behavior contract for the BI Platform's main application: a persistent application shell with navigation, a coherent visual language and component vocabulary for BI content (tables, definitions, statuses, charts), accessible and responsive interaction, and asynchronous patterns (frames, streams, inline validation, side panels, toasts, confirms) that preserve every existing route, authorization, and tenant-isolation behavior.

## Requirements

### Requirement: Main application pages share a coherent visual language
The system SHALL render all pages through a persistent application shell — a sidebar navigation surface collapsing on mobile, plus a shared component vocabulary for page headers, forms, tables, statuses, feedback, and empty states — so that every screen presents one coherent visual language. Public entry pages (sign-in, registration, password reset) SHALL use the same language in a centered entry layout.

#### Scenario: User moves between refreshed application sections
- **GIVEN** a signed-in user can access multiple pages rendered through the main application layout
- **WHEN** the user navigates between data source, dataset, report, dashboard, and member pages
- **THEN** the sidebar shell, typography, page hierarchy, and shared controls present a coherent visual language
- **AND** the sidebar identifies the current section while each page retains its content and role-appropriate actions

#### Scenario: Visitor opens a public entry page
- **GIVEN** a visitor is not signed in
- **WHEN** the visitor opens sign-in, registration, or a password reset page
- **THEN** the page uses the same application visual language in a centered entry layout while retaining its public-entry purpose

#### Scenario: Role-gated actions stay hidden for restricted roles
- **GIVEN** a viewer or analyst views any page of the refreshed UI
- **WHEN** the page renders actions the user's role is not authorized to perform
- **THEN** those actions are hidden in the UI exactly as in the current UI
- **AND** the server continues to deny the corresponding requests regardless of what the UI renders

### Requirement: BI content is presented with structured data display
The system SHALL present BI content — data tables, query and dataset definitions, status values, and chart surfaces — through the shared component vocabulary: styled data tables, structured definition panels instead of raw JSON dumps, status badges whose meaning is carried by text, and chart cards with designed loading, empty, and error states.

#### Scenario: User reads a report or dataset definition
- **GIVEN** a user opens a report or dataset whose definition is stored as structured data
- **WHEN** the definition is displayed
- **THEN** it is presented as a readable structured panel (fields, dimensions, metrics, filters) rather than a raw JSON dump
- **AND** no SQL internals or engine messages beyond what the engine already exposes are shown

#### Scenario: User views a chart surface
- **GIVEN** a user views a report visualization or dashboard widget
- **WHEN** the visualization renders, waits, has no data, or fails
- **THEN** the chart card presents a designed ready state, loading state, empty state, or error state respectively
- **AND** the rendered chart options still come only from the server-built option payload, with the server-rendered fallback remaining as the no-JavaScript path

#### Scenario: User scans a list of records
- **GIVEN** a user opens any index page (data sources, datasets, reports, dashboards, syncs, members)
- **WHEN** the list renders
- **THEN** records appear in a styled data table with readable status badges and consistent row actions
- **AND** an empty list presents an empty state with the next action available to the user's role

### Requirement: Main application layouts remain usable on narrow screens
The system SHALL adapt the sidebar navigation, content, forms, tables, and action groups on pages rendered through the main application layout so that essential content and actions remain reachable at narrow viewport widths without horizontal page overflow.

#### Scenario: User uses the application on a narrow viewport
- **GIVEN** a user opens a main application page on a narrow viewport
- **WHEN** the page is displayed
- **THEN** the sidebar collapses into a reachable navigation pattern (drawer or top bar) and page actions remain reachable by touch and keyboard
- **AND** the document does not require horizontal scrolling to access essential page content

#### Scenario: User views a wide data table on a narrow viewport
- **GIVEN** a user opens a page containing a data table on a narrow viewport
- **WHEN** the table cannot fit at its desktop column widths
- **THEN** the table remains readable and its data and row actions remain reachable
- **AND** the table does not force unrelated page content to overflow horizontally

### Requirement: Main application controls and feedback are accessible
The system SHALL provide accessible names for interactive controls, visible keyboard focus, readable text for status meaning, accessible tooltips that supplement rather than replace text labels, announced transient feedback, and reduced-motion behavior for pages rendered through the main application layout.

#### Scenario: User navigates a form using the keyboard
- **GIVEN** a user navigates a main application form without a pointer
- **WHEN** focus moves through fields, actions, and links
- **THEN** each control has an accessible name and visible focus
- **AND** each available action can be operated using the keyboard

#### Scenario: User encounters an icon-only action or truncated value
- **GIVEN** a main application page presents an icon-only action or a truncated or abbreviated value
- **WHEN** the user focuses or hovers the element
- **THEN** a tooltip exposes the supplementary hint and is dismissible and reachable by keyboard
- **AND** the action or value remains understandable without the tooltip, through an accessible name, adjacent text, or visible label

#### Scenario: Application status is displayed
- **GIVEN** a main application page displays a connection, sync, dataset, or report status
- **WHEN** the status or feedback is presented
- **THEN** its meaning is available as text and does not depend on color alone

#### Scenario: User prefers reduced motion
- **GIVEN** a user has enabled reduced motion in their operating system
- **WHEN** the user interacts with a main application page
- **THEN** nonessential motion is removed or reduced

### Requirement: Section navigation updates content without full page reloads
The system SHALL load tabbed or sectioned content (such as the dataset detail sections) through asynchronous frame navigation so that switching sections updates the section content in place, communicates the loading state, and keeps the section addressable by URL for deep links and browser history.

#### Scenario: User switches dataset detail sections
- **GIVEN** a user is on a dataset detail page with multiple sections (dimensions, metrics, relationships, preview, validation)
- **WHEN** the user activates a different section
- **THEN** the section content updates in place without a full page reload
- **AND** a loading state is presented while content is being fetched

#### Scenario: User deep-links or navigates back to a section
- **GIVEN** a user has switched to a non-default section
- **WHEN** the user reloads the page, uses browser back, or opens a shared link to that section
- **THEN** the same section is presented

#### Scenario: Section content fails to load
- **GIVEN** a user activates a section whose content cannot be loaded
- **WHEN** the asynchronous request fails
- **THEN** the failure is communicated as readable text with a retry action
- **AND** the previously displayed content or a meaningful empty state remains available

### Requirement: Long-running operation status updates in place
The system SHALL present sync, ingestion batch, and connection-test status so that an in-progress or completed state change updates the affected status surface in place without requiring a manual page reload, while the plain page load remains the no-JavaScript path.

#### Scenario: User watches a sync operation progress
- **GIVEN** a user views a sync or batch status surface showing an in-progress operation
- **WHEN** the operation changes state on the server
- **THEN** the status surface updates in place without a manual reload
- **AND** the status meaning is presented as text, not color alone

#### Scenario: JavaScript is unavailable
- **GIVEN** a user views a status surface with JavaScript disabled or failed
- **WHEN** the page loads
- **THEN** the current status is presented as server-rendered text and a manual reload remains available

### Requirement: Management forms submit asynchronously with inline validation
The system SHALL submit main-application management forms asynchronously so that validation errors are presented inline near the offending fields with focus moved to the first error, and successful submissions update the affected content in place and confirm the result with transient feedback, without requiring a full page reload. Forms SHALL continue to work as normal HTML submissions when JavaScript is unavailable. Every management form SHALL submit its fields under the parameter structure its server-side action requires, so that a valid submission is never rejected as malformed before validation runs. Destructive actions SHALL require an accessible confirmation dialog that states the consequence and requires an explicit confirm or cancel; confirming the dialog MUST close it and complete the pending action, and cancelling or dismissing MUST abort it.

#### Scenario: User submits a form with validation errors
- **GIVEN** an authorized user submits a management form with invalid data
- **WHEN** the submission is rejected
- **THEN** the form remains on screen with errors presented inline near the offending fields
- **AND** keyboard focus moves to the first error and the errors are available as text

#### Scenario: User submits a valid form
- **GIVEN** an authorized user submits a management form with valid data
- **WHEN** the submission succeeds
- **THEN** the affected list or record content updates in place without a full page reload
- **AND** a transient confirmation identifies what changed

#### Scenario: User triggers a destructive action
- **GIVEN** an authorized user activates a destructive action such as deleting a dashboard, report, dataset, or data source, or removing a member
- **WHEN** the action requires confirmation
- **THEN** an accessible confirmation dialog states the consequence and requires an explicit confirm or cancel
- **AND** the dialog is operable by keyboard and dismissible without performing the action

#### Scenario: User confirms a destructive action
- **GIVEN** a destructive action is waiting on its confirmation dialog
- **WHEN** the user activates the confirm control (pointer or keyboard)
- **THEN** the dialog closes and the pending action is submitted to the server
- **AND** on success the affected content updates (the record disappears from the list or page) and a transient confirmation states what was removed

#### Scenario: User cancels a destructive action
- **GIVEN** a destructive action is waiting on its confirmation dialog
- **WHEN** the user activates the cancel control or presses escape
- **THEN** the dialog closes, no request is submitted, and the record remains unchanged

### Requirement: Detail content opens in an accessible side panel
The system SHALL present supplementary detail content (such as a record's definition or operation counters) in an accessible side panel that opens over the current page, traps and manages keyboard focus, closes on the escape key or an explicit close control, and returns focus to the triggering element on close.

#### Scenario: User opens detail content from a list
- **GIVEN** a user views a list row or record with supplementary detail available
- **WHEN** the user activates the detail control
- **THEN** the detail content opens in a side panel over the current page without losing the list context
- **AND** the panel is identified as a dialog to assistive technology

#### Scenario: User closes the side panel
- **GIVEN** a side panel is open
- **WHEN** the user presses escape or activates the close control
- **THEN** the panel closes and keyboard focus returns to the element that opened it

### Requirement: Transient feedback is presented as toasts
The system SHALL present flash and operation-result feedback as transient toast notifications that are dismissible, announced to assistive technology, readable as text, and do not obscure or displace the content the user is working on.

#### Scenario: Operation completes while the user works
- **GIVEN** a user completes an operation that produces flash feedback
- **WHEN** the result is presented
- **THEN** a toast appears with the result as readable text and can be dismissed by the user
- **AND** the toast does not shift or cover the primary content the user is interacting with

#### Scenario: Feedback persists without JavaScript
- **GIVEN** a user completes an operation with JavaScript unavailable
- **WHEN** the result page loads
- **THEN** the flash message is presented as readable static text on the page
