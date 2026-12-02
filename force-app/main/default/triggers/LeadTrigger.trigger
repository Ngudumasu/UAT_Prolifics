trigger LeadTrigger on Lead (after insert, after update) {

    if (Trigger.isAfter && Trigger.isInsert) {
        LeadStageHistoryHandler.handleAfterInsert(Trigger.new);
        //Create initial follow-up tasks
        LeadTaskAutomationHandler.handleAfterInsert(Trigger.new);

    }

    if (Trigger.isAfter && Trigger.isUpdate) {
        LeadStageHistoryHandler.handleAfterUpdate(
            Trigger.new,
            Trigger.oldMap
        );
        // Create tasks for stage changes
        // and Lead owner changes
        LeadTaskAutomationHandler.handleAfterUpdate(
            Trigger.new,
            Trigger.oldMap
        );    
    }
}