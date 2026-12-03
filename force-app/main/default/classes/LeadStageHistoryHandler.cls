PUBLIC CLASS LeadStageHistoryHandler {

    // Create initial stage history when Leads are created
    PUBLIC STATIC VOID handleAfterInsert(List<Lead> newLeads) {

        Datetime currentTime = Datetime.now();

        List<Lead_Stage_History__c> historyRecords =
        NEW List<Lead_Stage_History__c>();

        FOR (Lead leadRecord : newLeads) {

            historyRecords.add(
            NEW Lead_Stage_History__c(
            Lead__c = leadRecord.Id,
            Stage__c = leadRecord.Status,
            Stage_Entry_Date__c = currentTime,
            Is_Current_Stage__c = TRUE
            )
            );

        }

        IF (!historyRecords.isEmpty()) {

            insert historyRecords;

        }

    }

    // Handle Lead Status changes
    PUBLIC STATIC VOID handleAfterUpdate(
    List<Lead> updatedLeads,
    Map<Id, Lead> oldLeadMap
    ) {

        Datetime currentTime = Datetime.now();

        Set<Id> changedLeadIds = NEW Set<Id>();

        Map<Id, Lead> changedLeads = NEW Map<Id, Lead>();

        // Identify Leads whose Status has changed
        FOR (Lead leadRecord : updatedLeads) {

            Lead oldLead = oldLeadMap.get(leadRecord.Id);

            IF (leadRecord.Status != oldLead.Status) {

                changedLeadIds.add(leadRecord.Id);

                changedLeads.put(leadRecord.Id, leadRecord);

            }

        }

        IF (changedLeadIds.isEmpty()) {

            RETURN;

        }

        // Find currently open history records
        List<Lead_Stage_History__c> currentHistoryRecords = [
        SELECT Id,
        Lead__c,
        Stage__c,
        Stage_Entry_Date__c,
        Is_Current_Stage__c
        FROM Lead_Stage_History__c
        WHERE Lead__c IN :changedLeadIds
        AND Is_Current_Stage__c = TRUE
        FOR UPDATE
        ];

        List<Lead_Stage_History__c> recordsToUpdate =
        NEW List<Lead_Stage_History__c>();

        // Close previous stage history records
        FOR (Lead_Stage_History__c historyRecord :
        currentHistoryRecords) {

            historyRecord.Stage_Exit_Date__c = currentTime;

            historyRecord.Is_Current_Stage__c = FALSE;

            recordsToUpdate.add(historyRecord);

        }

        IF (!recordsToUpdate.isEmpty()) {

            update recordsToUpdate;

        }

        // Create a new history record for each changed Lead
        List<Lead_Stage_History__c> recordsToInsert =
        NEW List<Lead_Stage_History__c>();

        FOR (Id leadId : changedLeadIds) {

            Lead leadRecord = changedLeads.get(leadId);

            recordsToInsert.add(
            NEW Lead_Stage_History__c(
            Lead__c = leadId,
            Stage__c = leadRecord.Status,
            Stage_Entry_Date__c = currentTime,
            Is_Current_Stage__c = TRUE
            )
            );

        }

        IF (!recordsToInsert.isEmpty()) {

            insert recordsToInsert;

        }

    }

}