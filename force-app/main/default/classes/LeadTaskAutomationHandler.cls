public class LeadTaskAutomationHandler {

    // ------------------------------------------------
    // LEAD CREATION
    // ------------------------------------------------
    public static void handleAfterInsert(List<Lead> newLeads) {

        List<Task> tasksToInsert = new List<Task>();

        for (Lead leadRecord : newLeads) {

            // Task for Sales Owner
            if (isUserId(leadRecord.OwnerId)) {

                tasksToInsert.add(createTask(
                leadRecord,
                leadRecord.OwnerId,
                'Initial Lead Contact',
                'High',
                1,
                'Contact the prospect and understand the initial requirement.'
                ));

            }

            // Task for Marketing Owner
            if (leadRecord.Marketing_Owner__c != null) {

                tasksToInsert.add(createTask(
                leadRecord,
                leadRecord.Marketing_Owner__c,
                'Review New Lead',
                'Normal',
                1,
                'Verify lead details, lead source and campaign information.'
                ));

            }

        }

        insertTasks(tasksToInsert);

    }

    // ------------------------------------------------
    // LEAD UPDATE
    // ------------------------------------------------
    public static void handleAfterUpdate(
    List<Lead> newLeads,
    Map<Id, Lead> oldMap
    ) {

        List<Task> tasksToInsert = new List<Task>();

        for (Lead leadRecord : newLeads) {

            Lead oldLead = oldMap.get(leadRecord.Id);

            if (oldLead == null) {

                continue;

            }

            // Do not create new tasks for converted Leads
            if (leadRecord.IsConverted) {

                continue;

            }

            // ----------------------------------------
            // 1. OWNER REASSIGNMENT
            // ----------------------------------------
            if (leadRecord.OwnerId != oldLead.OwnerId) {

                if (isUserId(leadRecord.OwnerId)) {

                    tasksToInsert.add(createTask(
                    leadRecord,
                    leadRecord.OwnerId,
                    'Follow Up on Reassigned Lead',
                    'High',
                    1,
                    'Review the Lead history and continue the follow-up.'
                    ));

                }

            }

            // ----------------------------------------
            // 2. STAGE CHANGE
            // ----------------------------------------
            if (leadRecord.Status != oldLead.Status) {

                String oldStage = oldLead.Status;

                String newStage = leadRecord.Status;

                // New -> Contacted
                if (oldStage == 'New' && newStage == 'Contacted') {

                    addSalesTask(
                    tasksToInsert, leadRecord,
                    'Complete Initial Discussion',
                    'High', 1,
                    'Record the discussion outcome and understand requirements.'
                    );

                    addMarketingTask(
                    tasksToInsert, leadRecord,
                    'Update Lead Engagement Details',
                    'Normal', 2,
                    'Update engagement information and feedback.'
                    );

                }

                // Contacted -> Nurturing
                else if (oldStage == 'Contacted' && newStage == 'Nurturing') {

                    addSalesTask(
                    tasksToInsert, leadRecord,
                    'Schedule Next Prospect Follow-up',
                    'Normal', 7,
                    'Plan the next conversation with the prospect.'
                    );

                    addMarketingTask(
                    tasksToInsert, leadRecord,
                    'Plan Nurturing Campaign Follow-up',
                    'High', 2,
                    'Review the relevant nurturing campaign and next action.'
                    );

                }

                // Nurturing -> MQL
                else if (oldStage == 'Nurturing' && newStage == 'MQL') {

                    addMarketingTask(
                    tasksToInsert, leadRecord,
                    'Review MQL Qualification',
                    'High', 1,
                    'Validate the qualification details before Sales handover.'
                    );

                    addSalesTask(
                    tasksToInsert, leadRecord,
                    'Review and Accept MQL',
                    'High', 1,
                    'Review the Marketing Qualified Lead and accept or reject it.'
                    );

                }

                // MQL -> SQL
                else if (oldStage == 'MQL' && newStage == 'SQL') {

                    addSalesTask(
                    tasksToInsert, leadRecord,
                    'Schedule Discovery Meeting',
                    'High', 2,
                    'Understand the prospect requirements, budget and timeline.'
                    );

                    addMarketingTask(
                    tasksToInsert, leadRecord,
                    'Update Marketing Feedback',
                    'Normal', 3,
                    'Capture feedback on lead quality and qualification.'
                    );

                }

                // SQL -> Opportunity
                else if (oldStage == 'SQL' && newStage == 'Opportunity') {

                    addSalesTask(
                    tasksToInsert, leadRecord,
                    'Complete Opportunity Handover',
                    'High', 1,
                    'Ensure requirements, discussions and next steps are documented.'
                    );

                    addMarketingTask(
                    tasksToInsert, leadRecord,
                    'Review Campaign Conversion',
                    'Normal', 3,
                    'Review campaign contribution and conversion feedback.'
                    );

                }

                // Any stage -> Disqualified
                else if (newStage == 'Disqualified') {

                    addMarketingTask(
                    tasksToInsert, leadRecord,
                    'Review Disqualification Feedback',
                    'Low', 3,
                    'Review the disqualification reason and provide marketing feedback.'
                    );

                }

            }

        }

        insertTasks(tasksToInsert);

    }

    // ------------------------------------------------
    // SALES TASK HELPER
    // ------------------------------------------------
    private static void addSalesTask(
    List<Task> tasksToInsert,
    Lead leadRecord,
    String subject,
    String priority,
    Integer dueDays,
    String description
    ) {

        if (isUserId(leadRecord.OwnerId)) {

            tasksToInsert.add(createTask(
            leadRecord,
            leadRecord.OwnerId,
            subject,
            priority,
            dueDays,
            description
            ));

        }

    }

    // ------------------------------------------------
    // MARKETING TASK HELPER
    // ------------------------------------------------
    private static void addMarketingTask(
    List<Task> tasksToInsert,
    Lead leadRecord,
    String subject,
    String priority,
    Integer dueDays,
    String description
    ) {

        if (leadRecord.Marketing_Owner__c != null) {

            tasksToInsert.add(createTask(
            leadRecord,
            leadRecord.Marketing_Owner__c,
            subject,
            priority,
            dueDays,
            description
            ));

        }

    }

    // ------------------------------------------------
    // COMMON TASK CREATION
    // ------------------------------------------------
    private static Task createTask(
    Lead leadRecord,
    Id assignedUserId,
    String subject,
    String priority,
    Integer dueDays,
    String description
    ) {

        return new Task(
        Subject = subject,
        WhoId = leadRecord.Id,
        OwnerId = assignedUserId,
        ActivityDate = Date.today().addDays(dueDays),
        Priority = priority,
        Status = 'Not Started',
        Description = description
        );

    }

    // ------------------------------------------------
    // VALIDATE THAT OWNER IS A USER
    // ------------------------------------------------
    private static Boolean isUserId(Id ownerId) {

        return ownerId != null &&
        String.valueOf(ownerId).startsWith('005');

    }

    // ------------------------------------------------
    // INSERT TASKS
    // ------------------------------------------------
    private static void insertTasks(List<Task> tasksToInsert) {

        if (!tasksToInsert.isEmpty()) {

            insert tasksToInsert;

        }

    }

}