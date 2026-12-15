/**
 * Logic for BookingUpgradeRequestTrigger. Decides which requests each check applies to and
 * calls the checks in order; each later check receives only the requests that passed the earlier ones.
 * To add a check (for example upgraded places, ADSD-19), call it after the eligibility check
 * with the list that check returns.
 */
public with sharing class BookingUpgradeRequestTriggerHandler {

    /**
     * Before insert: refuses requests for bookings that are not eligible for an upgrade, then
     * requests whose session has too few upgraded places left for the booking's guests.
     * @param newRequests Trigger.new
     */
    public void beforeInsert(List<Booking_Upgrade_Request__c> newRequests) {
        List<Booking_Upgrade_Request__c> eligibleRequests = BookingUpgradeEligibility.validateNewRequests(newRequests);
        BookingUpgradeAvailability.validateNewRequests(eligibleRequests);
    }

    /**
     * Before update: re-checks requests whose status changes to Completed (booking canceled,
     * then upgraded places left).
     * @param newRequests Trigger.new
     * @param oldRequestsById Trigger.oldMap
     */
    public void beforeUpdate(List<Booking_Upgrade_Request__c> newRequests, Map<Id, Booking_Upgrade_Request__c> oldRequestsById) {
        List<Booking_Upgrade_Request__c> completingRequests = getRequestsBecomingCompleted(newRequests, oldRequestsById);
        if (completingRequests.isEmpty()) {
            return;
        }
        List<Booking_Upgrade_Request__c> eligibleCompletions = BookingUpgradeEligibility.validateCompletions(completingRequests);
        BookingUpgradeAvailability.validateCompletions(eligibleCompletions);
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
