# Spec Delta

## MODIFIED Requirements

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
