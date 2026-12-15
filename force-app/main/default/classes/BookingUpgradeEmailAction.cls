/**
 * Emails the guest of each Booking Upgrade Request (ADSD-24).
 * Called by the after-save Flow Booking_Upgrade_Request_After_Save_Email_Guest with one of the
 * Visualforce templates in the Booking_Upgrades folder (Booking_Upgrade_Received, _Quote,
 * _Completed, _Declined). The email goes to the request's Guest__c Contact, is related to the
 * request and saved as an activity, so it shows in the request's activity history.
 * The sender is the running user: the org has no org-wide email address (design decision 13).
 *
 * Sending is asynchronous: the action checks each row in the save transaction (request found,
 * template known, guest has an email) and queues the valid rows in a chained SendJob of at most
 * chunkSize (25) messages. Queueable, not the Flow's Run Asynchronously path, because rendering one
 * Visualforce email costs about 150 ms CPU and only Apex can cap a chunk by size and by the org's
 * remaining daily single-email capacity before rendering; so a bulk save or a 200-record expiry
 * chunk never fails because of guest emails. Rows over the capacity are marked
 * SINGLE_EMAIL_LIMIT_EXCEEDED without rendering or sending.
 * A guest without an email address is skipped, and no failure is thrown back to the Flow,
 * so emailing never blocks the save of the request; the reason is returned in the Response.
 */
public with sharing class BookingUpgradeEmailAction {
    @TestVisible
    private static final String NO_EMAIL = 'The guest has no email address and cannot be emailed.';
    @TestVisible
    private static final String UNKNOWN_TEMPLATE = 'Email template not found: ';
    @TestVisible
    private static final String REQUEST_NOT_FOUND = 'Upgrade request not found or not accessible.';
    @TestVisible
    private static final String LIMIT_EXCEEDED = 'SINGLE_EMAIL_LIMIT_EXCEEDED';
    @TestVisible
    private static final String LIMIT_EXCEEDED_MESSAGE = 'The org has no single email capacity left today; the email was not sent.';
    @TestVisible
    private static final String QUEUE_LIMIT_EXCEEDED = 'QUEUEABLE_LIMIT_EXCEEDED';
    @TestVisible
    private static final String SKIPPED = 'Skipped';
    private static final String SINGLE_EMAIL_LIMIT_NAME = 'SingleEmail';

    /** Messages rendered and sent per SendJob: about 4 s CPU, well inside the async limit. */
    @TestVisible
    private static Integer chunkSize = 25;
    /** Test seam: remaining daily single-email capacity; null reads OrgLimits. */
    @TestVisible
    private static Integer capacityOverride;
    /** Emails sent in this transaction, which OrgLimits does not yet count. */
    @TestVisible
    private static Integer sentThisTransaction = 0;
    /** Test seam: Apex tests cannot chain Queueables, so tests collect the next job here instead. */
    @TestVisible
    private static Boolean chainingEnabled = !Test.isRunningTest();
    @TestVisible
    private static List<SendJob> unqueuedJobs = new List<SendJob>();
    /** Outcome per request Id of the SendJobs run in this transaction, for logs and tests. */
    @TestVisible
    private static Map<Id, Response> sendOutcomes = new Map<Id, Response>();
    @TestVisible
    private static EmailSender sender = new PlatformEmailSender();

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
        @InvocableVariable(
            label='Email Queued'
            description='True when the email was queued for sending; it is sent asynchronously while the org has daily email capacity'
        )
        public Boolean isSuccess = false;

        @InvocableVariable(label='Error Message' description='Why the email was not queued')
        public String errorMessage;

        @InvocableVariable(label='Error Type' description='Exception type or status code of the failure')
        public String errorType;
    }

    /** One queued email: the request and the resolved template. */
    public class EmailItem {
        public Id requestId;
        public Id templateId;

        public EmailItem(Id requestId, Id templateId) {
            this.requestId = requestId;
            this.templateId = templateId;
        }
    }

    /** Sends a list of messages and returns one Response per message, in order. */
    public interface EmailSender {
        List<Response> send(List<Messaging.SingleEmailMessage> messages);
    }

    /**
     * Checks every input and queues the valid ones for sending in one SendJob.
     * @param requests requests and template names, from the Flow
     * @return one Response per input, in the same order; isSuccess means queued; empty for null or empty input
     * @example
     * BookingUpgradeEmailAction.Request input = new BookingUpgradeEmailAction.Request();
     * input.requestId = upgradeRequest.Id;
     * input.templateName = 'Booking_Upgrade_Received';
     * BookingUpgradeEmailAction.sendEmails(new List<BookingUpgradeEmailAction.Request>{ input });
     */
    @InvocableMethod(
        label='Send Booking Upgrade Email'
        description='Queues an email to the guest of a booking upgrade request with a Booking_Upgrades template, logged on the request. Skips guests without an email address; never fails the save.'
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
        try {
            queueValidRows(requests, responses);
        } catch (Exception error) {
            markFailed(responses, error.getTypeName(), error.getMessage());
        }
        return responses;
    }

    private static void queueValidRows(List<Request> requests, List<Response> responses) {
        Map<Id, Booking_Upgrade_Request__c> upgradeRequestsById = queryUpgradeRequests(requestIdsOf(requests));
        Map<String, Id> templateIdsByName = queryTemplateIds(requests);

        List<EmailItem> items = new List<EmailItem>();
        List<Response> queuedResponses = new List<Response>();
        for (Integer i = 0; i < requests.size(); i++) {
            Request input = requests[i];
            Booking_Upgrade_Request__c upgradeRequest = input == null ? null : upgradeRequestsById.get(input.requestId);
            Id templateId = input == null ? null : templateIdsByName.get(input.templateName);
            String problem = checkRow(upgradeRequest, templateId, input?.templateName);
            if (problem == null) {
                items.add(new EmailItem(upgradeRequest.Id, templateId));
                queuedResponses.add(responses[i]);
            } else {
                responses[i].errorMessage = problem;
                responses[i].errorType = SKIPPED;
            }
        }
        if (items.isEmpty()) {
            return;
        }
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            markFailed(queuedResponses, QUEUE_LIMIT_EXCEEDED, 'No Queueable job is left in this transaction; the email was not queued.');
            return;
        }
        System.enqueueJob(new SendJob(items));
        for (Response response : queuedResponses) {
            response.isSuccess = true;
        }
    }

    private static String checkRow(Booking_Upgrade_Request__c upgradeRequest, Id templateId, String templateName) {
        if (upgradeRequest == null) {
            return REQUEST_NOT_FOUND;
        }
        if (templateId == null) {
            return UNKNOWN_TEMPLATE + templateName;
        }
        if (upgradeRequest.Guest__c == null || String.isBlank(upgradeRequest.Guest__r.Email)) {
            return NO_EMAIL;
        }
        return null;
    }

    private static Set<Id> requestIdsOf(List<Request> requests) {
        Set<Id> requestIds = new Set<Id>();
        for (Request input : requests) {
            if (input?.requestId != null) {
                requestIds.add(input.requestId);
            }
        }
        return requestIds;
    }

    private static Map<Id, Booking_Upgrade_Request__c> queryUpgradeRequests(Set<Id> requestIds) {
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

    /** Daily single-email capacity left for this transaction. */
    @TestVisible
    private static Integer remainingCapacity() {
        Integer remaining = capacityOverride;
        if (remaining == null) {
            System.OrgLimit singleEmail = OrgLimits.getMap().get(SINGLE_EMAIL_LIMIT_NAME);
            remaining = singleEmail == null ? 0 : singleEmail.getLimit() - singleEmail.getValue();
        }
        return Math.max(0, remaining - sentThisTransaction);
    }

    private static void markFailed(List<Response> responses, String errorType, String errorMessage) {
        for (Response response : responses) {
            response.isSuccess = false;
            response.errorType = errorType;
            response.errorMessage = errorMessage;
        }
    }

    /**
     * Renders and sends at most chunkSize queued emails, capped by the org's remaining daily
     * single-email capacity, then chains a job for the rest while capacity is left.
     * Rows past the capacity are marked SINGLE_EMAIL_LIMIT_EXCEEDED and not rendered.
     */
    public with sharing class SendJob implements Queueable {
        @TestVisible
        private final List<EmailItem> items;

        public SendJob(List<EmailItem> items) {
            this.items = items == null ? new List<EmailItem>() : items;
        }

        public void execute(QueueableContext context) {
            Integer capacity = remainingCapacity();
            Integer chunkCount = Math.min(Math.min(chunkSize, capacity), items.size());
            List<EmailItem> currentChunk = new List<EmailItem>();
            List<EmailItem> rest = new List<EmailItem>();
            for (Integer i = 0; i < items.size(); i++) {
                if (i < chunkCount) {
                    currentChunk.add(items[i]);
                } else {
                    rest.add(items[i]);
                }
            }
            try {
                sendChunk(currentChunk);
            } catch (Exception error) {
                recordOutcomes(currentChunk, error.getTypeName(), error.getMessage());
            }
            if (rest.isEmpty()) {
                return;
            }
            if (remainingCapacity() <= 0) {
                recordOutcomes(rest, LIMIT_EXCEEDED, LIMIT_EXCEEDED_MESSAGE);
                return;
            }
            chain(rest);
        }

        private void sendChunk(List<EmailItem> chunk) {
            if (chunk.isEmpty()) {
                return;
            }
            Set<Id> requestIds = new Set<Id>();
            for (EmailItem item : chunk) {
                requestIds.add(item.requestId);
            }
            Map<Id, Booking_Upgrade_Request__c> upgradeRequestsById = queryUpgradeRequests(requestIds);
            List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
            List<EmailItem> messageItems = new List<EmailItem>();
            for (EmailItem item : chunk) {
                Booking_Upgrade_Request__c upgradeRequest = upgradeRequestsById.get(item.requestId);
                String problem = checkRow(upgradeRequest, item.templateId, String.valueOf(item.templateId));
                if (problem != null) {
                    recordOutcome(item.requestId, false, SKIPPED, problem);
                    continue;
                }
                Messaging.SingleEmailMessage message = new Messaging.SingleEmailMessage();
                message.setTemplateId(item.templateId);
                message.setTargetObjectId(upgradeRequest.Guest__c);
                message.setWhatId(upgradeRequest.Id);
                message.setSaveAsActivity(true);
                message.setUseSignature(false);
                messages.add(message);
                messageItems.add(item);
            }
            if (messages.isEmpty()) {
                return;
            }
            List<Response> results = sender.send(messages);
            for (Integer i = 0; i < messageItems.size(); i++) {
                Response result = results[i];
                recordOutcome(messageItems[i].requestId, result.isSuccess, result.errorType, result.errorMessage);
                if (result.isSuccess) {
                    sentThisTransaction++;
                }
            }
        }

        private void chain(List<EmailItem> rest) {
            SendJob nextJob = new SendJob(rest);
            if (!chainingEnabled) {
                unqueuedJobs.add(nextJob);
                return;
            }
            try {
                System.enqueueJob(nextJob);
            } catch (Exception error) {
                recordOutcomes(rest, error.getTypeName(), error.getMessage());
            }
        }

        private void recordOutcomes(List<EmailItem> chunk, String errorType, String errorMessage) {
            for (EmailItem item : chunk) {
                recordOutcome(item.requestId, false, errorType, errorMessage);
            }
        }

        private void recordOutcome(Id requestId, Boolean isSuccess, String errorType, String errorMessage) {
            Response outcome = new Response();
            outcome.isSuccess = isSuccess;
            outcome.errorType = errorType;
            outcome.errorMessage = errorMessage;
            sendOutcomes.put(requestId, outcome);
            if (!isSuccess) {
                System.debug(LoggingLevel.WARN, 'Booking upgrade email not sent for ' + requestId + ': ' + errorType + ' ' + errorMessage);
            }
        }
    }

    /** Sends through Messaging.sendEmail; rows the platform refuses come back as failed Responses. */
    public with sharing class PlatformEmailSender implements EmailSender {
        public List<Response> send(List<Messaging.SingleEmailMessage> messages) {
            List<Response> responses = new List<Response>();
            for (Messaging.SendEmailResult result : Messaging.sendEmail(messages, false)) {
                Response response = new Response();
                response.isSuccess = result.isSuccess();
                if (!response.isSuccess && !result.getErrors().isEmpty()) {
                    Messaging.SendEmailError error = result.getErrors()[0];
                    response.errorMessage = error.getMessage();
                    response.errorType = String.valueOf(error.getStatusCode());
                }
                responses.add(response);
            }
            return responses;
        }
    }
}
