# Project notes

What a newcomer needs to know about this project. Keep it short and true; update it when the solution changes.

## Overview

A Salesforce project in a Developer Edition org. The org holds the Coral Cloud sample app (resort bookings: `Booking__c`, `Experience__c`, `Session__c`, `Guest_Review__c`, `Credit__c`, 10 Flows, about 41 Apex classes, its own permission sets and record pages) and this project's solutions: Equipment loans and Booking package upgrades. Coral Cloud does not touch Account; it uses Contact as the booking guest (Booking package upgrades reads it).

## Org

- One development org (`practice-org`); there is no separate test or production org for this project yet.
- Practice-org is a Developer Edition: 15 external single emails a day, and no org-wide email address (emails go from the acting user).
- Two Coral Cloud tests fail in the org and did before this project's work: `ExperienceControllerTest` does not compile (`getSessions(Contact)` is missing) and `SampleDataTest.generateData_works` expects 75 sessions but gets 50. RunLocalTests therefore fails; validate releases with RunSpecifiedTests on the project's own tests until they are fixed.

## Solutions

### Equipment loans (ADSD-9)

The operations team records equipment lent to customer Accounts; sales reps see an Account's open loans on the Account page, with overdue loans flagged.

- Object `Equipment_Loan__c` (Loan Number `EL-{00000}`): item name, optional serial number, Account and Contact (required lookups, restrict delete), expected and actual return dates.
- Validation rule `Contact_Must_Belong_To_Account`: the Contact must belong to the loan's Account; runs only on new loans or when Contact or Account changes.
- `Is_Open__c` (Open) is set by the before-save Flow `Equipment_Loan_Before_Save_Set_Open_Flag` from Actual Return Date; `Is_Overdue__c` (Overdue) is a formula, open and expected return date before today.
- `Account_Record_Page` is the desktop org default Account page; its Related tab has the "Open Equipment Loans" Dynamic Related List (filter Open = true).
- Access: `Equipment_Loan_Operations` (read, create, edit) and `Equipment_Loan_Viewer` (read), proven by `EquipmentLoanAccessTest`. No one can delete loans except administrators.
- Docs: [how it works](https://jira-aisf.atlassian.net/wiki/spaces/ADSD/pages/917506/Equipment+loans+to+customer+accounts+how+it+works) and [technical design](https://jira-aisf.atlassian.net/wiki/spaces/ADSD/pages/393219/Equipment+loans+to+customer+accounts+technical+design).

### Booking package upgrades (ADSD-15)

The upgrade team keeps a package catalogue per Experience; staff request an upgrade from a booking, and the request goes Quoted, Confirmed, Completed or Declined, with guest emails.

- Objects `Experience_Package__c` (Standard or Upgraded tier, price per guest, upgraded places) and `Booking_Upgrade_Request__c` (`UR-{00000}`, owned by queue `Booking_Upgrade_Queue`); new `Booking__c` fields (`Package__c`, `Upgrade_Extra_Cost__c`, `Is_Upgraded__c`, `Package_Tier__c`), `Total_Price__c` now adds the extra cost, and roll-up `Session__c.Upgraded_Guests__c`.
- Request entry: screen Flow `Booking_Screen_Request_Upgrade` (Request Upgrade action); Apex trigger `BookingUpgradeRequestTrigger` (eligibility, `BookingUpgradeAvailability` for places left); before-save Flows stamp each step and validation rules guard it; after-save Flow `Booking_Upgrade_Request_After_Save_Upgrade_Booking` updates the booking on completion.
- `BookingUpgradeQuoteExpiry` (daily 01:00) declines quotes after 3 days. It must be scheduled by hand: `System.schedule('Booking upgrade quote expiry', '0 0 1 * * ?', new BookingUpgradeQuoteExpiry());` as a Booking_Upgrade_Team user.
- Emails: Flow `Booking_Upgrade_Request_After_Save_Email_Guest` and `BookingUpgradeEmailAction`, four templates in folder `Booking_Upgrades`, amounts shown as EUR (assumption). The queued sending (at most 25 per job, capped by the daily allowance) is in open pull request #14, not yet merged.
- Pages: `Booking_Record_Page` and `Booking_Upgrade_Request_Record_Page` (org defaults), Packages list on `Experience_Record_Page`, Path `Booking_Upgrade_Request_Status`, app `Booking_Upgrades`. `Booking__c.object-meta.xml` in source is the full object file with only the View override changed.
- Access: `Booking_Upgrade_Team` (read, create, edit; no delete), proven by `BookingUpgradeAccessTest`. Users also need `Coral_Clouds` (and permission set license `EinsteinGPTSalesEmailsPsl`) and membership of the queue.
- Docs: [how it works](https://jira-aisf.atlassian.net/wiki/spaces/ADSD/pages/6914050) and [technical design](https://jira-aisf.atlassian.net/wiki/spaces/ADSD/pages/5898243).

## Known gaps

- `Account.object-meta.xml` in source holds only the View/Large override (Flexipage `Account_Record_Page`). Deployed to `practice-org`, it left the other 53 Account overrides, sharing, history, feeds, compact layout and search layouts unchanged. All other overrides there are Default, so it is not yet proven that a non-default override in another org survives the deploy: check that org's Account overrides after the first deploy.
- Code Analyzer PMD, CPD and SFGE need Java 11+, which the build Mac lacks; `EquipmentLoanAccessTest` has not been PMD-scanned.
- `EquipmentLoanAccessTest` asserts exact platform error text, so a Salesforce wording change can break it.
- Merging Contacts across Accounts can leave a loan whose Contact is on another Account (the validation rule does not run on merge). Accepted, like a Contact moving Account.
- The loan Auto Number counter in `practice-org` has gaps from rolled-back test inserts.

- Booking package upgrades: a package with a blank Name saves over the API (ADSD-16 AC-3, not fixed); pages, the app, the queue list view and a real email were not checked by a person; set email deliverability to All email after deploy.

## Lessons

- Dynamic Related List filter in FlexiPage XML: property `adminFilters` with a `valueList`, one `valueListItems` value per filter in the form `Field|EQUALS|value` (for example `Is_Open__c|EQUALS|true`). Set it once in Lightning App Builder and retrieve, rather than guessing the format.
- Record-triggered Flows need entry criteria, or Code Analyzer reports TriggerEntryCriteria (severity 2), which the guideline does not allow before a pull request.
- Retrieving a standard object (for example Account to change one override) brings the whole object file. Commit only the elements you change: a standard-object file with just the needed `actionOverrides` entry deploys, and the org keeps its other settings.
- A before-save Flow cannot read formulas or parent fields: read the record with Get Records and compute from its stored fields.
- A Path on an object without record types needs `recordTypeName` `__MASTER__`.
