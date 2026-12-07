import { LightningElement, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import getBoard from '@salesforce/apex/ReleaseCommandCenterController.getBoard';

/*
 * One colour family only: statuses step along a single cyan ramp as work
 * progresses. The actual colours live in the CSS theme (--s-* variables),
 * so the look can be changed in one place. New is grey (not started),
 * finished items are light grey, and red is kept for merge conflicts only.
 * Every colour is shown next to its text label.
 */
const STATUS = {
    NEW: { label: 'New', color: 'var(--s-new)', order: 1 },
    IN_PROGRESS: { label: 'In Progress', color: 'var(--s-progress)', order: 2 },
    IN_REVIEW: { label: 'In Review', color: 'var(--s-review)', order: 3 },
    READY_TO_PROMOTE: { label: 'Ready to Promote', color: 'var(--s-ready)', order: 4 },
    PROMOTED: { label: 'Promoted', color: 'var(--s-promoted)', order: 5 },
    MERGE_CONFLICT: { label: 'Merge Conflict', color: 'var(--s-conflict)', order: 6, alert: true },
    COMBINED: { label: 'Combined', color: 'var(--s-done)', order: 7, done: true },
    NEVERED: { label: 'Not Promoted', color: 'var(--s-done)', order: 8, done: true },
    CLOSED: { label: 'Closed', color: 'var(--s-done)', order: 9, done: true }
};
const UNKNOWN = { label: 'Other', color: 'var(--s-done)', order: 99 };
const KPI_STATUSES = ['NEW', 'IN_PROGRESS', 'IN_REVIEW', 'READY_TO_PROMOTE', 'PROMOTED'];
const AUTO_REFRESH_MS = 60000;

const statusOf = (code) => STATUS[code] || UNKNOWN;
const isDone = (code) => statusOf(code).done === true;

function initials(name) {
    if (!name) {
        return '–';
    }
    const parts = name.trim().split(/\s+/);
    return ((parts[0] || '').charAt(0) + (parts.length > 1 ? parts[parts.length - 1].charAt(0) : '')).toUpperCase();
}

function timeAgo(value, now) {
    if (!value) {
        return '';
    }
    const then = new Date(value).getTime();
    const minutes = Math.max(0, Math.round((now - then) / 60000));
    if (minutes < 1) {
        return 'just now';
    }
    if (minutes < 60) {
        return `${minutes}m ago`;
    }
    const hours = Math.round(minutes / 60);
    if (hours < 24) {
        return `${hours}h ago`;
    }
    const days = Math.round(hours / 24);
    if (days < 30) {
        return `${days}d ago`;
    }
    return new Date(value).toLocaleDateString();
}

function percent(part, whole) {
    return whole ? Math.round((part / whole) * 100) : 0;
}

function reduceError(error) {
    if (!error) {
        return undefined;
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    return (error.body && error.body.message) || error.message || 'Unknown error';
}

/*
 * Work items live in the production org's Lifecycle Center. In a sandbox
 * (host like mydomain--name.sandbox.lightning.force.com) the production host
 * is mydomain.lightning.force.com; anywhere else the list opens in this org.
 */
const WORK_ITEM_LIST_PATH = '/lightning/o/WorkItem/list';

function lifecycleCenterUrl() {
    const host = (window.location && window.location.hostname) || '';
    const match = host.match(/^([a-z0-9-]+?)--[a-z0-9]+\.sandbox\.(?:lightning\.force\.com|my\.salesforce\.com)$/i);
    return match ? 'https://' + match[1] + '.lightning.force.com' + WORK_ITEM_LIST_PATH : WORK_ITEM_LIST_PATH;
}

const DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

function pad2(n) {
    return String(n).padStart(2, '0');
}

export default class ReleaseCommandCenter extends NavigationMixin(LightningElement) {
    // Live pulse clock shown in the Active work items tile
    clockTime = '--:--:--';
    clockDate = '';
    _clockTimer;

    board;
    error;
    wiredResult;
    searchTerm = '';
    selectedStatus = 'ALL';
    showClosed = false;
    refreshing = false;
    lastRefreshed;
    now = Date.now();
    tooltip;
    notice;

    _timer;
    _noticeTimer;

    @wire(getBoard)
    wiredBoard(result) {
        this.wiredResult = result;
        const { data, error } = result;
        if (data) {
            this.board = data;
            this.error = undefined;
            this.lastRefreshed = new Date();
            this.now = Date.now();
        } else if (error) {
            this.error = reduceError(error);
        }
    }

    connectedCallback() {
        this.startClock();
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._timer = setInterval(() => this.refresh(), AUTO_REFRESH_MS);
    }

    disconnectedCallback() {
        this.stopClock();
        clearInterval(this._timer);
        clearTimeout(this._noticeTimer);
    }

    refresh() {
        if (!this.wiredResult || this.refreshing) {
            return Promise.resolve();
        }
        this.refreshing = true;
        return refreshApex(this.wiredResult).finally(() => {
            this.refreshing = false;
            this.lastRefreshed = new Date();
            this.now = Date.now();
        });
    }

    // ---------------------------------------------------------------- state

    get isLoading() {
        return !this.board && !this.error;
    }

    get hasBoard() {
        return !!this.board && !this.board.message;
    }

    get errorMessage() {
        return this.error || (this.board && this.board.message);
    }

    get isSample() {
        return !!(this.board && this.board.isSample);
    }

    get projectName() {
        return (this.board && this.board.projectName) || 'Lifecycle Center';
    }

    get pipelineName() {
        return (this.board && this.board.pipelineName) || 'Pipeline';
    }

    get updatedLabel() {
        return this.lastRefreshed
            ? this.lastRefreshed.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
            : '—';
    }

    get refreshClass() {
        return this.refreshing ? 'icon-btn icon-btn--spin' : 'icon-btn';
    }

    get items() {
        return (this.board && this.board.items) || [];
    }

    get stages() {
        return (this.board && this.board.stages) || [];
    }

    get activeItems() {
        return this.items.filter((i) => !isDone(i.status));
    }

    // ---------------------------------------------------------------- KPIs

    get totalCount() {
        return this.items.length;
    }

    get activeCount() {
        return this.activeItems.length;
    }

    get closedCount() {
        return this.totalCount - this.activeCount;
    }

    countBy(status) {
        return this.items.filter((i) => i.status === status).length;
    }

    get kpiTiles() {
        const active = this.activeCount;
        return KPI_STATUSES.map((code) => {
            const s = statusOf(code);
            const count = this.countBy(code);
            return {
                key: code,
                label: s.label,
                count,
                meta: `${percent(count, active)}% of active`,
                meterStyle: `width:${percent(count, active)}%`,
                dotStyle: `--c:${s.color}`
            };
        });
    }

    get conflictCount() {
        return this.countBy('MERGE_CONFLICT');
    }

    get hasConflicts() {
        return this.conflictCount > 0;
    }

    get conflictLabel() {
        return this.conflictCount === 1
            ? '1 work item has a merge conflict'
            : `${this.conflictCount} work items have merge conflicts`;
    }

    // ---------------------------------------------------------------- status mix bar

    get mixSegments() {
        const active = this.activeItems;
        const total = active.length;
        const counts = {};
        active.forEach((i) => {
            counts[i.status] = (counts[i.status] || 0) + 1;
        });
        let cursor = 0;
        return Object.keys(counts)
            .sort((a, b) => statusOf(a).order - statusOf(b).order)
            .map((code) => {
                const s = statusOf(code);
                const count = counts[code];
                const share = total ? (count / total) * 100 : 0;
                const center = cursor + share / 2;
                cursor += share;
                return {
                    key: code,
                    label: this.labelFor(code),
                    count,
                    pct: `${percent(count, total)}%`,
                    center,
                    style: `flex-grow:${count};--c:${s.color}`,
                    dotStyle: `--c:${s.color}`,
                    aria: `${this.labelFor(code)}: ${count} of ${total} active work items`
                };
            });
    }

    get hasMix() {
        return this.mixSegments.length > 0;
    }

    get mixAria() {
        return this.mixSegments.map((s) => `${s.label} ${s.count}`).join(', ');
    }

    labelFor(code) {
        const fromData = this.items.find((i) => i.status === code && i.statusLabel);
        return STATUS[code] ? STATUS[code].label : (fromData && fromData.statusLabel) || code;
    }

    handleSegEnter(event) {
        const key = event.currentTarget.dataset.key;
        const seg = this.mixSegments.find((s) => s.key === key);
        if (seg) {
            const left = Math.min(92, Math.max(8, seg.center));
            this.tooltip = { ...seg, style: `left:${left}%` };
        }
    }

    handleSegLeave() {
        this.tooltip = undefined;
    }

    // ---------------------------------------------------------------- filters

    get filterChips() {
        const pool = this.showClosed ? this.items : this.activeItems;
        const chips = [
            {
                key: 'ALL',
                label: 'All',
                count: pool.length,
                color: 'var(--s-done)'
            }
        ];
        const present = new Set(pool.map((i) => i.status));
        Object.keys(STATUS)
            .filter((code) => present.has(code))
            .forEach((code) => {
                chips.push({
                    key: code,
                    label: STATUS[code].label,
                    count: pool.filter((i) => i.status === code).length,
                    color: STATUS[code].color
                });
            });
        return chips.map((c) => ({
            ...c,
            pressed: String(this.selectedStatus === c.key),
            cls: this.selectedStatus === c.key ? 'chip chip--on' : 'chip',
            dotStyle: `--c:${c.color}`
        }));
    }

    handleSearch(event) {
        this.searchTerm = event.target.value || '';
    }

    handleChip(event) {
        const key = event.currentTarget.dataset.key;
        this.selectedStatus = this.selectedStatus === key ? 'ALL' : key;
    }

    handleToggleClosed(event) {
        this.showClosed = event.target.checked;
        if (!this.showClosed && isDone(this.selectedStatus)) {
            this.selectedStatus = 'ALL';
        }
    }

    get visibleItems() {
        const term = this.searchTerm.trim().toLowerCase();
        return this.items.filter((i) => {
            if (!this.showClosed && isDone(i.status)) {
                return false;
            }
            if (this.selectedStatus !== 'ALL' && i.status !== this.selectedStatus) {
                return false;
            }
            if (!term) {
                return true;
            }
            return [i.key, i.subject, i.assignee, i.statusLabel]
                .filter(Boolean)
                .some((v) => v.toLowerCase().includes(term));
        });
    }

    get visibleCountLabel() {
        const n = this.visibleItems.length;
        return `${n} work item${n === 1 ? '' : 's'} shown`;
    }

    // ---------------------------------------------------------------- pipeline flow + board

    get flowNodes() {
        const pool = this.showClosed ? this.items : this.activeItems;
        const last = this.stages.length - 1;
        return this.stages.map((stage, index) => {
            const inStage = pool.filter((i) => i.stageId === stage.id);
            const share = percent(inStage.length, pool.length);
            const ready = inStage.filter((i) => i.status === 'READY_TO_PROMOTE').length;
            return {
                id: stage.id,
                name: stage.name,
                environmentName: stage.environmentName || (stage.isDevelopment ? 'Dev sandboxes' : ''),
                indexLabel: String(index + 1).padStart(2, '0'),
                count: inStage.length,
                shareLabel: ready ? `${share}% of work · ${ready} ready to promote` : `${share}% of work`,
                shareStyle: `width:${share}%`,
                hasNext: index < last,
                cls: stage.isDevelopment ? 'node node--dev' : index === last ? 'node node--final' : 'node'
            };
        });
    }

    get flowStyle() {
        return `--cols:${Math.max(1, this.stages.length)}`;
    }

    get boardStyle() {
        return `--cols:${Math.max(1, this.stages.length)}`;
    }

    get columns() {
        const visible = this.visibleItems;
        let cardIndex = 0;
        return this.stages.map((stage) => {
            const cards = visible
                .filter((i) => i.stageId === stage.id)
                .map((i) => {
                    const s = statusOf(i.status);
                    const label = i.statusLabel || s.label;
                    const card = {
                        id: i.id,
                        key: i.key,
                        subject: i.subject || '(no subject)',
                        statusLabel: STATUS[i.status] ? s.label : label,
                        assignee: i.assignee || 'Unassigned',
                        initials: initials(i.assignee),
                        ago: timeAgo(i.lastModified, this.now),
                        approved: i.approved === true,
                        isAlert: s.alert === true,
                        style: `--c:${s.color};--i:${Math.min(cardIndex, 24)}`,
                        cls: s.alert ? 'card card--alert' : 'card',
                        aria: `${i.key}: ${i.subject || ''}. Status ${label}. ${i.assignee || 'Unassigned'}.`
                    };
                    cardIndex += 1;
                    return card;
                });
            return {
                id: stage.id,
                name: stage.name,
                environmentName: stage.environmentName,
                count: cards.length,
                cards,
                isEmpty: cards.length === 0,
                cls: stage.isDevelopment ? 'column column--dev' : 'column'
            };
        });
    }

    // ---------------------------------------------------------------- actions

    handleRefresh() {
        this.refresh();
    }

    startClock() {
        this.tickClock();
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._clockTimer = setInterval(() => this.tickClock(), 1000);
    }

    stopClock() {
        if (this._clockTimer) {
            clearInterval(this._clockTimer);
            this._clockTimer = null;
        }
    }

    tickClock() {
        const now = new Date();
        this.clockTime = pad2(now.getHours()) + ':' + pad2(now.getMinutes()) + ':' + pad2(now.getSeconds());
        this.clockDate = DAYS[now.getDay()] + ', ' + now.getDate() + ' ' + MONTHS[now.getMonth()] + ' ' + now.getFullYear();
    }

    openLifecycleCenter() {
        // Opened directly (not via NavigationMixin) so it runs inside the click
        // gesture and the new browser tab is not blocked.
        window.open(lifecycleCenterUrl(), '_blank');
    }

    handleOpen(event) {
        // Sample cards have no record behind them: open the Lifecycle Center
        // work item list instead (production org when running in a sandbox).
        if (this.isSample) {
            this.openLifecycleCenter();
            return;
        }
        const recordId = event.currentTarget.dataset.id;
        if (this.isSample) {
            this.showNotice('Sample item. In Production, clicking a card opens the work item.');
            return;
        }
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId, objectApiName: 'WorkItem', actionName: 'view' }
        });
    }

    handleCardKey(event) {
        if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            this.handleOpen(event);
        }
    }

    showNotice(text) {
        this.notice = text;
        clearTimeout(this._noticeTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._noticeTimer = setTimeout(() => {
            this.notice = undefined;
        }, 3500);
    }
}