/**
 * Sends a booking upgrade email to the guest of each Booking Upgrade Request (ADSD-24).
 * Called by the after-save Flow Booking_Upgrade_Request_After_Save_Email_Guest with one of the
 * Visualforce templates in the Booking_Upgrades folder (Booking_Upgrade_Received, _Quote,
 * _Completed, _Declined). The email goes to the request's Guest__c Contact, is related to the
 * request and saved as an activity, so it shows in the request's activity history.
 * The sender is the running user: the org has no org-wide email address (design decision 13).
 * A guest without an email address is skipped, and no failure is thrown back to the Flow,
 * so sending never blocks the save of the request; the reason is returned in the Response.
 */
public with sharing class BookingUpgradeEmailAction {
    @TestVisible
    private static final String NO_EMAIL = 'The guest has no email address and cannot be emailed.';
    @TestVisible
    private static final String UNKNOWN_TEMPLATE = 'Email template not found: ';
    @TestVisible
    private static final String REQUEST_NOT_FOUND = 'Upgrade request not found or not accessible.';

    /** One email to send: the request and the template's API name. */
    public class Request {
        @InvocableVariable(label='Upgrade Request ID' description='The Booking Upgrade Request the email is about' required=true)
        public Id requestId;

        @InvocableVariable(
            label='Email Template API Name'
            description='Booking_Upgrade_Received, Booking_Upgrade_Quote, Booking_Upgrade_Completed or Booking_Upgrade_Declined'
            required=true
        )
        public String templateName;
    }

    /** Outcome per input, in input order. */
    public class Response {
        @InvocableVariable(label='Email Sent' description='True when the email was handed to Salesforce for sending')
        public Boolean isSuccess = false;

        @InvocableVariable(label='Error Message' description='Why the email was not sent')
        public String errorMessage;

        @InvocableVariable(label='Error Type' description='Exception type or status code of the failure')
        public String errorType;
    }

    /**
     * Sends one templated email per input in a single sendEmail call.
     * @param requests requests and template names, from the Flow
     * @return one Response per input, in the same order; empty for null or empty input
     * @example
     * BookingUpgradeEmailAction.Request input = new BookingUpgradeEmailAction.Request();
     * input.requestId = upgradeRequest.Id;
     * input.templateName = 'Booking_Upgrade_Received';
     * BookingUpgradeEmailAction.sendEmails(new List<BookingUpgradeEmailAction.Request>{ input });
     */
    @InvocableMethod(
        label='Send Booking Upgrade Email'
        description='Emails the guest of a booking upgrade request with a Booking_Upgrades template and logs it on the request. Skips guests without an email address; never fails the save.'
        category='Booking Upgrades'
    )
    public static List<Response> sendEmails(List<Request> requests) {
        List<Response> responses = new List<Response>();
        if (requests == null || requests.isEmpty()) {
            return responses;
        }
        for (Integer i = 0; i < requests.size(); i++) {
            responses.add(new Response());
        }

        Map<Id, Booking_Upgrade_Request__c> upgradeRequestsById;
        Map<String, Id> templateIdsByName;
        try {
            upgradeRequestsById = queryUpgradeRequests(requests);
            templateIdsByName = queryTemplateIds(requests);
        } catch (QueryException queryError) {
            markAllFailed(responses, queryError);
            return responses;
        }

        List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        List<Response> messageResponses = new List<Response>();
        for (Integer i = 0; i < requests.size(); i++) {
            Messaging.SingleEmailMessage message = buildMessage(
                requests[i],
                upgradeRequestsById,
                templateIdsByName,
                responses[i]
            );
            if (message != null) {
                messages.add(message);
                messageResponses.add(responses[i]);
            }
        }
        send(messages, messageResponses);
        return responses;
    }

    private static Map<Id, Booking_Upgrade_Request__c> queryUpgradeRequests(List<Request> requests) {
        Set<Id> requestIds = new Set<Id>();
        for (Request input : requests) {
            if (input?.requestId != null) {
                requestIds.add(input.requestId);
            }
        }
        return new Map<Id, Booking_Upgrade_Request__c>(
            [
                SELECT Id, Guest__c, Guest__r.Email
                FROM Booking_Upgrade_Request__c
                WHERE Id IN :requestIds
                WITH USER_MODE
            ]
        );
    }

    /**
     * Template lookup runs in system mode: the templates are fixed setup metadata chosen by the Flow,
     * not business data, and the user who moves a request must not need folder access to email the guest.
     */
    private static Map<String, Id> queryTemplateIds(List<Request> requests) {
        Set<String> templateNames = new Set<String>();
        for (Request input : requests) {
            if (String.isNotBlank(input?.templateName)) {
                templateNames.add(input.templateName);
            }
        }
        Map<String, Id> templateIdsByName = new Map<String, Id>();
        for (EmailTemplate template : [
            SELECT Id, DeveloperName
            FROM EmailTemplate
            WHERE DeveloperName IN :templateNames AND IsActive = TRUE
            WITH SYSTEM_MODE
        ]) {
            templateIdsByName.put(template.DeveloperName, template.Id);
        }
        return templateIdsByName;
    }

    private static Messaging.SingleEmailMessage buildMessage(
        Request input,
        Map<Id, Booking_Upgrade_Request__c> upgradeRequestsById,
        Map<String, Id> templateIdsByName,
        Response response
    ) {
        Booking_Upgrade_Request__c upgradeRequest = input == null ? null : upgradeRequestsById.get(input.requestId);
        Id templateId = input == null ? null : templateIdsByName.get(input.templateName);
        if (upgradeRequest == null) {
            response.errorMessage = REQUEST_NOT_FOUND;
        } else if (templateId == null) {
            response.errorMessage = UNKNOWN_TEMPLATE + input.templateName;
        } else if (upgradeRequest.Guest__c == null || String.isBlank(upgradeRequest.Guest__r.Email)) {
            response.errorMessage = NO_EMAIL;
        } else {
            Messaging.SingleEmailMessage message = new Messaging.SingleEmailMessage();
            message.setTemplateId(templateId);
            message.setTargetObjectId(upgradeRequest.Guest__c);
            message.setWhatId(upgradeRequest.Id);
            message.setSaveAsActivity(true);
            message.setUseSignature(false);
            return message;
        }
        response.errorType = 'Skipped';
        return null;
    }

    private static void send(List<Messaging.SingleEmailMessage> messages, List<Response> messageResponses) {
        if (messages.isEmpty()) {
            return;
        }
        List<Messaging.SendEmailResult> results;
        try {
            results = Messaging.sendEmail(messages, false);
        } catch (EmailException sendError) {
            markAllFailed(messageResponses, sendError);
            return;
        }
        for (Integer i = 0; i < results.size(); i++) {
            Response response = messageResponses[i];
            response.isSuccess = results[i].isSuccess();
            if (!response.isSuccess && !results[i].getErrors().isEmpty()) {
                Messaging.SendEmailError error = results[i].getErrors()[0];
                response.errorMessage = error.getMessage();
                response.errorType = String.valueOf(error.getStatusCode());
            }
        }
    }

    private static void markAllFailed(List<Response> responses, Exception error) {
        for (Response response : responses) {
            response.isSuccess = false;
            response.errorMessage = error.getMessage();
            response.errorType = error.getTypeName();
        }
    }
}
