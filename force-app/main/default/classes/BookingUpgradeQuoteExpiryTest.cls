/**
 * Tests for BookingUpgradeQuoteExpiry (ADSD-21 AC-3 to AC-6).
 * Every test builds a full valid setup (Experience, active Standard and Upgraded packages, Contact
 * with email, Session 5 days ahead, bookings), so the request Flows, trigger and validation rules in
 * the org accept it. Requests reach Quoted through the status, as staff do on the Path, so the quote
 * Flow stamps Quote_Date__c; the test then moves Quote_Date__c back to put the response deadline
 * (quote date + 3 days) in the past.
 */
@IsTest
private class BookingUpgradeQuoteExpiryTest {

    private static final Integer BULK_SIZE = 251;
    private static final String STATUS_QUOTED = 'Quoted';
    private static final String STATUS_CONFIRMED = 'Confirmed';
    private static final String STATUS_DECLINED = 'Declined';
    private static final String STATUS_NEW = 'New';
    /** Quote date 4 days ago: the deadline was yesterday. */
    private static final Integer EXPIRED_QUOTE_AGE_DAYS = 4;
    /** Quote date 3 days ago: the deadline is today. */
    private static final Integer DEADLINE_TODAY_QUOTE_AGE_DAYS = 3;

    @TestSetup
    static void setupData() {
        Experience__c experience = new Experience__c(Name = 'Sunset Sailing', Price__c = 40);
        insert experience;
        insert new List<Experience_Package__c>{
            new Experience_Package__c(Name = 'Standard', Experience__c = experience.Id, Tier__c = 'Standard',
                Price_Per_Guest__c = 40, Is_Active__c = true),
            new Experience_Package__c(Name = 'Premium', Experience__c = experience.Id, Tier__c = 'Upgraded',
                Price_Per_Guest__c = 65, Upgraded_Places_Per_Session__c = 9999, Is_Active__c = true)
        };
        insert new Contact(FirstName = 'Test', LastName = 'Guest', Email = 'guest@example.com');
        insert new Session__c(Experience__c = experience.Id, Date__c = Date.today().addDays(5),
            Start_Time__c = Time.newInstance(10, 0, 0, 0));
    }

    // AC-3: a Quoted request past its response deadline is declined with the reason "Quote expired".
    @IsTest
    static void shouldDeclineWithQuoteExpired_WhenDeadlinePassed() {
        Booking_Upgrade_Request__c request = createQuotedRequests(createBookings(1), EXPIRED_QUOTE_AGE_DAYS)[0];

        Test.startTest();
        Database.executeBatch(new BookingUpgradeQuoteExpiry());
        Test.stopTest();

        Booking_Upgrade_Request__c result = getRequest(request.Id);
        Assert.areEqual(STATUS_DECLINED, result.Status__c, 'A quote past its deadline should be declined');
        Assert.areEqual('Quote expired', result.Decline_Reason__c, 'The decline reason should say the quote expired');
    }

    // AC-4: a Quoted request whose deadline is today has not passed and stays Quoted.
    @IsTest
    static void shouldStayQuoted_WhenDeadlineIsToday() {
        Booking_Upgrade_Request__c request = createQuotedRequests(createBookings(1), DEADLINE_TODAY_QUOTE_AGE_DAYS)[0];
        Assert.areEqual(Date.today(), getRequest(request.Id).Response_Deadline__c, 'Setup: the deadline should be today');

        Test.startTest();
        Database.executeBatch(new BookingUpgradeQuoteExpiry());
        Test.stopTest();

        assertStillOpen(getRequest(request.Id), STATUS_QUOTED);
    }

    // AC-4: a Quoted request quoted today (deadline in 3 days) stays Quoted.
    @IsTest
    static void shouldStayQuoted_WhenDeadlineInFuture() {
        Booking_Upgrade_Request__c request = createQuotedRequests(createBookings(1), 0)[0];

        Test.startTest();
        Database.executeBatch(new BookingUpgradeQuoteExpiry());
        Test.stopTest();

        assertStillOpen(getRequest(request.Id), STATUS_QUOTED);
    }

    // AC-5: a Confirmed request whose response deadline has passed stays Confirmed.
    @IsTest
    static void shouldStayConfirmed_WhenConfirmedDeadlinePassed() {
        Booking_Upgrade_Request__c request = createQuotedRequests(createBookings(1), 0)[0];
        update new Booking_Upgrade_Request__c(Id = request.Id, Status__c = STATUS_CONFIRMED);
        setQuoteDate(new List<Booking_Upgrade_Request__c>{ request }, EXPIRED_QUOTE_AGE_DAYS);
        Assert.isTrue(getRequest(request.Id).Response_Deadline__c < Date.today(), 'Setup: the deadline should have passed');

        Test.startTest();
        Database.executeBatch(new BookingUpgradeQuoteExpiry());
        Test.stopTest();

        assertStillOpen(getRequest(request.Id), STATUS_CONFIRMED);
    }

    // AC-6: after a quote expired, a new eligible request for the same booking is saved.
    @IsTest
    static void shouldSaveNewRequest_WhenEarlierQuoteExpired() {
        Booking__c booking = createBookings(1)[0];
        Booking_Upgrade_Request__c expired = createQuotedRequests(new List<Booking__c>{ booking }, EXPIRED_QUOTE_AGE_DAYS)[0];
        Test.startTest();
        Database.executeBatch(new BookingUpgradeQuoteExpiry());
        Test.stopTest();
        Assert.areEqual(STATUS_DECLINED, getRequest(expired.Id).Status__c, 'Setup: the earlier quote should have expired');

        Booking_Upgrade_Request__c newRequest = newRequest(booking.Id);
        Database.SaveResult result = Database.insert(newRequest, false);

        Assert.isTrue(result.isSuccess(), 'A new request after an expired quote should be saved: ' + result.getErrors());
        Assert.areEqual(STATUS_NEW, getRequest(newRequest.Id).Status__c, 'The new request should start as New');
    }

    // AC-3 to AC-5 in bulk: 251 expired quotes are all declined; open and confirmed ones in the same run are not.
    @IsTest
    static void shouldDeclineOnlyExpiredQuotes_WhenBulk() {
        List<Booking__c> bookings = createBookings(BULK_SIZE + 2);
        List<Booking__c> expiredBookings = new List<Booking__c>();
        for (Integer index = 0; index < BULK_SIZE; index++) {
            expiredBookings.add(bookings[index]);
        }
        createQuotedRequests(expiredBookings, EXPIRED_QUOTE_AGE_DAYS);
        Booking_Upgrade_Request__c openQuote = createQuotedRequests(new List<Booking__c>{ bookings[BULK_SIZE] }, 0)[0];
        Booking_Upgrade_Request__c confirmed = createQuotedRequests(new List<Booking__c>{ bookings[BULK_SIZE + 1] }, 0)[0];
        update new Booking_Upgrade_Request__c(Id = confirmed.Id, Status__c = STATUS_CONFIRMED);
        setQuoteDate(new List<Booking_Upgrade_Request__c>{ confirmed }, EXPIRED_QUOTE_AGE_DAYS);

        Test.startTest();
        // In a test only one execute() runs, so the chunk must hold every record.
        Database.executeBatch(new BookingUpgradeQuoteExpiry(), BULK_SIZE + 2);
        Test.stopTest();

        List<Booking_Upgrade_Request__c> declined = [
            SELECT Decline_Reason__c FROM Booking_Upgrade_Request__c WHERE Status__c = :STATUS_DECLINED
        ];
        Assert.areEqual(BULK_SIZE, declined.size(), 'Every expired quote should be declined');
        for (Booking_Upgrade_Request__c request : declined) {
            Assert.areEqual('Quote expired', request.Decline_Reason__c, 'Each expired quote should give the reason');
        }
        assertStillOpen(getRequest(openQuote.Id), STATUS_QUOTED);
        assertStillOpen(getRequest(confirmed.Id), STATUS_CONFIRMED);
    }

    // The scheduled run starts the batch, which declines the expired quotes.
    @IsTest
    static void shouldDeclineExpiredQuotes_WhenScheduledJobRuns() {
        Booking_Upgrade_Request__c request = createQuotedRequests(createBookings(1), EXPIRED_QUOTE_AGE_DAYS)[0];

        Test.startTest();
        new BookingUpgradeQuoteExpiry().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.areEqual(STATUS_DECLINED, getRequest(request.Id).Status__c, 'The scheduled run should decline the expired quote');
    }

    // The job can be scheduled daily at 01:00 with the class's cron expression.
    @IsTest
    static void shouldRegisterDailyJob_WhenScheduled() {
        Test.startTest();
        Id jobId = System.schedule('Booking upgrade quote expiry test', BookingUpgradeQuoteExpiry.CRON_DAILY_1AM,
            new BookingUpgradeQuoteExpiry());
        Test.stopTest();

        CronTrigger job = [SELECT CronExpression FROM CronTrigger WHERE Id = :jobId];
        Assert.areEqual('0 0 1 * * ?', job.CronExpression, 'The job should run daily at 01:00');
    }

    // Negative: a request that cannot be saved is recorded and does not stop the others.
    @IsTest
    static void shouldRecordFailure_WhenOneRequestCannotBeDeclined() {
        List<Booking_Upgrade_Request__c> requests = createQuotedRequests(createBookings(2), EXPIRED_QUOTE_AGE_DAYS);
        delete new Booking_Upgrade_Request__c(Id = requests[1].Id);
        BookingUpgradeQuoteExpiry job = new BookingUpgradeQuoteExpiry();

        Test.startTest();
        job.execute((Database.BatchableContext) null, requests);
        job.finish((Database.BatchableContext) null);
        Test.stopTest();

        Assert.areEqual(1, job.expiredCount, 'The saveable request should be declined');
        Assert.areEqual(1, job.failures.size(), 'The deleted request should be recorded as a failure');
        Assert.isTrue(job.failures[0].startsWith(String.valueOf(requests[1].Id)), 'The failure should name the request');
        Assert.areEqual(STATUS_DECLINED, getRequest(requests[0].Id).Status__c, 'The other request should still be declined');
    }

    // Negative: an empty chunk changes nothing.
    @IsTest
    static void shouldDoNothing_WhenScopeIsEmpty() {
        BookingUpgradeQuoteExpiry job = new BookingUpgradeQuoteExpiry();

        Test.startTest();
        job.execute((Database.BatchableContext) null, new List<Booking_Upgrade_Request__c>());
        Test.stopTest();

        Assert.areEqual(0, job.expiredCount, 'Nothing should be declined');
        Assert.isTrue(job.failures.isEmpty(), 'Nothing should fail');
    }

    private static void assertStillOpen(Booking_Upgrade_Request__c request, String expectedStatus) {
        Assert.areEqual(expectedStatus, request.Status__c, 'The request should not be changed by the expiry run');
        Assert.isNull(request.Decline_Reason__c, 'The request should have no decline reason');
    }

    private static Booking_Upgrade_Request__c getRequest(Id requestId) {
        return [
            SELECT Status__c, Decline_Reason__c, Quote_Date__c, Response_Deadline__c
            FROM Booking_Upgrade_Request__c WHERE Id = :requestId
        ];
    }

    private static List<Booking__c> createBookings(Integer count) {
        Id contactId = [SELECT Id FROM Contact LIMIT 1].Id;
        Id sessionId = [SELECT Id FROM Session__c LIMIT 1].Id;
        List<Booking__c> bookings = new List<Booking__c>();
        for (Integer index = 0; index < count; index++) {
            bookings.add(new Booking__c(Session__c = sessionId, Contact__c = contactId, Number_of_Guests__c = 2));
        }
        insert bookings;
        return bookings;
    }

    /** Inserts one request per booking, moves them to Quoted, then dates the quote quoteAgeDays ago. */
    private static List<Booking_Upgrade_Request__c> createQuotedRequests(List<Booking__c> bookings, Integer quoteAgeDays) {
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Booking__c booking : bookings) {
            requests.add(newRequest(booking.Id));
        }
        insert requests;
        List<Booking_Upgrade_Request__c> quotes = new List<Booking_Upgrade_Request__c>();
        for (Booking_Upgrade_Request__c request : requests) {
            quotes.add(new Booking_Upgrade_Request__c(Id = request.Id, Status__c = STATUS_QUOTED));
        }
        update quotes;
        if (quoteAgeDays > 0) {
            setQuoteDate(requests, quoteAgeDays);
        }
        return requests;
    }

    private static void setQuoteDate(List<Booking_Upgrade_Request__c> requests, Integer quoteAgeDays) {
        List<Booking_Upgrade_Request__c> changes = new List<Booking_Upgrade_Request__c>();
        for (Booking_Upgrade_Request__c request : requests) {
            changes.add(new Booking_Upgrade_Request__c(Id = request.Id, Quote_Date__c = Date.today().addDays(-quoteAgeDays)));
        }
        update changes;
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
}
