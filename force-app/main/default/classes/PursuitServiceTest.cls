@IsTest
private class PursuitServiceTest {

    @TestSetup
    static void setup() {
        Account a = new Account(Name = 'Pursuit Test Account', BillingCountry = 'United States');
        insert a;
    }

    @IsTest
    static void createsPursuitAtQualificationAndHandsOverOnWin() {
        Account a = [SELECT Id FROM Account LIMIT 1];
        Opportunity o = new Opportunity(Name = 'Test Opp', AccountId = a.Id,
            StageName = 'Prospecting', CloseDate = Date.today().addDays(30));
        insert o;
        System.assertEquals(0, [SELECT COUNT() FROM Pursuit__c WHERE Opportunity__c = :o.Id]);

        Test.startTest();
        o.StageName = PursuitService.TRIGGER_STAGE;
        update o;
        Pursuit__c p = [SELECT Id, Account__c, Stage__c, Pursuit_Lead__c FROM Pursuit__c WHERE Opportunity__c = :o.Id];
        System.assertEquals(a.Id, p.Account__c);
        System.assertEquals('Qualify', p.Stage__c);
        System.assertEquals(UserInfo.getUserId(), p.Pursuit_Lead__c);

        // moving back and forth does not duplicate
        o.StageName = 'Needs Analysis'; update o;
        o.StageName = PursuitService.TRIGGER_STAGE; update o;
        System.assertEquals(1, [SELECT COUNT() FROM Pursuit__c WHERE Opportunity__c = :o.Id]);

        p.Delivery_Partner__c = UserInfo.getUserId();
        update p;
        o.StageName = 'Closed Won';
        update o;
        Test.stopTest();

        p = [SELECT Stage__c, Handover_Date__c, Outcome__c FROM Pursuit__c WHERE Id = :p.Id];
        System.assertEquals('Won/Handover', p.Stage__c);
        System.assertEquals(Date.today(), p.Handover_Date__c);
        System.assertEquals('Won', p.Outcome__c);
    }

    @IsTest
    static void closedLostClosesPursuit() {
        Account a = [SELECT Id FROM Account LIMIT 1];
        Opportunity o = new Opportunity(Name = 'Lost Opp', AccountId = a.Id,
            StageName = PursuitService.TRIGGER_STAGE, CloseDate = Date.today().addDays(10));
        insert o;
        System.assertEquals(1, [SELECT COUNT() FROM Pursuit__c WHERE Opportunity__c = :o.Id]);
        o.StageName = 'Closed Lost';
        // Some orgs require loss details on Closed Lost (validation rules); set them only where the fields exist
        Map<String, Schema.SObjectField> oppFields = Schema.SObjectType.Opportunity.fields.getMap();
        if (oppFields.containsKey('Competitor_Lost_To__c')) o.put('Competitor_Lost_To__c', 'Test Competitor');
        if (oppFields.containsKey('Reason_for_Loss__c')) o.put('Reason_for_Loss__c', 'Functionality');
        update o;
        Pursuit__c p = [SELECT Stage__c, Outcome__c FROM Pursuit__c WHERE Opportunity__c = :o.Id];
        System.assertEquals('Closed', p.Stage__c);
        System.assertEquals('Lost', p.Outcome__c);
    }

    @IsTest
    static void addingMemberNotifiesFdAndRollsUp() {
        Account a = [SELECT Id FROM Account LIMIT 1];
        Id fdRt = Schema.SObjectType.Contact.getRecordTypeInfosByDeveloperName().get('FD').getRecordTypeId();
        Contact fd = new Contact(LastName = 'Engineer', FirstName = 'Test', Email = 'fd.test@example.com',
            AccountId = a.Id, RecordTypeId = fdRt);
        insert fd;
        Pursuit__c p = new Pursuit__c(Name = 'Manual Pursuit', Account__c = a.Id, Stage__c = 'Demo');
        insert p;

        Test.startTest();
        insert new Pursuit_Member__c(Pursuit__c = p.Id, Contact__c = fd.Id, Role__c = 'FD Lead', Allocation_Pct__c = 50);
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM Task WHERE WhatId = :p.Id AND WhoId = :fd.Id]);
        p = [SELECT Number_of_FDs__c, Total_Allocation__c FROM Pursuit__c WHERE Id = :p.Id];
        System.assertEquals(1, p.Number_of_FDs__c);
        System.assertEquals(50, p.Total_Allocation__c);
    }
}