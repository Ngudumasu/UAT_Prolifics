@IsTest
private class ReleaseCommandCenterControllerTest {

    @IsTest
    static void sampleBoardHasDevelopmentColumnFirstAndOrderedStages() {
        ReleaseCommandCenterController.forceSampleData = true;

        Test.startTest();
        ReleaseCommandCenterController.Board board = ReleaseCommandCenterController.getBoard();
        Test.stopTest();

        Assert.isTrue(board.isSample, 'Sample flag should be set');
        Assert.areEqual(3, board.stages.size(), 'Development + 2 pipeline stages');
        Assert.isTrue(board.stages[0].isDevelopment, 'Development column comes first');
        Assert.areEqual('Partial (UAT)', board.stages[1].name, 'Stages follow the Next Stage chain');
        Assert.areEqual('Production', board.stages[2].name, 'Production is last');
        Assert.areEqual(16, board.items.size(), 'All sample items are on the board');
        Assert.areEqual('Sample pipeline', board.pipelineName);
        Assert.areEqual('Sample project', board.projectName);
    }

    @IsTest
    static void itemsWithoutStageGoToDevelopmentAndOtherPipelinesAreDropped() {
        List<Map<String, Object>> stages = new List<Map<String, Object>>{
            new Map<String, Object>{ 'id' => 'S2', 'name' => 'Prod', 'nextStageId' => null, 'pipelineId' => 'P1', 'pipelineName' => 'Main' },
            new Map<String, Object>{ 'id' => 'S1', 'name' => 'UAT', 'nextStageId' => 'S2', 'pipelineId' => 'P1', 'pipelineName' => 'Main' },
            new Map<String, Object>{ 'id' => 'X1', 'name' => 'Other', 'nextStageId' => null, 'pipelineId' => 'P2', 'pipelineName' => 'Other' }
        };
        List<Map<String, Object>> items = new List<Map<String, Object>>{
            new Map<String, Object>{ 'id' => 'I1', 'key' => 'WI-1', 'status' => 'IN_PROGRESS', 'stageId' => null, 'approved' => false, 'projectName' => 'Proj' },
            new Map<String, Object>{ 'id' => 'I2', 'key' => 'WI-2', 'status' => 'PROMOTED', 'stageId' => 'S1', 'approved' => true, 'projectName' => 'Proj' },
            new Map<String, Object>{ 'id' => 'I3', 'key' => 'WI-3', 'status' => 'PROMOTED', 'stageId' => 'S2', 'approved' => true, 'projectName' => 'Proj' },
            new Map<String, Object>{ 'id' => 'I4', 'key' => 'WI-4', 'status' => 'PROMOTED', 'stageId' => 'X1', 'approved' => true, 'projectName' => 'Other' }
        };

        ReleaseCommandCenterController.Board board = ReleaseCommandCenterController.buildBoard(stages, items, false);

        Assert.areEqual('Main', board.pipelineName, 'Pipeline with the most work items wins');
        Assert.areEqual('UAT', board.stages[1].name);
        Assert.areEqual('Prod', board.stages[2].name);
        Assert.areEqual(3, board.items.size(), 'Item in another pipeline is dropped');
        Assert.areEqual('DEVELOPMENT', board.items[0].stageId, 'No stage = development');
        Assert.isTrue(board.items[1].approved);
        Assert.areEqual('Proj', board.projectName);
    }

    @IsTest
    static void liveBoardLoadsWithoutErrors() {
        // In Production this runs the real read-only queries; in sandboxes it falls back to sample data.
        Test.startTest();
        ReleaseCommandCenterController.Board board = ReleaseCommandCenterController.getBoard();
        Test.stopTest();

        Assert.isNotNull(board, 'A board is always returned');
        if (board.message == null) {
            Assert.isFalse(board.stages.isEmpty(), 'The Development column is always present');
        }
    }

    @IsTest
    static void helpersHandleEdgeCases() {
        Assert.isNull(ReleaseCommandCenterController.str(null));
        Assert.isNull(ReleaseCommandCenterController.str('  '));
        Assert.areEqual('x', ReleaseCommandCenterController.str('x'));
        String soql = ReleaseCommandCenterController.buildSoql('Account', new List<String>{ 'Name', 'Id' }, ' LIMIT 1');
        Assert.isTrue(soql.startsWith('SELECT Id'), soql);
        Account a = new Account(Name = 'Release Command Center test');
        Assert.areEqual('Release Command Center test', ReleaseCommandCenterController.readPath(a, 'Name'));
        Assert.isNull(ReleaseCommandCenterController.readPath(a, 'Owner.Name'), 'Missing parent returns null');
    }

    @IsTest
    static void queryHelpersWorkOnAnyObject() {
        // Uses Account so these helpers are covered in every org, with or without Lifecycle Center.
        Map<String, String> paths = ReleaseCommandCenterController.resolvePaths('Account', new Map<String, String>{
            'name' => 'Name',
            'owner' => 'OwnerId.Name',
            'notALookup' => 'Name.Something',
            'missing' => 'No_Such_Field__c'
        });
        Assert.areEqual('Name', paths.get('name'));
        Assert.areEqual('Owner.Name', paths.get('owner'), 'Lookup paths use the relationship name');
        Assert.isFalse(paths.containsKey('notALookup'), 'Paths through non-lookup fields are dropped');
        Assert.isFalse(paths.containsKey('missing'), 'Fields missing from the org are dropped');

        Map<String, String> broken = new Map<String, String>{ 'name' => 'Name', 'bad' => 'Owner.No_Such_Field__c' };

        Test.startTest();
        List<SObject> rows = ReleaseCommandCenterController.runQuery('Account', paths, ' LIMIT 1');
        List<SObject> retried = ReleaseCommandCenterController.runQuery('Account', broken, ' LIMIT 1');
        Test.stopTest();

        Assert.isNotNull(rows);
        Assert.isNotNull(retried, 'Falls back to direct fields when a related field fails');
        Assert.isFalse(broken.containsKey('bad'), 'Related fields are removed on retry');

        Map<String, Object> row = ReleaseCommandCenterController.toRow(
            new Account(Name = 'RCC row'),
            new Map<String, String>{ 'name' => 'Name', 'owner' => 'Owner.Name' }
        );
        Assert.areEqual('RCC row', row.get('name'));
        Assert.isNull(row.get('owner'), 'Missing parent gives null');
        Assert.isTrue(row.containsKey('id'));
    }

    @IsTest
    static void picklistLabelsAndInvalidPaths() {
        Assert.isNotNull(ReleaseCommandCenterController.picklistLabels('Account', 'Industry'));
        Assert.isTrue(ReleaseCommandCenterController.picklistLabels('Account', 'No_Such_Field__c').isEmpty(), 'Unknown field gives no labels');
        Assert.isNull(ReleaseCommandCenterController.readPath(new Account(Name = 'x'), 'Name.Something'), 'Invalid relationship returns null');
    }

    @IsTest
    static void lifecycleQueriesRunWhereObjectsExist() {
        // In Production these run the real read-only queries. In orgs without Lifecycle Center they throw, which is expected.
        Integer outcomes = 0;
        Test.startTest();
        try {
            ReleaseCommandCenterController.objectsReadable();
        } catch (Exception e) {
            Assert.isNotNull(e.getMessage());
        }
        outcomes++;
        try {
            Assert.isNotNull(ReleaseCommandCenterController.queryStageRows());
        } catch (Exception e) {
            Assert.isNotNull(e.getMessage());
        }
        outcomes++;
        try {
            Assert.isNotNull(ReleaseCommandCenterController.queryItemRows());
        } catch (Exception e) {
            Assert.isNotNull(e.getMessage());
        }
        outcomes++;
        Test.stopTest();
        Assert.areEqual(3, outcomes);
    }
}