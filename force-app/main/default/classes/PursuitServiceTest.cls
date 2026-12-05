@IsTest
private class PursuitServiceTest {

    private static final String FD_PERMISSION_SET = 'Pursuit_FD_Access';
    private static final String FD_RECORD_TYPE = 'FD';
    private static final String TEST_ACCOUNT = 'Pursuit Test Account';
    private static final String LEAD_SOURCE_PROBE = 'Pursuit Lead Source Probe';

    // Lead Source values the Restrict_Inactive_Lead_Source rule may accept. The list in Production can
    // differ from the sandbox, so insertOpp() tries these in turn (then any other active value).
    private static final List<String> LEAD_SOURCES = new List<String>{
        'Customer Referral', 'Existing Customer', 'Sales Prospecting', 'Email Marketing',
        'Events & Tradeshows', 'Virtual Events & Webinars', 'Workshops & Hands-On Sessions',
        'Social Media Marketing', 'Paid Campaigns', 'Vendors/Partners', 'SW Lead Program',
        'Enable', 'Website', 'Tier 2', 'Orphan'
    };
    private static String acceptedLeadSource;
    private static String fdLastError = '';

    @TestSetup
    static void setup() {
        Account a = new Account(Name = TEST_ACCOUNT, BillingCountry = 'United States');
        insert a;
        // Find an accepted Lead Source once; the tests read it back from this Opportunity.
        insertOpp(LEAD_SOURCE_PROBE, a.Id, openStage(0), false);
    }

    // ---------- Opportunity helpers ----------

    private static Account testAccount() {
        return [SELECT Id FROM Account WHERE Name = :TEST_ACCOUNT LIMIT 1];
    }

    // An Opportunity that passes the GD validation rules
    // (GD_at_Opportunity_level_is_made_required, Is_GD_involved_in_this_Opportunity1).
    private static Opportunity newOpp(String name, Id accountId, String stage) {
        Opportunity o = new Opportunity(
            Name = name,
            AccountId = accountId,
            StageName = stage,
            CloseDate = Date.today().addDays(30)
        );
        setIfExists(o, 'Is_GD_involved_in_this_Opportunity__c', 'Yes');
        return o;
    }

    private static Opportunity insertOpp(String name, Id accountId, String stage) {
        return insertOpp(name, accountId, stage, true);
    }

    // Inserts the Opportunity, trying Lead Source values until the org's validation rule accepts one.
    private static Opportunity insertOpp(String name, Id accountId, String stage, Boolean required) {
        if (acceptedLeadSource == null) {
            for (Opportunity probe : [SELECT LeadSource FROM Opportunity WHERE Name = :LEAD_SOURCE_PROBE LIMIT 1]) {
                acceptedLeadSource = probe.LeadSource;
            }
        }
        List<String> sources = new List<String>();
        if (acceptedLeadSource != null) sources.add(acceptedLeadSource);
        for (String s : LEAD_SOURCES) {
            if (!sources.contains(s)) sources.add(s);
        }
        for (Schema.PicklistEntry e : Opportunity.LeadSource.getDescribe().getPicklistValues()) {
            if (e.isActive() && !sources.contains(e.getValue())) sources.add(e.getValue());
        }

        String lastError = '';
        for (String source : sources) {
            Opportunity o = newOpp(name, accountId, stage);
            o.LeadSource = source;
            Database.SaveResult sr = Database.insert(o, false);
            if (sr.isSuccess()) {
                acceptedLeadSource = source;
                return [SELECT Id, Name, AccountId, OwnerId, CloseDate, StageName, LeadSource
                        FROM Opportunity WHERE Id = :o.Id];
            }
            lastError = describeErrors(sr.getErrors());
            // Only keep trying when the failure is about the Lead Source.
            if (!lastError.containsIgnoreCase('Lead Source') && !lastError.contains('LeadSource')) break;
        }
        if (required) System.assert(false, 'Could not insert a test Opportunity: ' + lastError);
        return null;
    }

    // The Opportunity as it looks after a stage change. IsWon / IsClosed are read-only, so the record is
    // built through JSON. This drives PursuitService without depending on the org's Closed Won / Closed Lost
    // validation rules, which differ between the sandbox and Production.
    private static Opportunity asStage(Opportunity o, String stage, Boolean isClosed, Boolean isWon) {
        Map<String, Object> fields = new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'Opportunity' },
            'Id' => o.Id,
            'Name' => o.Name,
            'AccountId' => o.AccountId,
            'OwnerId' => o.OwnerId,
            'CloseDate' => o.CloseDate,
            'StageName' => stage,
            'IsClosed' => isClosed,
            'IsWon' => isWon
        };
        return (Opportunity) JSON.deserialize(JSON.serialize(fields), Opportunity.class);
    }

    private static void changeStage(Opportunity before, Opportunity after) {
        PursuitService.handleOpportunities(
            new List<Opportunity>{ after },
            new Map<Id, Opportunity>{ before.Id => before }
        );
    }

    private static void setIfExists(SObject rec, String field, Object value) {
        if (rec.getSObjectType().getDescribe().fields.getMap().containsKey(field)) {
            rec.put(field, value);
        }
    }

    private static String describeErrors(List<Database.Error> errors) {
        List<String> parts = new List<String>();
        for (Database.Error e : errors) {
            parts.add(e.getStatusCode() + ': ' + e.getMessage() + ' ' + e.getFields());
        }
        return String.join(parts, '; ');
    }

    // Open stages that exist in this org (Production has no Prospecting / Needs Analysis).
    private static String openStage(Integer index) {
        List<String> stages = new List<String>();
        for (OpportunityStage s : [SELECT ApiName FROM OpportunityStage
                                   WHERE IsActive = true AND IsClosed = false ORDER BY SortOrder]) {
            if (s.ApiName != PursuitService.TRIGGER_STAGE) stages.add(s.ApiName);
        }
        return stages[Math.min(index, stages.size() - 1)];
    }

    private static String wonStage() {
        return [SELECT ApiName FROM OpportunityStage
                WHERE IsActive = true AND IsWon = true ORDER BY SortOrder LIMIT 1].ApiName;
    }

    private static String lostStage() {
        List<OpportunityStage> named = [SELECT ApiName FROM OpportunityStage
                                        WHERE IsActive = true AND ApiName = 'Closed Lost' LIMIT 1];
        if (!named.isEmpty()) return named[0].ApiName;
        return [SELECT ApiName FROM OpportunityStage
                WHERE IsActive = true AND IsClosed = true AND IsWon = false ORDER BY SortOrder LIMIT 1].ApiName;
    }

    private static Pursuit__c pursuitFor(Id oppId) {
        return [SELECT Id, Name, Account__c, Stage__c, Pursuit_Lead__c, Target_Close__c,
                       Delivery_Partner__c, Handover_Date__c, Outcome__c
                FROM Pursuit__c WHERE Opportunity__c = :oppId];
    }

    private static Integer pursuitCount(Id oppId) {
        return [SELECT COUNT() FROM Pursuit__c WHERE Opportunity__c = :oppId];
    }

    // ---------- FD contact helpers ----------
    // Pursuit_Member__c.Contact__c has a required lookup filter (Contact record type = FD), so member
    // tests need an FD Contact. Who may use that record type depends on profiles and permission sets,
    // which differ between orgs, so this tries the running user first and then other users.

    private static Contact createFdContact() {
        Id rtId = fdRecordTypeId();
        System.assertNotEquals(null, rtId, 'The Contact record type "' + FD_RECORD_TYPE + '" does not exist in this org');

        // One Account for every attempt, so the org's duplicate rules don't block repeated test Accounts.
        Account a = new Account(Name = 'Pursuit FD Account', BillingCountry = 'United States');
        Database.SaveResult ar = Database.insert(a, allowDuplicates());
        Id accountId = ar.isSuccess() ? a.Id : testAccount().Id;

        Integer attempt = 0;
        Contact fd = tryCreateFdContact(rtId, accountId, attempt);
        if (fd != null) return fd;

        for (User u : fdCandidates()) {
            attempt++;
            Integer n = attempt;
            System.runAs(u) {
                fd = tryCreateFdContact(rtId, accountId, n);
            }
            if (fd != null) return fd;
        }
        System.assert(false, 'No active user can create a Contact with the FD record type. Give the FD record type to the '
            + FD_PERMISSION_SET + ' permission set (deploy the record type together with it) or to the deploying user\'s profile. Last error: '
            + fdLastError);
        return null;
    }

    private static Id fdRecordTypeId() {
        for (Schema.RecordTypeInfo rt : Schema.SObjectType.Contact.getRecordTypeInfos()) {
            if (rt.getDeveloperName() == FD_RECORD_TYPE || rt.getName() == FD_RECORD_TYPE) return rt.getRecordTypeId();
        }
        return null;
    }

    // Saves even when an org duplicate rule only warns; allOrNone = false so failures come back as results.
    private static Database.DMLOptions allowDuplicates() {
        Database.DMLOptions opts = new Database.DMLOptions();
        opts.DuplicateRuleHeader.allowSave = true;
        opts.DuplicateRuleHeader.runAsCurrentUser = true;
        opts.OptAllOrNone = false;
        return opts;
    }

    private static Contact tryCreateFdContact(Id rtId, Id accountId, Integer attempt) {
        try {
            // Unique name and email per attempt, so duplicate rules don't match an earlier attempt.
            Contact c = new Contact(FirstName = 'Test', LastName = 'Engineer ' + attempt,
                                    Email = 'fd.test' + attempt + '@example.com',
                                    AccountId = accountId, RecordTypeId = rtId);
            Database.SaveResult cr = Database.insert(c, allowDuplicates());
            if (!cr.isSuccess()) {
                fdLastError = describeErrors(cr.getErrors());
                return null;
            }
            return c;
        } catch (Exception e) {
            fdLastError = e.getMessage();
            return null;
        }
    }

    // Users who may have the FD record type: holders of the Pursuit FD permission set, a user given that
    // permission set here, then one active user per profile.
    private static List<User> fdCandidates() {
        List<User> users = new List<User>();
        Set<Id> seen = new Set<Id>{ UserInfo.getUserId() };
        for (PermissionSetAssignment psa : [SELECT AssigneeId FROM PermissionSetAssignment
                                            WHERE PermissionSet.Name = :FD_PERMISSION_SET
                                            AND Assignee.IsActive = true LIMIT 5]) {
            if (seen.add(psa.AssigneeId)) users.add(new User(Id = psa.AssigneeId));
        }
        User withPs = userGivenFdPermissionSet();
        if (withPs != null && seen.add(withPs.Id)) users.add(withPs);

        Set<Id> profiles = new Set<Id>();
        for (User u : [SELECT Id, ProfileId FROM User
                       WHERE IsActive = true AND UserType = 'Standard' AND Id NOT IN :seen
                       ORDER BY LastLoginDate DESC NULLS LAST LIMIT 1000]) {
            if (users.size() >= 20) break;
            if (profiles.add(u.ProfileId)) users.add(u);
        }
        return users;
    }

    // A user with the running user's profile who holds the Pursuit_FD_Access permission set.
    private static User userGivenFdPermissionSet() {
        List<PermissionSet> ps = [SELECT Id FROM PermissionSet WHERE Name = :FD_PERMISSION_SET LIMIT 1];
        if (ps.isEmpty()) return null;
        List<User> existing = [SELECT Id FROM User
                               WHERE IsActive = true AND ProfileId = :UserInfo.getProfileId()
                               AND Id != :UserInfo.getUserId() LIMIT 1];
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            if (!existing.isEmpty()) {
                u = existing[0];
            } else {
                String unique = String.valueOf(Datetime.now().getTime());
                u = new User(
                    ProfileId = UserInfo.getProfileId(),
                    FirstName = 'Pursuit',
                    LastName = 'Test User',
                    Alias = 'pursuit',
                    Email = 'pursuit.test@example.com',
                    Username = 'pursuit.test.' + unique + '@example.com.invalid',
                    TimeZoneSidKey = 'Asia/Kolkata',
                    LocaleSidKey = 'en_US',
                    EmailEncodingKey = 'UTF-8',
                    LanguageLocaleKey = 'en_US'
                );
                if (!Database.insert(u, false).isSuccess()) u = null;
            }
            if (u != null && [SELECT COUNT() FROM PermissionSetAssignment
                              WHERE AssigneeId = :u.Id AND PermissionSetId = :ps[0].Id] == 0) {
                Database.insert(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps[0].Id), false);
            }
        }
        return u;
    }

    // ---------- Opportunity -> Pursuit ----------

    @IsTest
    static void insertAtTriggerStageCreatesPursuit() {
        Account a = testAccount();

        Test.startTest();
        // Long name covers the 70-character truncation of the pursuit name (70 + " - Pursuit" = 80)
        Opportunity o = insertOpp('Test Opp ' + 'X'.repeat(90), a.Id, PursuitService.TRIGGER_STAGE);
        Test.stopTest();

        Pursuit__c p = pursuitFor(o.Id);
        System.assertEquals(a.Id, p.Account__c);
        System.assertEquals('Qualify', p.Stage__c);
        System.assertEquals(o.OwnerId, p.Pursuit_Lead__c);
        System.assertEquals(o.CloseDate, p.Target_Close__c);
        System.assert(p.Name.endsWith(' - Pursuit'), 'Pursuit name should end with " - Pursuit"');
        System.assertEquals(80, p.Name.length(), 'Long names are cut to fit the 80-character Name field');
    }

    @IsTest
    static void reachingTriggerStageCreatesOnePursuitOnly() {
        Opportunity o = insertOpp('Stage Change Opp', testAccount().Id, openStage(0));
        System.assertEquals(0, pursuitCount(o.Id), 'No pursuit before the trigger stage');

        Opportunity atTrigger = asStage(o, PursuitService.TRIGGER_STAGE, false, false);
        Test.startTest();
        changeStage(asStage(o, o.StageName, false, false), atTrigger);
        // moving away and back to the trigger stage must not create a second pursuit
        changeStage(asStage(o, openStage(1), false, false), atTrigger);
        Test.stopTest();

        System.assertEquals(1, pursuitCount(o.Id), 'Pursuit must not be duplicated');
        System.assertEquals('Qualify', pursuitFor(o.Id).Stage__c);
    }

    @IsTest
    static void closedWonHandsOverAndNotifiesDeliveryPartner() {
        Opportunity o = insertOpp('Won Opp', testAccount().Id, PursuitService.TRIGGER_STAGE);
        Pursuit__c p = pursuitFor(o.Id);
        p.Delivery_Partner__c = UserInfo.getUserId();
        update p;

        Test.startTest();
        changeStage(asStage(o, PursuitService.TRIGGER_STAGE, false, false), asStage(o, wonStage(), true, true));
        Test.stopTest();

        p = pursuitFor(o.Id);
        System.assertEquals('Won/Handover', p.Stage__c);
        System.assertEquals(Date.today(), p.Handover_Date__c);
        System.assertEquals('Won', p.Outcome__c);
    }

    @IsTest
    static void closedWonWithoutDeliveryPartnerStillHandsOver() {
        Opportunity o = insertOpp('Won Opp No Partner', testAccount().Id, PursuitService.TRIGGER_STAGE);

        Test.startTest();
        changeStage(asStage(o, PursuitService.TRIGGER_STAGE, false, false), asStage(o, wonStage(), true, true));
        Test.stopTest();

        Pursuit__c p = pursuitFor(o.Id);
        System.assertEquals(null, p.Delivery_Partner__c);
        System.assertEquals('Won/Handover', p.Stage__c);
        System.assertEquals('Won', p.Outcome__c);
    }

    @IsTest
    static void closedLostClosesPursuit() {
        Opportunity o = insertOpp('Lost Opp', testAccount().Id, PursuitService.TRIGGER_STAGE);
        System.assertEquals(1, pursuitCount(o.Id), 'Inserting at the trigger stage creates a pursuit');

        Test.startTest();
        changeStage(asStage(o, PursuitService.TRIGGER_STAGE, false, false), asStage(o, lostStage(), true, false));
        Test.stopTest();

        Pursuit__c p = pursuitFor(o.Id);
        System.assertEquals('Closed', p.Stage__c);
        System.assertEquals('Lost', p.Outcome__c);
    }

    @IsTest
    static void closingWithoutPursuitDoesNothing() {
        Opportunity o = insertOpp('No Pursuit Opp', testAccount().Id, openStage(0));

        Test.startTest();
        changeStage(asStage(o, o.StageName, false, false), asStage(o, wonStage(), true, true));
        changeStage(asStage(o, o.StageName, false, false), asStage(o, lostStage(), true, false));
        Test.stopTest();

        System.assertEquals(0, pursuitCount(o.Id), 'Closing an opportunity without a pursuit changes nothing');
    }

    // ---------- Pursuit Member ----------

    @IsTest
    static void addingMemberNotifiesFdAndRollsUp() {
        Contact fd = createFdContact();
        Pursuit__c p = new Pursuit__c(Name = 'Manual Pursuit', Account__c = testAccount().Id, Stage__c = 'Demo',
                                      Pursuit_Lead__c = UserInfo.getUserId(),
                                      Target_Close__c = Date.today().addDays(60));
        insert p;

        Test.startTest();
        insert new Pursuit_Member__c(Pursuit__c = p.Id, Contact__c = fd.Id, Role__c = 'FD Lead',
                                     Allocation_Pct__c = 50, Start__c = Date.today(),
                                     End__c = Date.today().addDays(30));
        Test.stopTest();

        Task t = [SELECT Subject, Status, Description FROM Task WHERE WhatId = :p.Id AND WhoId = :fd.Id];
        System.assertEquals('FD notified: added to pursuit', t.Subject);
        System.assertEquals('Completed', t.Status);
        System.assert(t.Description.contains('Manual Pursuit'), 'Task body should name the pursuit');

        p = [SELECT Number_of_FDs__c, Total_Allocation__c FROM Pursuit__c WHERE Id = :p.Id];
        System.assertEquals(1, p.Number_of_FDs__c);
        System.assertEquals(50, p.Total_Allocation__c);
    }

    @IsTest
    static void memberWithoutContactIsIgnored() {
        Pursuit__c p = new Pursuit__c(Name = 'No Contact Pursuit', Account__c = testAccount().Id, Stage__c = 'Demo');
        insert p;

        Test.startTest();
        insert new Pursuit_Member__c(Pursuit__c = p.Id, Role__c = 'SME', Allocation_Pct__c = 25);
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE WhatId = :p.Id],
            'No notification when the member has no contact');
    }
}