import assert from 'node:assert/strict';
import test from 'node:test';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';

const project = fileURLToPath(new URL('../', import.meta.url));
const require = createRequire(path.join(project, 'package.json'));
const ts = require('typescript');
function execute(file, loader = require) {
  const source = fs.readFileSync(path.join(project, file), 'utf8');
  const code = ts.transpileModule(source, { compilerOptions: { module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2022, esModuleInterop: true } }).outputText;
  const context = { exports: {}, require: loader, Date, Error, URL, URLSearchParams, Map, Set, TextEncoder, TextDecoder };
  vm.runInNewContext(code, context, { filename: file });
  return context.exports;
}
const { APIError } = execute('app/components/api.ts');
const historical = execute('app/phone/historical-text.ts');
const transport = execute('app/phone/read-transport.ts', name => name === '../components/api' ? { APIError } : name === './historical-text' ? historical : require(name));
const model = execute('app/phone/model.ts', name => name === './historical-text' ? historical : name === './read-transport' ? transport : require(name));
const auto = execute('app/phone/current-search-auto-apply.ts', name => name === './model' ? model : require(name));
const catalog = JSON.parse(fs.readFileSync(path.join(project, 'app/i18n/messages.ar.json'), 'utf8'));
const i18n = execute('app/i18n/core.ts', name => name === './messages.ar.json' ? catalog : require(name));
const stamp = '2026-12-02T12:00:00.000Z';
const source = { id: 'lever:global:synthetic', name: 'Synthetic board', provider: 'lever',
  boardUrl: 'https://jobs.lever.co/synthetic', status: 'fresh', checkedAt: stamp,
  availableCount: 47, matchedCount: 47, limited: false, error: null };
const filters = { query: 'Software', location: 'Riyadh', remoteOnly: false, sources: [source.boardUrl] };
const job = index => ({ id: `synthetic-${index}`, title: `Synthetic role ${index}`, company: 'Synthetic employer',
  url: `https://jobs.lever.co/synthetic/${index}`, location: 'Riyadh', country: 'SA', remote: false,
  summary: 'Test only', checkedAt: stamp, stale: false, sourceName: source.name, autoApplySupported: true });
const page = (jobs, cursor, total = 47) => ({ ok: true, version: 1, generatedAt: stamp, status: 'complete',
  jobs, sources: [{ ...source, matchedCount: total }], nextCursor: cursor, totalMatches: total, limited: false, notice: 'Synthetic search' });
const emptyWorkspace = () => ({ jobs: [], recoverablePlans: [], attempts: [],
  workspaceUsage: { jobs: 0, plans: 0, attempts: 0, remainingServiceAttempts: 10000 } });

test('freezes every cursor page before splitting 47 eligible jobs into 20/20/7 exact reviews', async () => {
  const calls = [], first = page(Array.from({ length: 20 }, (_, i) => job(i)), 'page-2');
  const frozen = await auto.freezeCurrentSearch(first, filters, async cursor => {
    calls.push(cursor);
    return cursor === 'page-2' ? page(Array.from({ length: 20 }, (_, i) => job(i + 20)), 'page-3')
      : page(Array.from({ length: 7 }, (_, i) => job(i + 40)), null);
  });
  assert.deepEqual(calls, ['page-2', 'page-3']);
  assert.equal(frozen.jobs.length, 47);
  const selection = auto.selectCurrentSearchJobs(frozen, [], emptyWorkspace());
  assert.equal(selection.eligible.length, 47);
  assert.equal(selection.dispositions.length, 47);
  assert.deepEqual(Array.from(auto.currentSearchChunks(selection.eligible), chunk => chunk.length), [20, 20, 7]);
  const capacity = auto.currentSearchCapacity(selection.eligible, emptyWorkspace());
  assert.equal(capacity.enough, true);
  assert.equal(capacity.requiredPlans, 3);
  const saves = [], reviews = [], prepared = await auto.prepareCurrentSearchChunks(selection.eligible, {
    assertCurrent() {},
    async saveJob(candidate) { saves.push(candidate.id); return { ...candidate, country: 'SA', remoteId: `remote-${candidate.id}` }; },
    async prepareChunk(chunk) {
      assert.equal(saves.length, 47, 'every candidate is resolved before the first plan');
      reviews.push(chunk.map(item => item.remoteId));
      return { id: `review-${reviews.length}`, items: chunk };
    },
  });
  assert.deepEqual(reviews.map(chunk => chunk.length), [20, 20, 7]);
  assert.equal(prepared.plans.length, 3);
});

test('checks all pages when no employer is configured and never prepares a result', async () => {
  let fetched = 0;
  const unsupported = index => ({ ...job(index), autoApplySupported: undefined });
  const frozen = await auto.freezeCurrentSearch(page([unsupported(0)], 'second', 2), filters, async () => {
    fetched++;
    return page([unsupported(1)], null, 2);
  });
  const selected = auto.selectCurrentSearchJobs(frozen, [], emptyWorkspace());
  assert.equal(fetched, 1);
  assert.equal(selected.eligible.length, 0);
  assert.equal(selected.unavailable, 2);
  assert.deepEqual(Array.from(selected.dispositions, item => item.kind), ['unavailable', 'unavailable']);
});

test('changed cursor snapshot aborts before a review can be prepared', async () => {
  const first = page([job(0)], 'second', 2);
  await assert.rejects(auto.freezeCurrentSearch(first, filters, async () =>
    ({ ...page([job(1)], null, 2), sources: [{ ...source, checkedAt: '2026-12-02T12:01:00.000Z', matchedCount: 2 }] })), /changed/);
});

test('only raw repeated links are counted as duplicates', async () => {
  const duplicate = { ...job(2), url: job(0).url };
  const frozen = await auto.freezeCurrentSearch(page([job(0), job(1)], 'second', 3), filters,
    async () => page([duplicate], null, 3), () => {}, () => {}, page([job(0), job(1)], null, 3));
  assert.equal(frozen.jobs.length, 2);
  assert.equal(frozen.duplicateResults, 1);
});

test('a contradictory duplicate stays manual in either page order', async () => {
  const original = job(1);
  for (const conflicting of [{ stale: true }, { autoApplySupported: false }, { title: 'Another role' }]) {
    const duplicate = { ...original, id: 'other-board-id', ...conflicting };
    for (const [first, last] of [[original, duplicate], [duplicate, original]]) {
      const snapshot = await auto.freezeCurrentSearch(page([first], 'next', 2), filters, async () => page([last], null, 2));
      const selection = auto.selectCurrentSearchJobs(snapshot, [], emptyWorkspace());
      assert.equal(selection.eligible.length, 0);
      assert.equal(selection.stale + selection.unavailable, 1);
      assert.equal(snapshot.duplicateResults, 1);
    }
  }
});

test('the same URL cannot replace the opening or details shown before review', async () => {
  const shown = page([job(1)], null, 1);
  for (const replacement of [{ id: 'replacement' }, { company: 'Different employer' }]) {
    await assert.rejects(auto.freezeCurrentSearch(page([{ ...job(1), ...replacement }], null, 1),
      filters, async () => assert.fail('unexpected cursor'), () => {}, () => {}, shown), /changed|could not be completed/);
  }
});

test('a truncated cursor chain never turns an unobserved row into a duplicate', async () => {
  await assert.rejects(auto.freezeCurrentSearch(page([job(0), job(1)], null, 3), filters,
    async () => assert.fail('No cursor was returned')), /could not be completed safely/);
});

test('a changed displayed search cannot be silently replaced by a new first page', async () => {
  const shown = page([job(0)], null, 1);
  await assert.rejects(auto.freezeCurrentSearch(page([job(1)], null, 1), filters,
    async () => assert.fail('No cursor was returned'), () => {}, () => {}, shown), /could not be completed safely/);
});

test('dispositions separate stale, manual, uncertain, active and expired reviews', () => {
  const jobs = [job(0), { ...job(1), stale: true, autoApplySupported: false },
    { ...job(2), autoApplySupported: false }, job(3), job(4), job(5)];
  const frozen = { filters, generatedAt: stamp, status: 'partial', limited: false, totalMatches: 6,
    sources: [source], jobs, duplicateResults: 0 };
  const workspace = { ...emptyWorkspace(), recoverablePlans: [
    { id: 'active', stopped: false, expiresAt: '2026-12-03T00:00:00.000Z' },
    { id: 'expired', stopped: false, expiresAt: '2026-12-01T00:00:00.000Z' },
  ], attempts: [
    { url: job(3).url, state: 'uncertain', planId: 'active' },
    { url: job(4).url, state: 'ready', planId: 'active' },
    { url: job(5).url, state: 'ready', planId: 'expired' },
  ] };
  const selected = auto.selectCurrentSearchJobs(frozen, [], workspace, Date.parse(stamp));
  assert.deepEqual(Array.from(selected.dispositions, item => item.kind),
    ['eligible', 'stale', 'unavailable', 'uncertain', 'tracked', 'expired']);
  assert.equal(selected.eligible.length, 2);
  assert.equal(selected.uncertain, 1);
  assert.equal(selected.expiredReviews, 1);
});

test('a ready item outside the capped review list cannot enter a second review', async () => {
  const frozen = await auto.freezeCurrentSearch(page([job(3)], null, 1), filters, async () => assert.fail('unexpected cursor'));
  const workspace = { ...emptyWorkspace(), activePlanIds: [], attempts: [{ url: job(3).url, state: 'ready', planId: 'hidden' }],
    recoverablePlans: Array.from({ length: 20 }, (_, i) => ({ id: 'visible-' + i, stopped: false, expiresAt: '2026-12-03T00:00:00.000Z' })) };
  assert.equal(auto.selectCurrentSearchJobs(frozen, [], workspace, Date.parse(stamp)).alreadyTracked, 1);
  workspace.recoverablePlans = [];
  workspace.activePlanIds = ['hidden'];
  assert.equal(auto.selectCurrentSearchJobs(frozen, [], workspace, Date.parse(stamp)).eligible.length, 0);
});

test('disabled live integration makes a flagged posting manual until capability returns', () => {
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 1, sources: [source], jobs: [job(0)], duplicateResults: 0 };
  const selected = auto.selectCurrentSearchJobs(frozen, [], { ...emptyWorkspace(), capabilities: { liveEnabled: false } });
  assert.equal(selected.eligible.length, 0);
  assert.equal(selected.unavailable, 1);
  assert.equal(selected.dispositions[0].kind, 'unavailable');
});

test('capacity blocks the whole eligible set instead of silently taking the first twenty', () => {
  const eligible = Array.from({ length: 47 }, (_, i) => job(i));
  const workspace = { ...emptyWorkspace(), jobs: Array.from({ length: 180 }, (_, i) => ({ url: job(i + 100).url })),
    recoverablePlans: Array.from({ length: 98 }, (_, i) => ({ id: String(i) })),
    attempts: Array.from({ length: 480 }, (_, i) => ({ id: String(i) })),
    workspaceUsage: { jobs: 180, plans: 98, attempts: 480, remainingServiceAttempts: 1000 } };
  const capacity = auto.currentSearchCapacity(eligible, workspace);
  assert.equal(capacity.enough, false);
  assert.equal(capacity.requiredJobs, 47);
  assert.equal(capacity.availableJobs, 20);
  assert.equal(capacity.requiredPlans, 3);
  assert.equal(capacity.availablePlans, 2);
  assert.equal(capacity.requiredAttempts, 47);
  assert.equal(capacity.availableAttempts, 20);
  assert.equal(capacity.availableServiceAttempts, 1000);
});

test('capacity uses total authenticated counts and service headroom, never recoverable lists', () => {
  const eligible = [job(0), job(1)];
  const hiddenPlans = { ...emptyWorkspace(), workspaceUsage: { jobs: 0, plans: 100, attempts: 0, remainingServiceAttempts: 10000 } };
  assert.equal(auto.currentSearchCapacity(eligible, hiddenPlans).availablePlans, 0);
  assert.equal(auto.currentSearchCapacity(eligible, hiddenPlans).enough, false);
  const serviceFull = { ...emptyWorkspace(), workspaceUsage: { jobs: 0, plans: 0, attempts: 0, remainingServiceAttempts: 1 } };
  assert.equal(auto.currentSearchCapacity(eligible, serviceFull).availableServiceAttempts, 1);
  assert.equal(auto.currentSearchCapacity(eligible, serviceFull).enough, false);
  assert.equal(auto.currentSearchCapacity(eligible, { ...emptyWorkspace(), workspaceUsage: undefined }), null);
  assert.equal(auto.currentSearchCapacity(eligible, { ...emptyWorkspace(), workspaceUsage: { jobs: 0, plans: 0, attempts: 0 } }), null);
  assert.equal(auto.currentSearchCapacity(eligible, { ...emptyWorkspace(), jobs: [{ url: job(3).url }] }), null);
  assert.equal(model.workspaceUsageSchema.safeParse({ jobs: 0, plans: 1, attempts: 0, remainingServiceAttempts: 0 }).success, true);
  assert.equal(model.workspaceUsageSchema.safeParse({ jobs: 0, plans: 1, attempts: 0 }).success, false);
});

const phoneSource = fs.readFileSync(path.join(project, 'app/phone/PhoneApp.tsx'), 'utf8');
const phoneTree = ts.createSourceFile('PhoneApp.tsx', phoneSource, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
const phoneComponent = phoneTree.statements.find(node => ts.isFunctionDeclaration(node) && node.name?.text === 'PhoneApp');
assert(phoneComponent?.body);
const captureHandler = phoneComponent.body.statements.filter(ts.isVariableStatement)
  .flatMap(node => node.declarationList.declarations).find(node => node.name.getText(phoneTree) === 'captureCurrentSearch')?.initializer;
assert(captureHandler, 'The production all-page capture handler must exist');
const captureCode = ts.transpileModule(`globalThis.captureCurrentSearch=${captureHandler.getText(phoneTree)};`,
  { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } }).outputText;
const prepareHandler = phoneComponent.body.statements.filter(ts.isVariableStatement)
  .flatMap(node => node.declarationList.declarations).find(node => node.name.getText(phoneTree) === 'prepareAutoSearch')?.initializer;
assert(prepareHandler, 'The production current-search preflight handler must exist');
const prepareCode = ts.transpileModule(`globalThis.prepareAutoSearch=${prepareHandler.getText(phoneTree)};`,
  { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } }).outputText;

test('actual preparation handler makes no mutation when total capacity is missing or full', async () => {
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 2, sources: [source], jobs: [job(0), job(1)], duplicateResults: 0 };
  const selected = auto.selectCurrentSearchJobs(frozen, [], emptyWorkspace());
  for (const usage of [undefined,
    { jobs: 0, plans: 100, attempts: 0, remainingServiceAttempts: 10000 },
    { jobs: 0, plans: 0, attempts: 0, remainingServiceAttempts: 1 }]) {
    const workspace = { ...emptyWorkspace(), accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace', workspaceUsage: usage };
    const capture = { id: 'capture', scope: 'synthetic-scope', accountId: 'synthetic-owner',
      workspaceId: 'synthetic-workspace', phase: 'captured', frozen, selection: selected };
    let mutations = 0;
    const context = { run: async (_label, action) => action(1), autoSearchRef: { current: capture },
      local: () => ({ scope: 'synthetic-scope', records: [] }), online: () => workspace,
      account: { id: 'synthetic-owner' }, workspaceRef: { current: workspace },
      assertCurrent() {}, same: (left, right) => JSON.stringify(left) === JSON.stringify(right),
      selectCurrentSearchJobs: auto.selectCurrentSearchJobs, currentSearchCapacity: auto.currentSearchCapacity,
      async phoneAPI() { mutations++; throw Error('No request is allowed before preflight'); },
      editAutoSearch() { mutations++; },
    };
    vm.createContext(context); vm.runInContext(prepareCode, context);
    await assert.rejects(context.prepareAutoSearch(), usage ? /exceeds the workspace review capacity/ : /capacity could not be verified/);
    assert.equal(mutations, 0);
  }
});

test('actual capture handler completes 2,000 jobs across 40 pages after one rate-limit retry', async () => {
  const sources = Array.from({ length: 4 }, (_, index) => ({ ...source, id: `lever:global:synthetic-${index}`,
    boardUrl: `https://jobs.lever.co/synthetic-${index}`, availableCount: 500, matchedCount: 500 }));
  const largePage = index => ({ ...page(Array.from({ length: 50 }, (_, offset) => job(index * 50 + offset)),
    index < 39 ? `page-${index + 2}` : null, 2000), sources });
  const calls = [], waits = [], destinations = [];
  let captured = null, progress = null, rateLimited = false;
  const context = { rightsScope: false, run: async (_label, action) => action(1),
    local: () => ({ scope: 'synthetic-scope', records: [] }), searchPage: { ...largePage(1),
      jobs: [...largePage(0).jobs, ...largePage(1).jobs] }, searchedFilters: filters,
    restored: false, searchAbort: { current: null }, AbortController,
    setAutoCaptureProgress(next) { progress = typeof next === 'function' ? next(progress) : next; },
    assertCurrent() {}, freezeCurrentSearch: auto.freezeCurrentSearch, discoveryPageSchema: model.discoveryPageSchema,
    discoveryPath: model.discoveryPath, selectCurrentSearchJobs: auto.selectCurrentSearchJobs,
    async waitForSearchBudget(delay) { waits.push(delay); },
    async phoneAPI(route) {
      const cursor = new URL(route, 'https://career-finder.invalid').searchParams.get('cursor');
      const index = cursor ? Number(cursor.slice('page-'.length)) - 1 : 0;
      calls.push(index);
      if (index === 20 && !rateLimited) { rateLimited = true; throw new APIError('Wait briefly', 429); }
      return largePage(index);
    },
    APIError, account: null, workspaceRef: { current: null }, crypto: { randomUUID: () => 'capture-2000' },
    setAutoDispositionsOpen() {}, setAutoOpenReviews() {},
    setAutoSearch(value) { captured = value; }, setPlan() {}, setReviewAccepted() {},
    navigate(value) { destinations.push(value); }, setNotice() {},
  };
  vm.createContext(context); vm.runInContext(captureCode, context);
  await context.captureCurrentSearch();
  assert.equal(captured.frozen.jobs.length, 2000);
  assert.equal(captured.selection.dispositions.length, 2000);
  assert.equal(captured.selection.eligible.length, 2000);
  assert.equal(new Set(calls).size, 40);
  assert.equal(calls.length, 41);
  assert.equal(waits.filter(delay => delay === 3500).length, 39);
  assert.equal(waits.filter(delay => delay === 65000).length, 1);
  assert.deepEqual(destinations, ['apply']);
  assert.equal(progress, null);
  assert.equal(auto.currentSearchCapacity(captured.selection.eligible, emptyWorkspace()).enough, false);
});
let autoPanel;
function findAutoPanel(node) {
  if (ts.isJsxExpression(node) && node.expression?.getText(phoneTree).startsWith('autoSearch && autoSearch.scope === snapshot?.scope')) autoPanel = node.expression;
  ts.forEachChild(node, findAutoPanel);
}
findAutoPanel(phoneTree);
assert(autoPanel, 'The production current-search review must be visible on Apply');
const panelCode = ts.transpileModule(`globalThis.renderAutoPanel=()=>(${autoPanel.getText(phoneTree)});`,
  { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022, jsx: ts.JsxEmit.React } }).outputText;
const componentSource = fs.readFileSync(path.join(project, 'app/phone/components.tsx'), 'utf8');
const componentTree = ts.createSourceFile('components.tsx', componentSource, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
const requirement = componentTree.statements.find(node => ts.isFunctionDeclaration(node) && node.name?.text === 'presentEmployerRequirement');
assert(requirement, 'Expected the production requirement presenter');
const requirementCode = ts.transpileModule(`${requirement.getText(componentTree).replace(/^export /, '')}\nglobalThis.present = presentEmployerRequirement;`,
  { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } }).outputText;
const requirementContext = {};
vm.createContext(requirementContext); vm.runInContext(requirementCode, requirementContext);
function renderPanel(capture, language, workspace = null, planItems = new Map()) {
  const t = (key, values) => i18n.translate(key, language, values);
  const context = { rightsScope: true, React, t, language, formatNumber: i18n.formatNumber, presentEmployerRequirement: requirementContext.present,
    displayTime: value => i18n.formatDateTime(value, language),
    autoSearch: capture, autoPlanItems: planItems, autoReadyCount: 0,
    autoDispositionsOpen: true, autoOpenReviews: [], setAutoDispositionsOpen() {}, setAutoOpenReviews() {},
    autoCapacity: workspace && auto.currentSearchCapacity(capture.selection.eligible, workspace),
    snapshot: { scope: capture.scope, profileDirty: false }, account: workspace?.accountId ? { id: workspace.accountId } : null, workspace,
    busy: '', cannotSave: false, safetyError: '', formChanged: false,
    profileEssentials: () => ({ name: true, email: true, cv: true }),
    jobIdentity: model.jobIdentity, ReviewDetails: () => null,
    setAutoSearch() {}, navigate() {}, prepareAutoSearch() {}, editAutoSearch() {}, approveAutoSearch() {},
  };
  vm.createContext(context); vm.runInContext(panelCode, context);
  return renderToStaticMarkup(context.renderAutoPanel());
}
const approval = phoneComponent.body.statements.filter(ts.isVariableStatement)
  .flatMap(node => node.declarationList.declarations).find(node => node.name.getText(phoneTree) === 'approveAutoSearch')?.initializer;
assert(approval, 'The production current-search approval handler must exist');
const approvalCode = ts.transpileModule(`globalThis.approveAutoSearch=${approval.getText(phoneTree)};`,
  { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } }).outputText;
function approvalHarness({ confirmed = ['plan-a', 'plan-b'], changedDigest = false, firstReason = 'complete', stopBeforeSubmit = false } = {}) {
  const plans = ['plan-a', 'plan-b'].map((id, index) => ({ id, digest: `digest-${index}`,
    profileRevision: 1, items: [{ state: 'ready' }] }));
  const capture = { id: 'frozen-search', scope: 'synthetic-scope', accountId: 'synthetic-owner',
    workspaceId: 'synthetic-workspace', phase: 'prepared', plans, confirmedPlanIds: confirmed };
  const workspace = { accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace', capabilities: { liveEnabled: true },
    profile: { revision: 1 }, jobs: [], recoverablePlans: plans.map(plan => ({ ...plan })), attempts: [] };
  if (changedDigest) workspace.recoverablePlans[1].digest = 'changed';
  const posts = [], stops = [], context = { autoSearchRef: { current: capture }, stopRequestedRef: { current: false },
    account: { id: 'synthetic-owner' }, formChanged: false, document: { visibilityState: 'visible' },
    local: () => ({ scope: 'synthetic-scope', profileDirty: false, jobs: [], records: [] }), online: () => workspace,
    run: async (_label, action) => action(5), assertCurrent() {}, checkReview() {},
    setStopRequested() {}, setAutoSending() {}, setBatchPlanId() {}, setNotice() {},
    editAutoSearch(_id, transform) { context.autoSearchRef.current = transform(context.autoSearchRef.current); },
    async beginBatch() { if (stopBeforeSubmit) context.stopRequestedRef.current = true; return {}; }, async finishBatch() {},
    async holdStop() {}, async confirmStopped() {}, workspaceFromResponse: value => value, async putWorkspace() {},
    async phoneAPI(route, options) {
      if (route === '/api/phone/stop') { stops.push(options.body.planId); return {}; }
      if (route === '/api/phone/workspace') return workspace;
      assert.equal(route, '/api/phone/submit'); posts.push(options.body); return {};
    },
    async acceptPlanResult() { return workspace; },
    async runApprovedBatch() { return { reason: posts.length === 1 ? firstReason : 'complete' }; },
  };
  vm.createContext(context); vm.runInContext(approvalCode, context);
  return { approve: context.approveAutoSearch, posts, stops };
}

test('actual approval handler requires consent for every exact digest before the first submit', async () => {
  const missing = approvalHarness({ confirmed: ['plan-a'] });
  await assert.rejects(missing.approve(), /every exact current-search review/);
  assert.equal(missing.posts.length, 0);
  const changed = approvalHarness({ changedDigest: true });
  await assert.rejects(changed.approve(), /prepared review changed/);
  assert.equal(changed.posts.length, 0);
});

test('actual approval handler submits only reviewed plans and pauses before the next plan', async () => {
  const all = approvalHarness(); await all.approve();
  assert.deepEqual(Array.from(all.posts, post => [post.planId, post.digest, post.approved, post.reviewSchema]),
    [['plan-a', 'digest-0', true, 3], ['plan-b', 'digest-1', true, 3]]);
  const paused = approvalHarness({ firstReason: 'paused' }); await paused.approve();
  assert.deepEqual(Array.from(paused.posts, post => post.planId), ['plan-a']);
});

test('Stop before the first submit sends no application and stops both prepared reviews', async () => {
  const stopped = approvalHarness({ stopBeforeSubmit: true }); await stopped.approve();
  assert.equal(stopped.posts.length, 0);
  assert.deepEqual(stopped.stops, ['plan-a', 'plan-b']);
});

test('actual review UI reports all zero-support dispositions in English and Arabic without a submit action', async () => {
  const frozen = await auto.freezeCurrentSearch(page([{ ...job(0), autoApplySupported: false }, { ...job(1), autoApplySupported: false }], null, 2), filters,
    async () => assert.fail('No further page'));
  const selection = auto.selectCurrentSearchJobs(frozen, [], null);
  const capture = { id: 'synthetic', scope: 'guest', accountId: null, workspaceId: null,
    frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'captured' };
  for (const language of ['en', 'ar']) {
    const html = renderPanel(capture, language);
    assert.match(html, /Synthetic role 0/);
    assert.match(html, /Synthetic role 1/);
    assert.match(html, new RegExp(i18n.translate('No current result can be sent automatically. Open the original job results to apply on employer sites or save jobs for your records.', language).slice(0, 20)));
    assert(!html.includes(i18n.translate('Approve and submit these exact reviews', language)));
  }
});

test('current-search summary renders a blocked requirement in both languages without changing selection', () => {
  const reason = 'This employer requires: consentMarketing. Review those fields before submitting.';
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 1, sources: [source], jobs: [job(0)], duplicateResults: 0 };
  const selection = auto.selectCurrentSearchJobs(frozen, [], emptyWorkspace());
  const capture = { id: 'synthetic', scope: 'guest', accountId: null, workspaceId: null,
    frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'prepared' };
  const planItems = new Map([[model.jobIdentity(job(0).url), { state: 'blocked', reason }]]);
  for (const language of ['en', 'ar']) {
    const t = key => i18n.translate(key, language);
    const html = renderPanel(capture, language, null, planItems);
    const note = html.match(/<small>(.*?)<\/small>/)?.[1] ?? '';
    assert(note.includes(t('Future contact permission')));
    assert(!note.includes('consentMarketing'));
    assert(html.includes(t('Blocked by exact employer review')));
    if (language === 'ar') assert.match(note, /[\u0600-\u06ff]/u);
  }
  assert.equal(planItems.get(model.jobIdentity(job(0).url)).reason, reason);
  assert.deepEqual(Array.from(selection.eligible, item => item.url), [job(0).url]);
});

test('actual review UI offers original employer links when live support is disabled despite a flagged posting', () => {
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 1, sources: [source], jobs: [job(0)], duplicateResults: 0 };
  const workspace = { ...emptyWorkspace(), accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace',
    capabilities: { liveEnabled: false } };
  const selection = auto.selectCurrentSearchJobs(frozen, [], workspace);
  const capture = { id: 'synthetic', scope: 'synthetic-scope', accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace',
    frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'captured' };
  const html = renderPanel(capture, 'en', workspace);
  assert.match(html, /No current result can be sent automatically/);
  assert.match(html, /https:\/\/jobs\.lever\.co\/synthetic\/0/);
  assert.match(html, /Employer-site application required/);
  assert(!html.includes('Prepare every eligible result for review'));
});

test('actual review UI explains full capacity failure before offering approval', () => {
  const jobs = Array.from({ length: 47 }, (_, i) => job(i));
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 47, sources: [source], jobs, duplicateResults: 0 };
  const selection = auto.selectCurrentSearchJobs(frozen, [], emptyWorkspace());
  const capture = { id: 'synthetic', scope: 'guest', accountId: null, workspaceId: null,
    frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'captured' };
  const workspace = { ...emptyWorkspace(), accountId: null, workspaceId: null,
    jobs: Array.from({ length: 200 }, (_, i) => ({ url: job(i + 100).url })),
    workspaceUsage: { jobs: 200, plans: 0, attempts: 0, remainingServiceAttempts: 10000 },
    capabilities: { liveEnabled: true } };
  const html = renderPanel(capture, 'en', workspace);
  assert.match(html, /47/);
  assert.match(html, /New online job slots needed \/ available/);
  assert(!html.includes('Prepare every eligible result for review'));
  assert(!html.includes('Approve and submit these exact reviews'));
});

test('actual review UI blocks preparation when authenticated usage is unavailable', () => {
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 1, sources: [source], jobs: [job(0)], duplicateResults: 0 };
  const selection = auto.selectCurrentSearchJobs(frozen, [], emptyWorkspace());
  const capture = { id: 'synthetic', scope: 'synthetic-scope', accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace',
    frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'captured' };
  const workspace = { ...emptyWorkspace(), accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace',
    workspaceUsage: undefined, capabilities: { liveEnabled: true }, confirmedEmail: 'synthetic@example.test',
    profile: { email: 'synthetic@example.test' } };
  for (const language of ['en', 'ar']) {
    const html = renderPanel(capture, language, workspace);
    assert(html.includes(i18n.translate('Workspace capacity could not be verified. Refresh online records before preparing reviews; no applications were sent.', language)));
    assert(!html.includes(i18n.translate('Prepare every eligible result for review', language)));
  }
});

test('current-search capacity display keeps two of three supported results while preparation stays gated', () => {
  const supported = [job(0), job(1)];
  const manual = { ...job(2), autoApplySupported: false };
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 3, sources: [source], jobs: [...supported, manual], duplicateResults: 0 };
  const fitting = { jobs: 0, plans: 0, attempts: 0, remainingServiceAttempts: 100 };
  const states = [
    { name: 'inactive', liveEnabled: false, usage: fitting, verified: 0, manual: 3, prepare: false, alert: null },
    { name: 'unknown', liveEnabled: true, usage: undefined, verified: 2, manual: 1, prepare: false, alert: 'unknown' },
    { name: 'insufficient', liveEnabled: true, usage: { jobs: 199, plans: 0, attempts: 0, remainingServiceAttempts: 1 }, verified: 2, manual: 1, prepare: false, alert: 'insufficient' },
    { name: 'sufficient', liveEnabled: true, usage: fitting, verified: 2, manual: 1, prepare: true, alert: null },
  ];
  const unknownCopy = 'Workspace capacity could not be verified. Refresh online records before preparing reviews; no applications were sent.';
  const insufficientCopy = "The entire eligible set exceeds this workspace's capacity. Narrow the search deliberately; nothing was sent.";
  const prepareCopy = 'Prepare every eligible result for review';
  const submitCopy = 'Approve and submit these exact reviews';
  function shownMetric(html, label) {
    const token = `<dt>${label}</dt><dd>`;
    const start = html.indexOf(token);
    assert.notEqual(start, -1, label);
    return html.slice(start + token.length, html.indexOf('</dd>', start));
  }
  for (const state of states) {
    const workspace = { ...emptyWorkspace(), accountId: 'synthetic-owner', workspaceId: 'synthetic-workspace',
      capabilities: { liveEnabled: state.liveEnabled }, confirmedEmail: 'synthetic@example.test', emailUpdateRequired: false,
      profile: { email: 'synthetic@example.test' }, workspaceUsage: state.usage };
    const capacity = auto.currentSearchCapacity(supported, workspace);
    if (state.name === 'unknown') assert.equal(capacity, null);
    else assert.equal(capacity.enough, state.name !== 'insufficient', state.name);
    const selection = auto.selectCurrentSearchJobs(frozen, [], workspace);
    assert.equal(selection.eligible.length, state.verified, state.name);
    assert.equal(selection.unavailable, state.manual, state.name);
    assert.equal(selection.dispositions.length, 3, state.name);
    const capture = { id: 'synthetic-capacity-display', scope: 'synthetic-scope', accountId: 'synthetic-owner',
      workspaceId: 'synthetic-workspace', frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'captured' };
    for (const language of ['en', 'ar']) {
      const html = renderPanel(capture, language, workspace).replaceAll('&#x27;', "'").replaceAll('&apos;', "'").replaceAll('&#39;', "'");
      const number = value => i18n.formatNumber(value, language);
      const label = key => i18n.translate(key, language);
      assert.equal(shownMetric(html, label('Matched results reported by boards')), number(3));
      assert.equal(shownMetric(html, label('Unique current results checked')), number(3));
      assert.equal(shownMetric(html, label('Eligible for automatic review')), number(state.verified), `${state.name} ${language}`);
      assert.equal(shownMetric(html, label('Need employer-site application')), number(state.manual), `${state.name} ${language}`);
      assert.equal(html.split(label('Eligible for exact review')).length - 1, state.verified);
      assert.equal(html.split(label('Employer-site application required')).length - 1, state.manual);
      for (const posting of frozen.jobs) assert(html.includes(posting.title) && html.includes(posting.url));
      assert.equal(html.includes(label(prepareCopy)), state.prepare, `${state.name} ${language}`);
      assert(!html.includes(label(submitCopy)));
      assert.equal(html.includes(label(unknownCopy)), state.alert === 'unknown');
      assert.equal(html.includes(label(insufficientCopy)), state.alert === 'insufficient');
      if (state.alert) assert(html.includes('role="alert"'));
      if (state.name === 'insufficient') {
        const slots = `${number(2)} / ${number(1)}`;
        assert.equal(shownMetric(html, label('New online job slots needed / available')), slots);
        assert.equal(shownMetric(html, label('Service attempt slots needed / available')), slots);
      }
    }
  }
});

const hostedValidation = await import(pathToFileURL(path.join(project, 'server/validation.mjs')));
const hostedProvider = await import(pathToFileURL(path.join(project, 'server/provider.mjs')));
const websiteRoot = path.resolve(project, '../companion');
const websiteValidation = await import(pathToFileURL(path.join(websiteRoot, 'validation.mjs')));
const websiteLever = await import(pathToFileURL(path.join(websiteRoot, 'lever.mjs')));

function hostCopy(value) {
  return JSON.parse(JSON.stringify(value));
}

function serverProfile() {
  return { firstName: 'Synthetic', lastName: 'Applicant', email: 'synthetic@example.com', phone: '', website: '', linkedin: '', resume: { name: 'synthetic.pdf' } };
}

function marketingRequirement(answer) {
  const requirements = { requiredFields: ['name', 'email', 'resume', 'consentMarketing'] };
  const hosted = hostedProvider.requirementsError(serverProfile(), hostedValidation.answers(answer), requirements);
  const website = websiteLever.requirementsError(serverProfile(), websiteValidation.answers(answer), requirements);
  assert.equal(hosted, website);
  return hosted;
}

test('frozen current-search preparation keeps unanswered consent unanswered and preserves an explicit No', async () => {
  const workspaceId = '00000000-0000-4000-8000-000000000001';
  const frozen = { filters, generatedAt: stamp, status: 'complete', limited: false,
    totalMatches: 1, sources: [source], jobs: [job(0)], duplicateResults: 0 };
  const baseProfile = { ...model.blankProfile(), firstName: 'Synthetic', lastName: 'Applicant',
    email: 'synthetic@example.com', resume: { name: 'synthetic.pdf', mime: 'application/pdf', size: 16, sha256: 'ab'.repeat(32) }, revision: 3 };
  const workspace = { ...emptyWorkspace(), accountId: 'synthetic-owner', workspaceId,
    confirmedEmail: 'synthetic@example.com', capabilities: { liveEnabled: true }, profile: baseProfile,
    workspaceUsage: { jobs: 0, plans: 0, attempts: 0, remainingServiceAttempts: 100 } };
  const selection = auto.selectCurrentSearchJobs(frozen, [], workspace);
  const capture = { id: 'synthetic-consent', scope: 'synthetic-scope', accountId: 'synthetic-owner',
    workspaceId, frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: 'captured' };
  const serviceId = '00000000-0000-4000-8000-000000000010';
  const identity = model.employerAnswerIdentity(job(0));
  const profileKey = model.profileAnswerKey(baseProfile, { accountId: 'synthetic-owner', workspaceId });
  const empty = model.emptyEmployerAnswers();
  const cases = [
    { name: 'untouched', saved: { profileKey, byIdentity: {} }, revision: 3, expect: { comments: '' } },
    { name: 'explicit yes', saved: model.saveEmployerAnswer(empty, profileKey, identity, { consentMarketing: true }), revision: 3, expect: { comments: '', consentMarketing: true } },
    { name: 'explicit no', saved: model.saveEmployerAnswer(empty, profileKey, identity, { comments: 'Synthetic note', consentMarketing: false }), revision: 3, expect: { comments: 'Synthetic note', consentMarketing: false } },
    { name: 'saved comment', saved: model.saveEmployerAnswer(empty, profileKey, identity, { comments: 'Synthetic note' }), revision: 3, expect: { comments: 'Synthetic note' } },
    { name: 'profile switch', saved: model.saveEmployerAnswer(empty, profileKey, identity, { consentMarketing: false, consentStore: true }), revision: 4, expect: { comments: '' } }
  ];
  assert.equal(Object.hasOwn(cases[2].saved.byIdentity[identity], 'consentStore'), false);
  assert.equal(Object.hasOwn(cases[3].saved.byIdentity[identity], 'consentMarketing'), false);
  for (const item of cases) {
    const active = { ...workspace, profile: { ...baseProfile, revision: item.revision } };
    const posts = [];
    let preparedPlan = null;
    const context = {
      run: async (_label, action) => action(1),
      autoSearchRef: { current: capture },
      local: () => ({ scope: 'synthetic-scope', records: [], profileDirty: false, profile: active.profile }),
      online: () => active,
      account: { id: 'synthetic-owner' },
      workspaceRef: { current: active },
      assertCurrent() {},
      same: (left, right) => JSON.stringify(left) === JSON.stringify(right),
      selectCurrentSearchJobs: auto.selectCurrentSearchJobs,
      currentSearchCapacity: auto.currentSearchCapacity,
      prepareCurrentSearchChunks: auto.prepareCurrentSearchChunks,
      formChanged: false,
      employerAnswers: item.saved,
      phoneAPI: async (route, options = {}) => {
        if (route === '/api/phone/jobs') return { job: { ...job(0), id: serviceId, country: 'SA' } };
        if (route === '/api/phone/prepare') {
          posts.push(hostCopy(options.body));
          preparedPlan = hostCopy(model.planSchema.parse({
            id: '00000000-0000-4000-8000-000000000099', digest: 'cd'.repeat(32), profileRevision: item.revision,
            createdAt: stamp, expiresAt: '2099-01-01T00:00:00.000Z', stopped: false, approvedAt: null,
            items: [{ jobId: serviceId, job: { id: serviceId, url: job(0).url, title: job(0).title, company: job(0).company, location: job(0).location, country: 'SA' },
              title: job(0).title, company: job(0).company, state: 'blocked', reason: 'Synthetic employer requirements were not met.',
              payloadSummary: { name: 'Synthetic Applicant', email: 'synthetic@example.com', phone: '', website: '', comments: '' },
              resume: null, privacyPolicyUrl: null, requirementsRevision: null }]
          }));
          return { plan: preparedPlan };
        }
        if (route === '/api/phone/workspace') return { ...active, recoverablePlans: preparedPlan ? [preparedPlan] : [] };
        throw new Error(`unexpected ${options.method ?? 'GET'} ${route}`);
      },
      workspaceFromResponse: value => value,
      editAutoSearch() {},
      setNotice() {},
      putWorkspace: async () => {},
      jobIdentity: model.jobIdentity,
      hasHistoricalText: historical.hasHistoricalText,
      jobSchema: model.jobSchema,
      planSchema: model.planSchema,
      checkReview: model.checkReview,
      profileEssentials: model.profileEssentials,
      reviewRequest: model.reviewRequest,
      blankEmployerAnswer: model.blankEmployerAnswer,
      employerReviewRequest: model.employerReviewRequest,
      profileAnswerKey: model.profileAnswerKey
    };
    vm.createContext(context);
    vm.runInContext(prepareCode, context);
    await context.prepareAutoSearch();
    const body = posts[0];
    const answer = body.answers[serviceId];
    assert.deepEqual(answer, item.expect, item.name);
    assert.deepEqual(Object.keys(answer).sort(), Object.keys(item.expect).sort(), item.name);
    const requirement = marketingRequirement(answer);
    if (item.expect.consentMarketing === undefined) assert.match(requirement, /consentMarketing/, item.name);
    else assert.equal(requirement, '', item.name);
  }
});

test('one employer’s saved Yes or No is not reused for another employer', () => {
  const workspaceId = '00000000-0000-4000-8000-000000000001';
  const profile = { revision: 3, email: 'synthetic@example.com' };
  const key = model.profileAnswerKey(profile, { accountId: 'synthetic-owner', workspaceId });
  const first = model.employerAnswerIdentity(job(0));
  const second = model.employerAnswerIdentity(job(1));
  const saved = model.saveEmployerAnswer(
    model.saveEmployerAnswer(model.emptyEmployerAnswers(), key, first, { comments: 'Note for the first employer', consentMarketing: false }),
    key, second, { consentMarketing: true });
  const jobs = [
    { remoteId: '00000000-0000-4000-8000-000000000011', url: job(0).url, company: job(0).company },
    { remoteId: '00000000-0000-4000-8000-000000000012', url: job(1).url, company: job(1).company },
    { remoteId: '00000000-0000-4000-8000-000000000013', url: job(2).url, company: job(2).company },
  ];
  const body = hostCopy(model.currentSearchReviewRequest(workspaceId, jobs, saved, key));
  assert.deepEqual(body.answers[jobs[0].remoteId], { comments: 'Note for the first employer', consentMarketing: false });
  assert.deepEqual(body.answers[jobs[1].remoteId], { comments: '', consentMarketing: true });
  assert.deepEqual(body.answers[jobs[2].remoteId], { comments: '' });
  assert.equal(model.savedEmployerAnswer(saved, second, key).consentMarketing, true);
  assert.equal(model.savedEmployerAnswer(saved, model.employerAnswerIdentity(job(2)), key).consentMarketing, undefined);
  assert.equal(Object.hasOwn(body.answers[jobs[2].remoteId], 'consentMarketing'), false);
  const switched = model.profileAnswerKey({ revision: 4, email: profile.email }, { accountId: 'synthetic-owner', workspaceId });
  const dropped = hostCopy(model.currentSearchReviewRequest(workspaceId, [jobs[1]], saved, switched));
  assert.deepEqual(dropped.answers[jobs[1].remoteId], { comments: '' });
  const anotherEmployer = { ...jobs[1], company: 'Different employer' };
  const employerChanged = hostCopy(model.currentSearchReviewRequest(workspaceId, [anotherEmployer], saved, key));
  assert.deepEqual(employerChanged.answers[jobs[1].remoteId], { comments: '' });
  assert.deepEqual(hostCopy(model.savedEmployerAnswer(saved, model.employerAnswerIdentity(anotherEmployer), key)), { comments: '' });
  const anotherOwner = model.profileAnswerKey(profile, { accountId: 'different-owner', workspaceId });
  assert.deepEqual(hostCopy(model.currentSearchReviewRequest(workspaceId, [jobs[1]], saved, anotherOwner)).answers[jobs[1].remoteId], { comments: '' });
  assert.equal(marketingRequirement(body.answers[jobs[0].remoteId]), '');
  assert.match(marketingRequirement(body.answers[jobs[2].remoteId]), /consentMarketing/);
  const many = Array.from({ length: 7 }, (_, index) => ({
    remoteId: `00000000-0000-4000-8000-${String(index + 21).padStart(12, '0')}`,
    url: job(index + 20).url, company: job(index + 20).company,
  }));
  let oversized = model.emptyEmployerAnswers();
  for (const row of many) oversized = model.saveEmployerAnswer(oversized, key,
    model.employerAnswerIdentity(row), { comments: 'x'.repeat(5000) });
  assert.throws(() => model.employerReviewRequest(workspaceId, many, oversized, key), /message is too long/);
});
