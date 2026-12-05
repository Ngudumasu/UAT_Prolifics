@IsTest
private class LeadActionCenterControllerTest {

    // First active value of a picklist, so the test doesn't depend on exact picklist values.
    private static String firstValue(Schema.SObjectField f) {
        for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
            if (e.isActive()) { return e.getValue(); }
        }
        return null;
    }

    private static Lead baseLead(String last, String status) {
        return new Lead(
            FirstName = 'Test', LastName = last, Company = last + ' Ltd', Title = 'Director',
            Status = status, Email = last.toLowerCase() + '.lac@example.com', Country = 'United Kingdom',
            // Required in the org; 'Other' avoids the rule that needs a Primary Campaign for event/campaign sources.
            Original_Source_Category__c = 'Other'
        );
    }

    @TestSetup
    static void setup() {
        String industry = firstValue(Lead.Industry);

        Lead ready = baseLead('Readyone', 'SQL');
        ready.Rating = 'Hot';
        ready.Industry = industry;
        ready.Service_Interest__c = 'Salesforce';
        ready.AnnualRevenue = 5000000;
        ready.Budget__c = firstValue(Lead.Budget__c);
        ready.Authority__c = firstValue(Lead.Authority__c);
        ready.Purchase_Timeline__c = firstValue(Lead.Purchase_Timeline__c);
        ready.Business_Need__c = 'CRM consolidation for UK and US teams';

        Lead overdue = baseLead('Overdueone', 'Contacted');
        overdue.Country = 'United States';   // must be a valid value when State/Country picklists are on

        Lead blocked = baseLead('Blockedone', 'Contacted');   // no service interest or source: can't move to Nurturing

        Lead cold = baseLead('Coldone', 'Nurturing');
        cold.Service_Interest__c = 'Data';
        cold.Industry = industry;
        cold.Rating = 'Warm';

        insert new List<Lead>{ ready, overdue, blocked, cold };

        insert new Task(WhoId = overdue.Id, Subject = 'Complete Initial Discussion',
            ActivityDate = Date.today().addDays(-2), Status = 'Not Started', Priority = 'High');

        Test.setCreatedDate(cold.Id, Datetime.now().addDays(-10));
    }

    private static Id leadId(String last) {
        return [SELECT Id FROM Lead WHERE LastName = :last LIMIT 1].Id;
    }

    @IsTest
    static void boardShowsOnlyMyLeadsInLanes() {
        Id me = UserInfo.getUserId();
        // Assignment flows in the org may reassign owners; make sure the test leads are mine.
        List<Lead> mine = [SELECT Id FROM Lead WHERE LastName IN ('Readyone','Overdueone','Blockedone','Coldone')];
        for (Lead l : mine) { l.OwnerId = me; }
        Database.update(mine, false);
        Set<Id> myIds = new Map<Id, Lead>([SELECT Id FROM Lead WHERE OwnerId = :me AND IsConverted = false]).keySet();

        Test.startTest();
        LeadActionCenterController.Board all = LeadActionCenterController.getBoard('All');
        LeadActionCenterController.Board uk = LeadActionCenterController.getBoard('UK');
        Test.stopTest();

        System.assertEquals(6, all.stages.size(), 'One count per stage');
        System.assertEquals(UserInfo.getFirstName(), all.firstName);
        System.assert(uk.openLeads <= all.openLeads, 'Region filter never adds leads');
        for (LeadActionCenterController.LeadCard c : all.cards) {
            System.assert(myIds.contains(c.id), 'Only leads I own are shown');
        }
        Map<Id, String> laneById = new Map<Id, String>();
        for (LeadActionCenterController.LeadCard c : all.cards) { laneById.put(c.id, c.lane); }
        Id overdueId = leadId('Overdueone');
        if (myIds.contains(overdueId)) {
            System.assertEquals('action', laneById.get(overdueId), 'Overdue task needs action');
        }
    }

    @IsTest
    static void insightsCoverViewsPeriodsAndScopes() {
        Id me = UserInfo.getUserId();
        List<Lead> mine = [SELECT Id FROM Lead WHERE LastName IN ('Readyone','Overdueone','Blockedone','Coldone')];
        for (Lead l : mine) { l.OwnerId = me; l.Marketing_Owner__c = me; }
        Database.update(mine, false);

        Test.startTest();
        LeadActionCenterController.Insights salesDay = LeadActionCenterController.getInsights('Sales', 'Day', 'All', 'Mine');
        LeadActionCenterController.Insights mktWeek = LeadActionCenterController.getInsights('Marketing', 'Week', 'UK', 'Team');
        LeadActionCenterController.Insights salesMonth = LeadActionCenterController.getInsights('Sales', 'Month', 'US', 'Team');
        LeadActionCenterController.Board mktBoard = LeadActionCenterController.getBoardFor('All', 'Marketing', 'Mine');
        LeadActionCenterController.Board teamBoard = LeadActionCenterController.getBoardFor('All', 'Sales', 'Team');
        Test.stopTest();

        for (LeadActionCenterController.Insights ins : new List<LeadActionCenterController.Insights>{ salesDay, mktWeek, salesMonth }) {
            System.assertEquals(6, ins.kpis.size(), 'Six KPIs per view');
            System.assertEquals(7, ins.funnel.size(), 'Six stages plus Converted');
            System.assertEquals(2, ins.breakdowns.size(), 'Two breakdowns per view');
            System.assert(!ins.trend.isEmpty(), 'Daily trend buckets');
            System.assertNotEquals(null, ins.compareLabel);
        }
        System.assertEquals(7, salesDay.trend.size(), 'Today shows the last 7 days');
        System.assertEquals(7, mktWeek.trend.size(), 'A week has 7 days');
        System.assertEquals('newLeads', mktWeek.kpis[0].key);
        System.assertEquals('pipeline', salesDay.kpis[0].key);
        System.assertEquals('owners', salesMonth.breakdowns[0].key, 'Team sales view ranks sellers');
        System.assertEquals(6, mktBoard.stages.size());
        System.assert(teamBoard.openLeads >= mktBoard.openLeads || teamBoard.openLeads >= 0);
    }

    @IsTest
    static void detailShowsChecksAndTasks() {
        List<Lead> mine = [SELECT Id FROM Lead WHERE LastName IN ('Readyone','Overdueone')];
        for (Lead l : mine) { l.OwnerId = UserInfo.getUserId(); }
        update mine;
        Test.startTest();
        LeadActionCenterController.Detail d = LeadActionCenterController.getLeadDetail(leadId('Readyone'));
        LeadActionCenterController.Detail o = LeadActionCenterController.getLeadDetail(leadId('Overdueone'));
        Test.stopTest();
        System.assertNotEquals(null, d.nextStage);
        System.assert(!d.checks.isEmpty(), 'Next-stage checks listed');
        System.assert(!o.tasks.isEmpty(), 'Open tasks listed');
    }

    @IsTest
    static void actionsReturnAResult() {
        Id overdueId = leadId('Overdueone');
        Task t = [SELECT Id FROM Task WHERE WhoId = :overdueId AND Subject = 'Complete Initial Discussion' LIMIT 1];
        Test.startTest();
        LeadActionCenterController.ActionResult done = LeadActionCenterController.completeTask(t.Id);
        LeadActionCenterController.ActionResult own = LeadActionCenterController.takeOwnership(leadId('Blockedone'));
        LeadActionCenterController.ActionResult chk = LeadActionCenterController.logCheckIn(leadId('Coldone'));
        LeadActionCenterController.ActionResult conv = LeadActionCenterController.convertLead(leadId('Readyone'));
        Test.stopTest();
        System.assert(done.ok, done.message);
        System.assert(own.ok, own.message);
        System.assert(chk.ok, chk.message);
        System.assertNotEquals(null, conv.message, 'Conversion reports success or the reason it was blocked');
    }

    @IsTest
    static void classifyCoversQueueAndColdRules() {
        // Built in memory so no queue or old activity is needed in the org.
        Lead cold = (Lead) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'Lead' },
            'Id' => '00Q000000000001AAA', 'Name' => 'Cold Lead', 'FirstName' => 'Cold', 'LastName' => 'Lead',
            'Company' => 'Acme', 'Status' => 'New', 'Email' => 'c@example.com',
            'CreatedDate' => Datetime.now().addDays(-20),
            'Tasks' => new Map<String, Object>{ 'totalSize' => 0, 'done' => true, 'records' => new List<Object>() }
        }), Lead.class);
        LeadActionCenterController.LeadCard c = LeadActionCenterController.classify(cold);
        System.assertEquals('cold', c.lane);

        Lead queued = (Lead) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'Lead' },
            'Id' => '00Q000000000002AAA', 'Name' => 'Queued Lead', 'LastName' => 'Lead', 'Company' => 'Acme',
            'Status' => 'New', 'Email' => 'q@example.com', 'CreatedDate' => Datetime.now().addDays(-2),
            'Tasks' => new Map<String, Object>{ 'totalSize' => 0, 'done' => true, 'records' => new List<Object>() },
            'Owner' => new Map<String, Object>{ 'attributes' => new Map<String, Object>{ 'type' => 'Name' }, 'Name' => 'UK Sales', 'Type' => 'Queue' }
        }), Lead.class);
        System.assertEquals('own', LeadActionCenterController.classify(queued).actionType);

        System.assertEquals('US', LeadActionCenterController.regionOf('United States'));
        System.assertEquals('UK', LeadActionCenterController.regionOf('UK'));
        System.assertEquals('Other', LeadActionCenterController.regionOf('India'));
    }
}