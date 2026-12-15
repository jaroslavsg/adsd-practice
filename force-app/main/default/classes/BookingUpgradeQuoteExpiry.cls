/**
 * Daily expiry of unanswered upgrade quotes (ADSD-21, design Decision 10).
 * Finds Booking_Upgrade_Request__c records that are still Quoted after their Response_Deadline__c
 * (quote date + 3 days) and closes them as Declined with the reason "Quote expired". Confirmed,
 * Completed and Declined requests are never selected. The decline date and the decline email come
 * from the request's own Flows (ADSD-23, ADSD-24), which run on the Declined status this job sets.
 *
 * Runs as the user who schedules it, in user mode, so that user needs the Booking_Upgrade_Team
 * permission set. Scheduled once after deploy (design, Deployment notes):
 * @example
 * System.schedule('Booking upgrade quote expiry', BookingUpgradeQuoteExpiry.CRON_DAILY_1AM, new BookingUpgradeQuoteExpiry());
 */
public with sharing class BookingUpgradeQuoteExpiry implements Schedulable, Database.Batchable<SObject>, Database.Stateful {

    /** Cron expression for a daily run at 01:00 in the scheduling user's time zone. */
    public static final String CRON_DAILY_1AM = '0 0 1 * * ?';
    /** Decline reason written on expired quotes; ADSD-24's decline email shows it to the guest. */
    public static final String EXPIRED_REASON = 'Quote expired';
    /** Records per batch chunk; each chunk also runs the request's Flows, trigger and email action. */
    public static final Integer BATCH_SIZE = 200;

    private static final String STATUS_QUOTED = 'Quoted';
    private static final String STATUS_DECLINED = 'Declined';

    @TestVisible
    private Integer expiredCount = 0;
    @TestVisible
    private List<String> failures = new List<String>();

    /**
     * Schedulable entry point: starts the expiry batch.
     * @param context The scheduler context (not used)
     */
    public void execute(SchedulableContext context) {
        Database.executeBatch(new BookingUpgradeQuoteExpiry(), BATCH_SIZE);
    }

    /**
     * Selects the Quoted requests whose response deadline is before today.
     * @param context The batch context
     * @return Query locator over the expired quotes
     */
    public Database.QueryLocator start(Database.BatchableContext context) {
        Date runDate = Date.today();
        return Database.getQueryLocator([
            SELECT Id
            FROM Booking_Upgrade_Request__c
            WHERE Status__c = :STATUS_QUOTED AND Response_Deadline__c < :runDate
            WITH USER_MODE
        ]);
    }

    /**
     * Declines one chunk of expired quotes. A request that fails to save (for example one confirmed
     * since the query ran, or refused by a validation rule) is recorded and does not stop the others.
     * @param context The batch context
     * @param scope Expired Quoted requests
     */
    public void execute(Database.BatchableContext context, List<Booking_Upgrade_Request__c> scope) {
        if (scope == null || scope.isEmpty()) {
            return;
        }
        List<Booking_Upgrade_Request__c> declines = buildDeclines(scope);
        List<Database.SaveResult> results = Database.update(declines, false, AccessLevel.USER_MODE);
        recordResults(declines, results);
    }

    /**
     * Reports requests that could not be declined in the debug log; the next daily run retries them.
     * @param context The batch context
     */
    public void finish(Database.BatchableContext context) {
        if (!failures.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'BookingUpgradeQuoteExpiry declined ' + expiredCount
                + ' quotes; ' + failures.size() + ' could not be declined: ' + String.join(failures, '; '));
        }
    }

    /**
     * Builds the updates that close the given requests as expired: only Id, status and reason.
     * @param requests Expired Quoted requests
     * @return One update per request
     */
    @TestVisible
    private static List<Booking_Upgrade_Request__c> buildDeclines(List<Booking_Upgrade_Request__c> requests) {
        List<Booking_Upgrade_Request__c> declines = new List<Booking_Upgrade_Request__c>();
        for (Booking_Upgrade_Request__c request : requests) {
            declines.add(new Booking_Upgrade_Request__c(
                Id = request.Id,
                Status__c = STATUS_DECLINED,
                Decline_Reason__c = EXPIRED_REASON
            ));
        }
        return declines;
    }

    private void recordResults(List<Booking_Upgrade_Request__c> declines, List<Database.SaveResult> results) {
        for (Integer index = 0; index < results.size(); index++) {
            if (results[index].isSuccess()) {
                expiredCount++;
                continue;
            }
            List<String> messages = new List<String>();
            for (Database.Error error : results[index].getErrors()) {
                messages.add(error.getMessage());
            }
            failures.add(declines[index].Id + ': ' + String.join(messages, ', '));
        }
    }
}
