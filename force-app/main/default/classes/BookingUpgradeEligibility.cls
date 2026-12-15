/**
 * Eligibility rules for booking upgrade requests (ADSD-18).
 * On insert a request is refused when its booking is canceled, its session starts in less than
 * 48 hours (session Date__c and Start_Time__c read in the org time zone), the booking is already
 * upgraded, or the booking already has an open request (New, Quoted or Confirmed), also when two
 * requests for one booking arrive in the same save. On completion a request is refused when its
 * booking is canceled. Each refused request gets one error naming the first rule it breaks.
 *
 * Queries run WITH SYSTEM_MODE: the rules must apply whatever field access the user has on
 * Coral Cloud booking fields (Is_Canceled__c, session date and time), and they only return an
 * error, never data. Record sharing still follows this class ("with sharing").
 */
public with sharing class BookingUpgradeEligibility {

    public static final String STATUS_NEW = 'New';
    public static final String STATUS_QUOTED = 'Quoted';
    public static final String STATUS_CONFIRMED = 'Confirmed';
    public static final String STATUS_COMPLETED = 'Completed';
    public static final String TIER_UPGRADED = 'Upgraded';

    public static final String ERROR_BOOKING_CANCELED = 'Canceled bookings cannot be upgraded.';
    public static final String ERROR_TOO_LATE = 'Upgrades must be requested at least 2 days (48 hours) before the session starts.';
    public static final String ERROR_ALREADY_UPGRADED = 'This booking is already upgraded.';
    public static final String ERROR_OPEN_REQUEST = 'This booking already has an open upgrade request.';
    public static final String ERROR_COMPLETION_CANCELED = 'This upgrade cannot be completed because the booking is canceled.';

    @TestVisible
    private static final Integer MINIMUM_HOURS_BEFORE_SESSION = 48;
    private static final Set<String> OPEN_STATUSES = new Set<String>{ STATUS_NEW, STATUS_QUOTED, STATUS_CONFIRMED };

    /** Overrides the current time in tests, so the 48-hour boundary can be tested exactly. */
    @TestVisible
    private static Datetime currentTime;

    private static TimeZone orgTimeZone;

    /**
     * Checks new requests and adds an error to each one that is not eligible.
     * @param newRequests requests being inserted (Trigger.new)
     * @return the requests that passed every rule, for later checks
     */
    public static List<Booking_Upgrade_Request__c> validateNewRequests(List<Booking_Upgrade_Request__c> newRequests) {
        List<Booking_Upgrade_Request__c> eligibleRequests = new List<Booking_Upgrade_Request__c>();
        if (newRequests == null || newRequests.isEmpty()) {
            return eligibleRequests;
        }
        Map<Id, Booking__c> bookingsById = getBookings(newRequests);
        Set<Id> bookingIdsWithOpenRequest = getBookingIdsWithOpenRequest(bookingsById.keySet());
        Datetime earliestAllowedStart = getNow().addHours(MINIMUM_HOURS_BEFORE_SESSION);

        for (Booking_Upgrade_Request__c request : newRequests) {
            Booking__c booking = bookingsById.get(request.Booking__c);
            if (request.hasErrors() || booking == null) {
                continue;
            }
            String error = getNewRequestError(booking, earliestAllowedStart, bookingIdsWithOpenRequest);
            if (error != null) {
                request.addError(error);
                continue;
            }
            // This request now holds the booking's open request: a second one in the same save is refused.
            bookingIdsWithOpenRequest.add(booking.Id);
            eligibleRequests.add(request);
        }
        return eligibleRequests;
    }

    /**
     * Checks requests whose status changes to Completed and refuses those whose booking is canceled.
     * @param completingRequests requests moving to Completed
     * @return the requests that may be completed, for later checks
     */
    public static List<Booking_Upgrade_Request__c> validateCompletions(List<Booking_Upgrade_Request__c> completingRequests) {
        List<Booking_Upgrade_Request__c> eligibleRequests = new List<Booking_Upgrade_Request__c>();
        if (completingRequests == null || completingRequests.isEmpty()) {
            return eligibleRequests;
        }
        Map<Id, Booking__c> bookingsById = getBookings(completingRequests);
        for (Booking_Upgrade_Request__c request : completingRequests) {
            Booking__c booking = bookingsById.get(request.Booking__c);
            if (request.hasErrors() || booking == null) {
                continue;
            }
            if (booking.Is_Canceled__c) {
                request.addError(ERROR_COMPLETION_CANCELED);
                continue;
            }
            eligibleRequests.add(request);
        }
        return eligibleRequests;
    }

    private static String getNewRequestError(Booking__c booking, Datetime earliestAllowedStart, Set<Id> bookingIdsWithOpenRequest) {
        if (booking.Is_Canceled__c) {
            return ERROR_BOOKING_CANCELED;
        }
        Datetime sessionStart = getSessionStart(booking.Session__r);
        if (sessionStart != null && sessionStart < earliestAllowedStart) {
            return ERROR_TOO_LATE;
        }
        if (booking.Is_Upgraded__c || booking.Package__r?.Tier__c == TIER_UPGRADED) {
            return ERROR_ALREADY_UPGRADED;
        }
        if (bookingIdsWithOpenRequest.contains(booking.Id)) {
            return ERROR_OPEN_REQUEST;
        }
        return null;
    }

    /**
     * The session's start as an instant: Date__c and Start_Time__c read as local time in the
     * org time zone. A blank start time counts as the start of the day (the earliest possible start).
     * A session without a date has no start, so the 48-hour rule cannot apply.
     */
    @TestVisible
    private static Datetime getSessionStart(Session__c session) {
        if (session?.Date__c == null) {
            return null;
        }
        Time startTime = session.Start_Time__c ?? Time.newInstance(0, 0, 0, 0);
        Datetime localAsGmt = Datetime.newInstanceGmt(session.Date__c, startTime);
        TimeZone zone = getOrgTimeZone();
        // Offset taken at the approximate instant, then again at the corrected one, so a start near
        // a daylight-saving change uses the offset in force at that moment.
        Datetime approximateStart = localAsGmt.addSeconds(-zone.getOffset(localAsGmt) / 1000);
        return localAsGmt.addSeconds(-zone.getOffset(approximateStart) / 1000);
    }

    private static Datetime getNow() {
        return currentTime ?? Datetime.now();
    }

    private static TimeZone getOrgTimeZone() {
        if (orgTimeZone == null) {
            Organization org = [SELECT TimeZoneSidKey FROM Organization WITH SYSTEM_MODE LIMIT 1];
            orgTimeZone = TimeZone.getTimeZone(org.TimeZoneSidKey);
        }
        return orgTimeZone;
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
            SELECT Id, Is_Canceled__c, Is_Upgraded__c, Package__r.Tier__c,
                Session__r.Date__c, Session__r.Start_Time__c
            FROM Booking__c
            WHERE Id IN :bookingIds
            WITH SYSTEM_MODE
        ]);
    }

    private static Set<Id> getBookingIdsWithOpenRequest(Set<Id> bookingIds) {
        Set<Id> result = new Set<Id>();
        if (bookingIds.isEmpty()) {
            return result;
        }
        for (AggregateResult row : [
            SELECT Booking__c
            FROM Booking_Upgrade_Request__c
            WHERE Booking__c IN :bookingIds AND Status__c IN :OPEN_STATUSES
            WITH SYSTEM_MODE
            GROUP BY Booking__c
        ]) {
            result.add((Id) row.get('Booking__c'));
        }
        return result;
    }
}
