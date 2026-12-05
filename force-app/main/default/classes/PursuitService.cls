/**
 * Pursuit automation (Pursuit in Salesforce design, Option B).
 *  - Opportunity reaches Qualified      -> create a Pursuit (account, owner copied over)
 *  - Opportunity Closed Won             -> Pursuit to Won/Handover, stamp Handover Date, notify Delivery Partner
 *  - Opportunity Closed Lost            -> Pursuit to Closed, Outcome = Lost
 *  - Pursuit Member added               -> email the FD contact with pursuit details, log a Task on the Pursuit
 */
public without sharing class PursuitService {

    public static final String TRIGGER_STAGE = 'Qualified';
    public static Boolean sendEmails = true;

    // ---------- Opportunity ----------
    public static void handleOpportunities(List<Opportunity> opps, Map<Id, Opportunity> oldMap) {
        Set<Id> toCreate = new Set<Id>();
        Set<Id> won = new Set<Id>();
        Set<Id> lost = new Set<Id>();
        for (Opportunity o : opps) {
            Opportunity old = oldMap == null ? null : oldMap.get(o.Id);
            Boolean stageChanged = old == null || old.StageName != o.StageName;
            if (stageChanged && o.StageName == TRIGGER_STAGE) toCreate.add(o.Id);
            if (o.IsWon && (old == null || !old.IsWon)) won.add(o.Id);
            if (o.IsClosed && !o.IsWon && (old == null || !old.IsClosed)) lost.add(o.Id);
        }
        if (!toCreate.isEmpty()) createPursuits(opps, toCreate);
        if (!won.isEmpty()) handover(won);
        if (!lost.isEmpty()) closeLost(lost);
    }

    private static void createPursuits(List<Opportunity> opps, Set<Id> oppIds) {
        Set<Id> existing = new Set<Id>();
        for (Pursuit__c p : [SELECT Opportunity__c FROM Pursuit__c WHERE Opportunity__c IN :oppIds]) {
            existing.add(p.Opportunity__c);
        }
        List<Pursuit__c> inserts = new List<Pursuit__c>();
        for (Opportunity o : opps) {
            if (!oppIds.contains(o.Id) || existing.contains(o.Id)) continue;
            String nm = (o.Name == null ? 'Pursuit' : o.Name);
            if (nm.length() > 70) nm = nm.left(70); // Name is Text(80): 70 + " - Pursuit" (10) = 80
            inserts.add(new Pursuit__c(
                Name = nm + ' - Pursuit',
                Opportunity__c = o.Id,
                Account__c = o.AccountId,
                OwnerId = o.OwnerId,
                Pursuit_Lead__c = o.OwnerId,
                Stage__c = 'Qualify',
                Start_Date__c = Date.today(),
                Target_Close__c = o.CloseDate
            ));
        }
        if (!inserts.isEmpty()) insert inserts;
    }

    private static void handover(Set<Id> oppIds) {
        List<Pursuit__c> ps = [
            SELECT Id, Name, Delivery_Partner__c, Opportunity__r.Name, Account__r.Name, Stage__c
            FROM Pursuit__c
            WHERE Opportunity__c IN :oppIds AND Stage__c NOT IN ('Delivery', 'Closed')
        ];
        if (ps.isEmpty()) return;
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Pursuit__c p : ps) {
            p.Stage__c = 'Won/Handover';
            p.Handover_Date__c = Date.today();
            p.Outcome__c = 'Won';
            if (p.Delivery_Partner__c != null) {
                Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
                m.setTargetObjectId(p.Delivery_Partner__c);
                m.setSaveAsActivity(false);
                m.setSubject('Handover: ' + p.Name);
                m.setPlainTextBody(
                    'The opportunity ' + p.Opportunity__r.Name +
                    (p.Account__r != null ? ' (' + p.Account__r.Name + ')' : '') +
                    ' is Closed Won. The pursuit "' + p.Name + '" is now in handover to delivery.\n\n' +
                    'Open the pursuit: ' + URL.getOrgDomainUrl().toExternalForm() + '/' + p.Id);
                mails.add(m);
            }
        }
        update ps;
        send(mails);
    }

    private static void closeLost(Set<Id> oppIds) {
        List<Pursuit__c> ps = [
            SELECT Id FROM Pursuit__c
            WHERE Opportunity__c IN :oppIds AND Stage__c NOT IN ('Delivery', 'Closed')
        ];
        for (Pursuit__c p : ps) {
            p.Stage__c = 'Closed';
            p.Outcome__c = 'Lost';
        }
        if (!ps.isEmpty()) update ps;
    }

    // ---------- Pursuit Member ----------
    public static void notifyMembers(List<Pursuit_Member__c> members) {
        Set<Id> ids = new Set<Id>();
        for (Pursuit_Member__c m : members) if (m.Contact__c != null) ids.add(m.Id);
        if (ids.isEmpty()) return;

        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<Task> tasks = new List<Task>();
        for (Pursuit_Member__c m : [
            SELECT Id, Role__c, Allocation_Pct__c, Start__c, End__c, Contact__c, Contact__r.Email, Contact__r.FirstName,
                   Pursuit__c, Pursuit__r.Name, Pursuit__r.Stage__c, Pursuit__r.Type__c, Pursuit__r.Target_Close__c,
                   Pursuit__r.Account__r.Name, Pursuit__r.Pursuit_Lead__r.Name, Pursuit__r.Pursuit_Lead__r.Email
            FROM Pursuit_Member__c WHERE Id IN :ids
        ]) {
            String body =
                'Hi ' + (m.Contact__r.FirstName == null ? '' : m.Contact__r.FirstName) + ',\n\n' +
                'You have been added to a pursuit.\n\n' +
                'Pursuit: ' + m.Pursuit__r.Name + '\n' +
                'Account: ' + (m.Pursuit__r.Account__r == null ? '-' : m.Pursuit__r.Account__r.Name) + '\n' +
                'Stage: ' + nz(m.Pursuit__r.Stage__c) + '\n' +
                'Type: ' + nz(m.Pursuit__r.Type__c) + '\n' +
                'Target close: ' + nz(m.Pursuit__r.Target_Close__c) + '\n' +
                'Your role: ' + nz(m.Role__c) + '\n' +
                'Allocation: ' + (m.Allocation_Pct__c == null ? '-' : m.Allocation_Pct__c + '%') + '\n' +
                'Dates: ' + nz(m.Start__c) + ' to ' + nz(m.End__c) + '\n' +
                'Pursuit lead: ' + (m.Pursuit__r.Pursuit_Lead__r == null ? '-' : m.Pursuit__r.Pursuit_Lead__r.Name) + '\n';
            if (String.isNotBlank(m.Contact__r.Email)) {
                Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
                mail.setTargetObjectId(m.Contact__c);
                mail.setSaveAsActivity(false);
                mail.setSubject('You have been added to pursuit: ' + m.Pursuit__r.Name);
                mail.setPlainTextBody(body);
                if (m.Pursuit__r.Pursuit_Lead__r != null && m.Pursuit__r.Pursuit_Lead__r.Email != null) {
                    mail.setReplyTo(m.Pursuit__r.Pursuit_Lead__r.Email);
                }
                mails.add(mail);
            }
            tasks.add(new Task(
                WhatId = m.Pursuit__c,
                WhoId = m.Contact__c,
                Subject = 'FD notified: added to pursuit',
                Description = body,
                Status = 'Completed',
                Priority = 'Normal',
                ActivityDate = Date.today()
            ));
        }
        send(mails);
        if (!tasks.isEmpty()) insert tasks;
    }

    private static String nz(Object v) { return v == null ? '-' : String.valueOf(v); }

    private static void send(List<Messaging.SingleEmailMessage> mails) {
        if (mails.isEmpty() || !sendEmails) return;
        try {
            Messaging.sendEmail(mails, false);
        } catch (Exception e) {
            // Email deliverability may be off (e.g. "System email only"); never block the transaction.
            System.debug(LoggingLevel.WARN, 'Pursuit notification email not sent: ' + e.getMessage());
        }
    }
}