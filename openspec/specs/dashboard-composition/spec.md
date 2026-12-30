# dashboard-composition Specification

## Purpose
Dashboard builder save behavior: widget removal must compose correctly with global-filter
mappings, so that removing a widget never leaves the dashboard in an unsaveable state and the
stored filter declarations always reference existing widgets.

## Requirements


### Requirement: Removing a widget keeps the dashboard saveable
The system SHALL accept a dashboard save that removes a widget even when a global filter maps that widget, by dropping the destroyed widget's entry from the filter's mappings during the same save. The remaining mappings SHALL be preserved unchanged, the saved dashboard SHALL remain valid, and the derived layout SHALL reflect the remaining widgets. If the submission leaves a filter with no valid mappings, the save SHALL still succeed and the filter SHALL persist with an empty mapping set (affecting no widget) rather than being rejected.

#### Scenario: Removing a widget mapped by a global filter
- **GIVEN** a dashboard with a global filter mapped to a dimension of widget A and widget B
- **WHEN** the user removes widget A in the builder and saves
- **THEN** the save succeeds, widget A is destroyed, and the filter keeps only widget B's mapping
- **AND** the builder re-renders without a validation error and the read mode applies the filter to widget B only

#### Scenario: Removing the only mapped widget
- **GIVEN** a dashboard whose global filter maps only widget A
- **WHEN** the user removes widget A and saves
- **THEN** the save succeeds and the filter persists with no widget mappings
- **AND** applying the filter in read mode changes no widget and presents no error

#### Scenario: Unmapped widget removal is unchanged
- **GIVEN** a dashboard with a widget no global filter maps
- **WHEN** the user removes the widget and saves
- **THEN** the widget is destroyed and the layout is re-derived from the remaining widgets
