/**
 * Upgraded places check for booking upgrade requests (ADSD-19).
 * Places left on a session = the requested Upgraded package's Upgraded_Places_Per_Session__c minus
 * Session__c.Upgraded_Guests__c (roll-up of guests on bookings whose upgrade was completed), counted
 * in guests. A request is refused when fewer places are left than the booking's Number_of_Guests__c,
 * when it is entered and again when it is completed. Open requests do not hold places, so requests
 * entered in one save are each checked against completed upgrades only. Completions in one save take
 * places one after another, and the Session rows are locked so two saves cannot both take the last places.
 *
 * Queries run WITH SYSTEM_MODE: the check must apply whatever field access the user has, and it
 * only returns an error, never data. Record sharing still follows this class ("with sharing").
 */
public with sharing class BookingUpgradeAvailability {

    /**
     * Checks new requests (already eligible) and refuses those whose session has too few places left.
     * @param newRequests requests being inserted that passed the eligibility rules
     * @return the requests that passed, for later checks
     */
    public static List<Booking_Upgrade_Request__c> validateNewRequests(List<Booking_Upgrade_Request__c> newRequests) {
        return validate(newRequests, false);
    }

    /**
     * Checks requests moving to Completed and refuses those whose session no longer has places
     * for the booking's guests. Locks the sessions' rows until the save ends.
     * @param completingRequests requests moving to Completed that passed the eligibility rules
     * @return the requests that may be completed, for later checks
     */
    public static List<Booking_Upgrade_Request__c> validateCompletions(List<Booking_Upgrade_Request__c> completingRequests) {
        return validate(completingRequests, true);
    }

    /**
     * Error on entry, for example "Only 2 upgraded places are left on this session; the booking has 3 guests."
     * @param placesLeft places left on the session (below zero is shown as 0)
     * @param guests the booking's number of guests
     * @return the message
     */
    public static String buildNotEnoughPlacesMessage(Integer placesLeft, Integer guests) {
        return 'Only ' + describePlaces(placesLeft) + ' left on this session; the booking has ' + describeGuests(guests) + '.';
    }

    /**
     * Error on completion, for example "The upgraded places are no longer available: only 1 upgraded place
     * is left on this session; the booking has 2 guests."
     * @param placesLeft places left on the session (below zero is shown as 0)
     * @param guests the booking's number of guests
     * @return the message
     */
    public static String buildPlacesGoneMessage(Integer placesLeft, Integer guests) {
        return 'The upgraded places are no longer available: only ' + describePlaces(placesLeft)
            + ' left on this session; the booking has ' + describeGuests(guests) + '.';
    }

    private static List<Booking_Upgrade_Request__c> validate(List<Booking_Upgrade_Request__c> requests, Boolean isCompletion) {
        List<Booking_Upgrade_Request__c> passedRequests = new List<Booking_Upgrade_Request__c>();
        if (requests == null || requests.isEmpty()) {
            return passedRequests;
        }
        Map<Id, Booking__c> bookingsById = getBookings(requests);
        Map<Id, Decimal> placesByPackageId = getPlacesByPackageId(requests);
        Map<Id, Decimal> upgradedGuestsBySessionId = getUpgradedGuestsBySessionId(bookingsById.values(), isCompletion);

        for (Booking_Upgrade_Request__c request : requests) {
            Booking__c booking = bookingsById.get(request.Booking__c);
            if (request.hasErrors() || booking == null) {
                continue;
            }
            Decimal guests = booking.Number_of_Guests__c ?? 0;
            Decimal upgradedGuests = upgradedGuestsBySessionId.get(booking.Session__c) ?? 0;
            Decimal placesLeft = (placesByPackageId.get(request.Requested_Package__c) ?? 0) - upgradedGuests;
            if (placesLeft < guests) {
                request.addError(isCompletion
                    ? buildPlacesGoneMessage(placesLeft.intValue(), guests.intValue())
                    : buildNotEnoughPlacesMessage(placesLeft.intValue(), guests.intValue()));
                continue;
            }
            if (isCompletion) {
                // The places this completion takes are no longer free for the next completion in this save.
                upgradedGuestsBySessionId.put(booking.Session__c, upgradedGuests + guests);
            }
            passedRequests.add(request);
        }
        return passedRequests;
    }

    private static String describePlaces(Integer placesLeft) {
        Integer shown = Math.max(placesLeft ?? 0, 0);
        return shown == 1 ? '1 upgraded place is' : shown + ' upgraded places are';
    }

    private static String describeGuests(Integer guests) {
        return guests == 1 ? '1 guest' : guests + ' guests';
    }

    private static Map<Id, Booking__c> getBookings(List<Booking_Upgrade_Request__c> requests) {
        Set<Id> bookingIds = new Set<Id>();
        for (Booking_Upgrade_Request__c request : requests) {
            if (request.Booking__c != null) {
                bookingIds.add(request.Booking__c);
            }
        }
        if (bookingIds.isEmpty()) {
            return new Map<Id, Booking__c>();
        }
        return new Map<Id, Booking__c>([
            SELECT Id, Session__c, Number_of_Guests__c
            FROM Booking__c
            WHERE Id IN :bookingIds
            WITH SYSTEM_MODE
        ]);
    }

    private static Map<Id, Decimal> getPlacesByPackageId(List<Booking_Upgrade_Request__c> requests) {
        Set<Id> packageIds = new Set<Id>();
        for (Booking_Upgrade_Request__c request : requests) {
            if (request.Requested_Package__c != null) {
                packageIds.add(request.Requested_Package__c);
            }
        }
        Map<Id, Decimal> placesByPackageId = new Map<Id, Decimal>();
        if (packageIds.isEmpty()) {
            return placesByPackageId;
        }
        for (Experience_Package__c upgradePackage : [
            SELECT Id, Upgraded_Places_Per_Session__c
            FROM Experience_Package__c
            WHERE Id IN :packageIds
            WITH SYSTEM_MODE
        ]) {
            placesByPackageId.put(upgradePackage.Id, upgradePackage.Upgraded_Places_Per_Session__c);
        }
        return placesByPackageId;
    }

    private static Map<Id, Decimal> getUpgradedGuestsBySessionId(List<Booking__c> bookings, Boolean lockSessions) {
        Set<Id> sessionIds = new Set<Id>();
        for (Booking__c booking : bookings) {
            sessionIds.add(booking.Session__c);
        }
        Map<Id, Decimal> upgradedGuestsBySessionId = new Map<Id, Decimal>();
        if (sessionIds.isEmpty()) {
            return upgradedGuestsBySessionId;
        }
        List<Session__c> sessions = lockSessions
            ? [SELECT Id, Upgraded_Guests__c FROM Session__c WHERE Id IN :sessionIds WITH SYSTEM_MODE FOR UPDATE]
            : [SELECT Id, Upgraded_Guests__c FROM Session__c WHERE Id IN :sessionIds WITH SYSTEM_MODE];
        for (Session__c session : sessions) {
            upgradedGuestsBySessionId.put(session.Id, session.Upgraded_Guests__c ?? 0);
        }
        return upgradedGuestsBySessionId;
    }
}
