/**
 * Lead Action Center: sorts open leads into three action lanes for the Home page, and
 * reports Sales or Marketing performance for today, this week or this month.
 *  - Ready to convert: SQL or Opportunity, BANT complete, passes the Opportunity stage check
 *  - Needs action: overdue follow-up task, sitting in a queue > 24h, or missing what the next stage needs
 *  - Going cold: no activity for 7+ days
 * Views:  Sales (owner = me) or Marketing (marketing owner = me); scope Team shows every lead the user can see.
 * Stage checks mirror the Require_Information_For_* validation rules in the Prolifics org.
 */
public with sharing class LeadActionCenterController {

    public static final List<String> STAGES = new List<String>{ 'New', 'Contacted', 'Nurturing', 'MQL', 'SQL', 'Opportunity' };
    public static final Integer QUEUE_HOURS = 24;
    public static final Integer COLD_DAYS = 7;
    public static final Integer STALL_DAYS = 14;
    private static final Map<String, String> NEXT_STAGE = new Map<String, String>{
        'New' => 'Contacted', 'Contacted' => 'Nurturing', 'Nurturing' => 'MQL',
        'MQL' => 'SQL', 'SQL' => 'Opportunity', 'Opportunity' => 'Convert'
    };
    private static final Map<String, List<String>> GATES = new Map<String, List<String>>{
        'Contacted'   => new List<String>{ 'contact' },
        'Nurturing'   => new List<String>{ 'service', 'source' },
        'MQL'         => new List<String>{ 'service', 'industry', 'contact' },
        'SQL'         => new List<String>{ 'first', 'last', 'company', 'title', 'industry', 'contact' },
        'Opportunity' => new List<String>{ 'company', 'service', 'rating', 'revenue' }
    };
    private static final Map<String, String> LABELS = new Map<String, String>{
        'contact' => 'Email or phone', 'service' => 'Service interest', 'source' => 'Lead source',
        'industry' => 'Industry', 'first' => 'First name', 'last' => 'Last name', 'company' => 'Company',
        'title' => 'Title', 'rating' => 'Rating', 'revenue' => 'Annual revenue',
        'bant' => 'Budget, authority, need, timeline'
    };
    private static final Set<String> US_VALUES = new Set<String>{ 'US', 'USA', 'UNITED STATES', 'UNITED STATES OF AMERICA' };
    private static final Set<String> UK_VALUES = new Set<String>{ 'UK', 'GB', 'UNITED KINGDOM', 'GREAT BRITAIN', 'ENGLAND', 'SCOTLAND', 'WALES' };
    private static final Set<String> MQL_OR_LATER = new Set<String>{ 'MQL', 'SQL', 'Opportunity' };

    // ---------- Wrappers ----------
    public class Board {
        @AuraEnabled public List<LeadCard> cards = new List<LeadCard>();
        @AuraEnabled public List<StageCount> stages = new List<StageCount>();
        @AuraEnabled public Integer overdueTasks = 0;
        @AuraEnabled public Integer openLeads = 0;
        @AuraEnabled public String firstName;
        @AuraEnabled public Integer closedToday = 0;
        @AuraEnabled public Integer convertedToday = 0;
    }
    public class StageCount {
        @AuraEnabled public String stage;
        @AuraEnabled public Integer count;
        StageCount(String s, Integer c) { stage = s; count = c; }
    }
    public class LeadCard {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String subtitle;
        @AuraEnabled public String status;
        @AuraEnabled public String region;
        @AuraEnabled public String owner;
        @AuraEnabled public String lane;        // ready | action | cold | ok
        @AuraEnabled public String reason;
        @AuraEnabled public String actionLabel;
        @AuraEnabled public String actionType;  // convert | complete | own | edit | checkin
        @AuraEnabled public String taskId;
        @AuraEnabled public List<String> missing = new List<String>();
        @AuraEnabled public Integer sortKey = 0;
    }
    public class Detail {
        @AuraEnabled public String id;
        @AuraEnabled public String name;
        @AuraEnabled public String subtitle;
        @AuraEnabled public String facts;
        @AuraEnabled public String nextStage;
        @AuraEnabled public String salesOwner;
        @AuraEnabled public String marketingOwner;
        @AuraEnabled public List<Row> trail = new List<Row>();
        @AuraEnabled public List<Row> checks = new List<Row>();
        @AuraEnabled public List<Row> tasks = new List<Row>();
    }
    public class Row {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        @AuraEnabled public Boolean flag;     // trail: current stage; checks: passed; tasks: overdue
        @AuraEnabled public Decimal amount;   // trail: days in stage
        Row(String l, String v, Boolean f, Decimal a) { label = l; value = v; flag = f; amount = a; }
    }
    public class ActionResult {
        @AuraEnabled public Boolean ok;
        @AuraEnabled public String message;
        @AuraEnabled public String recordId;
        ActionResult(Boolean o, String m, String r) { ok = o; message = m; recordId = r; }
    }

    // Insights: KPIs with previous-period comparison, daily trend, stage funnel and two breakdowns
    public class Insights {
        @AuraEnabled public String view;
        @AuraEnabled public String period;
        @AuraEnabled public String rangeLabel;
        @AuraEnabled public String compareLabel;
        @AuraEnabled public List<Kpi> kpis = new List<Kpi>();
        @AuraEnabled public String trendTitle;
        @AuraEnabled public String seriesA;
        @AuraEnabled public String seriesB;
        @AuraEnabled public List<Bucket> trend = new List<Bucket>();
        @AuraEnabled public List<FunnelStep> funnel = new List<FunnelStep>();
        @AuraEnabled public List<Breakdown> breakdowns = new List<Breakdown>();
    }
    public class Kpi {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public String note;
        @AuraEnabled public String format;        // number | currency | percent | hours
        @AuraEnabled public Decimal value;
        @AuraEnabled public Decimal previous;
        @AuraEnabled public Boolean higherIsBetter = true;
        @AuraEnabled public Boolean compare = true;
        Kpi(String k, String l, String f, Decimal v, Decimal p, String h) {
            key = k; label = l; format = f; value = v; previous = p; note = h;
        }
    }
    public class Bucket {
        @AuraEnabled public String label;
        @AuraEnabled public String day;
        @AuraEnabled public Decimal a = 0;
        @AuraEnabled public Decimal b = 0;
        @AuraEnabled public Boolean current = false;
        @AuraEnabled public Boolean future = false;
    }
    public class FunnelStep {
        @AuraEnabled public String stage;
        @AuraEnabled public Decimal count;
        @AuraEnabled public Decimal rate;   // % of the previous step
        FunnelStep(String s, Decimal c, Decimal r) { stage = s; count = c; rate = r; }
    }
    public class Breakdown {
        @AuraEnabled public String key;
        @AuraEnabled public String title;
        @AuraEnabled public String subtitle;
        @AuraEnabled public String valueFormat;     // number | currency
        @AuraEnabled public String secondaryLabel;  // e.g. 'reached MQL'
        @AuraEnabled public Boolean secondaryIsShare = false; // show secondary as % of value
        @AuraEnabled public List<Slice> rows = new List<Slice>();
    }
    public class Slice implements Comparable {
        @AuraEnabled public String label;
        @AuraEnabled public Decimal value = 0;
        @AuraEnabled public Decimal secondary = 0;
        Slice(String l) { label = l; }
        public Integer compareTo(Object other) {
            Decimal o = ((Slice) other).value;
            return value == o ? 0 : (value > o ? -1 : 1);
        }
    }

    // ---------- Reads ----------
    @AuraEnabled
    public static Board getBoard(String region) {
        return getBoardFor(region, 'Sales', 'Mine');
    }

    @AuraEnabled
    public static Board getBoardFor(String region, String view, String scope) {
        Board b = new Board();
        Map<String, Integer> counts = new Map<String, Integer>();
        for (String s : STAGES) { counts.put(s, 0); }
        for (Lead l : queryLeads(null, view, scope)) {
            String r = regionOf(l.Country);
            if (String.isNotBlank(region) && region != 'All' && r != region) { continue; }
            counts.put(l.Status, counts.get(l.Status) + 1);
            b.openLeads++;
            for (Task t : l.Tasks) {
                if (t.ActivityDate != null && t.ActivityDate < Date.today()) { b.overdueTasks++; }
            }
            LeadCard c = classify(l);
            if (c.lane != 'ok') { b.cards.add(c); }
        }
        for (String s : STAGES) { b.stages.add(new StageCount(s, counts.get(s))); }
        Id me = UserInfo.getUserId();
        b.firstName = UserInfo.getFirstName();
        if (scope == 'Team') {
            b.closedToday = [SELECT COUNT() FROM Task WHERE IsClosed = true AND LastModifiedDate = TODAY AND Who.Type = 'Lead'];
            b.convertedToday = [SELECT COUNT() FROM Lead WHERE IsConverted = true AND ConvertedDate = TODAY];
        } else {
            b.closedToday = [SELECT COUNT() FROM Task WHERE OwnerId = :me AND IsClosed = true AND LastModifiedDate = TODAY AND Who.Type = 'Lead'];
            b.convertedToday = view == 'Marketing'
                ? [SELECT COUNT() FROM Lead WHERE IsConverted = true AND ConvertedDate = TODAY AND Marketing_Owner__c = :me]
                : [SELECT COUNT() FROM Lead WHERE IsConverted = true AND ConvertedDate = TODAY AND OwnerId = :me];
        }
        return b;
    }

    @AuraEnabled
    public static Insights getInsights(String view, String period, String region, String scope) {
        view = view == 'Marketing' ? 'Marketing' : 'Sales';
        period = (period == 'Week' || period == 'Month') ? period : 'Day';
        scope = scope == 'Team' ? 'Team' : 'Mine';

        Date today = Date.today();
        Datetime nowDt = Datetime.now();
        Date startD = period == 'Week' ? today.toStartOfWeek() : (period == 'Month' ? today.toStartOfMonth() : today);
        Datetime s = atMidnight(startD);
        Datetime ps;
        Datetime pe;
        if (period == 'Week') { ps = s.addDays(-7); pe = nowDt.addDays(-7); }
        else if (period == 'Month') { ps = s.addMonths(-1); pe = nowDt.addMonths(-1); }
        else { ps = s.addDays(-1); pe = nowDt.addDays(-1); }

        Insights ins = new Insights();
        ins.view = view;
        ins.period = period;
        String name = period == 'Day' ? 'Today' : (period == 'Week' ? 'This week' : 'This month');
        ins.rangeLabel = name + ' · ' + fmtDate(startD) + (period == 'Day' ? '' : ' – ' + fmtDate(today));
        ins.compareLabel = 'vs same time ' + (period == 'Day' ? 'yesterday' : (period == 'Week' ? 'last week' : 'last month'));

        Map<String, Decimal> cur = measure(s, nowDt, view, scope, region);
        Map<String, Decimal> prev = measure(ps, pe, view, scope, region);

        if (view == 'Sales') {
            ins.kpis.add(new Kpi('pipeline', 'Pipeline created', 'currency', cur.get('pipeline'), prev.get('pipeline'), 'Opportunity value from converted leads'));
            ins.kpis.add(new Kpi('converted', 'Leads converted', 'number', cur.get('converted'), prev.get('converted'), 'Became an account, contact and opportunity'));
            ins.kpis.add(new Kpi('sqls', 'SQLs reached', 'number', cur.get('stage:SQL'), prev.get('stage:SQL'), 'Leads that entered the SQL stage'));
            ins.kpis.add(new Kpi('convRate', 'SQL to conversion', 'percent', ratio(cur.get('converted'), cur.get('stage:SQL')), ratio(prev.get('converted'), prev.get('stage:SQL')), 'Conversions per SQL in the period'));
            ins.kpis.add(new Kpi('tasks', 'Follow-ups closed', 'number', cur.get('tasksClosed'), prev.get('tasksClosed'), 'Completed tasks on leads'));
            Kpi stalled = new Kpi('stalled', 'Stalled SQLs', 'number', stalledCount(view, scope, region), null, 'SQL or Opportunity leads ' + STALL_DAYS + '+ days in stage');
            stalled.compare = false;
            stalled.higherIsBetter = false;
            ins.kpis.add(stalled);
        } else {
            ins.kpis.add(new Kpi('newLeads', 'New leads', 'number', cur.get('newLeads'), prev.get('newLeads'), 'Leads created in the period'));
            ins.kpis.add(new Kpi('mqls', 'MQLs generated', 'number', cur.get('stage:MQL'), prev.get('stage:MQL'), 'Leads that entered the MQL stage'));
            ins.kpis.add(new Kpi('mqlToSql', 'MQL to SQL rate', 'percent', ratio(cur.get('stage:SQL'), cur.get('stage:MQL')), ratio(prev.get('stage:SQL'), prev.get('stage:MQL')), 'SQLs per MQL in the period'));
            ins.kpis.add(new Kpi('accepted', 'Sales-accepted', 'number', cur.get('accepted'), prev.get('accepted'), 'Leads a seller accepted'));
            ins.kpis.add(new Kpi('campaignPct', 'Campaign-attributed', 'percent', ratio(cur.get('campaignLeads'), cur.get('newLeads')), ratio(prev.get('campaignLeads'), prev.get('newLeads')), 'New leads with a primary campaign'));
            Kpi hrs = new Kpi('acceptHours', 'Hours to acceptance', 'hours', cur.get('acceptHours'), prev.get('acceptHours'), 'Average time for sales to accept');
            hrs.higherIsBetter = false;
            ins.kpis.add(hrs);
        }

        Decimal before = null;
        for (String st : STAGES) {
            Decimal c = cur.get('stage:' + st);
            ins.funnel.add(new FunnelStep(st, c, before == null ? null : ratio(c, before)));
            before = c;
        }
        ins.funnel.add(new FunnelStep('Converted', cur.get('converted'), ratio(cur.get('converted'), before)));

        buildTrend(ins, view, period, scope, region);
        buildBreakdowns(ins, view, s, nowDt, scope, region);
        return ins;
    }

    @AuraEnabled
    public static Detail getLeadDetail(Id leadId) {
        List<Lead> rows = queryLeads(leadId, 'Sales', 'Team');
        if (rows.isEmpty()) { throw new AuraHandledException('This lead is no longer open.'); }
        Lead l = rows[0];
        Detail d = new Detail();
        d.id = l.Id;
        d.name = l.Name;
        d.subtitle = subtitle(l);
        d.facts = 'Rating ' + valueOr(l.Rating, 'not set') + ' · ' + valueOr(l.LeadSource, 'No source')
            + ' · ' + valueOr(l.Service_Interest__c == null ? null : l.Service_Interest__c.replace(';', ', '), 'No service interest');
        d.nextStage = NEXT_STAGE.get(l.Status);
        d.salesOwner = ownerLabel(l);
        d.marketingOwner = l.Marketing_Owner__r == null ? 'Not set' : l.Marketing_Owner__r.Name;

        for (Lead_Stage_History__c h : [
            SELECT Stage__c, Stage_Entry_Date__c, Stage_Exit_Date__c, Is_Current_Stage__c
            FROM Lead_Stage_History__c WHERE Lead__c = :leadId ORDER BY Stage_Entry_Date__c ASC LIMIT 50
        ]) {
            Datetime fin = h.Stage_Exit_Date__c == null ? Datetime.now() : h.Stage_Exit_Date__c;
            Decimal days = h.Stage_Entry_Date__c == null ? 0
                : Decimal.valueOf(fin.getTime() - h.Stage_Entry_Date__c.getTime()).divide(86400000, 1);
            d.trail.add(new Row(h.Stage__c, days == 1 ? '1 day' : days + ' days', h.Is_Current_Stage__c, days));
        }

        List<String> keys = new List<String>();
        if (d.nextStage == 'Convert') { keys.addAll(GATES.get('Opportunity')); keys.add('bant'); }
        else if (GATES.containsKey(d.nextStage)) { keys.addAll(GATES.get(d.nextStage)); }
        if (l.Status == 'SQL') { keys.add('bant'); }
        for (String k : keys) {
            Boolean ok = (k == 'bant') ? bantComplete(l) : has(l, k);
            d.checks.add(new Row(LABELS.get(k), ok ? 'Done' : 'Missing', ok, null));
        }
        for (Task t : l.Tasks) {
            Boolean late = t.ActivityDate != null && t.ActivityDate < Date.today();
            String due = t.ActivityDate == null ? 'No due date'
                : late ? t.ActivityDate.daysBetween(Date.today()) + 'd overdue'
                : t.ActivityDate == Date.today() ? 'Due today'
                : 'Due in ' + Date.today().daysBetween(t.ActivityDate) + 'd';
            d.tasks.add(new Row(t.Subject, due, late, null));
        }
        return d;
    }

    // ---------- Actions ----------
    @AuraEnabled
    public static ActionResult convertLead(Id leadId) {
        try {
            LeadStatus conv = [SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true ORDER BY SortOrder LIMIT 1];
            Database.LeadConvert lc = new Database.LeadConvert();
            lc.setLeadId(leadId);
            lc.setConvertedStatus(conv.MasterLabel);
            Database.LeadConvertResult r = Database.convertLead(lc, false);
            if (r.isSuccess()) {
                return new ActionResult(true, 'Converted to an Account, Contact and Opportunity.', r.getOpportunityId() != null ? r.getOpportunityId() : r.getAccountId());
            }
            return new ActionResult(false, firstError(r.getErrors()), leadId);
        } catch (Exception e) {
            return new ActionResult(false, e.getMessage(), leadId);
        }
    }

    @AuraEnabled
    public static ActionResult takeOwnership(Id leadId) {
        Database.SaveResult r = Database.update(new Lead(Id = leadId, OwnerId = UserInfo.getUserId()), false);
        return r.isSuccess() ? new ActionResult(true, 'You now own this lead. Follow-up tasks have been created.', leadId)
                             : new ActionResult(false, firstError(r.getErrors()), leadId);
    }

    @AuraEnabled
    public static ActionResult completeTask(Id taskId) {
        Database.SaveResult r = Database.update(new Task(Id = taskId, Status = 'Completed'), false);
        return r.isSuccess() ? new ActionResult(true, 'Follow-up marked as done.', taskId)
                             : new ActionResult(false, firstError(r.getErrors()), taskId);
    }

    @AuraEnabled
    public static ActionResult logCheckIn(Id leadId) {
        Lead l = [SELECT Id, OwnerId FROM Lead WHERE Id = :leadId LIMIT 1];
        Id owner = String.valueOf(l.OwnerId).startsWith('005') ? l.OwnerId : UserInfo.getUserId();
        Task t = new Task(WhoId = leadId, OwnerId = owner, Subject = 'Check-in: keep the lead warm',
            ActivityDate = Date.today().addDays(2), Priority = 'Normal', Status = 'Not Started',
            Description = 'Created from the Lead Action Center: no activity for ' + COLD_DAYS + '+ days.');
        Database.SaveResult r = Database.insert(t, false);
        return r.isSuccess() ? new ActionResult(true, 'Check-in task created, due in 2 days.', t.Id)
                             : new ActionResult(false, firstError(r.getErrors()), leadId);
    }

    // ---------- Insight helpers ----------
    private static Map<String, Decimal> measure(Datetime s, Datetime e, String view, String scope, String region) {
        Map<String, Object> b = new Map<String, Object>{ 's' => s, 'e' => e, 'sd' => s.date(), 'ed' => e.date(), 'me' => UserInfo.getUserId() };
        String lf = leadFilter('', view, scope, region, b);
        String hf = leadFilter('Lead__r.', view, scope, region, b);
        Map<String, Decimal> m = new Map<String, Decimal>();

        m.put('newLeads', countOf('SELECT COUNT() FROM Lead WHERE CreatedDate >= :s AND CreatedDate < :e' + lf, b));
        m.put('campaignLeads', countOf('SELECT COUNT() FROM Lead WHERE CreatedDate >= :s AND CreatedDate < :e AND Primary_Campaign__c != null' + lf, b));

        for (String st : STAGES) { m.put('stage:' + st, 0); }
        for (AggregateResult ar : (List<AggregateResult>) q(
                'SELECT Stage__c st, COUNT_DISTINCT(Lead__c) n FROM Lead_Stage_History__c'
                + ' WHERE Stage_Entry_Date__c >= :s AND Stage_Entry_Date__c < :e' + hf + ' GROUP BY Stage__c', b)) {
            m.put('stage:' + String.valueOf(ar.get('st')), dec(ar.get('n')));
        }

        List<AggregateResult> conv = (List<AggregateResult>) q(
            'SELECT COUNT(Id) n, SUM(ConvertedOpportunity.Amount) amt FROM Lead'
            + ' WHERE IsConverted = true AND ConvertedDate >= :sd AND ConvertedDate <= :ed' + lf, b);
        m.put('converted', conv.isEmpty() ? 0 : dec(conv[0].get('n')));
        m.put('pipeline', conv.isEmpty() ? 0 : dec(conv[0].get('amt')));

        Decimal acc = 0;
        Decimal hrs = 0;
        Decimal hrsN = 0;
        for (Lead l : (List<Lead>) q(
                'SELECT Acceptance_Response_Hours__c FROM Lead WHERE Seller_Accepted__c = true'
                + ' AND Seller_Acceptance_Date__c >= :s AND Seller_Acceptance_Date__c < :e' + lf + ' LIMIT 2000', b)) {
            acc++;
            if (l.Acceptance_Response_Hours__c != null) { hrs += l.Acceptance_Response_Hours__c; hrsN++; }
        }
        m.put('accepted', acc);
        m.put('acceptHours', hrsN == 0 ? null : (hrs / hrsN).setScale(1));

        String tf = scope == 'Team' ? '' : ' AND OwnerId = :me';
        m.put('tasksClosed', countOf('SELECT COUNT() FROM Task WHERE IsClosed = true AND Who.Type = \'Lead\''
            + ' AND CompletedDateTime >= :s AND CompletedDateTime < :e' + tf, b));
        return m;
    }

    private static Decimal stalledCount(String view, String scope, String region) {
        Map<String, Object> b = new Map<String, Object>{ 'stall' => STALL_DAYS, 'late' => new List<String>{ 'SQL', 'Opportunity' } };
        String lf = leadFilter('', view, scope, region, b);
        return countOf('SELECT COUNT() FROM Lead WHERE IsConverted = false AND Status IN :late'
            + ' AND Days_in_Current_Stage__c >= :stall' + lf, b);
    }

    private static void buildTrend(Insights ins, String view, String period, String scope, String region) {
        Date today = Date.today();
        Date first;
        Date last;
        if (period == 'Week') { first = today.toStartOfWeek(); last = first.addDays(6); ins.trendTitle = 'This week, day by day'; }
        else if (period == 'Month') { first = today.toStartOfMonth(); last = first.addMonths(1).addDays(-1); ins.trendTitle = 'This month, day by day'; }
        else { first = today.addDays(-6); last = today; ins.trendTitle = 'Last 7 days'; }

        Map<String, Object> b = new Map<String, Object>{
            's' => atMidnight(first), 'e' => atMidnight(last.addDays(1)), 'sd' => first, 'ed' => last
        };
        String lf = leadFilter('', view, scope, region, b);
        String hf = leadFilter('Lead__r.', view, scope, region, b);
        Map<Date, Decimal> sa = new Map<Date, Decimal>();
        Map<Date, Decimal> sb = new Map<Date, Decimal>();

        if (view == 'Marketing') {
            ins.seriesA = 'New leads';
            ins.seriesB = 'MQLs';
            for (AggregateResult ar : (List<AggregateResult>) q(
                    'SELECT DAY_ONLY(convertTimezone(CreatedDate)) d, COUNT(Id) n FROM Lead'
                    + ' WHERE CreatedDate >= :s AND CreatedDate < :e' + lf + ' GROUP BY DAY_ONLY(convertTimezone(CreatedDate))', b)) {
                sa.put((Date) ar.get('d'), dec(ar.get('n')));
            }
            stageDaily('MQL', sb, b, hf);
        } else {
            ins.seriesA = 'SQLs reached';
            ins.seriesB = 'Converted';
            stageDaily('SQL', sa, b, hf);
            for (AggregateResult ar : (List<AggregateResult>) q(
                    'SELECT ConvertedDate d, COUNT(Id) n FROM Lead WHERE IsConverted = true'
                    + ' AND ConvertedDate >= :sd AND ConvertedDate <= :ed' + lf + ' GROUP BY ConvertedDate', b)) {
                sb.put((Date) ar.get('d'), dec(ar.get('n')));
            }
        }

        for (Date d = first; d <= last; d = d.addDays(1)) {
            Bucket k = new Bucket();
            Datetime dt = atMidnight(d);
            k.label = period == 'Month' ? String.valueOf(d.day()) : dt.format('EEE');
            k.day = dt.format('EEE, MMM d');
            k.a = sa.containsKey(d) ? sa.get(d) : 0;
            k.b = sb.containsKey(d) ? sb.get(d) : 0;
            k.current = d == today;
            k.future = d > today;
            ins.trend.add(k);
        }
    }

    private static void stageDaily(String stage, Map<Date, Decimal> target, Map<String, Object> b, String hf) {
        b.put('stage', stage);
        for (AggregateResult ar : (List<AggregateResult>) q(
                'SELECT DAY_ONLY(convertTimezone(Stage_Entry_Date__c)) d, COUNT_DISTINCT(Lead__c) n FROM Lead_Stage_History__c'
                + ' WHERE Stage__c = :stage AND Stage_Entry_Date__c >= :s AND Stage_Entry_Date__c < :e' + hf
                + ' GROUP BY DAY_ONLY(convertTimezone(Stage_Entry_Date__c))', b)) {
            target.put((Date) ar.get('d'), dec(ar.get('n')));
        }
    }

    private static void buildBreakdowns(Insights ins, String view, Datetime s, Datetime e, String scope, String region) {
        Map<String, Object> b = new Map<String, Object>{ 's' => s, 'e' => e, 'sd' => s.date(), 'ed' => e.date() };
        String lf = leadFilter('', view, scope, region, b);

        if (view == 'Marketing') {
            Breakdown src = new Breakdown();
            src.key = 'sources';
            src.title = 'Where new leads come from';
            src.subtitle = 'New leads by source, and how many reached MQL';
            src.valueFormat = 'number';
            src.secondaryLabel = 'reached MQL';
            src.secondaryIsShare = true;
            Breakdown camp = new Breakdown();
            camp.key = 'campaigns';
            camp.title = 'Top campaigns';
            camp.subtitle = 'New leads by primary campaign';
            camp.valueFormat = 'number';
            camp.secondaryLabel = 'reached MQL';
            camp.secondaryIsShare = true;
            Map<String, Slice> bySource = new Map<String, Slice>();
            Map<String, Slice> byCampaign = new Map<String, Slice>();
            for (Lead l : (List<Lead>) q(
                    'SELECT Original_Source_Category__c, LeadSource, Status, IsConverted, Primary_Campaign__r.Name FROM Lead'
                    + ' WHERE CreatedDate >= :s AND CreatedDate < :e' + lf + ' LIMIT 5000', b)) {
                Boolean mql = l.IsConverted || MQL_OR_LATER.contains(l.Status);
                String srcName = String.isNotBlank(l.Original_Source_Category__c) ? l.Original_Source_Category__c : valueOr(l.LeadSource, 'Unknown');
                tally(bySource, srcName, 1, mql ? 1 : 0);
                if (l.Primary_Campaign__r != null) { tally(byCampaign, l.Primary_Campaign__r.Name, 1, mql ? 1 : 0); }
            }
            src.rows = top(bySource);
            camp.rows = top(byCampaign);
            ins.breakdowns.add(src);
            ins.breakdowns.add(camp);
        } else {
            Breakdown who = new Breakdown();
            who.key = scope == 'Team' ? 'owners' : 'sources';
            who.title = scope == 'Team' ? 'Pipeline by seller' : 'Pipeline by source';
            who.subtitle = scope == 'Team' ? 'Opportunity value from leads each seller converted' : 'Opportunity value by original lead source';
            who.valueFormat = 'currency';
            who.secondaryLabel = 'converted';
            Breakdown svc = new Breakdown();
            svc.key = 'services';
            svc.title = 'Pipeline by service';
            svc.subtitle = 'Opportunity value by the lead\'s first service interest';
            svc.valueFormat = 'currency';
            svc.secondaryLabel = 'converted';
            Map<String, Slice> byWho = new Map<String, Slice>();
            Map<String, Slice> byService = new Map<String, Slice>();
            for (Lead l : (List<Lead>) q(
                    'SELECT Owner.Name, Original_Source_Category__c, LeadSource, Service_Interest__c, ConvertedOpportunity.Amount FROM Lead'
                    + ' WHERE IsConverted = true AND ConvertedDate >= :sd AND ConvertedDate <= :ed' + lf + ' LIMIT 5000', b)) {
                Decimal amt = (l.ConvertedOpportunity == null || l.ConvertedOpportunity.Amount == null) ? 0 : l.ConvertedOpportunity.Amount;
                String whoName = scope == 'Team'
                    ? (l.Owner == null ? 'Unknown' : l.Owner.Name)
                    : (String.isNotBlank(l.Original_Source_Category__c) ? l.Original_Source_Category__c : valueOr(l.LeadSource, 'Unknown'));
                tally(byWho, whoName, amt, 1);
                String service = String.isBlank(l.Service_Interest__c) ? 'Not set' : l.Service_Interest__c.split(';')[0];
                tally(byService, service, amt, 1);
            }
            who.rows = top(byWho);
            svc.rows = top(byService);
            ins.breakdowns.add(who);
            ins.breakdowns.add(svc);
        }
    }

    private static void tally(Map<String, Slice> m, String key, Decimal value, Decimal secondary) {
        if (!m.containsKey(key)) { m.put(key, new Slice(key)); }
        Slice sl = m.get(key);
        sl.value += value;
        sl.secondary += secondary;
    }

    private static List<Slice> top(Map<String, Slice> m) {
        List<Slice> all = m.values();
        all.sort();
        List<Slice> out = new List<Slice>();
        for (Integer i = 0; i < all.size() && i < 6; i++) { out.add(all[i]); }
        return out;
    }

    // Owner / marketing-owner and region filter, as a SOQL fragment with binds added to the map
    private static String leadFilter(String prefix, String view, String scope, String region, Map<String, Object> b) {
        List<String> parts = new List<String>();
        if (scope != 'Team') {
            b.put('me', UserInfo.getUserId());
            parts.add(prefix + (view == 'Marketing' ? 'Marketing_Owner__c' : 'OwnerId') + ' = :me');
        }
        if (region == 'US') {
            b.put('regionVals', new List<String>(US_VALUES));
            parts.add(prefix + 'Country IN :regionVals');
        } else if (region == 'UK') {
            b.put('regionVals', new List<String>(UK_VALUES));
            parts.add(prefix + 'Country IN :regionVals');
        }
        return parts.isEmpty() ? '' : ' AND ' + String.join(parts, ' AND ');
    }

    // Runs a dynamic query, passing only the binds the query uses
    private static List<SObject> q(String soql, Map<String, Object> b) {
        return Database.queryWithBinds(soql, usedBinds(soql, b), AccessLevel.SYSTEM_MODE);
    }
    private static Integer countOf(String soql, Map<String, Object> b) {
        return Database.countQueryWithBinds(soql, usedBinds(soql, b), AccessLevel.SYSTEM_MODE);
    }
    private static Map<String, Object> usedBinds(String soql, Map<String, Object> b) {
        Map<String, Object> out = new Map<String, Object>();
        for (String k : b.keySet()) {
            if (Pattern.compile(':' + k + '\\b').matcher(soql).find()) { out.put(k, b.get(k)); }
        }
        return out;
    }

    private static Decimal dec(Object o) {
        return o == null ? 0 : Decimal.valueOf(String.valueOf(o));
    }
    private static Decimal ratio(Decimal part, Decimal whole) {
        if (whole == null || whole == 0 || part == null) { return null; }
        return (part * 100 / whole).setScale(1);
    }
    private static Datetime atMidnight(Date d) {
        return Datetime.newInstance(d, Time.newInstance(0, 0, 0, 0));
    }
    private static String fmtDate(Date d) {
        return atMidnight(d).format('MMM d');
    }

    // ---------- Rules ----------
    @TestVisible
    private static LeadCard classify(Lead l) {
        LeadCard c = new LeadCard();
        c.id = l.Id;
        c.name = l.Name;
        c.subtitle = subtitle(l);
        c.status = l.Status;
        c.region = regionOf(l.Country);
        c.owner = ownerLabel(l);

        Task overdue = null;
        List<Task> openTasks = l.Tasks != null ? l.Tasks : new List<Task>();
        for (Task t : openTasks) {
            if (t.ActivityDate != null && t.ActivityDate < Date.today() && (overdue == null || t.ActivityDate < overdue.ActivityDate)) { overdue = t; }
        }
        Boolean isQueue = l.Owner != null && l.Owner.Type == 'Queue';
        Integer queueHours = isQueue ? Integer.valueOf((Datetime.now().getTime() - l.CreatedDate.getTime()) / 3600000) : 0;
        String next = NEXT_STAGE.get(l.Status);
        List<String> miss = missingFor(l, next == 'Convert' ? 'Opportunity' : next);
        if ((l.Status == 'SQL' || l.Status == 'Opportunity') && !bantComplete(l)) { miss.add('bant'); }
        Date lastTouch = l.LastActivityDate != null ? l.LastActivityDate : l.CreatedDate.date();
        Integer idle = lastTouch.daysBetween(Date.today());

        if ((l.Status == 'SQL' || l.Status == 'Opportunity') && miss.isEmpty() && missingFor(l, 'Opportunity').isEmpty()) {
            c.lane = 'ready';
            c.reason = l.Status == 'Opportunity' ? 'Meets every check for conversion' : 'BANT complete and ready for the Opportunity stage';
            c.actionLabel = 'Convert lead';
            c.actionType = 'convert';
            c.sortKey = l.Status == 'Opportunity' ? 0 : 1;
        } else if (overdue != null) {
            Integer late = overdue.ActivityDate.daysBetween(Date.today());
            c.lane = 'action';
            c.reason = overdue.Subject + ' is ' + late + (late == 1 ? ' day' : ' days') + ' overdue';
            c.actionLabel = overdue.Subject != null && overdue.Subject.startsWith('Review and Accept') ? 'Accept MQL' : 'Mark done';
            c.actionType = 'complete';
            c.taskId = overdue.Id;
            c.sortKey = -late;
        } else if (isQueue && queueHours > QUEUE_HOURS) {
            c.lane = 'action';
            c.reason = 'Unassigned in ' + l.Owner.Name + ' queue for ' + queueHours + ' hours';
            c.actionLabel = 'Take ownership';
            c.actionType = 'own';
            c.sortKey = -queueHours;
        } else if (!miss.isEmpty()) {
            c.lane = 'action';
            c.reason = next == 'Convert' ? 'Missing details for conversion' : 'Can\'t move to ' + next + ' yet';
            for (String k : miss) { c.missing.add(LABELS.get(k)); }
            c.actionLabel = 'Add ' + LABELS.get(miss[0]).toLowerCase();
            c.actionType = 'edit';
            c.sortKey = 100;
        } else if (idle >= COLD_DAYS) {
            c.lane = 'cold';
            c.reason = 'No activity for ' + idle + ' days';
            c.actionLabel = 'Send check-in';
            c.actionType = 'checkin';
            c.sortKey = -idle;
        } else {
            c.lane = 'ok';
        }
        return c;
    }

    // Open leads for the board. Mine: owner (Sales) or marketing owner (Marketing) is the signed-in user.
    // A single lead (details panel) is read without the owner filter; sharing still applies.
    private static List<Lead> queryLeads(Id onlyId, String view, String scope) {
        List<String> stages = STAGES;
        Id me = UserInfo.getUserId();
        String owner = (onlyId != null || scope == 'Team') ? ''
            : (view == 'Marketing' ? ' AND Marketing_Owner__c = :me' : ' AND OwnerId = :me');
        String filter = onlyId == null ? '' : ' AND Id = :onlyId';
        return Database.query(
            'SELECT Id, Name, FirstName, LastName, Title, Company, Status, Rating, LeadSource, Industry, Country, ' +
            'Email, Phone, AnnualRevenue, Service_Interest__c, Budget__c, Authority__c, Business_Need__c, ' +
            'Purchase_Timeline__c, Owner.Name, Owner.Type, Marketing_Owner__r.Name, CreatedDate, LastActivityDate, ' +
            '(SELECT Id, Subject, ActivityDate FROM Tasks WHERE IsClosed = false ORDER BY ActivityDate ASC NULLS LAST LIMIT 10) ' +
            'FROM Lead WHERE IsConverted = false AND Status IN :stages' + owner + filter +
            ' ORDER BY LastModifiedDate DESC LIMIT 400'
        );
    }

    private static List<String> missingFor(Lead l, String stage) {
        List<String> out = new List<String>();
        if (stage == null || !GATES.containsKey(stage)) { return out; }
        for (String k : GATES.get(stage)) { if (!has(l, k)) { out.add(k); } }
        return out;
    }

    private static Boolean has(Lead l, String k) {
        switch on k {
            when 'contact'  { return String.isNotBlank(l.Email) || String.isNotBlank(l.Phone); }
            when 'service'  { return String.isNotBlank(l.Service_Interest__c); }
            when 'source'   { return String.isNotBlank(l.LeadSource); }
            when 'industry' { return String.isNotBlank(l.Industry); }
            when 'first'    { return String.isNotBlank(l.FirstName); }
            when 'last'     { return String.isNotBlank(l.LastName); }
            when 'company'  { return String.isNotBlank(l.Company); }
            when 'title'    { return String.isNotBlank(l.Title); }
            when 'rating'   { return String.isNotBlank(l.Rating); }
            when 'revenue'  { return l.AnnualRevenue != null; }
            when else       { return true; }
        }
    }

    private static Boolean bantComplete(Lead l) {
        return String.isNotBlank(l.Budget__c) && String.isNotBlank(l.Authority__c)
            && String.isNotBlank(l.Business_Need__c) && String.isNotBlank(l.Purchase_Timeline__c);
    }

    @TestVisible
    private static String regionOf(String country) {
        String c = country == null ? '' : country.trim().toUpperCase();
        if (US_VALUES.contains(c)) { return 'US'; }
        if (UK_VALUES.contains(c)) { return 'UK'; }
        return 'Other';
    }

    private static String subtitle(Lead l) {
        return String.isBlank(l.Title) ? valueOr(l.Company, '') : l.Title + ', ' + valueOr(l.Company, '');
    }

    private static String ownerLabel(Lead l) {
        if (l.Owner == null) { return ''; }
        return l.Owner.Type == 'Queue' ? l.Owner.Name + ' queue' : l.Owner.Name;
    }

    private static String valueOr(String v, String fallback) { return String.isBlank(v) ? fallback : v; }

    private static String firstError(List<Database.Error> errs) {
        return (errs == null || errs.isEmpty()) ? 'Salesforce could not save this change.' : errs[0].getMessage();
    }
}