# Development guideline

Rules for everyone who changes this Salesforce project.

## Choosing configuration or code

- Prefer standard features and declarative configuration (fields, validation rules, Flows, page layouts, record pages).
- Use Apex when a rule cannot be met declaratively, needs to handle many records reliably, or would make a Flow hard to follow.
- Use a Lightning Web Component only when a standard component cannot show or do what is needed.

## Naming

- Custom objects and fields: English words in title case, API names with underscores (`Equipment_Request__c`, `Return_Date__c`).
- Flows: `<Object>_<Trigger>_<Purpose>` (`Equipment_Request_After_Save_Notify_Manager`).
- Apex: classes in PascalCase; a trigger is `<Object>Trigger`, its logic lives in `<Object>TriggerHandler`; tests end with `Test`.
- LWC: camelCase folder names (`equipmentRequestList`).

## Metadata quality

- Every object, field, Flow and Apex class has a description; fields that users fill in have help text.
- Access is granted through permission sets, never by changing profiles.
- No hard-coded record IDs, user names or URLs.

## Apex

- One trigger per object; no logic in the trigger itself.
- Code handles lists of records: no SOQL or DML inside loops.
- Respect sharing (`with sharing` unless there is a written reason) and field access.
- Tests create their own data (`@TestSetup`, no `SeeAllData`), assert real outcomes, and cover bulk (more than 200 records) and negative cases. Coverage of new code is at least 85%.

## Lightning Web Components

- Use Salesforce Lightning Design System classes and styling hooks; no hard-coded colours.
- Every component has Jest tests for what it shows and what it does.
- Label every input for accessibility.

## Delivery

- Work happens on a branch, never directly on `main`; changes reach `main` through a reviewed pull request.
- Commit messages start with the Jira key (`PRAC-12: add return date`).
- Before a pull request: all local Apex tests pass and Code Analyzer shows no severity 1 or 2 violations.
