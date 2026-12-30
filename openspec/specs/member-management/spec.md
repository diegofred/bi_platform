# member-management Specification

## Purpose
Member invitation and role management behavior for an organization: the Add-member form contract
and the protection of the organization's last active owner, so that member management works
end-to-end and an organization can never lock itself out of member administration.

## Requirements


### Requirement: Add member submits a well-formed invitation
The system SHALL render the Add-member form with its fields submitted under the parameter structure the member-creation action requires (nested membership attributes), so that a valid submission creates the membership. Creating a membership for an unknown email SHALL create the user record and an invited membership; creating one for an existing user SHALL create an active membership. Success SHALL append the member row in place and confirm with transient feedback; a rejected submission (duplicate membership, invalid email) SHALL present the validation message without losing the form.

#### Scenario: Owner adds a member with a new email
- **GIVEN** an owner or admin views the members page
- **WHEN** the user submits the Add-member form with an email that has no user account and a role they may grant
- **THEN** the user record and an invited membership are created in the organization
- **AND** the member row appears in the table without a full page reload and a transient confirmation identifies the added member

#### Scenario: Owner adds an existing user
- **GIVEN** an owner or admin submits the Add-member form with the email of an existing user
- **WHEN** the submission succeeds
- **THEN** an active membership is created for that user in the organization
- **AND** the member row appears in place with the chosen role and an Active status

#### Scenario: Add-member submission is rejected
- **GIVEN** an owner or admin submits the Add-member form with an invalid or duplicate membership
- **WHEN** the server rejects the submission
- **THEN** the user sees the validation message and the form retains its context
- **AND** no partial membership row is appended to the table

#### Scenario: Member management is tenant-isolated
- **GIVEN** a user who is not a member of the organization
- **WHEN** the user requests another organization's membership record (read, update or delete)
- **THEN** the request fails as not found
- **AND** no membership data of another organization is disclosed

### Requirement: The last active owner is protected
The system SHALL refuse any role change or membership removal that would leave an organization with zero active owners, whether attempted through the UI or directly against the server. The refusal SHALL present a stable, actionable message and leave the membership unchanged.

#### Scenario: Demoting the last owner is refused
- **GIVEN** an organization whose only active owner views the members page
- **WHEN** the owner changes their own role to a non-owner role and submits
- **THEN** the change is refused with a message identifying the last-owner protection
- **AND** the membership remains owner and the members table is unchanged

#### Scenario: Removing the last owner is refused
- **GIVEN** an organization whose only active owner
- **WHEN** a removal of that owner's membership is requested
- **THEN** the removal is refused with the same stable message
- **AND** the membership remains active with the owner role

#### Scenario: Transferring ownership remains possible
- **GIVEN** an organization with one owner and another member
- **WHEN** the owner grants the owner role to the other member and then changes their own role
- **THEN** both changes succeed because the organization retains an active owner at every accepted state
