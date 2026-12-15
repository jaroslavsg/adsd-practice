/**
 * Proves the booking upgrade access rules of ADSD-25 (design decision 16) at runtime.
 * Runs as Standard User test users: the upgrade team (Booking_Upgrade_Team plus Coral Cloud's
 * existing Coral_Clouds booking access), a Coral Cloud user without the team permission set, and a
 * user with neither. Apex runs in system mode even inside System.runAs, so every DML and query under
 * test uses user mode (AccessLevel.USER_MODE / WITH USER_MODE) to apply the user's object and field
 * permissions and sharing. The request Flows, trigger and validation rules in the org run as usual.
 * The guest Contact has no email, so the guest email Flow skips sending (Developer Edition email limit).
 * Like EquipmentLoanAccessTest, the data helpers are private to this class by design.
 */
@IsTest
private with sharing class BookingUpgradeAccessTest {

    private static final String USERNAME_DOMAIN = '@bookingupgradeaccesstest.example.com';
    private static final String TEAM_LAST_NAME = 'BUA Upgrade Team';
    private static final String CORAL_LAST_NAME = 'BUA Coral Only';
    private static final String NO_ACCESS_LAST_NAME = 'BUA No Access';
    private static final String TEAM_PERMISSION_SET = 'Booking_Upgrade_Team';
    private static final String CORAL_PERMISSION_SET = 'Coral_Clouds';
    private static final List<String> CORAL_PERMISSION_SET_LICENSES = new List<String>{ 'EinsteinGPTSalesEmailsPsl' };
    private static final String UPGRADE_EXPERIENCE = 'BUA Sunset Sailing 4417';
    private static final String CATALOGUE_EXPERIENCE = 'BUA Reef Snorkelling 4418';
    private static final String UPGRADED_PACKAGE = 'BUA Premium';
    private static final String STANDARD_PACKAGE = 'BUA Standard';
    private static final String NEW_PACKAGE_PREFIX = 'BUA New Package ';
    private static final String QUEUE_NAME = 'Booking_Upgrade_Queue';
    private static final Decimal EXPERIENCE_PRICE = 40;
    private static final Decimal UPGRADED_PRICE = 65;
    private static final Integer GUESTS = 2;
    private static final Decimal TOTAL_BEFORE_UPGRADE = EXPERIENCE_PRICE * GUESTS;
    private static final Decimal TOTAL_AFTER_UPGRADE = UPGRADED_PRICE * GUESTS;
    private static final Integer BULK_COUNT = 201;

    @TestSetup
    static void createTestData() {
        List<Experience__c> experiences = new List<Experience__c>{
            new Experience__c(Name = UPGRADE_EXPERIENCE, Price__c = EXPERIENCE_PRICE),
            new Experience__c(Name = CATALOGUE_EXPERIENCE, Price__c = 30)
        };
        insert experiences;
        insert new List<Experience_Package__c>{
            new Experience_Package__c(Name = STANDARD_PACKAGE, Experience__c = experiences[0].Id, Tier__c = 'Standard',
                Price_Per_Guest__c = EXPERIENCE_PRICE, Is_Active__c = true),
            new Experience_Package__c(Name = UPGRADED_PACKAGE, Experience__c = experiences[0].Id, Tier__c = 'Upgraded',
                Price_Per_Guest__c = UPGRADED_PRICE, Upgraded_Places_Per_Session__c = 9999, Is_Active__c = true)
        };
        // No email: the guest email Flow skips the guest, so no email counts against the org's limit.
        insert new Contact(FirstName = 'Anna', LastName = 'BUA Guest');
        insert new Session__c(Experience__c = experiences[0].Id, Date__c = Date.today().addDays(5),
            Start_Time__c = Time.newInstance(10, 0, 0, 0));
        createBookings(1);

        // Users and permission set assignments are setup objects: insert them in their own context
        // to avoid mixed DML with the records above.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            createUsersWithPermissionSets();
        }
    }

    // AC-1: the upgrade team creates, edits and deactivates an Experience's packages.
    @IsTest
    static void teamUserCreatesEditsAndDeactivatesPackage_ChangesSaved() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Id experienceId = getExperienceId(CATALOGUE_EXPERIENCE);
        Experience_Package__c pkg = new Experience_Package__c(Name = NEW_PACKAGE_PREFIX + 'Gold',
            Experience__c = experienceId, Tier__c = 'Upgraded', Price_Per_Guest__c = 55,
            Upgraded_Places_Per_Session__c = 6, Benefits__c = 'Welcome drink', Is_Active__c = true);

        Test.startTest();
        System.runAs(teamUser) {
            Database.insert(pkg, AccessLevel.USER_MODE);
            Database.update(new Experience_Package__c(Id = pkg.Id, Price_Per_Guest__c = 60,
                Benefits__c = 'Welcome drink and snorkel kit', Upgraded_Places_Per_Session__c = 8),
                AccessLevel.USER_MODE);
            Database.update(new Experience_Package__c(Id = pkg.Id, Is_Active__c = false), AccessLevel.USER_MODE);
        }
        Test.stopTest();

        Experience_Package__c saved = [
            SELECT Experience__c, Tier__c, Price_Per_Guest__c, Benefits__c, Upgraded_Places_Per_Session__c, Is_Active__c
            FROM Experience_Package__c WHERE Id = :pkg.Id
        ];
        Assert.areEqual(experienceId, saved.Experience__c, 'The package should belong to the Experience');
        Assert.areEqual('Upgraded', saved.Tier__c, 'The tier should be saved');
        Assert.areEqual(60, saved.Price_Per_Guest__c, 'The price change should be saved');
        Assert.areEqual('Welcome drink and snorkel kit', saved.Benefits__c, 'The benefits change should be saved');
        Assert.areEqual(8, saved.Upgraded_Places_Per_Session__c, 'The places change should be saved');
        Assert.isFalse(saved.Is_Active__c, 'The team should be able to deactivate the package');
    }

    // AC-1 bulk: more than 200 packages created and edited in user mode.
    @IsTest
    static void teamUserCreatesAndEditsPackagesInBulk_AllSaved() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Id experienceId = getExperienceId(CATALOGUE_EXPERIENCE);
        List<Experience_Package__c> packages = new List<Experience_Package__c>();
        for (Integer i = 0; i < BULK_COUNT; i++) {
            // Inactive, so the one-active-package-per-tier rule does not apply.
            packages.add(new Experience_Package__c(Name = NEW_PACKAGE_PREFIX + i, Experience__c = experienceId,
                Tier__c = 'Standard', Price_Per_Guest__c = 30, Is_Active__c = false));
        }

        Test.startTest();
        System.runAs(teamUser) {
            Database.insert(packages, AccessLevel.USER_MODE);
            List<Experience_Package__c> changes = new List<Experience_Package__c>();
            for (Experience_Package__c pkg : packages) {
                changes.add(new Experience_Package__c(Id = pkg.Id, Price_Per_Guest__c = 35));
            }
            Database.update(changes, AccessLevel.USER_MODE);
        }
        Test.stopTest();

        Integer savedCount = [
            SELECT COUNT() FROM Experience_Package__c
            WHERE Experience__c = :experienceId AND Price_Per_Guest__c = 35 AND CreatedById = :teamUser.Id
        ];
        Assert.areEqual(BULK_COUNT, savedCount, 'Every package should be created and edited');
    }

    // AC-2 and AC-5: the team creates a request, quotes, confirms and completes it with only Coral Cloud's
    // booking access; the booking's package and Total Price change.
    @IsTest
    static void teamUserProcessesRequestToCompletion_BookingUpgraded() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Booking__c booking = getBooking();
        Id upgradedPackageId = getPackageId(UPGRADED_PACKAGE);
        Booking_Upgrade_Request__c request = new Booking_Upgrade_Request__c(
            Booking__c = booking.Id, Requested_Package__c = upgradedPackageId);
        Booking__c bookingBefore;
        Booking__c bookingAfter;

        Test.startTest();
        System.runAs(teamUser) {
            Database.insert(request, AccessLevel.USER_MODE);
            bookingBefore = readBookingAsUser(booking.Id);
            setStatus(request.Id, 'Quoted');
            setStatus(request.Id, 'Confirmed');
            setStatus(request.Id, 'Completed');
            bookingAfter = readBookingAsUser(booking.Id);
        }
        Test.stopTest();

        Booking_Upgrade_Request__c saved = [
            SELECT Status__c, OwnerId, Quote_Date__c, Confirmed_By__c, Completed_Date__c,
                Previous_Total_Price__c, New_Total_Price__c
            FROM Booking_Upgrade_Request__c WHERE Id = :request.Id
        ];
        Assert.areEqual('Completed', saved.Status__c, 'The team should be able to complete the request');
        Assert.areEqual(getQueueId(), saved.OwnerId, 'The request should be owned by the upgrade queue');
        Assert.areEqual(Date.today(), saved.Quote_Date__c, 'Quoting should stamp the quote date');
        Assert.areEqual(teamUser.Id, saved.Confirmed_By__c, 'The team member should be recorded as confirming');
        Assert.isNotNull(saved.Completed_Date__c, 'Completion should be stamped');
        Assert.areEqual(TOTAL_BEFORE_UPGRADE, saved.Previous_Total_Price__c, 'The previous total should be recorded');
        Assert.areEqual(TOTAL_AFTER_UPGRADE, saved.New_Total_Price__c, 'The new total should be recorded');

        Assert.isNull(bookingBefore.Package__c, 'Before completion the booking should have no package');
        Assert.areEqual(TOTAL_BEFORE_UPGRADE, bookingBefore.Total_Price__c, 'Total before the upgrade');
        Assert.areEqual(upgradedPackageId, bookingAfter.Package__c, 'Completion should set the booking package');
        Assert.areEqual('Upgraded', bookingAfter.Package_Tier__c, 'The booking should show the Upgraded tier');
        Assert.isTrue(bookingAfter.Is_Upgraded__c, 'The booking should be marked upgraded');
        Assert.areEqual(TOTAL_AFTER_UPGRADE, bookingAfter.Total_Price__c, 'The booking total should include the upgrade');
    }

    // AC-2: the team declines a quoted request with a reason; the booking is unchanged.
    @IsTest
    static void teamUserDeclinesQuotedRequest_RequestDeclined() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Booking__c booking = getBooking();
        Booking_Upgrade_Request__c request = new Booking_Upgrade_Request__c(
            Booking__c = booking.Id, Requested_Package__c = getPackageId(UPGRADED_PACKAGE));

        Test.startTest();
        System.runAs(teamUser) {
            Database.insert(request, AccessLevel.USER_MODE);
            setStatus(request.Id, 'Quoted');
            Database.update(new Booking_Upgrade_Request__c(Id = request.Id, Status__c = 'Declined',
                Decline_Reason__c = 'Guest changed plans'), AccessLevel.USER_MODE);
        }
        Test.stopTest();

        Booking_Upgrade_Request__c saved = [
            SELECT Status__c, Decline_Reason__c, Declined_Date__c FROM Booking_Upgrade_Request__c WHERE Id = :request.Id
        ];
        Assert.areEqual('Declined', saved.Status__c, 'The team should be able to decline the request');
        Assert.areEqual('Guest changed plans', saved.Decline_Reason__c, 'The decline reason should be saved');
        Assert.isNotNull(saved.Declined_Date__c, 'The decline should be stamped');
        Booking__c savedBooking = [SELECT Package__c, Is_Upgraded__c FROM Booking__c WHERE Id = :booking.Id];
        Assert.isNull(savedBooking.Package__c, 'A declined request should not change the booking package');
        Assert.isFalse(savedBooking.Is_Upgraded__c, 'A declined request should not mark the booking upgraded');
    }

    // AC-2 bulk: more than 200 requests created and quoted in user mode.
    @IsTest
    static void teamUserCreatesAndQuotesRequestsInBulk_AllSaved() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Id upgradedPackageId = getPackageId(UPGRADED_PACKAGE);
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Booking__c booking : createBookings(BULK_COUNT)) {
            requests.add(new Booking_Upgrade_Request__c(Booking__c = booking.Id, Requested_Package__c = upgradedPackageId));
        }

        Test.startTest();
        System.runAs(teamUser) {
            Database.insert(requests, AccessLevel.USER_MODE);
            List<Booking_Upgrade_Request__c> quotes = new List<Booking_Upgrade_Request__c>();
            for (Booking_Upgrade_Request__c request : requests) {
                quotes.add(new Booking_Upgrade_Request__c(Id = request.Id, Status__c = 'Quoted'));
            }
            Database.update(quotes, AccessLevel.USER_MODE);
        }
        Test.stopTest();

        Integer quotedCount = [
            SELECT COUNT() FROM Booking_Upgrade_Request__c
            WHERE Status__c = 'Quoted' AND OwnerId = :getQueueId() AND CreatedById = :teamUser.Id
        ];
        Assert.areEqual(BULK_COUNT, quotedCount, 'Every request should be created for the queue and quoted');
    }

    // AC-3: a Coral Cloud user without the team permission set opens the Experience and booking,
    // but cannot create a package.
    @IsTest
    static void coralUserWithoutTeamPermissionSetCreatesPackage_IsRefused() {
        User coralUser = getTestUser(CORAL_LAST_NAME);
        Id experienceId = getExperienceId(CATALOGUE_EXPERIENCE);
        Experience_Package__c pkg = new Experience_Package__c(Name = NEW_PACKAGE_PREFIX + 'Refused',
            Experience__c = experienceId, Tier__c = 'Standard', Price_Per_Guest__c = 30);

        Integer visibleExperiences;
        SecurityException caught;
        Test.startTest();
        System.runAs(coralUser) {
            visibleExperiences = [SELECT COUNT() FROM Experience__c WHERE Id = :experienceId WITH USER_MODE];
            try {
                Database.insert(pkg, AccessLevel.USER_MODE);
            } catch (SecurityException e) {
                caught = e;
            }
        }
        Test.stopTest();

        Assert.areEqual(1, visibleExperiences, 'The Coral Cloud user should be able to open the Experience');
        assertEntityDenied(caught, 'Experience_Package__c', 'Without the team permission set no package is created');
        Assert.areEqual(0, [SELECT COUNT() FROM Experience_Package__c WHERE Experience__c = :experienceId],
            'No package should be created');
    }

    // AC-3 bulk: the same user cannot create upgrade requests for a booking they can open.
    @IsTest
    static void coralUserWithoutTeamPermissionSetCreatesRequestsInBulk_IsRefused() {
        User coralUser = getTestUser(CORAL_LAST_NAME);
        Booking__c booking = getBooking();
        Id upgradedPackageId = getPackageId(UPGRADED_PACKAGE);
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Integer i = 0; i < BULK_COUNT; i++) {
            requests.add(new Booking_Upgrade_Request__c(Booking__c = booking.Id, Requested_Package__c = upgradedPackageId));
        }

        Integer visibleBookings;
        SecurityException caught;
        Test.startTest();
        System.runAs(coralUser) {
            visibleBookings = [SELECT COUNT() FROM Booking__c WHERE Id = :booking.Id WITH USER_MODE];
            try {
                Database.insert(requests, AccessLevel.USER_MODE);
            } catch (SecurityException e) {
                caught = e;
            }
        }
        Test.stopTest();

        Assert.areEqual(1, visibleBookings, 'The Coral Cloud user should be able to open the booking');
        assertEntityDenied(caught, 'Booking_Upgrade_Request__c', 'Without the team permission set no request is created');
        Assert.areEqual(0, [SELECT COUNT() FROM Booking_Upgrade_Request__c], 'No request should be created');
    }

    // AC-3: the same user cannot edit a package.
    @IsTest
    static void coralUserWithoutTeamPermissionSetEditsPackage_IsRefused() {
        User coralUser = getTestUser(CORAL_LAST_NAME);
        Id packageId = getPackageId(UPGRADED_PACKAGE);

        SecurityException caught;
        Test.startTest();
        System.runAs(coralUser) {
            try {
                Database.update(new Experience_Package__c(Id = packageId, Price_Per_Guest__c = 1), AccessLevel.USER_MODE);
            } catch (SecurityException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertEntityDenied(caught, 'Experience_Package__c', 'Without the team permission set no package is edited');
        Assert.areEqual(UPGRADED_PRICE, [SELECT Price_Per_Guest__c FROM Experience_Package__c WHERE Id = :packageId].Price_Per_Guest__c,
            'The package should be unchanged');
    }

    // AC-3: the same user cannot edit an upgrade request.
    @IsTest
    static void coralUserWithoutTeamPermissionSetEditsRequest_IsRefused() {
        User coralUser = getTestUser(CORAL_LAST_NAME);
        Booking_Upgrade_Request__c request = createRequest();

        SecurityException caught;
        Test.startTest();
        System.runAs(coralUser) {
            try {
                Database.update(new Booking_Upgrade_Request__c(Id = request.Id, Status__c = 'Quoted'), AccessLevel.USER_MODE);
            } catch (SecurityException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertEntityDenied(caught, 'Booking_Upgrade_Request__c', 'Without the team permission set no request is edited');
        Assert.areEqual('New', [SELECT Status__c FROM Booking_Upgrade_Request__c WHERE Id = :request.Id].Status__c,
            'The request should be unchanged');
    }

    // AC-3: a user with neither permission set gets no packages or requests.
    @IsTest
    static void userWithoutPermissionSetsQueriesPackagesAndRequests_IsRefused() {
        User noAccessUser = getTestUser(NO_ACCESS_LAST_NAME);
        createRequest();

        QueryException packageError;
        QueryException requestError;
        Test.startTest();
        System.runAs(noAccessUser) {
            try {
                List<Experience_Package__c> packages = [SELECT Id FROM Experience_Package__c WITH USER_MODE];
            } catch (QueryException e) {
                packageError = e;
            }
            try {
                List<Booking_Upgrade_Request__c> requests = [SELECT Id FROM Booking_Upgrade_Request__c WITH USER_MODE];
            } catch (QueryException e) {
                requestError = e;
            }
        }
        Test.stopTest();

        Assert.isNotNull(packageError, 'The package query should be refused without object access');
        Assert.isTrue(packageError.getMessage().contains('Experience_Package__c'),
            'The refusal should name the package object: ' + packageError.getMessage());
        Assert.isNotNull(requestError, 'The request query should be refused without object access');
        Assert.isTrue(requestError.getMessage().contains('Booking_Upgrade_Request__c'),
            'The refusal should name the request object: ' + requestError.getMessage());
    }

    // AC-4: the team cannot delete a package.
    @IsTest
    static void teamUserDeletesPackage_IsRefused() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Id packageId = getPackageId(STANDARD_PACKAGE);

        TypeException caught;
        Test.startTest();
        System.runAs(teamUser) {
            try {
                Database.delete(new Experience_Package__c(Id = packageId), AccessLevel.USER_MODE);
            } catch (TypeException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertAccessRefused(caught, 'DELETE', 'Experience_Package__c', 'The team should not be able to delete a package');
        Assert.areEqual(1, [SELECT COUNT() FROM Experience_Package__c WHERE Id = :packageId], 'The package should still exist');
    }

    // AC-4: the team cannot delete a request.
    @IsTest
    static void teamUserDeletesRequest_IsRefused() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Booking_Upgrade_Request__c request = createRequest();

        TypeException caught;
        Test.startTest();
        System.runAs(teamUser) {
            try {
                Database.delete(request, AccessLevel.USER_MODE);
            } catch (TypeException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertAccessRefused(caught, 'DELETE', 'Booking_Upgrade_Request__c', 'The team should not be able to delete a request');
        Assert.areEqual(1, [SELECT COUNT() FROM Booking_Upgrade_Request__c WHERE Id = :request.Id], 'The request should still exist');
    }

    // AC-4: an administrator (the running user) can delete a request.
    @IsTest
    static void administratorDeletesRequest_RequestDeleted() {
        Booking_Upgrade_Request__c request = createRequest();

        Test.startTest();
        Database.DeleteResult result = Database.delete(request, AccessLevel.USER_MODE);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'An administrator should be able to delete a request');
        Assert.areEqual(0, [SELECT COUNT() FROM Booking_Upgrade_Request__c WHERE Id = :request.Id], 'The request should be deleted');
    }

    // Decision 11 (AC-5): with Coral Cloud's booking edit access the team still cannot set the booking's
    // package themselves; only completing a request sets it.
    @IsTest
    static void teamUserSetsBookingPackageDirectly_IsRefused() {
        User teamUser = getTestUser(TEAM_LAST_NAME);
        Booking__c booking = getBooking();
        Id upgradedPackageId = getPackageId(UPGRADED_PACKAGE);

        Exception caught;
        Test.startTest();
        System.runAs(teamUser) {
            try {
                Database.update(new Booking__c(Id = booking.Id, Package__c = upgradedPackageId), AccessLevel.USER_MODE);
            } catch (Exception e) {
                caught = e;
            }
        }
        Test.stopTest();

        Assert.isNotNull(caught, 'The read-only booking package should not be editable by the team');
        Assert.isNull([SELECT Package__c FROM Booking__c WHERE Id = :booking.Id].Package__c, 'The booking should be unchanged');
    }

    // ---------- helpers ----------

    private static void setStatus(Id requestId, String status) {
        Database.update(new Booking_Upgrade_Request__c(Id = requestId, Status__c = status), AccessLevel.USER_MODE);
    }

    private static Booking__c readBookingAsUser(Id bookingId) {
        return [
            SELECT Package__c, Package_Tier__c, Is_Upgraded__c, Total_Price__c
            FROM Booking__c WHERE Id = :bookingId WITH USER_MODE
        ];
    }

    private static List<Booking__c> createBookings(Integer count) {
        Id contactId = [SELECT Id FROM Contact WHERE LastName = 'BUA Guest' LIMIT 1].Id;
        Id sessionId = [SELECT Id FROM Session__c WHERE Experience__r.Name = :UPGRADE_EXPERIENCE LIMIT 1].Id;
        List<Booking__c> bookings = new List<Booking__c>();
        for (Integer i = 0; i < count; i++) {
            bookings.add(new Booking__c(Session__c = sessionId, Contact__c = contactId, Number_of_Guests__c = GUESTS));
        }
        insert bookings;
        return bookings;
    }

    private static Booking_Upgrade_Request__c createRequest() {
        Booking_Upgrade_Request__c request = new Booking_Upgrade_Request__c(
            Booking__c = getBooking().Id, Requested_Package__c = getPackageId(UPGRADED_PACKAGE));
        insert request;
        return request;
    }

    private static Booking__c getBooking() {
        return [SELECT Id FROM Booking__c WHERE Session__r.Experience__r.Name = :UPGRADE_EXPERIENCE LIMIT 1];
    }

    private static Id getExperienceId(String name) {
        return [SELECT Id FROM Experience__c WHERE Name = :name LIMIT 1].Id;
    }

    private static Id getPackageId(String name) {
        return [SELECT Id FROM Experience_Package__c WHERE Name = :name LIMIT 1].Id;
    }

    private static Id getQueueId() {
        return [SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = :QUEUE_NAME LIMIT 1].Id;
    }

    private static void createUsersWithPermissionSets() {
        Id standardProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id;
        Map<String, Id> permSetIdByName = new Map<String, Id>();
        for (PermissionSet ps : [
            SELECT Id, Name FROM PermissionSet WHERE Name IN (:TEAM_PERMISSION_SET, :CORAL_PERMISSION_SET)
        ]) {
            permSetIdByName.put(ps.Name, ps.Id);
        }

        String uniqueKey = String.valueOf(UserInfo.getOrganizationId()).left(15) + Datetime.now().getTime();
        User teamUser = buildUser(standardProfileId, TEAM_LAST_NAME, 'buateam', uniqueKey);
        User coralUser = buildUser(standardProfileId, CORAL_LAST_NAME, 'buacoral', uniqueKey);
        User noAccessUser = buildUser(standardProfileId, NO_ACCESS_LAST_NAME, 'buanone', uniqueKey);
        insert new List<User>{ teamUser, coralUser, noAccessUser };

        // Coral_Clouds includes the Einstein GPT Sales Emails user permission, which the Salesforce user
        // license allows only with this permission set license: assign it first, as Setup would require.
        List<PermissionSetLicenseAssign> licenseAssignments = new List<PermissionSetLicenseAssign>();
        for (PermissionSetLicense psl : [
            SELECT Id FROM PermissionSetLicense WHERE DeveloperName IN :CORAL_PERMISSION_SET_LICENSES
        ]) {
            licenseAssignments.add(new PermissionSetLicenseAssign(AssigneeId = teamUser.Id, PermissionSetLicenseId = psl.Id));
            licenseAssignments.add(new PermissionSetLicenseAssign(AssigneeId = coralUser.Id, PermissionSetLicenseId = psl.Id));
        }
        insert licenseAssignments;

        insert new List<PermissionSetAssignment>{
            new PermissionSetAssignment(AssigneeId = teamUser.Id, PermissionSetId = permSetIdByName.get(TEAM_PERMISSION_SET)),
            new PermissionSetAssignment(AssigneeId = teamUser.Id, PermissionSetId = permSetIdByName.get(CORAL_PERMISSION_SET)),
            new PermissionSetAssignment(AssigneeId = coralUser.Id, PermissionSetId = permSetIdByName.get(CORAL_PERMISSION_SET))
        };
    }

    private static User buildUser(Id profileId, String lastName, String aliasValue, String uniqueKey) {
        return new User(
            ProfileId = profileId,
            LastName = lastName,
            Alias = aliasValue,
            Email = aliasValue + USERNAME_DOMAIN,
            Username = aliasValue + '.' + uniqueKey + USERNAME_DOMAIN,
            TimeZoneSidKey = 'Europe/Riga',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
    }

    private static User getTestUser(String lastName) {
        String usernamePattern = '%' + USERNAME_DOMAIN;
        return [SELECT Id FROM User WHERE LastName = :lastName AND Username LIKE :usernamePattern LIMIT 1];
    }

    // User-mode DML by a user who can read the object but lacks this operation's permission is refused
    // with a System.TypeException "DML operation <OPERATION> not allowed on <object>".
    private static void assertAccessRefused(Exception caught, String operation, String objectName, String message) {
        Assert.isNotNull(caught, message);
        Assert.areEqual('DML operation ' + operation + ' not allowed on ' + objectName, caught.getMessage(), message);
    }

    // User-mode DML by a user with no access to the object at all (not even read) is refused by the
    // platform with a System.SecurityException "Access to entity '<object>' denied".
    private static void assertEntityDenied(Exception caught, String objectName, String message) {
        Assert.isNotNull(caught, message);
        Assert.areEqual('Access to entity \'' + objectName + '\' denied', caught.getMessage(), message);
    }
}
