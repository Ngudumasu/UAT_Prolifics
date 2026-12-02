trigger PursuitOpportunityTrigger on Opportunity (after insert, after update) {
    PursuitService.handleOpportunities(Trigger.new, Trigger.isUpdate ? Trigger.oldMap : null);
}