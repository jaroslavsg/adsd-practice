/**
 * The only trigger on Booking_Upgrade_Request__c. Routes events to BookingUpgradeRequestTriggerHandler;
 * holds no logic itself.
 */
trigger BookingUpgradeRequestTrigger on Booking_Upgrade_Request__c (before insert, before update) {
    BookingUpgradeRequestTriggerHandler handler = new BookingUpgradeRequestTriggerHandler();
    switch on Trigger.operationType {
        when BEFORE_INSERT {
            handler.beforeInsert(Trigger.new);
        }
        when BEFORE_UPDATE {
            handler.beforeUpdate(Trigger.new, Trigger.oldMap);
        }
    }
}
