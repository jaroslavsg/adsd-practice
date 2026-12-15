/**
 * Logic for BookingUpgradeRequestTrigger. Decides which requests each check applies to and
 * calls the checks in order; each later check receives only the requests that passed the earlier ones.
 * To add a check (for example upgraded places, ADSD-19), call it after the eligibility check
 * with the list that check returns.
 */
public with sharing class BookingUpgradeRequestTriggerHandler {

    /**
     * Before insert: refuses requests for bookings that are not eligible for an upgrade.
     * @param newRequests Trigger.new
     */
    public void beforeInsert(List<Booking_Upgrade_Request__c> newRequests) {
        List<Booking_Upgrade_Request__c> eligibleRequests = BookingUpgradeEligibility.validateNewRequests(newRequests);
        // Next checks on insert receive eligibleRequests.
    }

    /**
     * Before update: re-checks the booking of requests whose status changes to Completed.
     * @param newRequests Trigger.new
     * @param oldRequestsById Trigger.oldMap
     */
    public void beforeUpdate(List<Booking_Upgrade_Request__c> newRequests, Map<Id, Booking_Upgrade_Request__c> oldRequestsById) {
        List<Booking_Upgrade_Request__c> completingRequests = getRequestsBecomingCompleted(newRequests, oldRequestsById);
        if (completingRequests.isEmpty()) {
            return;
        }
        List<Booking_Upgrade_Request__c> eligibleCompletions = BookingUpgradeEligibility.validateCompletions(completingRequests);
        // Next checks on completion receive eligibleCompletions.
    }

    private static List<Booking_Upgrade_Request__c> getRequestsBecomingCompleted(
        List<Booking_Upgrade_Request__c> newRequests,
        Map<Id, Booking_Upgrade_Request__c> oldRequestsById
    ) {
        List<Booking_Upgrade_Request__c> completingRequests = new List<Booking_Upgrade_Request__c>();
        for (Booking_Upgrade_Request__c request : newRequests) {
            Booking_Upgrade_Request__c oldRequest = oldRequestsById?.get(request.Id);
            if (request.Status__c == BookingUpgradeEligibility.STATUS_COMPLETED
                && oldRequest?.Status__c != BookingUpgradeEligibility.STATUS_COMPLETED) {
                completingRequests.add(request);
            }
        }
        return completingRequests;
    }
}
