# user-onboarding Specification

## Purpose
The signed-in user with no organization is guided into the product instead of being denied by
policy on a stale post-authentication destination, so that a fresh signup can always reach a
working organization.

## Requirements


### Requirement: A signed-in user without an organization is guided to create one
The system SHALL route a signed-in user who has no active organization membership to an organization-creation surface after authentication, instead of a destination that denies them by policy. The surface SHALL explain that an organization is required and offer to create one; creating an organization SHALL grant the creator an owner membership, select it as the tenant, and land the user on the overview scoped to it. The overview of a user without an organization SHALL present the same guidance as a visible action, so the state is never a dead end.

#### Scenario: New signup lands on organization setup
- **GIVEN** a visitor completes registration and holds no organization membership
- **WHEN** the post-authentication redirect occurs
- **THEN** the user reaches the organization-creation surface (not a policy denial on a stale return URL)
- **AND** after creating an organization the overview shows the new organization's name and the user's role-gated cards

#### Scenario: Returning to the product with no organization
- **GIVEN** a signed-in user with no organization membership opens the overview
- **WHEN** the page renders
- **THEN** the page presents a visible action to create an organization
- **AND** no section renders as an empty area with no next step

#### Scenario: A stale return URL never traps a new user
- **GIVEN** an unauthenticated visitor was redirected from a protected page and then registers
- **WHEN** authentication completes for a user with no organization membership
- **THEN** the destination is the organization-creation surface regardless of the stored return URL
- **AND** the stored return URL is not used to route the user into a policy denial
