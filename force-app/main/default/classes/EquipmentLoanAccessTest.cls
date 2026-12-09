/**
 * Proves the Equipment Loan access rules of ADSD-14 (design decisions 10-12) at runtime.
 * Runs as Standard User test users holding Equipment_Loan_Operations, Equipment_Loan_Viewer
 * or neither permission set. Apex runs in system mode even inside System.runAs, so every
 * DML and query under test uses user mode (AccessLevel.USER_MODE / WITH USER_MODE) to apply
 * the user's object and field permissions and sharing.
 * This is the only Apex of the Equipment Loan solution; its data helpers are private by design.
 */
@IsTest
private with sharing class EquipmentLoanAccessTest {

    private static final String USERNAME_DOMAIN = '@equipmentloanaccesstest.example.com';
    private static final String OPERATIONS_LAST_NAME = 'ELA Operations';
    private static final String VIEWER_LAST_NAME = 'ELA Viewer';
    private static final String NO_ACCESS_LAST_NAME = 'ELA No Access';
    private static final String ACCOUNT_NAME = 'ELA Test Account Northwind 7731';
    private static final String SETUP_ITEM_PREFIX = 'ELA Setup Item ';
    private static final String NEW_ITEM_PREFIX = 'ELA New Item ';
    private static final Integer SETUP_LOAN_COUNT = 3;
    private static final Integer BULK_LOAN_COUNT = 201;

    @TestSetup
    static void createTestData() {
        Account acct = new Account(Name = ACCOUNT_NAME);
        insert acct;

        List<Contact> contacts = new List<Contact>{
            new Contact(FirstName = 'Ilze', LastName = 'Elatreceiver Alpha', AccountId = acct.Id),
            new Contact(FirstName = 'Janis', LastName = 'Elatreceiver Beta', AccountId = acct.Id)
        };
        insert contacts;

        // Setup loans: an open one due later, an overdue one, and a returned one.
        List<Equipment_Loan__c> loans = new List<Equipment_Loan__c>();
        for (Integer i = 0; i < SETUP_LOAN_COUNT; i++) {
            loans.add(buildLoan(SETUP_ITEM_PREFIX + i, acct.Id, contacts[0].Id));
        }
        loans[0].Serial_Number__c = 'SN-OPEN-0';
        loans[0].Expected_Return_Date__c = Date.today().addDays(30);
        loans[1].Serial_Number__c = 'SN-OVERDUE-1';
        loans[1].Expected_Return_Date__c = Date.today().addDays(-10);
        loans[2].Serial_Number__c = 'SN-RETURNED-2';
        loans[2].Expected_Return_Date__c = Date.today().addDays(-10);
        loans[2].Actual_Return_Date__c = Date.today().addDays(-2);
        insert loans;

        // Users and permission set assignments are setup objects: insert them as the
        // running user in their own context to avoid mixed DML with the records above.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            createUsersWithPermissionSets();
        }
    }

    // AC-1: operations user creates a loan.
    @IsTest
    static void operationsUserCreatesLoan_LoanIsSaved() {
        User opsUser = getTestUser(OPERATIONS_LAST_NAME);
        Contact receiver = getContact('Elatreceiver Alpha');
        Equipment_Loan__c loan = buildLoan(NEW_ITEM_PREFIX + 'single', receiver.AccountId, receiver.Id);
        loan.Serial_Number__c = 'SN-NEW-1';

        Database.SaveResult result;
        Test.startTest();
        System.runAs(opsUser) {
            result = Database.insert(loan, AccessLevel.USER_MODE);
        }
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Operations user should be able to create a loan');
        Equipment_Loan__c saved = [
            SELECT Item_Name__c, Serial_Number__c, Account__c, Contact__c, Is_Open__c, OwnerId
            FROM Equipment_Loan__c WHERE Id = :result.getId()
        ];
        Assert.areEqual(NEW_ITEM_PREFIX + 'single', saved.Item_Name__c, 'Item name should be saved');
        Assert.areEqual('SN-NEW-1', saved.Serial_Number__c, 'Serial number should be saved');
        Assert.areEqual(receiver.AccountId, saved.Account__c, 'Account should be saved');
        Assert.areEqual(receiver.Id, saved.Contact__c, 'Contact should be saved');
        Assert.isTrue(saved.Is_Open__c, 'A new loan without actual return date should be open');
        Assert.areEqual(opsUser.Id, saved.OwnerId, 'The operations user should own the loan');
    }

    // AC-1 bulk: more than 200 loans in one user-mode insert.
    @IsTest
    static void operationsUserCreatesLoansInBulk_AllLoansSaved() {
        User opsUser = getTestUser(OPERATIONS_LAST_NAME);
        Contact receiver = getContact('Elatreceiver Alpha');
        List<Equipment_Loan__c> loans = new List<Equipment_Loan__c>();
        for (Integer i = 0; i < BULK_LOAN_COUNT; i++) {
            loans.add(buildLoan(NEW_ITEM_PREFIX + i, receiver.AccountId, receiver.Id));
        }

        Test.startTest();
        System.runAs(opsUser) {
            Database.insert(loans, AccessLevel.USER_MODE);
        }
        Test.stopTest();

        String itemPattern = NEW_ITEM_PREFIX + '%';
        Integer savedCount = [
            SELECT COUNT() FROM Equipment_Loan__c
            WHERE Item_Name__c LIKE :itemPattern AND OwnerId = :opsUser.Id AND Is_Open__c = true
        ];
        Assert.areEqual(BULK_LOAN_COUNT, savedCount, 'Every loan of the bulk insert should be saved and open');
    }

    // AC-2: operations user edits item name, serial number, Contact, expected and actual return date
    // of a loan created by someone else (internal OWD Public Read/Write).
    @IsTest
    static void operationsUserEditsLoan_ChangesAreSaved() {
        User opsUser = getTestUser(OPERATIONS_LAST_NAME);
        Contact otherReceiver = getContact('Elatreceiver Beta');
        Equipment_Loan__c loan = getSetupLoan(0);
        Date newExpected = Date.today().addDays(45);
        Date returnedOn = Date.today();
        Equipment_Loan__c changes = new Equipment_Loan__c(
            Id = loan.Id,
            Item_Name__c = 'ELA Edited Item',
            Serial_Number__c = 'SN-EDITED',
            Contact__c = otherReceiver.Id,
            Expected_Return_Date__c = newExpected,
            Actual_Return_Date__c = returnedOn
        );

        Database.SaveResult result;
        Test.startTest();
        System.runAs(opsUser) {
            result = Database.update(changes, AccessLevel.USER_MODE);
        }
        Test.stopTest();

        Assert.isTrue(result.isSuccess(), 'Operations user should be able to edit any loan');
        Equipment_Loan__c saved = [
            SELECT Item_Name__c, Serial_Number__c, Contact__c, Expected_Return_Date__c,
                Actual_Return_Date__c, Is_Open__c, OwnerId
            FROM Equipment_Loan__c WHERE Id = :loan.Id
        ];
        Assert.areEqual('ELA Edited Item', saved.Item_Name__c, 'Item name change should be saved');
        Assert.areEqual('SN-EDITED', saved.Serial_Number__c, 'Serial number change should be saved');
        Assert.areEqual(otherReceiver.Id, saved.Contact__c, 'Contact change should be saved');
        Assert.areEqual(newExpected, saved.Expected_Return_Date__c, 'Expected return date change should be saved');
        Assert.areEqual(returnedOn, saved.Actual_Return_Date__c, 'Actual return date should be saved');
        Assert.isFalse(saved.Is_Open__c, 'Recording the return should close the loan');
        Assert.areNotEqual(opsUser.Id, saved.OwnerId, 'The edited loan should belong to another user');
    }

    // Design decision 11: operations has no Delete.
    @IsTest
    static void operationsUserDeletesLoan_IsRefused() {
        User opsUser = getTestUser(OPERATIONS_LAST_NAME);
        Equipment_Loan__c loan = getSetupLoan(0);

        TypeException caught;
        Test.startTest();
        System.runAs(opsUser) {
            try {
                Database.delete(loan, AccessLevel.USER_MODE);
            } catch (TypeException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertAccessRefused(caught, 'DELETE', 'Operations user should not be able to delete a loan');
        Assert.areEqual(1, [SELECT COUNT() FROM Equipment_Loan__c WHERE Id = :loan.Id], 'The loan should still exist');
    }

    // AC-3: viewer reads every loan field, including the overdue flag.
    @IsTest
    static void viewerReadsLoans_AllFieldsReturned() {
        User viewer = getTestUser(VIEWER_LAST_NAME);
        Map<Id, Equipment_Loan__c> expectedById = new Map<Id, Equipment_Loan__c>([
            SELECT Id, Name, Item_Name__c, Serial_Number__c, Account__c, Contact__c,
                Expected_Return_Date__c, Actual_Return_Date__c, Is_Open__c, Is_Overdue__c
            FROM Equipment_Loan__c
        ]);

        List<Equipment_Loan__c> visible;
        Test.startTest();
        System.runAs(viewer) {
            visible = [
                SELECT Id, Name, Item_Name__c, Serial_Number__c, Account__c, Contact__c,
                    Expected_Return_Date__c, Actual_Return_Date__c, Is_Open__c, Is_Overdue__c
                FROM Equipment_Loan__c
                WITH USER_MODE
                ORDER BY Item_Name__c
            ];
        }
        Test.stopTest();

        Assert.areEqual(SETUP_LOAN_COUNT, visible.size(), 'Viewer should see every loan');
        for (Equipment_Loan__c loan : visible) {
            Equipment_Loan__c expected = expectedById.get(loan.Id);
            Assert.areEqual(expected.Name, loan.Name, 'Viewer should read the loan number');
            Assert.areEqual(expected.Item_Name__c, loan.Item_Name__c, 'Viewer should read the item name');
            Assert.areEqual(expected.Serial_Number__c, loan.Serial_Number__c, 'Viewer should read the serial number');
            Assert.areEqual(expected.Account__c, loan.Account__c, 'Viewer should read the Account');
            Assert.areEqual(expected.Contact__c, loan.Contact__c, 'Viewer should read the Contact');
            Assert.areEqual(expected.Expected_Return_Date__c, loan.Expected_Return_Date__c,
                'Viewer should read the expected return date');
            Assert.areEqual(expected.Actual_Return_Date__c, loan.Actual_Return_Date__c,
                'Viewer should read the actual return date');
        }
        Assert.isFalse(visible[0].Is_Overdue__c, 'Open loan due later should not be overdue for the viewer');
        Assert.isTrue(visible[1].Is_Overdue__c, 'Open loan due before today should be overdue for the viewer');
        Assert.isFalse(visible[2].Is_Overdue__c, 'Returned loan should not be overdue for the viewer');
        Assert.isNotNull(visible[2].Actual_Return_Date__c, 'Viewer should see the actual return date');
    }

    // AC-4: viewer cannot create a loan.
    @IsTest
    static void viewerCreatesLoan_IsRefused() {
        User viewer = getTestUser(VIEWER_LAST_NAME);
        Contact receiver = getContact('Elatreceiver Alpha');
        Equipment_Loan__c loan = buildLoan(NEW_ITEM_PREFIX + 'viewer', receiver.AccountId, receiver.Id);

        TypeException caught;
        Test.startTest();
        System.runAs(viewer) {
            try {
                Database.insert(loan, AccessLevel.USER_MODE);
            } catch (TypeException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertAccessRefused(caught, 'INSERT', 'Viewer should not be able to create a loan');
        Assert.areEqual(SETUP_LOAN_COUNT, [SELECT COUNT() FROM Equipment_Loan__c], 'No loan should be created');
    }

    // AC-5: viewer cannot edit a loan.
    @IsTest
    static void viewerEditsLoan_IsRefused() {
        User viewer = getTestUser(VIEWER_LAST_NAME);
        Equipment_Loan__c loan = getSetupLoan(0);
        Equipment_Loan__c changes = new Equipment_Loan__c(Id = loan.Id, Item_Name__c = 'ELA Viewer Edit');

        TypeException caught;
        Test.startTest();
        System.runAs(viewer) {
            try {
                Database.update(changes, AccessLevel.USER_MODE);
            } catch (TypeException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertAccessRefused(caught, 'UPDATE', 'Viewer should not be able to edit a loan');
        Equipment_Loan__c saved = [SELECT Item_Name__c FROM Equipment_Loan__c WHERE Id = :loan.Id];
        Assert.areEqual(loan.Item_Name__c, saved.Item_Name__c, 'The loan should be unchanged');
    }

    // AC-5: viewer cannot delete a loan.
    @IsTest
    static void viewerDeletesLoan_IsRefused() {
        User viewer = getTestUser(VIEWER_LAST_NAME);
        Equipment_Loan__c loan = getSetupLoan(0);

        TypeException caught;
        Test.startTest();
        System.runAs(viewer) {
            try {
                Database.delete(loan, AccessLevel.USER_MODE);
            } catch (TypeException e) {
                caught = e;
            }
        }
        Test.stopTest();

        assertAccessRefused(caught, 'DELETE', 'Viewer should not be able to delete a loan');
        Assert.areEqual(1, [SELECT COUNT() FROM Equipment_Loan__c WHERE Id = :loan.Id], 'The loan should still exist');
    }

    // AC-6: a user with neither permission set gets no loans.
    @IsTest
    static void userWithoutPermissionSetsQueriesLoans_NoLoansReturned() {
        User noAccessUser = getTestUser(NO_ACCESS_LAST_NAME);

        List<Equipment_Loan__c> visible;
        QueryException caught;
        Test.startTest();
        System.runAs(noAccessUser) {
            try {
                visible = [SELECT Id, Item_Name__c FROM Equipment_Loan__c WITH USER_MODE];
            } catch (QueryException e) {
                caught = e;
            }
        }
        Test.stopTest();

        Assert.isNull(visible, 'No loans should be returned to a user without loan access');
        Assert.isNotNull(caught, 'The user-mode query should be refused without object access');
        Assert.isTrue(caught.getMessage().contains('Equipment_Loan__c'),
            'The refusal should name the Equipment Loan object: ' + caught.getMessage());
    }

    // ---------- helpers ----------

    private static Equipment_Loan__c buildLoan(String itemName, Id accountId, Id contactId) {
        return new Equipment_Loan__c(
            Item_Name__c = itemName,
            Account__c = accountId,
            Contact__c = contactId,
            Expected_Return_Date__c = Date.today().addDays(14)
        );
    }

    private static void createUsersWithPermissionSets() {
        Id standardProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id;
        Map<String, Id> permSetIdByName = new Map<String, Id>();
        for (PermissionSet ps : [
            SELECT Id, Name FROM PermissionSet
            WHERE Name IN ('Equipment_Loan_Operations', 'Equipment_Loan_Viewer')
        ]) {
            permSetIdByName.put(ps.Name, ps.Id);
        }

        String uniqueKey = String.valueOf(UserInfo.getOrganizationId()).left(15) + Datetime.now().getTime();
        User opsUser = buildUser(standardProfileId, OPERATIONS_LAST_NAME, 'elaops', uniqueKey);
        User viewer = buildUser(standardProfileId, VIEWER_LAST_NAME, 'elaview', uniqueKey);
        User noAccessUser = buildUser(standardProfileId, NO_ACCESS_LAST_NAME, 'elanone', uniqueKey);
        insert new List<User>{ opsUser, viewer, noAccessUser };

        insert new List<PermissionSetAssignment>{
            new PermissionSetAssignment(
                AssigneeId = opsUser.Id, PermissionSetId = permSetIdByName.get('Equipment_Loan_Operations')),
            new PermissionSetAssignment(
                AssigneeId = viewer.Id, PermissionSetId = permSetIdByName.get('Equipment_Loan_Viewer'))
        };
    }

    private static User buildUser(Id profileId, String lastName, String aliasValue, String uniqueKey) {
        return new User(
            ProfileId = profileId,
            LastName = lastName,
            Alias = aliasValue,
            Email = aliasValue + USERNAME_DOMAIN,
            Username = aliasValue + '.' + uniqueKey + USERNAME_DOMAIN,
            TimeZoneSidKey = 'Europe/Riga',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
    }

    private static User getTestUser(String lastName) {
        String usernamePattern = '%' + USERNAME_DOMAIN;
        return [SELECT Id FROM User WHERE LastName = :lastName AND Username LIKE :usernamePattern LIMIT 1];
    }

    private static Contact getContact(String lastName) {
        return [SELECT Id, AccountId FROM Contact WHERE LastName = :lastName AND Account.Name = :ACCOUNT_NAME LIMIT 1];
    }

    private static Equipment_Loan__c getSetupLoan(Integer position) {
        String itemName = SETUP_ITEM_PREFIX + position;
        return [SELECT Id, Item_Name__c FROM Equipment_Loan__c WHERE Item_Name__c = :itemName LIMIT 1];
    }

    // User-mode DML without the object permission is refused by the platform with a
    // System.TypeException "DML operation <OPERATION> not allowed on <object>".
    private static void assertAccessRefused(Exception caught, String operation, String message) {
        Assert.isNotNull(caught, message);
        Assert.areEqual('DML operation ' + operation + ' not allowed on Equipment_Loan__c', caught.getMessage(),
            message);
    }
}
