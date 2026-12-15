/**
 * Tests for BookingUpgradeAvailability through BookingUpgradeRequestTrigger (ADSD-19 AC-1 to AC-6).
 * Every test builds a full valid setup (Experience, active Standard and Upgraded packages, Contact,
 * Session 5 days ahead, bookings), so the request Flows and validation rules in the org accept it.
 * A booking "upgraded by a completed request" is a booking with Is_Upgraded__c checked: that flag
 * drives the Session__c.Upgraded_Guests__c roll-up, and completion sets it (ADSD-22).
 */
@IsTest
private class BookingUpgradeAvailabilityTest {

    private static final Integer BULK_SIZE = 251;

    @TestSetup
    static void setupData() {
        Experience__c experience = new Experience__c(Name = 'Sunset Sailing', Price__c = 40);
        insert experience;
        insert new List<Experience_Package__c>{
            new Experience_Package__c(Name = 'Standard', Experience__c = experience.Id, Tier__c = 'Standard',
                Price_Per_Guest__c = 40, Is_Active__c = true),
            new Experience_Package__c(Name = 'Premium', Experience__c = experience.Id, Tier__c = 'Upgraded',
                Price_Per_Guest__c = 65, Upgraded_Places_Per_Session__c = 4, Is_Active__c = true)
        };
        insert new Contact(FirstName = 'Test', LastName = 'Guest', Email = 'guest@example.com');
        insert new Session__c(Experience__c = experience.Id, Date__c = Date.today().addDays(5),
            Start_Time__c = Time.newInstance(10, 0, 0, 0));
    }

    // AC-1: places left exactly equal to the booking's guests.
    @IsTest
    static void shouldSave_WhenPlacesLeftEqualGuests() {
        setUpgradedPlaces(4);
        Booking__c booking = createBookings(1, 4, false)[0];

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Enough places are left: ' + result.getErrors());
    }

    // AC-1: completed upgrades reduce the places, and what is left still covers the guests.
    @IsTest
    static void shouldSave_WhenPlacesLeftAfterCompletedUpgradesCoverGuests() {
        setUpgradedPlaces(5);
        createBookings(1, 2, true);
        Booking__c booking = createBookings(1, 3, false)[0];

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), '5 places minus 2 upgraded guests cover 3 guests: ' + result.getErrors());
    }

    // AC-2
    @IsTest
    static void shouldRefuseWithPlacesLeft_WhenTooFewPlaces() {
        setUpgradedPlaces(4);
        createBookings(1, 2, true);
        Booking__c booking = createBookings(1, 3, false)[0];

        Test.startTest();
        Database.SaveResult result = Database.insert(newRequest(booking.Id), false);
        Test.stopTest();

        assertRefused(result, 'Only 2 upgraded places are left on this session; the booking has 3 guests.');
    }

    // AC-2: more guests upgraded than places (places lowered later) shows 0 left.
    @IsTest
    static void shouldShowZeroPlacesLeft_WhenUpgradedGuestsExceedPlaces() {
        Test.startTest();
        String message = BookingUpgradeAvailability.buildNotEnoughPlacesMessage(-1, 1);
        Test.stopTest();

        Assert.areEqual('Only 0 upgraded places are left on this session; the booking has 1 guest.', message,
            'Places left below zero should be shown as 0');
    }

    // AC-3
    @IsTest
    static void shouldShowPlacesLeft_OnOpenRequest() {
        setUpgradedPlaces(10);
        createBookings(1, 3, true);
        Booking__c booking = createBookings(1, 2, false)[0];

        Test.startTest();
        Booking_Upgrade_Request__c request = newRequest(booking.Id);
        insert request;
        Test.stopTest();

        Assert.areEqual(7, getPlacesLeft(request.Id), '10 places minus 3 upgraded guests should leave 7');
    }

    // AC-4: places run out between confirmation and completion.
    @IsTest
    static void shouldRefuseCompletion_WhenPlacesRunOut() {
        setUpgradedPlaces(4);
        Booking__c booking = createBookings(1, 3, false)[0];
        Booking_Upgrade_Request__c request = createConfirmedRequests(new List<Booking__c>{ booking })[0];
        createBookings(1, 2, true);

        Test.startTest();
        Database.SaveResult result = Database.update(
            new Booking_Upgrade_Request__c(Id = request.Id, Status__c = BookingUpgradeEligibility.STATUS_COMPLETED), false);
        Test.stopTest();

        assertRefused(result, 'The upgraded places are no longer available: only 2 upgraded places are left on this session; the booking has 3 guests.');
        Assert.areEqual(BookingUpgradeEligibility.STATUS_CONFIRMED,
            [SELECT Status__c FROM Booking_Upgrade_Request__c WHERE Id = :request.Id].Status__c, 'The request should stay Confirmed');
        Booking__c unchanged = [SELECT Is_Upgraded__c, Package__c, Upgrade_Extra_Cost__c FROM Booking__c WHERE Id = :booking.Id];
        Assert.isFalse(unchanged.Is_Upgraded__c, 'The booking should not be upgraded');
        Assert.isNull(unchanged.Package__c, 'The booking package should be unchanged');
        Assert.isNull(unchanged.Upgrade_Extra_Cost__c, 'The booking extra cost should be unchanged');
    }

    // AC-4 positive: places still left at completion.
    @IsTest
    static void shouldComplete_WhenPlacesStillLeft() {
        setUpgradedPlaces(4);
        Booking__c booking = createBookings(1, 3, false)[0];
        Booking_Upgrade_Request__c request = createConfirmedRequests(new List<Booking__c>{ booking })[0];

        Test.startTest();
        Database.SaveResult result = Database.update(
            new Booking_Upgrade_Request__c(Id = request.Id, Status__c = BookingUpgradeEligibility.STATUS_COMPLETED), false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Completion with enough places should succeed: ' + result.getErrors());
    }

    // AC-4: two completions in one save cannot both take the last places.
    @IsTest
    static void shouldRefuseSecondCompletion_WhenOneSaveTakesTheLastPlaces() {
        setUpgradedPlaces(4);
        List<Booking_Upgrade_Request__c> requests = createConfirmedRequests(createBookings(2, 3, false));

        Test.startTest();
        List<Database.SaveResult> results = Database.update(new List<Booking_Upgrade_Request__c>{
            new Booking_Upgrade_Request__c(Id = requests[0].Id, Status__c = BookingUpgradeEligibility.STATUS_COMPLETED),
            new Booking_Upgrade_Request__c(Id = requests[1].Id, Status__c = BookingUpgradeEligibility.STATUS_COMPLETED)
        }, false);
        Test.stopTest();

        Assert.isTrue(results[0].isSuccess(), 'The first completion should succeed: ' + results[0].getErrors());
        assertRefused(results[1], 'The upgraded places are no longer available: only 1 upgraded place is left on this session; the booking has 3 guests.');
    }

    // AC-5
    @IsTest
    static void shouldLowerPlacesLeft_WhenUpgradeCompleted() {
        setUpgradedPlaces(10);
        List<Booking__c> bookings = createBookings(2, 2, false);
        Booking_Upgrade_Request__c completing = createConfirmedRequests(new List<Booking__c>{ bookings[0] })[0];
        Booking_Upgrade_Request__c other = newRequest(bookings[1].Id);
        insert other;
        Assert.areEqual(10, getPlacesLeft(other.Id), 'No upgrade completed yet: all 10 places left');

        Test.startTest();
        update new Booking_Upgrade_Request__c(Id = completing.Id, Status__c = BookingUpgradeEligibility.STATUS_COMPLETED);
        // Completion marks the booking upgraded (ADSD-22 Flow); set here so this test does not depend on it.
        update new Booking__c(Id = bookings[0].Id, Is_Upgraded__c = true);
        Test.stopTest();

        Assert.areEqual(8, getPlacesLeft(other.Id), 'Places left should drop by the completed booking\'s 2 guests');
    }

    // AC-6: declined and expired (declined with "Quote expired") requests do not take places.
    @IsTest
    static void shouldNotCountDeclinedOrExpiredRequests() {
        setUpgradedPlaces(4);
        List<Booking__c> bookings = createBookings(3, 4, false);
        List<Booking_Upgrade_Request__c> earlier = new List<Booking_Upgrade_Request__c>{
            newRequest(bookings[0].Id), newRequest(bookings[1].Id)
        };
        insert earlier;
        update new List<Booking_Upgrade_Request__c>{
            new Booking_Upgrade_Request__c(Id = earlier[0].Id, Status__c = 'Declined', Decline_Reason__c = 'Guest changed plans'),
            new Booking_Upgrade_Request__c(Id = earlier[1].Id, Status__c = 'Declined', Decline_Reason__c = 'Quote expired')
        };

        Test.startTest();
        Booking_Upgrade_Request__c request = newRequest(bookings[2].Id);
        Database.SaveResult result = Database.insert(request, false);
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Declined requests should not take places: ' + result.getErrors());
        Assert.areEqual(4, getPlacesLeft(request.Id), 'All 4 places should still be left');
    }

    // Bulk: open requests hold no places, so 251 requests of 2 guests each fit 3 places.
    @IsTest
    static void shouldSaveAll_WhenBulkRequestsEachFit() {
        setUpgradedPlaces(3);
        List<Booking_Upgrade_Request__c> requests = newRequests(createBookings(BULK_SIZE, 2, false));

        Test.startTest();
        insert requests;
        Test.stopTest();

        Assert.areEqual(BULK_SIZE, [SELECT COUNT() FROM Booking_Upgrade_Request__c], 'Every request should be saved');
    }

    // Bulk negative: 251 requests of 2 guests against 1 place, all refused.
    @IsTest
    static void shouldRefuseAll_WhenBulkRequestsExceedPlaces() {
        setUpgradedPlaces(1);
        List<Booking_Upgrade_Request__c> requests = newRequests(createBookings(BULK_SIZE, 2, false));

        Test.startTest();
        List<Database.SaveResult> results = Database.insert(requests, false);
        Test.stopTest();

        for (Database.SaveResult result : results) {
            assertRefused(result, 'Only 1 upgraded place is left on this session; the booking has 2 guests.');
        }
        Assert.areEqual(0, [SELECT COUNT() FROM Booking_Upgrade_Request__c], 'No request should be saved');
    }

    // ---- helpers ----

    private static void setUpgradedPlaces(Integer places) {
        update new Experience_Package__c(Id = getUpgradedPackageId(), Upgraded_Places_Per_Session__c = places);
    }

    private static List<Booking__c> createBookings(Integer count, Integer guests, Boolean isUpgraded) {
        Id contactId = [SELECT Id FROM Contact LIMIT 1].Id;
        Id sessionId = [SELECT Id FROM Session__c LIMIT 1].Id;
        List<Booking__c> bookings = new List<Booking__c>();
        for (Integer i = 0; i < count; i++) {
            bookings.add(new Booking__c(Session__c = sessionId, Contact__c = contactId,
                Number_of_Guests__c = guests, Is_Upgraded__c = isUpgraded));
        }
        insert bookings;
        return bookings;
    }

    /** Inserts one request per booking and moves them New, Quoted, Confirmed, as staff do on the Path. */
    private static List<Booking_Upgrade_Request__c> createConfirmedRequests(List<Booking__c> bookings) {
        List<Booking_Upgrade_Request__c> requests = newRequests(bookings);
        insert requests;
        update setStatus(requests, BookingUpgradeEligibility.STATUS_QUOTED);
        update setStatus(requests, BookingUpgradeEligibility.STATUS_CONFIRMED);
        return requests;
    }

    private static List<Booking_Upgrade_Request__c> setStatus(List<Booking_Upgrade_Request__c> requests, String status) {
        List<Booking_Upgrade_Request__c> changes = new List<Booking_Upgrade_Request__c>();
        for (Booking_Upgrade_Request__c request : requests) {
            changes.add(new Booking_Upgrade_Request__c(Id = request.Id, Status__c = status));
        }
        return changes;
    }

    private static List<Booking_Upgrade_Request__c> newRequests(List<Booking__c> bookings) {
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Booking__c booking : bookings) {
            requests.add(newRequest(booking.Id));
        }
        return requests;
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

    private static Decimal getPlacesLeft(Id requestId) {
        return [SELECT Upgraded_Places_Left__c FROM Booking_Upgrade_Request__c WHERE Id = :requestId].Upgraded_Places_Left__c;
    }

    private static void assertRefused(Database.SaveResult result, String expectedError) {
        Assert.isFalse(result.isSuccess(), 'The save should be refused with: ' + expectedError);
        List<String> messages = new List<String>();
        for (Database.Error error : result.getErrors()) {
            messages.add(error.getMessage());
        }
        Assert.isTrue(messages.contains(expectedError), 'Expected error "' + expectedError + '", got ' + messages);
    }
}
