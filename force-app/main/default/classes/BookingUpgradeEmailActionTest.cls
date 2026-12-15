/**
 * Tests for BookingUpgradeEmailAction and the four Booking_Upgrades email templates (ADSD-24).
 * Sending runs in BookingUpgradeEmailAction.SendJob; tests inject a fake sender and the email
 * capacity so they do not depend on the org's real daily email limit.
 * Each test builds a full valid setup: Experience, active Standard and Upgraded packages,
 * a Session more than 48 hours ahead, guest Contacts with and without email, and their bookings.
 */
@IsTest
private class BookingUpgradeEmailActionTest {
    private static final String EXPERIENCE_NAME = 'Sunset Kayak Tour Email Test';
    private static final String UPGRADED_PACKAGE_NAME = 'Kayak Premium Email Test';
    private static final String BENEFITS = 'Private guide, sparkling wine and a waterproof photo pack.';
    private static final String DECLINE_REASON = 'The premium boats are under repair that day.';
    private static final String GUEST_EMAIL = 'guest.with.email@example.com';
    private static final Decimal STANDARD_PRICE = 40;
    private static final Decimal UPGRADED_PRICE = 65;
    private static final Integer GUESTS = 3;
    private static final Integer SESSION_DAYS_AHEAD = 7;
    private static final Integer BULK_SIZE = 201;

    private static final String TEMPLATE_RECEIVED = 'Booking_Upgrade_Received';
    private static final String TEMPLATE_QUOTE = 'Booking_Upgrade_Quote';
    private static final String TEMPLATE_COMPLETED = 'Booking_Upgrade_Completed';
    private static final String TEMPLATE_DECLINED = 'Booking_Upgrade_Declined';

    @TestSetup
    static void setupData() {
        Experience__c experience = new Experience__c(Name = EXPERIENCE_NAME, Price__c = STANDARD_PRICE);
        insert experience;
        insert new List<Experience_Package__c>{
            new Experience_Package__c(
                Name = 'Kayak Standard Email Test',
                Experience__c = experience.Id,
                Tier__c = 'Standard',
                Price_Per_Guest__c = STANDARD_PRICE,
                Is_Active__c = true
            ),
            new Experience_Package__c(
                Name = UPGRADED_PACKAGE_NAME,
                Experience__c = experience.Id,
                Tier__c = 'Upgraded',
                Price_Per_Guest__c = UPGRADED_PRICE,
                Benefits__c = BENEFITS,
                Upgraded_Places_Per_Session__c = 9999,
                Is_Active__c = true
            )
        };
        Session__c session = new Session__c(
            Experience__c = experience.Id,
            Date__c = Date.today().addDays(SESSION_DAYS_AHEAD),
            Start_Time__c = Time.newInstance(10, 0, 0, 0)
        );
        insert session;

        Contact guestWithEmail = new Contact(FirstName = 'Anna', LastName = 'Email', Email = GUEST_EMAIL);
        Contact guestWithoutEmail = new Contact(FirstName = 'Boris', LastName = 'NoEmail');
        insert new List<Contact>{ guestWithEmail, guestWithoutEmail };

        Booking__c bookingWithEmail = newBooking(session.Id, guestWithEmail.Id);
        Booking__c bookingWithoutEmail = newBooking(session.Id, guestWithoutEmail.Id);
        insert new List<Booking__c>{ bookingWithEmail, bookingWithoutEmail };

        insert new List<Booking_Upgrade_Request__c>{
            newRequest(bookingWithEmail.Id, upgradedPackageId()),
            newRequest(bookingWithoutEmail.Id, upgradedPackageId())
        };
    }

    // ---------- AC-1, AC-5: request received ----------

    @IsTest
    static void shouldQueueReceivedEmailAndLogItWhenSent_WhenGuestHasEmail() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        Integer emailsBefore = loggedEmailCount(request.Id);
        BookingUpgradeEmailAction.capacityOverride = 1;

        Test.startTest();
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(request.Id, TEMPLATE_RECEIVED) }
        );
        Integer emailInvocations = Limits.getEmailInvocations();
        Integer queuedJobs = Limits.getQueueableJobs();
        Test.stopTest();

        Assert.areEqual(1, responses.size(), 'One response per input');
        Assert.isTrue(responses[0].isSuccess, 'Email should be queued: ' + responses[0].errorMessage);
        Assert.areEqual(0, emailInvocations, 'Nothing is sent in the save transaction');
        Assert.areEqual(1, queuedJobs, 'One send job queued');
        BookingUpgradeEmailAction.Response outcome = BookingUpgradeEmailAction.sendOutcomes.get(request.Id);
        Assert.isNotNull(outcome, 'The send job handled the request');
        // The platform still applies the org's real daily cap to sendEmail in tests, so the row is
        // either sent and logged, or refused with the limit code and not logged.
        if (outcome.isSuccess) {
            Assert.areEqual(emailsBefore + 1, loggedEmailCount(request.Id), 'Sent email is logged on the request activity history');
        } else {
            Assert.areEqual(BookingUpgradeEmailAction.LIMIT_EXCEEDED, outcome.errorType, 'Only the org email limit may refuse it');
            Assert.areEqual(emailsBefore, loggedEmailCount(request.Id), 'Refused email is not logged');
        }
    }

    @IsTest
    static void shouldBuildEmailToGuestLoggedOnRequest_WhenJobRuns() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        FakeSender fake = useFakeSender(5);
        Id templateId = templateId(TEMPLATE_RECEIVED);

        Test.startTest();
        new BookingUpgradeEmailAction.SendJob(
                new List<BookingUpgradeEmailAction.EmailItem>{ new BookingUpgradeEmailAction.EmailItem(request.Id, templateId) }
            )
            .execute(null);
        Test.stopTest();

        Assert.areEqual(1, fake.messages.size(), 'One email handed to sendEmail');
        Messaging.SingleEmailMessage message = fake.messages[0];
        Assert.areEqual(templateId, message.getTemplateId(), 'Template used');
        Assert.areEqual(request.Guest__c, message.getTargetObjectId(), 'Sent to the guest Contact');
        Assert.areEqual(request.Id, message.getWhatId(), 'Related to the request');
        Assert.isTrue(message.getSaveAsActivity(), 'Saved as activity on the request');
        Assert.isTrue(BookingUpgradeEmailAction.sendOutcomes.get(request.Id).isSuccess, 'Outcome recorded as sent');
    }

    @IsTest
    static void shouldNameExperienceSessionDateAndPackage_InReceivedEmail() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);

        Test.startTest();
        Messaging.SingleEmailMessage email = render(TEMPLATE_RECEIVED, request);
        Test.stopTest();

        String body = email.getPlainTextBody();
        Assert.isTrue(body.contains(EXPERIENCE_NAME), 'Experience named: ' + body);
        Assert.isTrue(body.contains(formatDate(Date.today().addDays(SESSION_DAYS_AHEAD))), 'Session date shown: ' + body);
        Assert.isTrue(body.contains(UPGRADED_PACKAGE_NAME), 'Requested package named: ' + body);
        assertPlainAndWithoutIdsOrLinks(email, request);
    }

    // ---------- AC-2: quote ----------

    @IsTest
    static void shouldShowPackageBenefitsExtraCostAndDeadline_InQuoteEmail() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        moveToStatus(request.Id, 'Quoted', null);

        Test.startTest();
        Messaging.SingleEmailMessage email = render(TEMPLATE_QUOTE, request);
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(request.Id, TEMPLATE_QUOTE) }
        );
        Test.stopTest();

        String body = email.getPlainTextBody();
        Decimal extraCost = (UPGRADED_PRICE - STANDARD_PRICE) * GUESTS;
        Assert.isTrue(body.contains(UPGRADED_PACKAGE_NAME), 'Requested package named: ' + body);
        Assert.isTrue(body.contains(BENEFITS), 'Benefits shown: ' + body);
        Assert.isTrue(body.contains(formatMoney(extraCost)), 'Extra cost ' + formatMoney(extraCost) + ' shown: ' + body);
        Assert.isTrue(body.contains(formatDate(Date.today().addDays(3))), 'Response deadline shown: ' + body);
        assertPlainAndWithoutIdsOrLinks(email, request);
        Assert.isTrue(responses[0].isSuccess, 'Quote email should be sent: ' + responses[0].errorMessage);
    }

    // ---------- AC-3: completion ----------

    @IsTest
    static void shouldShowNewPackageAndNewTotal_InCompletedEmail() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        moveToStatus(request.Id, 'Quoted', null);
        moveToStatus(request.Id, 'Confirmed', null);
        moveToStatus(request.Id, 'Completed', null);

        Test.startTest();
        Messaging.SingleEmailMessage email = render(TEMPLATE_COMPLETED, request);
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(request.Id, TEMPLATE_COMPLETED) }
        );
        Test.stopTest();

        String body = email.getPlainTextBody();
        Decimal newTotal = STANDARD_PRICE * GUESTS + (UPGRADED_PRICE - STANDARD_PRICE) * GUESTS;
        Booking__c booking = [SELECT Total_Price__c FROM Booking__c WHERE Id = :request.Booking__c];
        Assert.areEqual(newTotal, booking.Total_Price__c, 'Booking total after the upgrade');
        Assert.isTrue(body.contains(UPGRADED_PACKAGE_NAME), 'New package named: ' + body);
        Assert.isTrue(body.contains(formatMoney(newTotal)), 'New total ' + formatMoney(newTotal) + ' shown: ' + body);
        assertPlainAndWithoutIdsOrLinks(email, request);
        Assert.isTrue(responses[0].isSuccess, 'Completion email should be sent: ' + responses[0].errorMessage);
    }

    // ---------- AC-4: decline ----------

    @IsTest
    static void shouldIncludeDeclineReason_InDeclinedEmail() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        moveToStatus(request.Id, 'Declined', DECLINE_REASON);

        Test.startTest();
        Messaging.SingleEmailMessage email = render(TEMPLATE_DECLINED, request);
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(request.Id, TEMPLATE_DECLINED) }
        );
        Test.stopTest();

        String body = email.getPlainTextBody();
        Assert.isTrue(body.contains(DECLINE_REASON), 'Decline reason shown: ' + body);
        assertPlainAndWithoutIdsOrLinks(email, request);
        Assert.isTrue(responses[0].isSuccess, 'Decline email should be sent: ' + responses[0].errorMessage);
    }

    // ---------- AC-6: guest without email ----------

    @IsTest
    static void shouldSaveRequestWithWarningAndSkipEmail_WhenGuestHasNoEmail() {
        Booking_Upgrade_Request__c request = [
            SELECT Id, Guest_Email_Warning__c
            FROM Booking_Upgrade_Request__c
            WHERE Guest__r.Email = NULL
            LIMIT 1
        ];
        Integer emailsBefore = loggedEmailCount(request.Id);

        Test.startTest();
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(request.Id, TEMPLATE_RECEIVED) }
        );
        Integer emailInvocations = Limits.getEmailInvocations();
        Integer queuedJobs = Limits.getQueueableJobs();
        Test.stopTest();

        Assert.areEqual(0, queuedJobs, 'No send job queued');
        Assert.areEqual(
            'The guest has no email address and cannot be emailed.',
            request.Guest_Email_Warning__c,
            'Saved request shows the warning'
        );
        Assert.isFalse(responses[0].isSuccess, 'No email for a guest without an address');
        Assert.areEqual(BookingUpgradeEmailAction.NO_EMAIL, responses[0].errorMessage, 'Reason returned');
        Assert.areEqual(0, emailInvocations, 'sendEmail not called');
        Assert.areEqual(emailsBefore, loggedEmailCount(request.Id), 'Nothing logged');
    }

    // ---------- negative and edge cases ----------

    @IsTest
    static void shouldReturnErrorWithoutThrowing_WhenTemplateUnknown() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);

        Test.startTest();
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(request.Id, 'No_Such_Template_X') }
        );
        Integer emailInvocations = Limits.getEmailInvocations();
        Integer queuedJobs = Limits.getQueueableJobs();
        Test.stopTest();

        Assert.areEqual(0, queuedJobs, 'No send job queued');
        Assert.isFalse(responses[0].isSuccess, 'Unknown template is reported');
        Assert.areEqual(
            BookingUpgradeEmailAction.UNKNOWN_TEMPLATE + 'No_Such_Template_X',
            responses[0].errorMessage,
            'Error names the template'
        );
        Assert.areEqual(0, emailInvocations, 'sendEmail not called');
    }

    @IsTest
    static void shouldReturnError_WhenRequestDoesNotExist() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        Id deletedId = request.Id;
        delete request;

        Test.startTest();
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>{ newActionRequest(deletedId, TEMPLATE_RECEIVED) }
        );
        Test.stopTest();

        Assert.isFalse(responses[0].isSuccess, 'Missing request is reported');
        Assert.areEqual(BookingUpgradeEmailAction.REQUEST_NOT_FOUND, responses[0].errorMessage, 'Reason returned');
    }

    @IsTest
    static void shouldReturnEmptyList_WhenNoInput() {
        Test.startTest();
        List<BookingUpgradeEmailAction.Response> nullResponses = BookingUpgradeEmailAction.sendEmails(null);
        Test.stopTest();

        Assert.isTrue(nullResponses.isEmpty(), 'Null input gives no responses');
    }

    @IsTest
    static void shouldReturnEmptyList_WhenInputEmpty() {
        Test.startTest();
        List<BookingUpgradeEmailAction.Response> emptyResponses = BookingUpgradeEmailAction.sendEmails(
            new List<BookingUpgradeEmailAction.Request>()
        );
        Test.stopTest();

        Assert.isTrue(emptyResponses.isEmpty(), 'Empty input gives no responses');
    }

    // ---------- bulk ----------

    @IsTest
    static void shouldHandleEveryRowInOneSendCall_WhenBulkRequests() {
        List<Booking_Upgrade_Request__c> requests = insertBulkRequests();
        List<BookingUpgradeEmailAction.Request> actionRequests = new List<BookingUpgradeEmailAction.Request>();
        for (Booking_Upgrade_Request__c request : requests) {
            actionRequests.add(newActionRequest(request.Id, TEMPLATE_RECEIVED));
        }
        useFakeSender(0);

        Test.startTest();
        List<BookingUpgradeEmailAction.Response> responses = BookingUpgradeEmailAction.sendEmails(actionRequests);
        Integer queuedJobs = Limits.getQueueableJobs();
        Integer emailInvocations = Limits.getEmailInvocations();
        Test.stopTest();

        Assert.areEqual(BULK_SIZE, responses.size(), 'One response per input');
        for (BookingUpgradeEmailAction.Response response : responses) {
            Assert.isTrue(response.isSuccess, 'Every row is queued: ' + response.errorMessage);
        }
        Assert.areEqual(1, queuedJobs, 'All rows queued in one send job');
        Assert.areEqual(0, emailInvocations, 'Nothing is rendered or sent in the save transaction');

        // The job, run as it would be with 30 emails left today: one sendEmail call of one chunk,
        // then a chained job for the rest.
        FakeSender fake = useFakeSender(30);
        new BookingUpgradeEmailAction.SendJob(itemsFor(requests, TEMPLATE_RECEIVED)).execute(null);
        Assert.areEqual(1, fake.calls, 'One sendEmail call per job');
        Assert.areEqual(BookingUpgradeEmailAction.chunkSize, fake.messages.size(), 'One chunk rendered and sent');
        Assert.areEqual(1, BookingUpgradeEmailAction.unqueuedJobs.size(), 'Next job chained for the rest');
        BookingUpgradeEmailAction.SendJob nextJob = BookingUpgradeEmailAction.unqueuedJobs.remove(0);
        Assert.areEqual(BULK_SIZE - BookingUpgradeEmailAction.chunkSize, nextJob.items.size(), 'Rest handed on');

        // The chained job is a new transaction with 5 emails left.
        BookingUpgradeEmailAction.sentThisTransaction = 0;
        BookingUpgradeEmailAction.capacityOverride = 5;
        nextJob.execute(null);
        Assert.areEqual(2, fake.calls, 'One sendEmail call in the chained job');
        Assert.areEqual(30, fake.messages.size(), 'Only rows within the capacity are rendered');
        Assert.isTrue(BookingUpgradeEmailAction.unqueuedJobs.isEmpty(), 'No job chained once capacity is used up');
        assertOutcomes(requests, 30, BULK_SIZE - 30);
    }

    @IsTest
    static void shouldMarkEveryRowLimitExceededWithoutSending_WhenNoCapacityLeft() {
        List<Booking_Upgrade_Request__c> requests = [SELECT Id FROM Booking_Upgrade_Request__c WHERE Guest__r.Email = :GUEST_EMAIL];
        FakeSender fake = useFakeSender(0);

        Test.startTest();
        new BookingUpgradeEmailAction.SendJob(itemsFor(requests, TEMPLATE_RECEIVED)).execute(null);
        Test.stopTest();

        Assert.areEqual(0, fake.calls, 'sendEmail not called');
        Assert.isTrue(BookingUpgradeEmailAction.unqueuedJobs.isEmpty(), 'No job chained');
        assertOutcomes(requests, 0, requests.size());
    }

    @IsTest
    static void shouldRecordFailureWithoutThrowing_WhenSendFails() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        FakeSender fake = useFakeSender(5);
        fake.failure = new SendFailureException('Mail server unavailable');

        Test.startTest();
        new BookingUpgradeEmailAction.SendJob(itemsFor(new List<Booking_Upgrade_Request__c>{ request }, TEMPLATE_RECEIVED))
            .execute(null);
        Test.stopTest();

        BookingUpgradeEmailAction.Response outcome = BookingUpgradeEmailAction.sendOutcomes.get(request.Id);
        Assert.isFalse(outcome.isSuccess, 'Failure recorded');
        Assert.areEqual('Mail server unavailable', outcome.errorMessage, 'Reason recorded');
    }

    @IsTest
    static void shouldSkipRowInJob_WhenGuestEmailRemovedAfterQueueing() {
        Booking_Upgrade_Request__c request = requestForGuest(GUEST_EMAIL);
        update new Contact(Id = request.Guest__c, Email = null);
        FakeSender fake = useFakeSender(5);

        Test.startTest();
        new BookingUpgradeEmailAction.SendJob(itemsFor(new List<Booking_Upgrade_Request__c>{ request }, TEMPLATE_RECEIVED))
            .execute(null);
        Test.stopTest();

        Assert.areEqual(0, fake.calls, 'sendEmail not called');
        Assert.areEqual(
            BookingUpgradeEmailAction.NO_EMAIL,
            BookingUpgradeEmailAction.sendOutcomes.get(request.Id).errorMessage,
            'Reason recorded'
        );
    }

    @IsTest
    static void shouldSaveAllAndQueueEmails_WhenBulkInsertWithRealSender() {
        Test.startTest();
        List<Booking_Upgrade_Request__c> requests = insertBulkRequests();
        Test.stopTest();

        Assert.areEqual(
            BULK_SIZE,
            [SELECT COUNT() FROM Booking_Upgrade_Request__c WHERE Id IN :requests],
            'Bulk save never fails because of guest emails'
        );
    }

    // ---------- helpers ----------

    private class SendFailureException extends Exception {
    }

    /** Records what the job hands to sendEmail and reports every message as sent. */
    private class FakeSender implements BookingUpgradeEmailAction.EmailSender {
        public Integer calls = 0;
        public List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        public Exception failure;

        public List<BookingUpgradeEmailAction.Response> send(List<Messaging.SingleEmailMessage> batch) {
            calls++;
            if (failure != null) {
                throw failure;
            }
            messages.addAll(batch);
            List<BookingUpgradeEmailAction.Response> results = new List<BookingUpgradeEmailAction.Response>();
            for (Messaging.SingleEmailMessage message : batch) {
                BookingUpgradeEmailAction.Response result = new BookingUpgradeEmailAction.Response();
                result.isSuccess = true;
                results.add(result);
            }
            return results;
        }
    }

    /** Fresh fake sender and a fresh transaction with the given email capacity. */
    private static FakeSender useFakeSender(Integer capacity) {
        FakeSender fake = new FakeSender();
        BookingUpgradeEmailAction.sender = fake;
        BookingUpgradeEmailAction.capacityOverride = capacity;
        BookingUpgradeEmailAction.sentThisTransaction = 0;
        BookingUpgradeEmailAction.sendOutcomes.clear();
        BookingUpgradeEmailAction.unqueuedJobs.clear();
        return fake;
    }

    private static List<Booking_Upgrade_Request__c> insertBulkRequests() {
        Contact guest = [SELECT Id FROM Contact WHERE Email = :GUEST_EMAIL LIMIT 1];
        Session__c session = [SELECT Id FROM Session__c WHERE Experience__r.Name = :EXPERIENCE_NAME LIMIT 1];
        List<Booking__c> bookings = new List<Booking__c>();
        for (Integer i = 0; i < BULK_SIZE; i++) {
            bookings.add(newBooking(session.Id, guest.Id));
        }
        insert bookings;
        Id packageId = upgradedPackageId();
        List<Booking_Upgrade_Request__c> requests = new List<Booking_Upgrade_Request__c>();
        for (Booking__c booking : bookings) {
            requests.add(newRequest(booking.Id, packageId));
        }
        insert requests;
        return requests;
    }

    private static List<BookingUpgradeEmailAction.EmailItem> itemsFor(List<Booking_Upgrade_Request__c> requests, String templateName) {
        Id templateId = templateId(templateName);
        List<BookingUpgradeEmailAction.EmailItem> items = new List<BookingUpgradeEmailAction.EmailItem>();
        for (Booking_Upgrade_Request__c request : requests) {
            items.add(new BookingUpgradeEmailAction.EmailItem(request.Id, templateId));
        }
        return items;
    }

    private static Id templateId(String templateName) {
        return [SELECT Id FROM EmailTemplate WHERE DeveloperName = :templateName LIMIT 1].Id;
    }

    private static void assertOutcomes(List<Booking_Upgrade_Request__c> requests, Integer expectedSent, Integer expectedOverLimit) {
        Integer sent = 0;
        Integer overLimit = 0;
        for (Booking_Upgrade_Request__c request : requests) {
            BookingUpgradeEmailAction.Response outcome = BookingUpgradeEmailAction.sendOutcomes.get(request.Id);
            Assert.isNotNull(outcome, 'Every row has an outcome');
            if (outcome.isSuccess) {
                sent++;
            } else {
                Assert.areEqual(BookingUpgradeEmailAction.LIMIT_EXCEEDED, outcome.errorType, 'Only the email limit refuses rows');
                overLimit++;
            }
        }
        Assert.areEqual(expectedSent, sent, 'Rows sent');
        Assert.areEqual(expectedOverLimit, overLimit, 'Rows marked over the email limit');
    }

    private static Booking__c newBooking(Id sessionId, Id contactId) {
        return new Booking__c(Session__c = sessionId, Contact__c = contactId, Number_of_Guests__c = GUESTS);
    }

    private static Booking_Upgrade_Request__c newRequest(Id bookingId, Id packageId) {
        return new Booking_Upgrade_Request__c(Booking__c = bookingId, Requested_Package__c = packageId);
    }

    private static Id upgradedPackageId() {
        return [SELECT Id FROM Experience_Package__c WHERE Name = :UPGRADED_PACKAGE_NAME LIMIT 1].Id;
    }

    private static Booking_Upgrade_Request__c requestForGuest(String email) {
        return [
            SELECT Id, Name, Booking__c, Guest__c
            FROM Booking_Upgrade_Request__c
            WHERE Guest__r.Email = :email
            LIMIT 1
        ];
    }

    private static BookingUpgradeEmailAction.Request newActionRequest(Id requestId, String templateName) {
        BookingUpgradeEmailAction.Request actionRequest = new BookingUpgradeEmailAction.Request();
        actionRequest.requestId = requestId;
        actionRequest.templateName = templateName;
        return actionRequest;
    }

    /** Sends only Id plus the changed fields (test DML runs in user mode). */
    private static void moveToStatus(Id requestId, String status, String declineReason) {
        Booking_Upgrade_Request__c change = new Booking_Upgrade_Request__c(Id = requestId, Status__c = status);
        if (declineReason != null) {
            change.Decline_Reason__c = declineReason;
        }
        update change;
    }

    private static Messaging.SingleEmailMessage render(String templateName, Booking_Upgrade_Request__c request) {
        return Messaging.renderStoredEmailTemplate(templateId(templateName), request.Guest__c, request.Id);
    }

    private static Integer loggedEmailCount(Id requestId) {
        return [SELECT COUNT() FROM EmailMessage WHERE RelatedToId = :requestId];
    }

    /** AC-7: plain text, no HTML or logo, no Salesforce Ids, no links. */
    private static void assertPlainAndWithoutIdsOrLinks(Messaging.SingleEmailMessage email, Booking_Upgrade_Request__c request) {
        String body = email.getPlainTextBody();
        String subject = email.getSubject();
        String everything = subject + '\n' + body;
        Assert.isTrue(String.isNotBlank(body), 'Plain-text body rendered');
        Assert.isTrue(String.isBlank(email.getHtmlBody()), 'No HTML body (and so no logo)');
        Assert.isTrue(subject.contains(request.Name), 'Subject names the request number: ' + subject);
        Assert.isTrue(body.trim().startsWith('Dear Anna Email,'), 'English greeting: ' + body);
        for (Id recordId : new List<Id>{ request.Id, request.Guest__c, request.Booking__c, upgradedPackageId() }) {
            Assert.isFalse(everything.contains(String.valueOf(recordId).left(15)), 'No record Id in the email');
        }
        Assert.isFalse(everything.containsIgnoreCase('http'), 'No links in the email');
        Assert.isFalse(everything.containsIgnoreCase('<img'), 'No images in the email');
    }

    private static String formatDate(Date value) {
        return String.valueOf(value.day()) + ' ' + MONTHS[value.month() - 1] + ' ' + String.valueOf(value.year());
    }

    private static final List<String> MONTHS = new List<String>{
        'January', 'February', 'March', 'April', 'May', 'June',
        'July', 'August', 'September', 'October', 'November', 'December'
    };

    private static String formatMoney(Decimal value) {
        return 'EUR ' + String.valueOf(value.setScale(2));
    }
}
