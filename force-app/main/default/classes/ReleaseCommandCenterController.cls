/**
 * Release Command Center - read-only data provider for the releaseCommandCenter LWC.
 *
 * Reads Lifecycle Center (DevOps Center) records - pipeline stages and work items -
 * with the running user's own access (USER_MODE). Nothing is ever inserted, updated
 * or deleted.
 *
 * The Lifecycle Center objects (WorkItem, DevopsPipelineStage) only exist in the org
 * that hosts Lifecycle Center (Production). This class never names them in static
 * code, so it also compiles in the Dev and Partial sandboxes; there it returns
 * clearly-labelled sample data so the UI can be built and reviewed.
 */
public with sharing class ReleaseCommandCenterController {

    @TestVisible private static Boolean forceSampleData = false;

    private static final String WORK_ITEM = 'WorkItem';
    private static final String STAGE = 'DevopsPipelineStage';
    private static final String DEV_COLUMN_ID = 'DEVELOPMENT';
    private static final Integer MAX_ITEMS = 1000;
    private static final Integer MAX_STAGES = 200;

    // ------------------------------------------------------------------ DTOs

    public class Board {
        @AuraEnabled public Boolean isSample = false;
        @AuraEnabled public String message;
        @AuraEnabled public String projectName;
        @AuraEnabled public String pipelineName;
        @AuraEnabled public Datetime generatedAt = Datetime.now();
        @AuraEnabled public List<Stage> stages = new List<Stage>();
        @AuraEnabled public List<Item> items = new List<Item>();
    }

    public class Stage {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String environmentName;
        @AuraEnabled public Integer position;
        @AuraEnabled public Boolean isDevelopment = false;
    }

    public class Item {
        @AuraEnabled public String id;
        @AuraEnabled public String key;
        @AuraEnabled public String subject;
        @AuraEnabled public String status;
        @AuraEnabled public String statusLabel;
        @AuraEnabled public String assignee;
        @AuraEnabled public String stageId;
        @AuraEnabled public String environmentName;
        @AuraEnabled public String projectName;
        @AuraEnabled public Boolean approved = false;
        @AuraEnabled public Datetime lastModified;
    }

    // ------------------------------------------------------------------ API

    @AuraEnabled(cacheable=true)
    public static Board getBoard() {
        if (forceSampleData || !objectsExist()) {
            return buildBoard(sampleStageRows(), sampleItemRows(), true);
        }
        if (!objectsReadable()) {
            Board denied = new Board();
            denied.message = 'You do not have access to Lifecycle Center records. '
                + 'Ask your admin to assign the Lifecycle Center User permission set.';
            return denied;
        }
        try {
            return buildBoard(queryStageRows(), queryItemRows(), false);
        } catch (Exception e) {
            Board failed = new Board();
            failed.message = 'Could not load Lifecycle Center data: ' + e.getMessage();
            return failed;
        }
    }

    // ------------------------------------------------------------------ Board assembly (shared by real and sample data)

    /**
     * Builds the board from plain rows.
     * stageRows keys: id, name, environmentName, nextStageId, pipelineId, pipelineName
     * itemRows keys:  id, key, subject, status, statusLabel, assignee, stageId,
     *                 environmentName, projectName, approved, lastModified
     */
    @TestVisible
    private static Board buildBoard(List<Map<String, Object>> stageRows, List<Map<String, Object>> itemRows, Boolean isSample) {
        Board board = new Board();
        board.isSample = isSample;

        // 1. Pick the pipeline: the one whose stages hold the most work items.
        Map<String, String> stagePipeline = new Map<String, String>();
        Map<String, String> pipelineNames = new Map<String, String>();
        for (Map<String, Object> s : stageRows) {
            String pid = str(s.get('pipelineId'));
            stagePipeline.put(str(s.get('id')), pid);
            pipelineNames.put(pid, str(s.get('pipelineName')));
        }
        Map<String, Integer> pipelineScore = new Map<String, Integer>();
        for (String pid : pipelineNames.keySet()) {
            pipelineScore.put(pid, 0);
        }
        for (Map<String, Object> i : itemRows) {
            String pid = stagePipeline.get(str(i.get('stageId')));
            if (pid != null) {
                pipelineScore.put(pid, pipelineScore.get(pid) + 1);
            }
        }
        String chosenPipeline;
        for (String pid : pipelineScore.keySet()) {
            if (chosenPipeline == null || pipelineScore.get(pid) > pipelineScore.get(chosenPipeline)) {
                chosenPipeline = pid;
            }
        }
        board.pipelineName = pipelineNames.get(chosenPipeline);

        // 2. Order that pipeline's stages by following the Next Stage chain.
        Map<String, Map<String, Object>> byId = new Map<String, Map<String, Object>>();
        Set<String> pointedTo = new Set<String>();
        for (Map<String, Object> s : stageRows) {
            if (str(s.get('pipelineId')) == chosenPipeline) {
                byId.put(str(s.get('id')), s);
            }
        }
        for (Map<String, Object> s : byId.values()) {
            String nextId = str(s.get('nextStageId'));
            if (nextId != null) {
                pointedTo.add(nextId);
            }
        }
        List<Map<String, Object>> ordered = new List<Map<String, Object>>();
        Set<String> placed = new Set<String>();
        for (Map<String, Object> s : byId.values()) {
            if (pointedTo.contains(str(s.get('id')))) {
                continue; // not a head of the chain
            }
            Map<String, Object> cursor = s;
            while (cursor != null && !placed.contains(str(cursor.get('id')))) {
                ordered.add(cursor);
                placed.add(str(cursor.get('id')));
                cursor = byId.get(str(cursor.get('nextStageId')));
            }
        }
        for (Map<String, Object> s : byId.values()) { // anything left (e.g. a loop)
            if (!placed.contains(str(s.get('id')))) {
                ordered.add(s);
                placed.add(str(s.get('id')));
            }
        }

        // 3. Development column first, then the pipeline stages.
        Stage dev = new Stage();
        dev.id = DEV_COLUMN_ID;
        dev.name = 'Development';
        dev.environmentName = 'Dev sandboxes';
        dev.position = 0;
        dev.isDevelopment = true;
        board.stages.add(dev);
        Integer position = 1;
        for (Map<String, Object> s : ordered) {
            Stage st = new Stage();
            st.id = str(s.get('id'));
            st.name = str(s.get('name'));
            st.environmentName = str(s.get('environmentName'));
            st.position = position++;
            board.stages.add(st);
        }

        // 4. Work items: no stage yet = still in development.
        Map<String, Integer> projectCount = new Map<String, Integer>();
        for (Map<String, Object> r : itemRows) {
            String stageId = str(r.get('stageId'));
            if (stageId != null && !byId.containsKey(stageId)) {
                continue; // belongs to a different pipeline
            }
            Item it = new Item();
            it.id = str(r.get('id'));
            it.key = str(r.get('key'));
            it.subject = str(r.get('subject'));
            it.status = str(r.get('status'));
            it.statusLabel = str(r.get('statusLabel'));
            it.assignee = str(r.get('assignee'));
            it.stageId = stageId == null ? DEV_COLUMN_ID : stageId;
            it.environmentName = str(r.get('environmentName'));
            it.projectName = str(r.get('projectName'));
            it.approved = (r.get('approved') instanceof Boolean) && (Boolean) r.get('approved');
            it.lastModified = (Datetime) r.get('lastModified');
            board.items.add(it);
            if (it.projectName != null) {
                Integer c = projectCount.get(it.projectName);
                projectCount.put(it.projectName, c == null ? 1 : c + 1);
            }
        }
        for (String p : projectCount.keySet()) {
            if (board.projectName == null || projectCount.get(p) > projectCount.get(board.projectName)) {
                board.projectName = p;
            }
        }
        return board;
    }

    // ------------------------------------------------------------------ Real data (Production)

    private static Boolean objectsExist() {
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        return gd.containsKey(WORK_ITEM.toLowerCase()) && gd.containsKey(STAGE.toLowerCase());
    }

    @TestVisible private static Boolean objectsReadable() {
        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        return gd.get(WORK_ITEM.toLowerCase()).getDescribe().isAccessible()
            && gd.get(STAGE.toLowerCase()).getDescribe().isAccessible();
    }

    @TestVisible private static List<Map<String, Object>> queryStageRows() {
        Map<String, String> paths = resolvePaths(STAGE, new Map<String, String>{
            'name' => 'Name',
            'nextStageId' => 'NextStageId',
            'pipelineId' => 'DevopsPipelineId',
            'pipelineName' => 'DevopsPipelineId.Name',
            'environmentName' => 'DevOpsEnvironmentId.Name'
        });
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (SObject s : runQuery(STAGE, paths, ' ORDER BY CreatedDate LIMIT ' + MAX_STAGES)) {
            rows.add(toRow(s, paths));
        }
        return rows;
    }

    @TestVisible private static List<Map<String, Object>> queryItemRows() {
        Map<String, String> paths = resolvePaths(WORK_ITEM, new Map<String, String>{
            'key' => 'Name',
            'subject' => 'Subject',
            'status' => 'Status',
            'assignee' => 'AssignedToId.Name',
            'stageId' => 'DevopsPipelineStageId',
            'environmentName' => 'DevelopmentEnvironmentId.Name',
            'projectName' => 'DevopsProjectId.Name',
            'approved' => 'IsDevelopmentApproved',
            'lastModified' => 'LastModifiedDate'
        });
        Map<String, String> statusLabels = picklistLabels(WORK_ITEM, 'Status');
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (SObject s : runQuery(WORK_ITEM, paths, ' ORDER BY LastModifiedDate DESC LIMIT ' + MAX_ITEMS)) {
            Map<String, Object> row = toRow(s, paths);
            String status = str(row.get('status'));
            row.put('statusLabel', statusLabels.containsKey(status) ? statusLabels.get(status) : status);
            rows.add(row);
        }
        return rows;
    }

    /**
     * Turns wanted fields into query paths that exist in this org.
     * 'AssignedToId.Name' becomes 'AssignedTo.Name' using the field's relationship name.
     * Fields that don't exist are dropped, so a schema change can't break the query.
     */
    @TestVisible private static Map<String, String> resolvePaths(String objectName, Map<String, String> wanted) {
        Map<String, Schema.SObjectField> fields =
            Schema.getGlobalDescribe().get(objectName.toLowerCase()).getDescribe().fields.getMap();
        Map<String, String> resolved = new Map<String, String>();
        for (String key : wanted.keySet()) {
            String path = wanted.get(key);
            String fieldName = path.substringBefore('.');
            Schema.SObjectField f = fields.get(fieldName.toLowerCase());
            if (f == null) {
                continue;
            }
            if (path.contains('.')) {
                String relationship = f.getDescribe().getRelationshipName();
                if (relationship != null) {
                    resolved.put(key, relationship + '.' + path.substringAfter('.'));
                }
            } else {
                resolved.put(key, fieldName);
            }
        }
        return resolved;
    }

    /** Runs the query read-only as the user; if a related field fails, retries with direct fields only. */
    @TestVisible private static List<SObject> runQuery(String objectName, Map<String, String> paths, String tail) {
        try {
            return Database.query(buildSoql(objectName, paths.values(), tail), AccessLevel.USER_MODE);
        } catch (Exception e) {
            List<String> direct = new List<String>();
            for (String key : paths.keySet().clone()) {
                if (paths.get(key).contains('.')) {
                    paths.remove(key);
                } else {
                    direct.add(paths.get(key));
                }
            }
            return Database.query(buildSoql(objectName, direct, tail), AccessLevel.USER_MODE);
        }
    }

    @TestVisible
    private static String buildSoql(String objectName, List<String> fieldPaths, String tail) {
        Set<String> unique = new Set<String>{ 'Id' };
        unique.addAll(fieldPaths);
        return 'SELECT ' + String.join(new List<String>(unique), ', ') + ' FROM ' + objectName + tail;
    }

    @TestVisible private static Map<String, Object> toRow(SObject record, Map<String, String> paths) {
        Map<String, Object> row = new Map<String, Object>{ 'id' => record.Id };
        for (String key : paths.keySet()) {
            row.put(key, readPath(record, paths.get(key)));
        }
        return row;
    }

    @TestVisible
    private static Object readPath(SObject record, String path) {
        try {
            if (!path.contains('.')) {
                return record.get(path);
            }
            SObject parent = record.getSObject(path.substringBefore('.'));
            return parent == null ? null : parent.get(path.substringAfter('.'));
        } catch (SObjectException e) {
            return null;
        }
    }

    @TestVisible private static Map<String, String> picklistLabels(String objectName, String fieldName) {
        Map<String, String> labels = new Map<String, String>();
        Schema.SObjectField f = Schema.getGlobalDescribe().get(objectName.toLowerCase())
            .getDescribe().fields.getMap().get(fieldName.toLowerCase());
        if (f != null) {
            for (Schema.PicklistEntry e : f.getDescribe().getPicklistValues()) {
                labels.put(e.getValue(), e.getLabel());
            }
        }
        return labels;
    }

    @TestVisible
    private static String str(Object value) {
        if (value == null) {
            return null;
        }
        String s = String.valueOf(value);
        return String.isBlank(s) ? null : s;
    }

    // ------------------------------------------------------------------ Sample data (sandboxes)

    @TestVisible
    private static List<Map<String, Object>> sampleStageRows() {
        return new List<Map<String, Object>>{
            new Map<String, Object>{
                'id' => 'SAMPLE-STAGE-PROD', 'name' => 'Production', 'environmentName' => 'Production org',
                'nextStageId' => null, 'pipelineId' => 'SAMPLE-PIPE', 'pipelineName' => 'Sample pipeline'
            },
            new Map<String, Object>{
                'id' => 'SAMPLE-STAGE-PARTIAL', 'name' => 'Partial (UAT)', 'environmentName' => 'Partial sandbox',
                'nextStageId' => 'SAMPLE-STAGE-PROD', 'pipelineId' => 'SAMPLE-PIPE', 'pipelineName' => 'Sample pipeline'
            }
        };
    }

    @TestVisible
    private static List<Map<String, Object>> sampleItemRows() {
        // key, subject, status, stage (null = development), assignee, approved, hours ago
        List<List<Object>> seed = new List<List<Object>>{
            new List<Object>{ 'WI-000101', 'Lead scoring model for inbound web leads', 'IN_PROGRESS', null, 'Sample Dev A', false, 2 },
            new List<Object>{ 'WI-000102', 'Account hierarchy view on the Account page', 'IN_PROGRESS', null, 'Sample Dev B', false, 5 },
            new List<Object>{ 'WI-000103', 'Auto-assign cases by region and product', 'IN_PROGRESS', null, 'Sample Dev C', false, 9 },
            new List<Object>{ 'WI-000104', 'Quote PDF template with new branding', 'IN_PROGRESS', null, 'Sample Dev A', false, 20 },
            new List<Object>{ 'WI-000105', 'Opportunity close-date validation rule', 'IN_REVIEW', null, 'Sample Dev B', false, 3 },
            new List<Object>{ 'WI-000106', 'Campaign influence report for marketing', 'IN_REVIEW', null, 'Sample Dev D', false, 7 },
            new List<Object>{ 'WI-000107', 'Duplicate rule for contacts by email', 'READY_TO_PROMOTE', null, 'Sample Dev C', true, 4 },
            new List<Object>{ 'WI-000108', 'New fields on Lead: Industry segment and Source detail', 'NEW', null, null, false, 30 },
            new List<Object>{ 'WI-000109', 'Merge conflict on Account page layout', 'MERGE_CONFLICT', null, 'Sample Dev D', false, 1 },
            new List<Object>{ 'WI-000110', 'Sales dashboard filters by region and owner', 'PROMOTED', 'SAMPLE-STAGE-PARTIAL', 'Sample Dev A', true, 26 },
            new List<Object>{ 'WI-000111', 'Email-to-case routing for support inbox', 'READY_TO_PROMOTE', 'SAMPLE-STAGE-PARTIAL', 'Sample Dev B', true, 12 },
            new List<Object>{ 'WI-000112', 'Flow: notify owner when a deal goes stale', 'PROMOTED', 'SAMPLE-STAGE-PARTIAL', 'Sample Dev C', true, 40 },
            new List<Object>{ 'WI-000113', 'Permission set for sales operations', 'PROMOTED', 'SAMPLE-STAGE-PROD', 'Sample Dev D', true, 70 },
            new List<Object>{ 'WI-000114', 'Lead conversion field mapping update', 'PROMOTED', 'SAMPLE-STAGE-PROD', 'Sample Dev A', true, 96 },
            new List<Object>{ 'WI-000115', 'Retire legacy opportunity stages', 'CLOSED', 'SAMPLE-STAGE-PROD', 'Sample Dev B', true, 150 },
            new List<Object>{ 'WI-000116', 'Contact role required on closed-won deals', 'CLOSED', 'SAMPLE-STAGE-PROD', 'Sample Dev C', true, 200 }
        };
        Map<String, String> labels = new Map<String, String>{
            'NEW' => 'New', 'IN_PROGRESS' => 'In Progress', 'IN_REVIEW' => 'In Review',
            'READY_TO_PROMOTE' => 'Ready to Promote', 'PROMOTED' => 'Promoted',
            'MERGE_CONFLICT' => 'Merge Conflict', 'CLOSED' => 'Closed'
        };
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        Datetime now = Datetime.now();
        for (List<Object> s : seed) {
            String status = (String) s[2];
            rows.add(new Map<String, Object>{
                'id' => 'SAMPLE-' + (String) s[0],
                'key' => s[0],
                'subject' => s[1],
                'status' => status,
                'statusLabel' => labels.get(status),
                'stageId' => s[3],
                'assignee' => s[4],
                'approved' => s[5],
                'environmentName' => s[3] == null ? 'Dev sandbox' : null,
                'projectName' => 'Sample project',
                'lastModified' => now.addMinutes(-60 * (Integer) s[6])
            });
        }
        return rows;
    }
}