/**
 * Tests for BookingUpgradeRequestTrigger, BookingUpgradeRequestTriggerHandler and
 * BookingUpgradeEligibility (ADSD-18 AC-1 to AC-7). Every test builds a full valid setup
 * (Experience, active Standard and Upgraded packages, Contact, Session, Booking), so the
 * request Flows and validation rules active in the org accept the requests that should pass.
 * The fixed-date tests assume the org time zone Europe/Riga (UTC+2 in winter, UTC+3 in summer).
 */
@IsTest
private class BookingUpgradeEligibilityTest {

    private static final Integer BULK_SIZE = 251;
    private static final Integer GUESTS_PER_BOOKING = 2;
    private static final Time SESSION_START_TIME = Time.newInstance(10, 0, 0, 0);
    // 10:00 in Riga on these dates is 08:00 GMT (winter) and 07:00 GMT (summer).
    private static final Date WINTER_SESSION_DATE = Date.newInstance(2030, 1, 15);
    private static final Datetime WINTER_SESSION_START_GMT = Datetime.newInstanceGmt(2030, 1, 15, 8, 0, 0);
    private static final Date SUMMER_SESSION_DATE = Date.newInstance(2030, 7, 15);
    private static final Datetime SUMMER_SESSION_START_GMT = Datetime.newInstanceGmt(2030, 7, 15, 7, 0, 0);

    @TestSetup
    static void setupData() {
        Experience__c experience = new Experience__c(Name = 'Reef Snorkeling', Price__c = 40);
        insert experience;
        insert new List<Experience_Package__c>{
            new Experience_Package__c(Name = 'Standard', Experience__c = experience.Id, Tier__c = 'Standard',
                Price_Per_Guest__c = 40, Is_Active__c = true),
            new Experience_Package__c(Name = 'Premium', Experience__c = experience.Id, Tier__c = 'Upgraded',
                Price_Per_Guest__c = 65, Upgraded_Places_Per_Session__c = 9999, Is_Active__c = true)
        };
        insert new Contact(FirstName = 'Test', LastName = 'Guest', Email = 'guest@example.com');
        createSession(Date.today().addDays(5));
    }

    // AC-3 (session 5 days ahead, real time): saved, status New.
    @IsTest
    static void shouldSaveWithStatusNew_WhenBookingEligible() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'An eligible request should be saved: ' + result.getErrors());
        Assert.areEqual(BookingUpgradeEligibility.STATUS_NEW, getStatus(result.getId()), 'A new request should have status New');
    }

    // AC-1
    @IsTest
    static void shouldRefuse_WhenBookingCanceled() {
        // Only the changed field is sent: the booking's master-detail fields cannot be updated.
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        update new Booking__c(Id = booking.Id, Is_Canceled__c = true);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_BOOKING_CANCELED);
    }

    // AC-2 (real time): session tomorrow.
    @IsTest
    static void shouldRefuse_WhenSessionStartsTomorrow() {
        Booking__c booking = createBookings(1, createSession(Date.today().addDays(1)))[0];

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_TOO_LATE);
    }

    // AC-2: one second less than 48 hours before the session start in Riga time.
    @IsTest
    static void shouldRefuse_WhenSessionStartsOneSecondUnder48Hours() {
        Booking__c booking = createBookings(1, createSession(WINTER_SESSION_DATE))[0];
        BookingUpgradeEligibility.currentTime = WINTER_SESSION_START_GMT.addHours(-48).addSeconds(1);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_TOO_LATE);
    }

    // AC-3: exactly 48 hours before the session start in Riga winter time.
    @IsTest
    static void shouldSave_WhenSessionStartsInExactly48HoursInWinter() {
        Booking__c booking = createBookings(1, createSession(WINTER_SESSION_DATE))[0];
        BookingUpgradeEligibility.currentTime = WINTER_SESSION_START_GMT.addHours(-48);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Exactly 48 hours before the session is allowed: ' + result.getErrors());
        Assert.areEqual(BookingUpgradeEligibility.STATUS_NEW, getStatus(result.getId()), 'The request should have status New');
    }

    // AC-3: exactly 48 hours before the session start in Riga summer (daylight-saving) time.
    @IsTest
    static void shouldSave_WhenSessionStartsInExactly48HoursInSummer() {
        Booking__c booking = createBookings(1, createSession(SUMMER_SESSION_DATE))[0];
        BookingUpgradeEligibility.currentTime = SUMMER_SESSION_START_GMT.addHours(-48);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Exactly 48 hours before a summer session is allowed: ' + result.getErrors());
    }

    // Session start without a start time counts from the start of the day.
    @IsTest
    static void shouldReadBlankStartTimeAsStartOfDay() {
        Session__c session = new Session__c(Date__c = WINTER_SESSION_DATE);

        Test.startTest();
        Datetime start = BookingUpgradeEligibility.getSessionStart(session);
        Test.stopTest();

        Assert.areEqual(Datetime.newInstanceGmt(2030, 1, 14, 22, 0, 0), start, 'Midnight in Riga winter time is 22:00 GMT the day before');
        Assert.isNull(BookingUpgradeEligibility.getSessionStart(new Session__c()), 'A session without a date has no start');
    }

    // AC-4: booking on an Upgraded package.
    @IsTest
    static void shouldRefuse_WhenBookingOnUpgradedPackage() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        update new Booking__c(Id = booking.Id, Package__c = getUpgradedPackageId());

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_ALREADY_UPGRADED);
    }

    // AC-4: booking marked upgraded.
    @IsTest
    static void shouldRefuse_WhenBookingMarkedUpgraded() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        update new Booking__c(Id = booking.Id, Is_Upgraded__c = true);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_ALREADY_UPGRADED);
    }

    // AC-5: earlier request New.
    @IsTest
    static void shouldRefuse_WhenBookingHasNewRequest() {
        assertSecondRequestRefusedAfter(new List<String>());
    }

    // AC-5: earlier request Quoted.
    @IsTest
    static void shouldRefuse_WhenBookingHasQuotedRequest() {
        assertSecondRequestRefusedAfter(new List<String>{ BookingUpgradeEligibility.STATUS_QUOTED });
    }

    // AC-5: earlier request Confirmed.
    @IsTest
    static void shouldRefuse_WhenBookingHasConfirmedRequest() {
        assertSecondRequestRefusedAfter(new List<String>{
            BookingUpgradeEligibility.STATUS_QUOTED, BookingUpgradeEligibility.STATUS_CONFIRMED
        });
    }

    // AC-5: two requests for one booking in the same save.
    @IsTest
    static void shouldRefuseSecond_WhenTwoRequestsForOneBookingInOneSave() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];

        Test.startTest();
        List<Database.SaveResult> results = Database.insert(
            new List<Booking_Upgrade_Request__c>{ newRequest(booking.Id), newRequest(booking.Id) }, false);
        Test.stopTest();

        Assert.isTrue(results[0].isSuccess(), 'The first request should be saved: ' + results[0].getErrors());
        assertRefused(results[1], BookingUpgradeEligibility.ERROR_OPEN_REQUEST);
        Assert.areEqual(1, [SELECT COUNT() FROM Booking_Upgrade_Request__c WHERE Booking__c = :booking.Id],
            'Only one request should exist for the booking');
    }

    // AC-6: earlier request Declined.
    @IsTest
    static void shouldSave_WhenEarlierRequestDeclined() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        Booking_Upgrade_Request__c earlier = newRequest(booking.Id);
        insert earlier;
        earlier.Status__c = 'Declined';
        earlier.Decline_Reason__c = 'Guest changed plans';
        update earlier;

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'A request after a declined one should be saved: ' + result.getErrors());
    }

    // AC-6: earlier request Completed. The booking's upgrade marks are cleared afterwards so that
    // only the open-request rule is tested (completion may mark the booking upgraded, AC-4).
    @IsTest
    static void shouldSave_WhenEarlierRequestCompleted() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        Booking_Upgrade_Request__c earlier = newRequest(booking.Id);
        insert earlier;
        moveThroughStatuses(earlier, new List<String>{
            BookingUpgradeEligibility.STATUS_QUOTED, BookingUpgradeEligibility.STATUS_CONFIRMED,
            BookingUpgradeEligibility.STATUS_COMPLETED
        });
        Assert.areEqual(BookingUpgradeEligibility.STATUS_COMPLETED, getStatus(earlier.Id), 'Completion of an eligible booking should be allowed');
        update new Booking__c(Id = booking.Id, Package__c = null, Is_Upgraded__c = false, Upgrade_Extra_Cost__c = null);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'A request after a completed one should be saved: ' + result.getErrors());
    }

    // AC-7: open request, booking canceled, completion refused.
    @IsTest
    static void shouldRefuseCompletion_WhenBookingCanceled() {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        Booking_Upgrade_Request__c request = newRequest(booking.Id);
        insert request;
        moveThroughStatuses(request, new List<String>{
            BookingUpgradeEligibility.STATUS_QUOTED, BookingUpgradeEligibility.STATUS_CONFIRMED
        });
        update new Booking__c(Id = booking.Id, Is_Canceled__c = true);

        Test.startTest();
        request.Status__c = BookingUpgradeEligibility.STATUS_COMPLETED;
        Database.SaveResult result = Database.update(request, false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_COMPLETION_CANCELED);
        Assert.areEqual(BookingUpgradeEligibility.STATUS_CONFIRMED, getStatus(request.Id), 'The request should stay Confirmed');
    }

    // Bulk: 251 eligible bookings in one save.
    @IsTest
    static void shouldSaveAll_WhenBulkRequestsEligible() {
        List<Booking__c> bookings = createBookings(BULK_SIZE, getUpcomingSessionId());
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Booking__c booking : bookings) {
            requests.add(newRequest(booking.Id));
        }

        Test.startTest();
        insert requests;
        Test.stopTest();

        Assert.areEqual(BULK_SIZE, [SELECT COUNT() FROM Booking_Upgrade_Request__c WHERE Status__c = 'New'],
            'Every eligible request should be saved with status New');
    }

    // Bulk negative: 251 canceled bookings in one save, every request refused.
    @IsTest
    static void shouldRefuseAll_WhenBulkBookingsCanceled() {
        List<Booking__c> bookings = createBookings(BULK_SIZE, getUpcomingSessionId());
        List<Booking__c> canceledBookings = new List<Booking__c>();
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Booking__c booking : bookings) {
            canceledBookings.add(new Booking__c(Id = booking.Id, Is_Canceled__c = true));
            requests.add(newRequest(booking.Id));
        }
        update canceledBookings;

        Test.startTest();
        List<Database.SaveResult> results = Database.insert(requests, false);
        Test.stopTest();

        for (Database.SaveResult result : results) {
            assertRefused(result, BookingUpgradeEligibility.ERROR_BOOKING_CANCELED);
        }
        Assert.areEqual(0, [SELECT COUNT() FROM Booking_Upgrade_Request__c], 'No request should be saved');
    }

    // ---- helpers ----

    private static void assertSecondRequestRefusedAfter(List<String> earlierStatuses) {
        Booking__c booking = createBookings(1, getUpcomingSessionId())[0];
        Booking_Upgrade_Request__c earlier = newRequest(booking.Id);
        insert earlier;
        moveThroughStatuses(earlier, earlierStatuses);

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, BookingUpgradeEligibility.ERROR_OPEN_REQUEST);
    }

    /** Moves a request one step at a time, as staff do on the Path. */
    private static void moveThroughStatuses(Booking_Upgrade_Request__c request, List<String> statuses) {
        for (String status : statuses) {
            update new Booking_Upgrade_Request__c(Id = request.Id, Status__c = status);
        }
    }

    private static void assertRefused(Database.SaveResult result, String expectedError) {
        Assert.isFalse(result.isSuccess(), 'The request should be refused with: ' + expectedError);
        List<String> messages = new List<String>();
        for (Database.Error error : result.getErrors()) {
            messages.add(error.getMessage());
        }
        Assert.isTrue(messages.contains(expectedError), 'Expected error "' + expectedError + '", got ' + messages);
    }

    private static Id createSession(Date sessionDate) {
        Session__c session = new Session__c(
            Experience__c = [SELECT Id FROM Experience__c LIMIT 1].Id,
            Date__c = sessionDate,
            Start_Time__c = SESSION_START_TIME
        );
        insert session;
        return session.Id;
    }

    private static List<Booking__c> createBookings(Integer count, Id sessionId) {
        Id contactId = [SELECT Id FROM Contact LIMIT 1].Id;
        List<Booking__c> bookings = new List<Booking__c>();
        for (Integer i = 0; i < count; i++) {
            bookings.add(new Booking__c(Session__c = sessionId, Contact__c = contactId, Number_of_Guests__c = GUESTS_PER_BOOKING));
        }
        insert bookings;
        return bookings;
    }

    private static Booking_Upgrade_Request__c newRequest(Id bookingId) {
        return new Booking_Upgrade_Request__c(Booking__c = bookingId, Requested_Package__c = getUpgradedPackageId());
    }

    private static Id upgradedPackageId;

    private static Id getUpgradedPackageId() {
        if (upgradedPackageId == null) {
            upgradedPackageId = [SELECT Id FROM Experience_Package__c WHERE Tier__c = 'Upgraded' LIMIT 1].Id;
        }
        return upgradedPackageId;
    }

    private static Id getUpcomingSessionId() {
        return [SELECT Id FROM Session__c WHERE Date__c = :Date.today().addDays(5) LIMIT 1].Id;
    }

    private static String getStatus(Id requestId) {
        return [SELECT Status__c FROM Booking_Upgrade_Request__c WHERE Id = :requestId].Status__c;
    }
}
