/**
 * Covers LeadTrigger, LeadStageHistoryHandler and LeadTaskAutomationHandler.
 * Lead data is built to pass the Lead validation rules and the Lead_Auto_Update_Status flow:
 *  - Rating is set on insert only (Validation_On_Manual_Rating_change fires when Rating changes)
 *  - Rating is not 'Hot' and Service Interest is added at Nurturing, so the flow does not move the status
 */
@IsTest
private class LeadTriggerHandlerTest {

    private static Lead newLead(String key) {
        Lead l = new Lead(
            FirstName = 'Test',
            LastName = 'Lead ' + key,
            Company = 'Lead Test Company ' + key,
            Title = 'CTO',
            Email = 'lead.test.' + key.toLowerCase() + '@example.com',
            Industry = 'Technology, Telecom & Communications',
            Rating = 'Warm',
            LeadSource = 'Website',
            AnnualRevenue = 1000000,
            Status = 'New',
            Marketing_Owner__c = UserInfo.getUserId()
        );
        // Required on Lead in the dev org. 'Organic Website' is not one of the categories that
        // VR01_Source_Campaign_Required ties to a Primary Campaign. Set by name so the class still
        // compiles in an org that does not have the field yet.
        setIfExists(l, 'Original_Source_Category__c', 'Organic Website');
        return l;
    }

    private static void setIfExists(SObject rec, String field, Object value) {
        if (rec.getSObjectType().getDescribe().fields.getMap().containsKey(field)) {
            rec.put(field, value);
        }
    }

    private static Set<String> taskSubjects(Id leadId) {
        Set<String> subjects = new Set<String>();
        for (Task t : [SELECT Subject FROM Task WHERE WhoId = :leadId]) subjects.add(t.Subject);
        return subjects;
    }

    // Another active user with the same profile (so they can own Leads); created if none exists.
    private static User otherUser() {
        List<User> existing = [SELECT Id FROM User
                               WHERE IsActive = true AND ProfileId = :UserInfo.getProfileId()
                               AND Id != :UserInfo.getUserId() LIMIT 1];
        if (!existing.isEmpty()) return existing[0];
        User u = new User(
            ProfileId = UserInfo.getProfileId(),
            FirstName = 'Lead',
            LastName = 'Test Owner',
            Alias = 'leadown',
            Email = 'lead.owner.test@example.com',
            Username = 'lead.owner.' + Datetime.now().getTime() + '@example.com.invalid',
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    @IsTest
    static void insertCreatesStageHistoryAndTasks() {
        Lead l = newLead('A');

        Test.startTest();
        insert l;
        Test.stopTest();

        Lead_Stage_History__c h = [SELECT Stage__c, Is_Current_Stage__c, Stage_Entry_Date__c
                                   FROM Lead_Stage_History__c WHERE Lead__c = :l.Id];
        System.assertEquals('New', h.Stage__c);
        System.assertEquals(true, h.Is_Current_Stage__c);
        System.assertNotEquals(null, h.Stage_Entry_Date__c);

        Set<String> subjects = taskSubjects(l.Id);
        System.assert(subjects.contains('Initial Lead Contact'), 'Sales owner task expected');
        System.assert(subjects.contains('Review New Lead'), 'Marketing owner task expected');
    }

    @IsTest
    static void stageProgressionTracksHistoryAndCreatesTasks() {
        Lead l = newLead('B');
        insert l;

        // Only the changed fields are sent, so nothing else on the Lead (e.g. Rating) counts as changed
        Test.startTest();
        update new Lead(Id = l.Id, Status = 'Contacted');
        update new Lead(Id = l.Id, Status = 'Nurturing', Service_Interest__c = 'AI');
        update new Lead(Id = l.Id, Status = 'MQL');
        update new Lead(Id = l.Id, Status = 'SQL');
        update new Lead(Id = l.Id, Status = 'Opportunity');
        Test.stopTest();

        System.assertEquals('Opportunity', [SELECT Status FROM Lead WHERE Id = :l.Id].Status);

        List<Lead_Stage_History__c> history = [
            SELECT Stage__c, Is_Current_Stage__c, Stage_Exit_Date__c
            FROM Lead_Stage_History__c WHERE Lead__c = :l.Id
        ];
        System.assertEquals(6, history.size(), 'One history row per stage');
        Integer current = 0;
        for (Lead_Stage_History__c h : history) {
            if (h.Is_Current_Stage__c) {
                current++;
                System.assertEquals('Opportunity', h.Stage__c);
                System.assertEquals(null, h.Stage_Exit_Date__c);
            } else {
                System.assertNotEquals(null, h.Stage_Exit_Date__c, 'Closed stages get an exit date');
            }
        }
        System.assertEquals(1, current, 'Only the latest stage is current');

        Set<String> subjects = taskSubjects(l.Id);
        for (String expected : new List<String>{
                'Complete Initial Discussion', 'Update Lead Engagement Details',        // New -> Contacted
                'Schedule Next Prospect Follow-up', 'Plan Nurturing Campaign Follow-up', // Contacted -> Nurturing
                'Review MQL Qualification', 'Review and Accept MQL',                    // Nurturing -> MQL
                'Schedule Discovery Meeting', 'Update Marketing Feedback',              // MQL -> SQL
                'Complete Opportunity Handover', 'Review Campaign Conversion'}) {       // SQL -> Opportunity
            System.assert(subjects.contains(expected), 'Missing task: ' + expected);
        }
    }

    @IsTest
    static void disqualifyingCreatesMarketingTask() {
        Lead l = newLead('C');
        insert l;

        Lead dq = new Lead(Id = l.Id, Status = 'Disqualified', Disqualification_Reason__c = 'No budget this year');
        setIfExists(dq, 'Disqualification_Detail__c', 'Customer confirmed no budget until next year.');

        Test.startTest();
        update dq;
        Test.stopTest();

        System.assertEquals('Disqualified', [SELECT Status FROM Lead WHERE Id = :l.Id].Status);
        System.assert(taskSubjects(l.Id).contains('Review Disqualification Feedback'),
            'Marketing owner should get a disqualification review task');
    }

    @IsTest
    static void ownerChangeCreatesFollowUpForNewOwner() {
        Lead l = newLead('D');
        insert l;
        User newOwner = otherUser();
        Integer historyBefore = [SELECT COUNT() FROM Lead_Stage_History__c WHERE Lead__c = :l.Id];

        Test.startTest();
        update new Lead(Id = l.Id, OwnerId = newOwner.Id);
        Test.stopTest();

        Task t = [SELECT OwnerId FROM Task WHERE WhoId = :l.Id AND Subject = 'Follow Up on Reassigned Lead'];
        System.assertEquals(newOwner.Id, t.OwnerId);
        System.assertEquals(historyBefore, [SELECT COUNT() FROM Lead_Stage_History__c WHERE Lead__c = :l.Id],
            'No new history row when the status does not change');
    }

    @IsTest
    static void convertedOrUnknownLeadsAreSkipped() {
        Lead l = newLead('E');
        insert l;
        Integer tasksBefore = [SELECT COUNT() FROM Task WHERE WhoId = :l.Id];

        // IsConverted is read-only, so build the converted version through JSON
        Lead converted = (Lead) JSON.deserialize(
            '{"attributes":{"type":"Lead"},"Id":"' + l.Id + '","IsConverted":true,"Status":"Contacted",' +
            '"OwnerId":"' + UserInfo.getUserId() + '"}', Lead.class);

        Test.startTest();
        LeadTaskAutomationHandler.handleAfterUpdate(new List<Lead>{ converted }, new Map<Id, Lead>{ l.Id => l });
        LeadTaskAutomationHandler.handleAfterUpdate(new List<Lead>{ l }, new Map<Id, Lead>());
        Test.stopTest();

        System.assertEquals(tasksBefore, [SELECT COUNT() FROM Task WHERE WhoId = :l.Id],
            'No tasks for converted leads or leads without a previous version');
    }
}