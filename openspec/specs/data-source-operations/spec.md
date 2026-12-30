# data-source-operations Specification

## Purpose
Sync trigger behavior for data sources: a sync request that selects nothing is refused with
actionable feedback instead of enqueueing a job that ends as an unexplained Cancelled row, so the
sync history only records real work.

## Requirements


### Requirement: A sync trigger with no selected tables is refused with feedback
The system SHALL refuse a sync trigger for a data source that has no tables selected for ingestion, presenting a message that identifies the cause and the next step (select tables on the source's tables page). No sync job SHALL be enqueued or recorded for such a request, and no success-flavored toast SHALL claim a sync started. A trigger scoped to explicit table identifiers SHALL only enqueue the tables that belong to the same organization's source and are selected for ingestion; if none qualify, the same refusal feedback applies.

#### Scenario: Sync now with zero selected tables
- **GIVEN** a data source whose tables are all not selected for ingestion
- **WHEN** the user triggers "Sync now (selected tables)"
- **THEN** the user sees a message that no tables are selected and how to select them
- **AND** no sync job is created and the sync history is unchanged

#### Scenario: Sync now with selected tables is unchanged
- **GIVEN** a data source with at least one table selected for ingestion
- **WHEN** the user triggers a sync (all selected or scoped to explicit table ids)
- **THEN** a sync job is enqueued for exactly those tables and the toast reports that the sync started
- **AND** the sync history records the job with its counters as before

#### Scenario: Sync trigger is tenant-scoped
- **GIVEN** a user who is not authorized to sync the source, or table identifiers belonging to another organization
- **WHEN** a sync trigger is requested
- **THEN** the request is denied or the foreign identifiers are ignored, and no job touches another organization's tables
