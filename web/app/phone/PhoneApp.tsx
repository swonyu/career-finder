"use client";
import { prepareSearchResultReveal } from "./search-focus";
import { setLanguagePreference, useI18n } from "../i18n/LocaleProvider";

import { useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from "react";
import { z } from "zod";
import { ArrowRight, ArrowUpRight, Bookmark, Check, ChevronRight, Download, FileText, HelpCircle, LoaderCircle, MapPin, Plus, RefreshCw, Search, Send, ShieldCheck, SlidersHorizontal, Settings2, Trash2, UserRound, X } from "lucide-react";
import { APIError } from "../components/api";
import { BrandMark } from "../components/SiteFrame";
import SignInOptions from "../components/SignInOptions";
import ThemeSettings from "../components/ThemeSettings";
import LanguageSettings from "../components/LanguageSettings";
import { ANDROID_SOURCE_URL, IPHONE_SOURCE_URL } from "../install-links";
import { formatDateTime, formatNumber, jobsLabel, savedJobsLabel } from "../i18n/core";
import ProviderConnections from "../components/ProviderConnections";
import SignOutButton from "../components/SignOutButton";
import OAuthFeedback from "../components/OAuthFeedback";
import { phoneSafety, heldPlan } from "./safety";
import { phoneAPI as requestPhoneAPI, workspaceFromResponse, acknowledgeWorkspacePublication } from "./api";
import { displayHistoricalText, hasHistoricalText, hasUnpairedText, historicalTextFields } from "./historical-text";
import { PhoneReadError, readEvidence, readRecoveryURL } from "./read-transport";
import { parseDiscoverySourceIdentity } from "../../shared/discovery-source-identity.mjs";
import { discoverySourceKey, distinctDiscoverySources } from "./discovery-sources";
import { emptySearchHistory, evaluateSearchHistory, restoreRetainedSearchNewResult, type SearchNewResult } from "./search-history";
import { ApplicationGuide } from "./ApplicationGuide";
import { SavedComparison } from "./SavedComparison";
import { jobFromRecord } from "./saved-comparison";
import { readCheckedPDF } from "./pdf";
import { applicationRecordsCSV, followUpCalendar, matchesSavedList, savedListEmptyMessage, type SavedStage } from "./record-tools";
import { observeNavigationInset } from "./navigation-inset";
import { continueApprovedPlan } from "./dispatch";
import { currentSearchCapacity, freezeCurrentSearch, prepareCurrentSearchChunks, selectCurrentSearchJobs, type FrozenSearch, type SearchSelection } from "./current-search-auto-apply";
import { stopBatchOnce as stopCapturedBatch, type BatchContext } from "./batch-stop";
import { HistoricalTextNotice, ApplicationDetails, JobCard, JobShare, Modal, ProfileEditor, Readiness, RecordEditor, RecordSummary, ReviewDetails, presentEmployerRequirement, recoverPhoneFocus } from "./components";
import { mergeFields, profileFields, recordFields, type ProfileField, type RecordField, blankJobLinkDraft, receiptLabel, blankProfile, blankRecord, retainRecordJobContext, blankSnapshot, catalogSchema, civilDate, stageNames, stages, checkReview, discoveryPageSchema, discoveryPath, draftProfileSchema, employerAnswerIdentity, employerReviewRequest, emptyEmployerAnswers, emptyFilters, jobIdentity, jobSchema, linkedInFillChanges, linkedInSearch, parseSnapshot, planSchema, profileAnswerKey, profileEssentials, profileRequest, profileSchema, publicURL, saveEmployerAnswer, today, updateRecord, type ApplicationRecord, type PhoneSafety, type RecoveryDraft, type SavedEmployerAnswer, type SavedEmployerAnswers, type Catalog, type DiscoveryPage, type Filters, type Job, type JobLinkDraft, type PhoneSnapshot, type Plan, type Profile, type ProfileSuggestion, type Receipt, type Workspace } from "./model";
import { PhoneVaultError, exportPhoneSnapshot, listPhoneSnapshots, loadPhoneSnapshot, removePhoneSnapshot, savePhoneSnapshot } from "./vault";

type Account = { id: string; email: string; name: string } | null;
type Tab = "search" | "saved" | "apply" | "profile" | "settings";
type Dialog = { kind: "details"; job: Job } | { kind: "record"; job: Job; record: ApplicationRecord; existed: boolean; scope: string; editorId: string; initialDraft?: ApplicationRecord; conflicts?: RecordField[]; removed?: boolean; version?: number; recoveryBase?: ApplicationRecord } | { kind: "remove"; job: Job; scope: string } | { kind: "add"; draft: JobLinkDraft; scope: string; editorId: string } | { kind: "delete-record"; record: ApplicationRecord; scope: string } | { kind: "clear"; scope: string; generation: number } | { kind: "clear-old"; scope: string; updatedAt: string } | { kind: "recover"; draft: RecoveryDraft } | { kind: "versions" } | { kind: "linkedin-suggestion"; accountId: string; workspaceId: string; scope: string; suggestion: ProfileSuggestion; confirmedEmail: string } | { kind: "signin" } | null;
type Notice = { text: string; values?: readonly number[]; error?: boolean } | null;
type InstallPrompt = Event & { prompt: () => Promise<{ outcome: "accepted" | "dismissed" }>; userChoice: Promise<{ outcome: "accepted" | "dismissed" }> };
type AutoSearch = { id: string; scope: string; accountId: string | null; workspaceId: string | null; frozen: FrozenSearch; selection: SearchSelection; plans: Plan[]; confirmedPlanIds: string[]; preparedJobs: number; phase: "captured" | "preparing" | "prepared" | "sending" | "paused" | "complete" | "stopped" };
const tabs = [{ id: "search", label: "Search", icon: Search }, { id: "saved", label: "Saved", icon: Bookmark }, { id: "apply", label: "Apply", icon: Send }, { id: "profile", label: "Profile", icon: UserRound }, { id: "settings", label: "Settings", icon: Settings2 }] as const;
const rightsScope = true;
const titles = { search: rightsScope ? "Job search options" : "Search jobs", saved: "Saved jobs", apply: "Applications", profile: "Profile", settings: "Settings" };
const subtitles = { search: rightsScope ? "Save a job link to follow up later." : "Search selected employer boards and save jobs to review later.", saved: "View saved jobs, application records and follow-up dates.", apply: "Review every detail you share and keep track of the outcome.", profile: "Edit your contact details, CV and job preferences.", settings: "Manage appearance, language, account connections and saved data." };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const isConfirmedLiveReceipt = (receipt: Receipt) => receipt.state === "confirmed" && receipt.evidenceMode === "live" && receipt.mode === "local" && Boolean(receipt.applicationId?.trim()) && !hasUnpairedText(receipt.applicationId ?? "");

const discoveryCoverageNotice = "Search covers only the selected public employer boards. Results can change or close; open the employer posting to confirm requirements and location eligibility.";
const discoveryLimitNotice = "One or more boards reached a job or data-size limit. Filters apply to the retained subset.";
function FieldConflict({ label, saved, draft, disabled, choose }: {
  label: string; saved: unknown; draft: unknown; disabled: boolean; choose: (saved: boolean, trigger: HTMLButtonElement) => void;
}) {
  const { t } = useI18n();
  function display(value: unknown) {
    if (Array.isArray(value)) return displayHistoricalText(value.join(", "));
    if (value && typeof value === "object" && "name" in value && "sha256" in value) {
      return displayHistoricalText(String(value.name)) + " · " + String(value.sha256);
    }
    return typeof value === "string" ? displayHistoricalText(value) : "";
  }
  return <section className="phone-warning" role="group" aria-label={t(label)}>
    <h3>{t(label)}</h3>
    <p>{t("Review conflicting fields before saving.")}</p>
    <p className="preserve-lines"><strong>{t("Saved in this browser")}</strong><br /><bdi>{display(saved) || t("Not added")}</bdi></p>
    <p className="preserve-lines"><strong>{t("Your edit")}</strong><br /><bdi>{display(draft) || t("Not added")}</bdi></p>
    <div className="phone-dialog-actions">
      <button type="button" data-merge-choice className="button secondary" disabled={disabled} onClick={event => choose(true, event.currentTarget)}>{t("Use saved value")}</button>
      <button type="button" className="button secondary" disabled={disabled} onClick={event => choose(false, event.currentTarget)}>{t("Keep my edit")}</button>
    </div>
  </section>;
}

function discoveryNoticeText(notice: string, t: (source: string) => string): string {
  // Only this known server composition is split. Provider and employer text stay opaque.
  return notice === `${discoveryCoverageNotice} ${discoveryLimitNotice}`
    ? `${t(discoveryCoverageNotice)} ${t(discoveryLimitNotice)}`
    : t(notice);
}

function RightsScopedSearchOptions({ onAdd, disabled }: { onAdd: () => void; disabled: boolean }) {
  const { t } = useI18n();
  return <section className="phone-search-card">
    <p className="phone-inline-note" role="status">{t("In-app employer-board search is unavailable while source display rights are reviewed. Use Find jobs from my CV in the iPhone app for Headcount Labs Saudi listings, or save a job link yourself.")}</p>
    <button className="button primary full" type="button" disabled={disabled} onClick={onAdd}>{t("Add job link")}</button>
  </section>;
}

function DiscoveryEmptyState({ status, busy, onRetry, onChooseBoards, onSearchSaudiEmployers, retryComplete = false }: { status: DiscoveryPage["status"]; busy: boolean; onRetry?: () => void; onChooseBoards: () => void; onSearchSaudiEmployers?: () => void; retryComplete?: boolean }) {
  const { t } = useI18n();
  const title = status === "unavailable" ? "Current openings could not be checked."
    : status === "partial" ? "No matches in the results we could check."
      : "No matching jobs in these boards.";
  const detail = status === "unavailable" ? "The selected boards did not return results. Retry the same search, or review the source details."
    : status === "partial" ? "This search is incomplete. Review the source details, or retry the same search."
      : "Try a broader job title, another location, or a different employer board. You can also search LinkedIn above.";
  return <div className="phone-empty compact"><h2>{t(title)}</h2><p>{t(detail)}</p><div className="phone-actions">{onSearchSaudiEmployers && <button type="button" className="button" disabled={busy} onClick={onSearchSaudiEmployers}>{t("Search Saudi employer boards")}</button>}<button type="button" className="button secondary" onClick={onChooseBoards}>{t("Choose employer boards")}</button>{(status !== "complete" || retryComplete) && onRetry && <button type="button" className="button secondary" disabled={busy} onClick={onRetry}>{t("Retry this search")}</button>}</div></div>;
}

function message(error: unknown): string {
  if (error instanceof z.ZodError) return "Some information could not be verified. Check your details and try again.";
  return error instanceof Error ? error.message : "This could not be completed. Your earlier information is still here.";
}
function waitForSearchBudget(milliseconds: number, signal: AbortSignal): Promise<void> {
  if (signal.aborted) return Promise.reject(new DOMException("Cancelled", "AbortError"));
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { signal.removeEventListener("abort", cancel); resolve(); }, milliseconds);
    const cancel = () => { clearTimeout(timer); reject(new DOMException("Cancelled", "AbortError")); };
    signal.addEventListener("abort", cancel, { once: true });
  });
}
function withPDF(online: Profile, local?: Profile): Profile {
  return online.resume && local?.resume?.sha256 === online.resume.sha256 && local.resume.dataBase64 ? { ...online, resume: { ...online.resume, dataBase64: local.resume.dataBase64 } } : online;
}
function mergeJobs(local: Job[] | null, online: Job[]): Job[] {
  const remote = new Map(online.map(job => [jobIdentity(job.url), job]));
  if (!local) return online.map(job => ({ ...job, remoteId: job.id }));
  return local.map(job => { const match = remote.get(jobIdentity(job.url)); return match ? { ...job, remoteId: match.id } : { ...job, remoteId: undefined }; });
}
function download(value: string, filename: string, mime = "application/json") {
  const link = document.createElement("a");
  const url = URL.createObjectURL(new Blob([value], { type: mime }));
  let clickReturned = false;
  try {
    link.href = url;
    link.download = filename;
    document.body.appendChild(link);
    link.click();
    clickReturned = true;
  } finally {
    try {
      link.remove();
    } finally {
      // A normal click return needs time for the browser to consume the URL.
      if (clickReturned) setTimeout(() => URL.revokeObjectURL(url), 30_000);
      else URL.revokeObjectURL(url);
    }
  }
}


export default function PhoneApp({ account }: { account: Account }) {
  const { t: translate, language } = useI18n();
  const t: typeof translate = (...args) => displayHistoricalText(translate(...args));
  const phoneAPI: typeof requestPhoneAPI = (path, options = {}) => requestPhoneAPI(path, { ...options, expectedAccountId: account?.id });
  const displayTime = (value: string) => formatDateTime(value, language);
  const countryNames = new Intl.DisplayNames([language], { type: "region" });
  const countryName = (code: string) => code ? countryNames.of(code) ?? code : "";
  const workModeLabel = (mode: string) => t(({ "on-site": "On site", hybrid: "Hybrid", remote: "Remote" } as Record<string, string>)[mode] ?? mode);
  const experienceLabel = (level: string) => t(({ any: "Any level", entry: "Entry level", mid: "Mid level", senior: "Senior level" } as Record<string, string>)[level] ?? level);
  const [tab, setTab] = useState<Tab>("search"), [notice, setNotice] = useState<Notice>(null), [busy, setBusy] = useState("");
  const [snapshot, setSnapshot] = useState<PhoneSnapshot | null>(null), [workspace, setWorkspace] = useState<Workspace | null>(null);
  const [profile, setProfile] = useState<Profile>(blankProfile), [formChanged, setFormChanged] = useState(false);
  const [loading, setLoading] = useState(true), [locked, setLocked] = useState(false), [storageProblem, setStorageProblem] = useState("");
  const [checkingIdentity, setCheckingIdentity] = useState(false);
  const [catalog, setCatalog] = useState<Catalog | null>(null), [catalogError, setCatalogError] = useState("");
  const [boardsTouched, setBoardsTouched] = useState(false), [customBoard, setCustomBoard] = useState("");
  const [filters, setFiltersState] = useState<Filters>({ ...emptyFilters }), [searchPage, setSearchPage] = useState<DiscoveryPage | null>(null), [searchedFilters, setSearchedFilters] = useState<Filters | null>(null), [restored, setRestored] = useState(false);
  const [freshSearchPage, setFreshSearchPage] = useState<DiscoveryPage | null>(null);
  const filterDraftRef = useRef<Filters>({ ...emptyFilters });
  const startupFilterEdits = useRef(new Set<keyof Filters>()), liveSearchShown = useRef(false);
  const searchForm = useRef<HTMLFormElement>(null), searchOptions = useRef<HTMLDetailsElement>(null), searchResultsHeading = useRef<HTMLHeadingElement>(null);
  const [searchNewResult, setSearchNewResult] = useState<SearchNewResult | null>(null), [showNewOnly, setShowNewOnlyState] = useState(false);
  const showNewOnlyRef = useRef(false);
  const setShowNewOnly = (value: boolean) => { showNewOnlyRef.current = value; setShowNewOnlyState(value); };
  const [savedFilter, setSavedFilter] = useState<"all" | "applied" | "followups">("all"), [savedQuery, setSavedQuery] = useState(""), [savedStage, setSavedStage] = useState<SavedStage>("all");
  const [dialog, setDialog] = useState<Dialog>(null), [selected, setSelected] = useState<string[]>([]), [plan, setPlan] = useState<Plan | null>(null);
  const [employerAnswers, setEmployerAnswers] = useState<SavedEmployerAnswers>(emptyEmployerAnswers()), [reviewAccepted, setReviewAccepted] = useState(false);
  const activeAnswerKey = account && workspace?.workspaceId ? profileAnswerKey(workspace.profile, { accountId: account.id, workspaceId: workspace.workspaceId }) : "";
  const [batchPlanId, setBatchPlanId] = useState<string | null>(null), [stopRequested, setStopRequested] = useState(false);
  const stopRequestedRef = useRef(false);
  const [autoSearch, setAutoSearchState] = useState<AutoSearch | null>(null), autoSearchRef = useRef<AutoSearch | null>(null);
  const [autoSending, setAutoSending] = useState(false);
  const [autoCaptureProgress, setAutoCaptureProgress] = useState<{ checked: number; total: number; waiting: boolean } | null>(null);
  const [autoDispositionsOpen, setAutoDispositionsOpen] = useState(false), [autoOpenReviews, setAutoOpenReviews] = useState<string[]>([]);
  const [editorDraft, setEditorDraft] = useState<ApplicationRecord | null>(null);
  const [safetyState, setSafetyState] = useState<PhoneSafety>({ holds: [], recovery: [] });
  const [safetyError, setSafetyError] = useState(""), [storageCode, setStorageCode] = useState(""), [recoveryStatus, setRecoveryStatus] = useState("");
  const profileRecoveryId = useRef<string | null>(null), recordRecoveryId = useRef<string | null>(null);
  const recordRecoveryLifecycle = useRef({ retired: new Map<string, Set<string>>(), editorVersion: 0 });
  const clearingRecovery = useRef<{ scope: string } | null>(null);
  const closedJobDrafts = useRef(new Set<string>());
  const holdPromises = useRef(new Map<string, Promise<void>>()), stopHoldsInMemory = useRef(new Set<string>());
  const quarantine = useRef<{ snapshot: PhoneSnapshot; profile: Profile; formChanged: boolean; dialog: Dialog; dialogDirty: boolean; editorDraft: ApplicationRecord | null } | null>(null);
  const navRef = useRef<HTMLElement | null>(null);
  const [hasQuarantinedEdits, setHasQuarantinedEdits] = useState(false);
  const [dialogDirty, setDialogDirty] = useState(false), [confirmDialogDiscard, setConfirmDialogDiscard] = useState(false);
  const discardHeading = useRef<HTMLHeadingElement>(null);
  const storageRetryButton = useRef<HTMLButtonElement>(null), retryEditor = useRef<HTMLElement | null>(null);
  const [profileConflicts, setProfileConflicts] = useState<ProfileField[]>([]);
  const discardReturn = useRef<HTMLElement | null>(null);
  const [olderDrafts, setOlderDrafts] = useState<Array<{ scope: string; updatedAt: string }>>([]);
  const [installPrompt, setInstallPrompt] = useState<InstallPrompt | null>(null);
  const snapshotRef = useRef<PhoneSnapshot | null>(null), workspaceRef = useRef<Workspace | null>(null), busyRef = useRef(false), epoch = useRef(0), searchAbort = useRef<AbortController | null>(null), heading = useRef<HTMLHeadingElement>(null);
  const directoryTask = useRef<Promise<Catalog> | null>(null);
  const identityCheckRef = useRef<() => void>(() => {}), identityCheckPending = useRef(false), identityUnverified = useRef(false);
  const pdfCheck = useRef<AbortController | null>(null);
  const [readIssue, setReadIssue] = useState<PhoneReadError | null>(null);
  const readIssueRef = useRef<PhoneReadError | null>(null);
  const rememberReadIssue = (value: PhoneReadError | null) => { readIssueRef.current = value; setReadIssue(value); };
  const setAutoSearch = (value: AutoSearch | null) => { autoSearchRef.current = value; setAutoSearchState(value); };
  const editAutoSearch = (id: string, change: (value: AutoSearch) => AutoSearch) => {
    const current = autoSearchRef.current;
    if (current?.id === id) setAutoSearch(change(current));
  };

  function setFilters(value: Filters) {
    // Update on the actual edit/restore event so a pending request can save the
    // latest draft without relying on the render that started that request.
    filterDraftRef.current = value;
    setFiltersState(value);
  }
  function editFilter<K extends keyof Filters>(key: K, value: Filters[K]) {
    if (!snapshotRef.current) startupFilterEdits.current.add(key);
    setFilters({ ...filterDraftRef.current, [key]: value });
  }
  const putSnapshot = (value: PhoneSnapshot) => { snapshotRef.current = value; setSnapshot(value); };
  const putWorkspace = async (value: Workspace) => {
    const issue = readIssueRef.current;
    workspaceRef.current = value; setWorkspace(value);
    try {
      const published = await acknowledgeWorkspacePublication(value);
      if (!published || workspaceRef.current !== value || readIssueRef.current !== issue) return;
      const action = issue?.operation ?? issue?.intent;
      if (action) {
        const { planId, accountId, workspaceId } = action;
        if (planId && accountId === value.accountId && workspaceId === value.workspaceId) {
          const recoveredReview = value.recoverablePlans.find(review => review.id === planId) ?? null;
          setPlan(open => open?.id === planId ? recoveredReview : open);
          setReviewAccepted(false);
        }
        setNotice({ text: "Online records refreshed. Check the earlier action before trying it again." });
      }
      rememberReadIssue(null);
    } catch (error) {
      if (workspaceRef.current === value) { identityUnverified.current = true; setCheckingIdentity(true); setSafetyError(message(error)); }
      throw error;
    }
  };
  async function openSavedWorkspace(remote: Workspace | null, generation: number, cancelled: () => boolean) {
    const current = () => !cancelled() && generation === epoch.current;
    const scope = account ? `account:${encodeURIComponent(account.id)}:${remote?.workspaceId ?? "new"}` : "guest";
    let local: PhoneSnapshot | null;
    try { local = await loadPhoneSnapshot(scope); }
    catch (error) { if (current()) { setStorageProblem(message(error)); if (error instanceof PhoneVaultError) setStorageCode(error.code); } throw error; }
    if (!current()) return;
    if (remote) {
      const confirmed = workspaceRef.current;
      if (!confirmed || confirmed.accountId !== remote.accountId || confirmed.workspaceId !== remote.workspaceId) { lock(); throw Error("Your workspace changed while its saved data was opening. Reload to continue."); }
      remote = confirmed;
    }
    // Initial and visibility reads can overlap. Only the first verified load
    // may adopt this scope; a later vault read must not replace live edits.
    if (snapshotRef.current) {
      if (snapshotRef.current.scope !== scope) { lock(); throw Error("Your workspace changed while its saved data was opening. Reload to continue."); }
      return;
    }
    const data = local ?? blankSnapshot(scope);
    const savedProfile = remote && !data.profileDirty && remote.profile.revision >= data.profile.revision ? withPDF(remote.profile, data.profile) : data.profile;
    const next = { ...data, profile: savedProfile, jobs: remote ? mergeJobs(local?.jobs ?? null, remote.jobs) : data.jobs };
    const draft = filterDraftRef.current, edits = startupFilterEdits.current;
    const mergedFilters: Filters = {
      query: edits.has("query") ? draft.query : next.filters.query,
      location: edits.has("location") ? draft.location : next.filters.location,
      remoteOnly: edits.has("remoteOnly") ? draft.remoteOnly : next.filters.remoteOnly,
      sources: [...(edits.has("sources") ? draft.sources : next.filters.sources)],
    };
    putSnapshot(next); setProfile(savedProfile); setFilters(mergedFilters); edits.clear();
    try { const safety = await phoneSafety.load(scope); if (current()) setSafetyState(safety); }
    catch (error) { if (current()) setSafetyError(message(error)); }
    if (!current()) return;
    if (next.lastSearch && !liveSearchShown.current) {
      setSearchPage({ ...next.lastSearch.page, nextCursor: null }); setSearchedFilters(next.lastSearch.filters); setRestored(true);
      const savedNew = next.lastSearch.newResult;
      setSearchNewResult(restoreRetainedSearchNewResult(savedNew, next.lastSearch.filters, next.searchHistory));
      setShowNewOnly(false);
    }
    if (account) {
      const prefix = `account:${encodeURIComponent(account.id)}:`;
      const mainRows = await listPhoneSnapshots(prefix), recoveryRows = await phoneSafety.list(prefix);
      const old = [...new Map([...recoveryRows, ...mainRows].map(row => [row.scope, row])).values()];
      if (current()) setOlderDrafts(old.filter(row => row.scope !== scope));
    }
  }
  function unfinished(): RecoveryDraft[] {
    const drafts: RecoveryDraft[] = [], savedAt = new Date().toISOString();
    if (formChanged) { profileRecoveryId.current ??= crypto.randomUUID(); drafts.push({ id: profileRecoveryId.current, savedAt, profile }); }
    if (dialog?.kind === "record" && editorDraft && !same(editorDraft, dialog.record) && recordRecoveryId.current === dialog.editorId && !recordRecoveryLifecycle.current.retired.get(dialog.scope)?.has(dialog.editorId)) { drafts.push({ id: dialog.editorId, savedAt, record: { job: dialog.job, original: dialog.recoveryBase ?? dialog.record, draft: editorDraft, existed: dialog.existed } }); }
    if (dialog?.kind === "add" && dialogDirty && !closedJobDrafts.current.has(dialog.editorId)) drafts.push({ id: dialog.editorId, savedAt, jobLink: dialog.draft });
    return drafts;
  }
  function adoptSafety(scope: string, value: PhoneSafety) { if (snapshotRef.current?.scope === scope && !identityUnverified.current) { setSafetyState(value); setSafetyError(""); } }
  async function preserveUnfinished(scope: string, drafts: RecoveryDraft[]) {
    for (const draft of drafts) {
      // A resolved editor cannot be recreated by a delayed autosave callback.
      const retired = () => Boolean(draft.record && recordRecoveryLifecycle.current.retired.get(scope)?.has(draft.id) || draft.jobLink && closedJobDrafts.current.has(draft.id));
      if (retired()) continue;
      // A delayed autosave must not recreate data after the recovery reset.
      if (clearingRecovery.current?.scope === scope) throw new PhoneVaultError("reset_pending", "This save was cancelled because the browser draft is being removed. Your previous data was not restored.");
      let value: PhoneSafety;
      try { value = await phoneSafety.recover(scope, draft); }
      catch (error) { if (retired()) continue; throw error; }
      if (!retired()) adoptSafety(scope, value);
    }
  }
  function storageFailure(error: unknown) {
    if (error instanceof PhoneVaultError && !["invalid_snapshot", "invalid_scope"].includes(error.code)) { setStorageCode(error.code); setStorageProblem(message(error)); }
  }
  const lock = () => {
    rememberReadIssue(null);
    pdfCheck.current?.abort();
    const current = snapshotRef.current, drafts = unfinished();
    const resolvedDialog = dialog?.kind === "add" ? closedJobDrafts.current.has(dialog.editorId) : dialog?.kind === "record" ? recordRecoveryLifecycle.current.retired.get(dialog.scope)?.has(dialog.editorId) : false;
    const recoverableDialog = resolvedDialog ? null : dialog;
    if (current) {
      quarantine.current = { snapshot: current, profile, formChanged, dialog: recoverableDialog, dialogDirty: Boolean(recoverableDialog && dialogDirty), editorDraft: recoverableDialog?.kind === "record" ? editorDraft : null }; setHasQuarantinedEdits(true);
      if (drafts.length) { setRecoveryStatus("Keeping unfinished edits private for the original account…"); void preserveUnfinished(current.scope, drafts).then(() => setRecoveryStatus("Unfinished edits were saved privately for the original account. Sign in with that account to recover them.")).catch(() => setRecoveryStatus("Unfinished edits are kept on this page. Sign in with the original account and recover or export them before reloading.")); }
    }
    setSafetyState({ holds: [], recovery: [] }); setSafetyError(""); setEditorDraft(null); setStorageCode(""); epoch.current++; identityUnverified.current = false; snapshotRef.current = null; workspaceRef.current = null; startupFilterEdits.current.clear(); liveSearchShown.current = false; setSnapshot(null); setWorkspace(null); setProfile(blankProfile()); setFormChanged(false); setPlan(null); setSelected([]); setAutoSearch(null); setAutoSending(false); setAutoDispositionsOpen(false); setAutoOpenReviews([]); setDialog(null); setDialogDirty(false); setConfirmDialogDiscard(false); setOlderDrafts([]); setStorageProblem(""); setSearchPage(null); setSearchedFilters(null); setSearchNewResult(null); setShowNewOnly(false); setFilters({ ...emptyFilters }); setEmployerAnswers(emptyEmployerAnswers()); setReviewAccepted(false); setCheckingIdentity(false); setLocked(true); };
  const lockFromEffect = useEffectEvent(() => lock());

  function loadDirectory(signal?: AbortSignal): Promise<Catalog> {
    if (!directoryTask.current) {
      directoryTask.current = phoneAPI("/api/discovery/sources").then(value => catalogSchema.parse(value)).catch(error => {
        directoryTask.current = null;
        throw error;
      });
    }
    const directory = directoryTask.current;
    if (!signal) return directory;
    // The page still needs the shared directory when an individual search is cancelled.
    return new Promise((resolve, reject) => {
      const cancel = () => reject(new DOMException("Cancelled", "AbortError"));
      if (signal.aborted) { cancel(); return; }
      signal.addEventListener("abort", cancel, { once: true });
      directory.then(resolve, reject).finally(() => signal.removeEventListener("abort", cancel));
    });
  }

  useEffect(() => {
    let cancelled = false; const generation = ++epoch.current, controller = new AbortController();
    async function start() {
      try {
        let remote = account ? workspaceFromResponse(await phoneAPI("/api/phone/workspace", { signal: controller.signal })) : null;
        if (cancelled || generation !== epoch.current) return;
        if (remote && remote.accountId !== account?.id) { lock(); throw Error("The signed-in account changed. Reload to open the correct workspace."); }
        if (remote) {
          const confirmed = workspaceRef.current;
          if (confirmed && (confirmed.accountId !== remote.accountId || confirmed.workspaceId !== remote.workspaceId)) { lock(); throw Error("Your workspace changed while this page was opening. Reload to continue."); }
          // A later visibility check may finish before this first request.
          // Keep its confirmed workspace instead of reopening an older scope.
          remote = confirmed ?? remote;
          await putWorkspace(remote);
          if (cancelled || generation !== epoch.current) return;
        }
        await openSavedWorkspace(remote, generation, () => cancelled);
      } catch (error) { if (!cancelled && generation === epoch.current) {
        if (error instanceof PhoneReadError) rememberReadIssue(error);
        if (account) { identityUnverified.current = true; setCheckingIdentity(true); }
        setNotice({ text: message(error), error: true });
      } }
      finally { if (!cancelled) setLoading(false); }
    }
    void start();
    void loadDirectory().then(parsed => { if (!cancelled) { setCatalog(parsed); setCatalogError(""); } }).catch(error => { if (!cancelled) setCatalogError(message(error)); });
    return () => { cancelled = true; controller.abort(); epoch.current = generation + 1; searchAbort.current?.abort(); pdfCheck.current?.abort(); };
    // The platform identity is fixed for this server-rendered page. A changed account requires a fresh page.
    // eslint-disable-next-line original-hooks/exhaustive-deps
  }, [account?.id]);

  useEffect(() => {
    if (!snapshot?.scope || locked || loading) return;
    const scope = snapshot.scope, drafts = unfinished();
    if (!drafts.length) return;
    const timer = setTimeout(() => { void preserveUnfinished(scope, drafts).catch(error => { if (snapshotRef.current?.scope === scope) setSafetyError("Unfinished edits could not be saved for recovery. Keep this page open or export them. " + message(error)); }); }, 600);
    return () => clearTimeout(timer);
    // The captured draft is saved only to its original owner and workspace.
    // eslint-disable-next-line original-hooks/exhaustive-deps
  }, [profile, formChanged, dialog, dialogDirty, editorDraft, snapshot?.scope, locked, loading]);
  useEffect(() => {
    const nav = navRef.current; if (!nav) return;
    return observeNavigationInset(nav);
  }, []);

  useEffect(() => {
    const fromAddress = () => {
      const requested = window.location.hash.slice(1);
      if (tabs.some(item => item.id === requested)) setTab(requested as Tab);
    };
    const frame = requestAnimationFrame(fromAddress);
    window.addEventListener("hashchange", fromAddress);
    return () => { cancelAnimationFrame(frame); window.removeEventListener("hashchange", fromAddress); };
  }, []);

  useEffect(() => {
    if (!formChanged && !(dialog && dialogDirty)) return;
    const prevent = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ""; };
    window.addEventListener("beforeunload", prevent); return () => window.removeEventListener("beforeunload", prevent);
  }, [formChanged, dialog, dialogDirty]);

  useEffect(() => { if (confirmDialogDiscard) { discardHeading.current?.focus(); discardHeading.current?.scrollIntoView({ block: "nearest" }); } }, [confirmDialogDiscard]);

  useEffect(() => {
    const available = (event: Event) => {
      if ("prompt" in event && typeof event.prompt === "function") { event.preventDefault(); setInstallPrompt(event as InstallPrompt); }
    };
    const installed = () => setInstallPrompt(null);
    window.addEventListener("beforeinstallprompt", available); window.addEventListener("appinstalled", installed);
    return () => { window.removeEventListener("beforeinstallprompt", available); window.removeEventListener("appinstalled", installed); };
  }, []);

  useEffect(() => {
    if (!account) return;
    const recheckWarning = "Your account could not be confirmed. Your unfinished edits are kept on this page; retry when the connection is available.";
    let disposed = false, inFlight = false; let controller: AbortController | null = null;
    const check = () => {
      identityUnverified.current = true; setCheckingIdentity(true);
      pdfCheck.current?.abort();
      if (document.visibilityState !== "visible") return;
      if (busyRef.current || inFlight) { identityCheckPending.current = true; return; }
      identityCheckPending.current = false; inFlight = true;
      const generation = epoch.current; controller = new AbortController();
      void phoneAPI("/api/phone/workspace", { signal: controller.signal }).then(async data => {
        const current = workspaceFromResponse(data), previous = workspaceRef.current;
        if (disposed || generation !== epoch.current) return;
        if (current.accountId !== account.id || previous && current.workspaceId !== previous.workspaceId) { lockFromEffect(); setNotice({ text: "Your account or workspace changed in another page. Reload to continue.", error: true }); }
        else {
          await putWorkspace(current);
          if (disposed || generation !== epoch.current) return;
          if (!snapshotRef.current) await openSavedWorkspace(current, generation, () => disposed);
          if (disposed || generation !== epoch.current) return;
          identityUnverified.current = false; setCheckingIdentity(false);
          setNotice(previous => previous?.text === recheckWarning ? null : previous);
        }
      }).catch(error => {
        if (disposed || generation !== epoch.current) return;
        if (error instanceof PhoneReadError) rememberReadIssue(error);
        if (error instanceof APIError && error.status === 401) { lockFromEffect(); setNotice({ text: "Your sign-in has ended. Sign in again to open this private workspace.", error: true }); }
        else setNotice({ text: recheckWarning, error: true });
      }).finally(() => { inFlight = false; if (!disposed && identityCheckPending.current && !busyRef.current) check(); });
    };
    identityCheckRef.current = check;
    document.addEventListener("visibilitychange", check); window.addEventListener("pageshow", check); window.addEventListener("focus", check);
    return () => { disposed = true; controller?.abort(); identityCheckRef.current = () => {}; identityCheckPending.current = false; document.removeEventListener("visibilitychange", check); window.removeEventListener("pageshow", check); window.removeEventListener("focus", check); };
    // eslint-disable-next-line original-hooks/exhaustive-deps
  }, [account?.id]);

  function assertCurrent(generation: number, scope?: string) {
    if (identityUnverified.current) throw Error("Your account needs to be confirmed before this result can be shown. Your saved information is still here.");
    if (generation !== epoch.current || scope && scope !== snapshotRef.current?.scope) throw Error("This page changed while the request was running. Reload before continuing.");
  }
  async function persist(next: PhoneSnapshot, generation = epoch.current) {
    assertCurrent(generation, next.scope);
    try { await savePhoneSnapshot(next.scope, parseSnapshot(next, next.scope)); }
    catch (error) { storageFailure(error); throw error; }
    assertCurrent(generation, next.scope); putSnapshot(next);
  }
  async function run(label: string, action: (generation: number) => Promise<void>) {
    if (busyRef.current) return;
    busyRef.current = true; setBusy(label); setNotice(null); const generation = epoch.current;
    try { await action(generation); }
    catch (error) {
      if (error instanceof PhoneReadError) {
        rememberReadIssue(error);
        if (error.operation || error.intent) { identityUnverified.current = true; setCheckingIdentity(true); identityCheckPending.current = true; }
      }
      if (error instanceof DOMException && error.name === "AbortError") setNotice({ text: label === "Checking all current search results" ? "Current-search check cancelled. Nothing was sent." : "Search cancelled. Your earlier results are still here." });
      else {
        if (error instanceof APIError && (error.status === 401 || ["account_changed", "workspace_changed", "sign_in_required"].includes(error.code))) lock();
        setNotice({ text: message(error), error: true });
      }
    } finally { busyRef.current = false; setBusy(""); if (identityCheckPending.current) identityCheckRef.current(); }
  }
  function local(access: "write" | "discardEdits" = "write"): PhoneSnapshot {
    if (locked || checkingIdentity || identityUnverified.current || !snapshotRef.current) throw Error("Confirm this page’s account before changing your saved information.");
    if (storageProblem && access !== "discardEdits") throw Error("This phone’s saved data needs attention. Export or reload it before making changes.");
    return snapshotRef.current;
  }
  function online(): Workspace & { workspaceId: string } {
    const current = workspaceRef.current;
    if (locked || checkingIdentity || identityUnverified.current || !current?.workspaceId || current.accountId !== account?.id) throw Error("Open your private workspace from Profile first.");
    if (current.deleting) throw Error("This account is being deleted. Finish deletion in Account before making changes.");
    if (current.emailUpdateRequired) throw Error("Confirm your connected email in Profile before applying.");
    return current as Workspace & { workspaceId: string };
  }
  const navigate = (next: Tab) => {
    setTab(next); setNotice(null);
    window.history.replaceState(window.history.state, "", `#${next}`);
    requestAnimationFrame(() => { heading.current?.focus(); window.scrollTo({ top: 0, behavior: "instant" }); });
  };
  const chooseEmployerBoards = () => {
    if (!searchOptions.current) return;
    searchOptions.current.open = true;
    searchOptions.current.querySelector("summary")?.focus();
  };

  const addEmployerBoard = () => {
    try {
      const input = customBoard.trim();
      const url = new URL(publicURL(input));
      if (!["jobs.lever.co", "jobs.eu.lever.co", "boards.greenhouse.io", "job-boards.greenhouse.io", "job-boards.eu.greenhouse.io"].includes(url.hostname)) throw Error("Choose a Lever or Greenhouse employer board. Other job links can be added directly in Saved.");
      // Parse the original input: URL normalization must not erase forbidden paths.
      const source = parseDiscoverySourceIdentity(input);
      if (searchSources.some(value => discoverySourceKey(value) === source.id)) throw Error("This board is already selected.");
      if (searchSources.length >= 4) throw Error("Uncheck one board before adding another. You can search four at a time.");
      setBoardsTouched(true);
      editFilter("sources", [...searchSources, source.boardUrl]);
      setCustomBoard("");
    } catch (error) { setNotice({ text: message(error), error: true }); }
  };

  const searchJobs = (mode: "new" | "more" | "retry" = "new", revealResults = false, suggestedBoards?: string[]) => run(mode === "more" ? "Loading more jobs" : "Searching employer boards", async generation => {
    if (rightsScope) throw Error("In-app employer-board search is currently unavailable. In the web app, choose Add job link to save a posting you found elsewhere.");
    // A new result page changes the user's current search. Earlier prepared
    // reviews remain available in Saved reviews, but cannot be relabelled as it.
    setAutoSearch(null);
    setFreshSearchPage(null);
    if (suggestedBoards?.length) {
      setBoardsTouched(true);
      editFilter("sources", suggestedBoards);
    }
    const more = mode === "more";
    if (mode !== "new" && !searchedFilters) throw Error("Search again to refresh these results.");
    const originalDraft = filterDraftRef.current;
    const source = mode !== "new" && searchedFilters ? searchedFilters
      : { ...originalDraft, sources: suggestedBoards ?? searchSources };
    const requested = { ...source, sources: [...new Set(source.sources.map(value => value.trim()).filter(Boolean))] };
    const needsDefaults = mode === "new" && !requested.sources.length && !originalDraft.sources.length && !boardsTouched;
    if (!requested.sources.length && !needsDefaults) throw Error("Choose an employer board under Search options first.");
    const cursor = more && !restored ? searchPage?.nextCursor : null;
    if (more && !cursor) throw Error("Search again to refresh these results.");
    const controller = new AbortController(); searchAbort.current = controller;
    const reveal = revealResults && mode === "new" ? prepareSearchResultReveal(searchForm.current, () => searchResultsHeading.current,
      () => generation === epoch.current && !busyRef.current && filterDraftRef.current === originalDraft) : null;
    let searchCompleted = false;
    const draftScope = snapshotRef.current?.scope;
    const saveFilterDraft = async () => {
      if (!draftScope || storageProblem) return;
      assertCurrent(generation, draftScope);
      const data = local();
      const draft = { ...filterDraftRef.current, sources: [...filterDraftRef.current.sources] };
      if (!same(data.filters, draft)) await persist({ ...data, filters: draft }, generation);
    };
    try {
      // Save the attempted search before the network can fail or be cancelled.
      // Earlier results remain a separate snapshot with their original filters.
      await saveFilterDraft();
      if (needsDefaults) {
        const directory = await loadDirectory(controller.signal);
        assertCurrent(generation, draftScope);
        if (controller.signal.aborted) throw new DOMException("Cancelled", "AbortError");
        setCatalog(directory); setCatalogError("");
        requested.sources = distinctDiscoverySources(directory.defaults);
        if (!requested.sources.length) throw Error("Choose an employer board under Search options first.");
      }
      let page: DiscoveryPage;
      try {
        page = discoveryPageSchema.parse(await phoneAPI(discoveryPath(requested, cursor), { signal: controller.signal }));
      } catch (error) {
        const ownerChanged = error instanceof APIError && (error.status === 401 || ["account_changed", "workspace_changed", "sign_in_required"].includes(error.code));
        const changedPage = more && !ownerChanged && error instanceof APIError && error.status === 409;
        const currentScope = snapshotRef.current?.scope;
        const expectedStartupScope = account ? `account:${encodeURIComponent(account.id)}:${workspaceRef.current?.workspaceId ?? "new"}` : "guest";
        const sameOwner = draftScope ? currentScope === draftScope : !currentScope || currentScope === expectedStartupScope;
        // Retire a rejected cursor before draft storage, which may fail. Startup
        // may adopt this account's scope while the public page read is pending.
        if (changedPage && generation === epoch.current && !identityUnverified.current && !locked && sameOwner) setRestored(true);
        // Retain edits made while the request was pending, but never write into
        // a changed account. Vault failures before/after transport are not retried.
        if (!ownerChanged && generation === epoch.current && draftScope === snapshotRef.current?.scope && !identityUnverified.current) await saveFilterDraft();
        throw error;
      }
      assertCurrent(generation);
      if (page.status === "unavailable" && !page.jobs.length && searchPage?.jobs.length) {
        // Keep the previous result's filters, coverage and timestamp together.
        setRestored(true);
        await saveFilterDraft();
        assertCurrent(generation);
        throw Error("Current openings could not be checked.");
      }
      let result = page;
      if (more && searchPage) {
        const jobs = new Map(searchPage.jobs.map(job => [jobIdentity(job.url), job])); page.jobs.forEach(job => jobs.set(jobIdentity(job.url), job));
        if (jobs.size > 200) {
          await saveFilterDraft();
          throw Error("You have viewed 200 results. Refine the job title, location, or employer boards to narrow your search.");
        }
        result = { ...page, jobs: [...jobs.values()] };
      }
      // The form remains an editable draft. A response must never replace
      // newer edits, including when retrying or paginating an earlier search.
      const keepNewOnly = more && showNewOnlyRef.current;
      liveSearchShown.current = true; setFreshSearchPage(result); setSearchPage(result); setSearchedFilters(requested); setRestored(false); setSearchNewResult(null); setShowNewOnly(false);
      if (snapshotRef.current && !storageProblem) {
        const data = local();
        const familiarity = evaluateSearchHistory({ history: data.searchHistory ?? emptySearchHistory(), filters: requested, page: result, now: Date.now(), previousResult: more ? searchNewResult ?? undefined : undefined });
        await persist({ ...data, filters: filterDraftRef.current, ...(familiarity.result ? { searchHistory: familiarity.history } : {}), lastSearch: { filters: requested, page: { ...result, nextCursor: null }, ...(familiarity.result ? { newResult: familiarity.result } : {}) } }, generation);
        setSearchNewResult(familiarity.result);
        if (keepNewOnly && familiarity.result?.comparedSourceIds.length) setShowNewOnly(true);
      }
      searchCompleted = true;
    } finally {
      reveal?.(searchCompleted);
      if (searchAbort.current === controller) searchAbort.current = null;
    }
  });

  const captureCurrentSearch = () => run("Checking all current search results", async generation => {
    if (rightsScope) throw Error("In-app employer-board search is currently unavailable. In the web app, choose Add job link to save a posting you found elsewhere.");
    const data = local(), first = searchPage, requested = searchedFilters;
    if (!first || !requested || restored) throw Error("Search again to check current openings before preparing applications.");
    const scope = data.scope, controller = new AbortController();
    searchAbort.current = controller;
    setAutoCaptureProgress({ checked: 0, total: first.totalMatches, waiting: false });
    try {
      let requestedPages = 0;
      // Search may have merged and deduplicated earlier visible pages. Fetch
      // the raw first page again so the cursor and total row count are proven.
      const fetchCapturedPage = async (cursor: string | null) => {
          if (requestedPages++ > 0) await waitForSearchBudget(3_500, controller.signal);
          assertCurrent(generation, scope);
          for (let retry = 0; ; retry++) {
            try { return discoveryPageSchema.parse(await phoneAPI(discoveryPath(requested, cursor), { signal: controller.signal })); }
            catch (error) {
              if (!(error instanceof APIError && error.status === 429 && retry === 0)) throw error;
              setAutoCaptureProgress(previous => previous && { ...previous, waiting: true });
              await waitForSearchBudget(65_000, controller.signal);
              assertCurrent(generation, scope);
              setAutoCaptureProgress(previous => previous && { ...previous, waiting: false });
            }
          }
        };
      const rawFirst = await fetchCapturedPage(null);
      const frozen = await freezeCurrentSearch(rawFirst, requested,
        cursor => fetchCapturedPage(cursor),
        () => assertCurrent(generation, scope),
        (checked, total) => setAutoCaptureProgress({ checked, total, waiting: false }), first);
      const current = workspaceRef.current;
      if (account && current?.accountId !== account.id) throw Error("Confirm your account before reviewing applications.");
      const selection = selectCurrentSearchJobs(frozen, data.records, current);
      setAutoDispositionsOpen(false); setAutoOpenReviews([]);
      setAutoSearch({ id: crypto.randomUUID(), scope, accountId: account?.id ?? null, workspaceId: current?.workspaceId ?? null,
        frozen, selection, plans: [], confirmedPlanIds: [], preparedJobs: 0, phase: "captured" });
      setPlan(null); setReviewAccepted(false); navigate("apply");
      setNotice({ text: "Every returned page of this search was checked. Review the exact counts before preparing applications." });
    } finally { if (searchAbort.current === controller) searchAbort.current = null; setAutoCaptureProgress(null); }
  });

  const prepareAutoSearch = () => run("Preparing all current-search reviews", async generation => {
    const capture = autoSearchRef.current, data = local(), current = online();
    if (!capture || capture.phase !== "captured" || capture.scope !== data.scope || capture.accountId !== account?.id || capture.workspaceId !== current.workspaceId) {
      throw Error("This search belongs to another account or workspace. Search again before reviewing applications.");
    }
    const assertCapture = () => {
      assertCurrent(generation, capture.scope);
      if (autoSearchRef.current?.id !== capture.id || workspaceRef.current?.accountId !== capture.accountId || workspaceRef.current.workspaceId !== capture.workspaceId) {
        throw Error("This search or workspace changed. Search again before reviewing applications.");
      }
    };
    if (!same(selectCurrentSearchJobs(capture.frozen, data.records, current), capture.selection)) throw Error("Your application records changed. Check this search again before preparing reviews.");
    const capacity = currentSearchCapacity(capture.selection.eligible, current);
    if (!capacity) throw Error("Workspace capacity could not be verified. Refresh online records before preparing reviews; no applications were sent.");
    if (!capacity.enough) throw Error("This entire eligible set exceeds the workspace review capacity. Narrow this search deliberately and check it again; no applications were sent.");
    if (!capture.selection.eligible.length || !current.capabilities.liveEnabled) throw Error("No current result has an available automatic employer integration. Open an employer job page to apply yourself.");
    if (!current.confirmedEmail) throw Error("Automatic applications require a verified account email. Check Profile before preparing reviews.");
    if (current.profile.email.trim().toLowerCase() !== current.confirmedEmail.trim().toLowerCase()) throw Error("The application email must match your signed-in account.");
    if (formChanged || data.profileDirty || data.profile.revision !== current.profile.revision) throw Error("Save or compare your profile online in Profile before preparing an application.");
    if (hasHistoricalText(current.profile)) throw Error("Some historical text needs repair before it can be sent. Your original information is still here.");
    const essentials = profileEssentials(current.profile);
    if (!Object.values(essentials).every(Boolean)) throw Error("Add your name, a valid email, and a PDF CV in Profile first.");
    editAutoSearch(capture.id, value => ({ ...value, phase: "preparing" }));
    try {
      let savedCount = 0;
      const prepared = await prepareCurrentSearchChunks(capture.selection.eligible, {
        assertCurrent: assertCapture,
        saveJob: async job => {
          // The workspace permits 120 writes per minute. Pace the sequence so
          // a large eligible set does not exhaust that budget mid-review.
          if (savedCount++ > 0) { await new Promise(resolve => setTimeout(resolve, 700)); assertCapture(); }
          if (hasHistoricalText(job)) throw Error("A job contains historical text that needs repair before review.");
          const result = await phoneAPI("/api/phone/jobs", { method: "POST", body: { expectedWorkspaceId: current.workspaceId,
            url: job.url, title: job.title, company: job.company, location: job.location, country: job.country ?? "" } });
          const saved = jobSchema.parse(result.job);
          if (jobIdentity(saved.url) !== jobIdentity(job.url) || saved.title !== job.title || saved.company !== job.company || saved.location !== job.location || job.country && saved.country !== job.country) {
            throw Error("An employer changed a job while this search was being reviewed. Search again before preparing applications.");
          }
          return { ...job, country: job.country ?? "", remoteId: saved.id };
        },
        onSaved: count => editAutoSearch(capture.id, value => ({ ...value, preparedJobs: count })),
        prepareChunk: async jobs => {
          const ids = jobs.map(job => job.remoteId!);
          const result = await phoneAPI("/api/phone/prepare", { method: "POST", body: employerReviewRequest(current.workspaceId, jobs.map(job => ({ remoteId: job.remoteId!, url: job.url, company: job.company })), employerAnswers, profileAnswerKey(current.profile, { accountId: current.accountId, workspaceId: current.workspaceId })) });
          const review = planSchema.parse(result.plan);
          if (!same(review.items.map(item => item.jobId), ids)) throw Error("The service returned a different application review. Refresh before continuing.");
          checkReview(review, current.profile, jobs, data.records);
          return review;
        },
        onPrepared: review => editAutoSearch(capture.id, value => ({ ...value, plans: [...value.plans, review] })),
      });
      assertCapture();
      const refreshed = workspaceFromResponse(await phoneAPI("/api/phone/workspace")); assertCapture();
      if (refreshed.accountId !== current.accountId || refreshed.workspaceId !== current.workspaceId || refreshed.profile.revision !== current.profile.revision ||
          prepared.plans.some(review => !refreshed.recoverablePlans.some(row => row.id === review.id && row.digest === review.digest))) {
        throw Error("Your workspace or prepared reviews changed. Refresh before approving anything.");
      }
      await putWorkspace(refreshed); assertCapture();
      editAutoSearch(capture.id, value => ({ ...value, plans: prepared.plans, phase: "prepared" }));
      setNotice({ text: "All eligible results now have exact reviews. Nothing was sent. Open each review and approve only the details you checked." });
    } catch (error) {
      editAutoSearch(capture.id, value => ({ ...value, phase: "paused" }));
      throw error;
    }
  });

  function exportUnfinished() {
    if (!snapshotRef.current || locked || identityUnverified.current) throw Error("Confirm this account before exporting private edits.");
    const drafts = unfinished(); if (!drafts.length) throw Error("There are no unfinished edits on this page.");
    download(JSON.stringify({ format: "Career Finder unfinished edits", version: 1, scope: snapshotRef.current.scope, exportedAt: new Date().toISOString(), drafts }, null, 2), "Career-Finder-unfinished-edits.json");
    setNotice({ text: "The download contains your unfinished edits, including a CV when present. Keep it private. It is a readable record, not an automatic restore file." });
  }
  const exportRecordDraft = async (event: { currentTarget: HTMLButtonElement }) => {
    const invoker = event.currentTarget, dialogElement = invoker.closest("dialog"), form = dialogElement?.querySelector("form");
    const generation = epoch.current, editorId = dialog?.kind === "record" || dialog?.kind === "add" ? dialog.editorId : null, jobLinkEditor = dialog?.kind === "add";
    await run("Exporting unfinished edits", async () => exportUnfinished());
    // Busy disables the focused action. Recover only its still-open editor after the controls are enabled again.
    requestAnimationFrame(() => {
      const owner = invoker.ownerDocument;
      if (!owner.hasFocus() || generation !== epoch.current || busyRef.current || identityUnverified.current || identityCheckPending.current ||
          !editorId || (jobLinkEditor ? closedJobDrafts.current.has(editorId) : recordRecoveryId.current !== editorId) || discardHeading.current?.isConnected ||
          !dialogElement?.isConnected || !dialogElement.open || !form?.isConnected || form.closest("dialog") !== dialogElement ||
          dialogElement.querySelector("form") !== form || form.closest("[hidden], [inert]") ||
          !invoker.isConnected || invoker.closest("dialog") !== dialogElement || invoker.matches(":disabled") || invoker.closest("[hidden], [inert]")) return;
      const active = owner.activeElement;
      if (!active?.isConnected || active === owner.body || active === owner.documentElement || active === dialogElement) invoker.focus({ preventScroll: false });
    });
  };
  function retireRecordRecovery(scope: string, id: string): number {
    let retired = recordRecoveryLifecycle.current.retired.get(scope);
    if (!retired) { retired = new Set<string>(); recordRecoveryLifecycle.current.retired.set(scope, retired); }
    retired.add(id);
    return ++recordRecoveryLifecycle.current.editorVersion;
  }
  async function discardRecovery(scope: string, id: string | null, publish: () => boolean = () => true) {
    if (!id) return;
    try { const value = await phoneSafety.discard(scope, id); if (publish()) adoptSafety(scope, value); }
    catch { if (publish()) setSafetyError("A recovery copy may still be saved in this browser. Check recovery again."); }
  }
  function refreshProfile(data: PhoneSnapshot, base: Profile, edits: Profile, changed: boolean) {
    const remote = workspaceRef.current?.profile;
    const latest = remote && !data.profileDirty && remote.revision >= data.profile.revision ? withPDF(remote, data.profile) : data.profile;
    const merged = changed ? mergeFields(base, edits, latest, profileFields, profileConflicts) : null;
    putSnapshot({ ...data, profile: latest });
    // A local edit may not silently claim an updated online revision.
    setProfile(merged ? { ...merged.draft, revision: edits.revision } : latest);
    setProfileConflicts(merged?.conflicts ?? []);
    setPlan(null); setReviewAccepted(false);
  }

  function refreshRecord(editor: Extract<Dialog, { kind: "record" }>, draft: ApplicationRecord, data: PhoneSnapshot) {
    const latest = data.records.find(value => value.identity === editor.record.identity);
    if (editor.removed || editor.existed && !latest) {
      // Retain the original for recovery and export, never turn a deletion into an add.
      setDialog({ ...editor, initialDraft: draft, removed: true });
      setEditorDraft(draft);
      return;
    }
    const record = latest ?? editor.record;
    const merged = mergeFields(editor.record, draft, record, recordFields, editor.conflicts);
    setDialog({ ...editor, record, existed: Boolean(latest), initialDraft: merged.draft,
      version: (editor.version ?? 0) + 1, conflicts: merged.conflicts,
      recoveryBase: merged.conflicts.length ? editor.recoveryBase ?? editor.record : undefined });
    setEditorDraft(merged.draft);
  }

  function resolveProfileConflict(key: ProfileField, useSaved: boolean, trigger: HTMLButtonElement) {
    retryEditor.current = trigger.closest("dialog, main");
    const data = local();
    if (useSaved) setProfile(previous => ({ ...previous, [key]: data.profile[key] }));
    setProfileConflicts(previous => previous.filter(field => field !== key));
  }
  function resolveRecordConflict(key: RecordField, useSaved: boolean, trigger: HTMLButtonElement) {
    retryEditor.current = trigger.closest("dialog, main");
    if (dialog?.kind !== "record" || !editorDraft || dialog.removed || !dialog.conflicts?.includes(key)) return;
    const draft = useSaved ? { ...editorDraft, [key]: dialog.record[key] } : editorDraft;
    const conflicts = dialog.conflicts.filter(field => field !== key);
    setEditorDraft(draft);
    setDialog({ ...dialog, conflicts, initialDraft: draft, version: (dialog.version ?? 0) + 1,
      recoveryBase: conflicts.length ? dialog.recoveryBase : undefined });
  }

  const retryStorage = () => run("Checking saved browser data", async generation => {
    const current = snapshotRef.current; if (!current) throw Error("Reload this account before opening its saved browser data.");
    await preserveUnfinished(current.scope, unfinished()); assertCurrent(generation, current.scope);
    const latest = await loadPhoneSnapshot(current.scope); assertCurrent(generation, current.scope);
    const data = latest ?? blankSnapshot(current.scope);
    refreshProfile(data, current.profile, profile, formChanged);
    if (dialog?.kind === "record" && editorDraft) refreshRecord(dialog, editorDraft, data);
    setStorageProblem(""); setStorageCode("");
    setNotice({ text: "Saved data checked. Your unfinished edits are still on this page. Compare the saved version before choosing Save again." });
  });
  const recoverLocked = (exportOnly = false) => run("Confirming the original account", async generation => {
    const saved = quarantine.current; if (!account || !saved) throw Error("Sign in with your original account and reload to open its saved recovery drafts.");
    const assertRecovery = () => {
      assertCurrent(generation);
      if (quarantine.current !== saved || document.visibilityState !== "visible") throw Error("This recovery request is no longer current. Confirm your original account again; your unfinished edits were kept.");
    };
    assertRecovery();
    const current = workspaceFromResponse(await phoneAPI("/api/phone/workspace"));
    assertRecovery();
    if (current.accountId !== account.id) throw Error("Sign in with the original account before recovering these private edits.");
    if (exportOnly) { download(JSON.stringify({ format: "Career Finder unfinished edits", version: 1, scope: saved.snapshot.scope, profile: saved.formChanged ? saved.profile : undefined, record: saved.dialog?.kind === "record" ? { job: saved.dialog.job, original: saved.dialog.record, draft: saved.editorDraft } : undefined, jobLink: saved.dialog?.kind === "add" ? saved.dialog.draft : undefined }, null, 2), "Career-Finder-unfinished-edits.json"); setRecoveryStatus("Recovery download started. It contains your unfinished edits; keep the file private."); return; }
    const scope = `account:${encodeURIComponent(account.id)}:${current.workspaceId ?? "new"}`;
    if (scope !== saved.snapshot.scope) throw Error("This account now uses a different workspace. Export these unfinished edits first; earlier workspace drafts stay separate.");
    const latest = await loadPhoneSnapshot(scope); assertRecovery();
    const safety = await phoneSafety.load(scope); assertRecovery();
    await putWorkspace(current); assertRecovery();
    const data = latest ?? blankSnapshot(scope);
    refreshProfile(data, saved.snapshot.profile, saved.profile, saved.formChanged);
    setFormChanged(saved.formChanged);
    if (saved.dialog?.kind === "record" && saved.editorDraft) refreshRecord(saved.dialog, saved.editorDraft, data);
    else { setDialog(saved.dialog); setEditorDraft(saved.editorDraft); }
    setDialogDirty(Boolean(saved.dialogDirty));
    setSafetyState(safety); setSafetyError(""); setStorageProblem(""); setStorageCode(""); identityUnverified.current = false; setCheckingIdentity(false); setLocked(false); quarantine.current = null; setHasQuarantinedEdits(false); setRecoveryStatus("");
    setNotice({ text: "Original account confirmed. Your unfinished edits are back; review the saved version before saving them." });
  });
  async function holdStop(scope: string, planId: string): Promise<void> {
    const key = `${scope}:${planId}`; stopHoldsInMemory.current.add(key);
    const previous = holdPromises.current.get(key); if (previous) return previous;
    const task = phoneSafety.hold(scope, planId).then(value => { adoptSafety(scope, value); });
    holdPromises.current.set(key, task);
    void task.catch(error => { holdPromises.current.delete(key); setSafetyError("Stop intent could not be saved. No further applications will be sent by this page. Keep it open and confirm Stop again. " + message(error)); });
    return task;
  }
  async function confirmStopped(result: Record<string, unknown>, scope: string, planId: string) {
    const stopped = planSchema.parse(result.plan);
    if (stopped.id !== planId || !stopped.stopped) throw Error("Stop could not be confirmed. This review remains held on this browser.");
    adoptSafety(scope, await phoneSafety.confirm(scope, planId));
  }

  const saveJob = (job: Job) => run("Saving job", async generation => {
    const data = local(), identity = jobIdentity(job.url), addDraft = dialog?.kind === "add" ? dialog : null;
    if (addDraft && data.scope !== addDraft.scope) throw Error("This job-link draft belongs to a different workspace. Open it again.");
    if (data.jobs.some(saved => jobIdentity(saved.url) === identity)) { setNotice({ text: "This job is already in Saved." }); return; }
    if (data.jobs.length >= 200) throw Error("Your shortlist holds up to 200 jobs. Remove a bookmark to make room; its private application record will stay.");
    await persist({ ...data, jobs: [job, ...data.jobs] }, generation);
    if (addDraft) {
      closedJobDrafts.current.add(addDraft.editorId);
      await discardRecovery(data.scope, addDraft.editorId); assertCurrent(generation, data.scope);
      setDialogDirty(false); setConfirmDialogDiscard(false);
    }
    setNotice({ text: "Saved on this phone. Find it in Saved whenever you need it." }); setDialog(null);
  });
  const openAddJob = () => {
    const data = local();
    recordRecoveryLifecycle.current.editorVersion++;
    setDialogDirty(false); setConfirmDialogDiscard(false);
    setDialog({ kind: "add", draft: blankJobLinkDraft(), scope: data.scope, editorId: crypto.randomUUID() });
  };
  const editAddedJob = (change: Partial<JobLinkDraft>) => {
    setDialog(previous => previous?.kind === "add" ? { ...previous, draft: { ...previous.draft, ...change } } : previous);
    setDialogDirty(true); setConfirmDialogDiscard(false);
  };
  const saveAddedJob = () => {
    if (dialog?.kind !== "add") return;
    try {
      const draft = dialog.draft;
      const job = jobSchema.parse({ id: crypto.randomUUID(), title: draft.title.trim(), company: draft.company.trim(), url: publicURL(draft.url.trim()), location: draft.location.trim(), country: "" });
      if (!job.title || !job.company) throw Error("Add a job title and employer so you can find this job later.");
      return saveJob(job);
    } catch (error) { setNotice({ text: message(error), error: true }); }
  };
  const discardDialogEdits = () => run("Discarding unfinished edits", async generation => {
    // A blocked main draft must not trap an editor. Discard only removes its
    // own recovery copy and still requires the current account and scope.
    const data = local("discardEdits"), current = dialog;
    let recordVersion: number | null = null;
    if (current?.kind === "add") {
      if (data.scope !== current.scope) throw Error("This job-link draft belongs to a different workspace. Open it again.");
      closedJobDrafts.current.add(current.editorId);
      await discardRecovery(data.scope, current.editorId);
    } else if (current?.kind === "record") {
      if (data.scope !== current.scope || recordRecoveryId.current !== current.editorId) throw Error("This record belongs to a different workspace. Open it again.");
      recordVersion = retireRecordRecovery(data.scope, current.editorId);
      await discardRecovery(data.scope, current.editorId, () => generation === epoch.current && recordVersion === recordRecoveryLifecycle.current.editorVersion && snapshotRef.current?.scope === data.scope && !identityUnverified.current && recordRecoveryId.current === current.editorId);
    } else return;
    assertCurrent(generation, data.scope);
    if (current.kind === "record") {
      if (recordVersion !== recordRecoveryLifecycle.current.editorVersion || recordRecoveryId.current !== current.editorId) return;
      recordRecoveryId.current = null;
    }
    setEditorDraft(null); setDialogDirty(false); setConfirmDialogDiscard(false); setDialog(null);
  });
  const rememberDiscardOpener = (opener: HTMLElement | null) => { discardReturn.current = opener; setConfirmDialogDiscard(true); };
  const requestDialogClose = () => {
    if (dialog?.kind === "record") {
      const { scope, editorId } = dialog;
      if (busyRef.current || locked || checkingIdentity || identityUnverified.current || snapshotRef.current?.scope !== scope || recordRecoveryId.current !== editorId) return;
      // The dirty flag follows an effect; the actual draft decides whether this
      // editor has returned to its original saved value.
      if (editorDraft && same(editorDraft, dialog.record)) {
        const generation = epoch.current, version = retireRecordRecovery(scope, editorId);
        recordRecoveryId.current = null; setEditorDraft(null); setDialogDirty(false); setConfirmDialogDiscard(false); setDialog(null);
        // Close immediately. A failed cleanup keeps its recovery copy available;
        // an older completion must not update a replacement editor or account.
        return discardRecovery(scope, editorId, () => generation === epoch.current && version === recordRecoveryLifecycle.current.editorVersion && snapshotRef.current?.scope === scope && !identityUnverified.current && recordRecoveryId.current === null);
      }
    } else if (!dialogDirty) { setDialog(null); return; }
    const active = document.activeElement; rememberDiscardOpener(active instanceof HTMLElement ? active : null);
  };
  const keepEditing = (event: { currentTarget: HTMLButtonElement }) => {
    const opener = discardReturn.current, removed = event.currentTarget, dialogElement = removed.closest("dialog");
    const form = dialogElement?.querySelector("form");
    setConfirmDialogDiscard(false);
    // The alert unmounts after this handler; retain the same editor and recheck current focus after removal.
    requestAnimationFrame(() => {
      const owner = removed.ownerDocument;
      if (!owner || !dialogElement || !form) return;
      const lost = () => {
        if (!dialogElement.isConnected || !dialogElement.open || !form.isConnected || form.closest("dialog") !== dialogElement ||
            removed.isConnected || discardHeading.current?.isConnected || form.closest("[hidden], [inert]")) return false;
        const active = owner.activeElement;
        return !active?.isConnected || active === owner.body || active === owner.documentElement || active === dialogElement;
      };
      if (!lost()) return;
      const usable = (node: EventTarget | null): node is HTMLElement => node instanceof HTMLElement && node.isConnected && dialogElement.contains(node) && node !== dialogElement &&
        !node.matches(":disabled") && !node.closest("[hidden], [inert]");
      if (usable(opener)) opener.focus({ preventScroll: false });
      if (!lost()) return;
      const editor = Array.from(form.querySelectorAll<HTMLElement>("select, textarea, input:not([type='hidden'])")).find(usable);
      if (editor) editor.focus({ preventScroll: false });
    });
  };
  const editRecord = (job: Job) => { const data = local(), existing = data.records.find(record => record.identity === jobIdentity(job.url)); recordRecoveryLifecycle.current.editorVersion++; setDialogDirty(false); setConfirmDialogDiscard(false); const record = existing ?? blankRecord(job); recordRecoveryId.current = crypto.randomUUID(); setEditorDraft(record); setDialog({ kind: "record", job, record, existed: Boolean(existing), scope: data.scope, editorId: recordRecoveryId.current }); };
  const saveRecord = (draft: ApplicationRecord, clearApplied: boolean) => run("Saving application record", async generation => {
    if (dialog?.kind !== "record") return;
    const data = local(), editorId = dialog.editorId; if (data.scope !== dialog.scope || recordRecoveryId.current !== editorId) throw Error("This record belongs to a different workspace. Open it again.");
    if (dialog.removed) throw Error("This record was removed in another tab. Export your edits or discard them and reopen the job.");
    if (dialog.conflicts?.length) throw Error("Review conflicting fields before saving.");
    const current = data.records.find(row => row.identity === dialog.record.identity);
    if (dialog.existed ? !current || !same(current, dialog.record) : current) throw Error("This application record changed. Close it and reopen the latest version.");
    const updated = updateRecord(current ?? dialog.record, draft, clearApplied);
    const connected = workspaceRef.current;
    if (updated.appliedElsewhere !== dialog.record.appliedElsewhere && connected?.activePlanIds.some(id => { const active = connected.recoverablePlans.find(item => item.id === id); return !active || active.items.some(job => jobIdentity(job.job.url) === updated.identity); })) throw Error("Stop the approved application in Apply before changing its applied mark.");
    if (!current && data.records.length >= 500) throw Error("This browser holds up to 500 private application records. Export your records and remove an older record before adding another.");
    const records = data.records.filter(row => row.identity !== updated.identity); records.unshift(updated);
    await persist({ ...data, records }, generation);
    if (updated.appliedElsewhere) setSelected(previous => previous.filter(identity => identity !== updated.identity));
    // Retire only after the main record is confirmed saved. A failed save must
    // leave the unfinished editor and its recovery copy active.
    const version = retireRecordRecovery(data.scope, editorId);
    await discardRecovery(data.scope, editorId, () => generation === epoch.current && version === recordRecoveryLifecycle.current.editorVersion && snapshotRef.current?.scope === data.scope && !identityUnverified.current && recordRecoveryId.current === editorId);
    assertCurrent(generation, data.scope);
    if (version !== recordRecoveryLifecycle.current.editorVersion || recordRecoveryId.current !== editorId) return;
    recordRecoveryId.current = null; setEditorDraft(null); setPlan(null); setReviewAccepted(false); setDialog(null); setNotice({ text: "Application record saved on this phone. Your private notes were not uploaded." });
  });
  const removeBookmark = () => run("Removing bookmark", async generation => {
    if (dialog?.kind !== "remove") return;
    const data = local(); if (data.scope !== dialog.scope) throw Error("Your workspace changed. Open the saved job again.");
    const identity = jobIdentity(dialog.job.url);
    // Keep the last observed location/source/check with any retained record.
    const removedJob = data.jobs.find(job => jobIdentity(job.url) === identity);
    const records = removedJob ? data.records.map(record => record.identity === identity ? retainRecordJobContext(record, removedJob) : record) : data.records;
    await persist({ ...data, records, jobs: data.jobs.filter(job => jobIdentity(job.url) !== identity) }, generation);
    setSelected(previous => previous.filter(id => id !== identity)); setDialog(null); setNotice({ text: "Bookmark removed. Any application record and follow-up date were kept." });
  });

  const readPDF = async (file: File) => { await run("Checking PDF", async generation => {
    const scope = snapshotRef.current?.scope;
    if (!scope || locked) throw Error("Open your current phone draft before choosing a PDF. Your previous CV was kept.");
    const controller = new AbortController(); pdfCheck.current?.abort(); pdfCheck.current = controller;
    try {
      const checked = await readCheckedPDF(file, { signal: controller.signal });
      if (controller.signal.aborted || pdfCheck.current !== controller) throw Error("PDF check cancelled. Your previous CV was kept.");
      assertCurrent(generation, scope);
      setProfile(previous => ({ ...previous, resume: checked.resume })); setFormChanged(true);
      setNotice({
        text: checked.pageCount === 1
          ? "PDF checked (1 page). Save on this phone to keep it, or Save profile online to upload it to your private workspace."
          : "PDF checked ({0} pages). Save on this phone to keep it, or Save profile online to upload it to your private workspace.",
        values: [checked.pageCount],
      });
    } catch (error) {
      if (controller.signal.aborted) throw Error("PDF check cancelled while your account was being confirmed. Your previous CV was kept. Choose the file again once your account is confirmed.");
      throw error;
    } finally { if (pdfCheck.current === controller) pdfCheck.current = null; }
  }); };
  const saveLocalProfile = () => run("Saving phone draft", async generation => {
    if (profileConflicts.length) throw Error("Review conflicting fields before saving.");
    const data = local(), value = draftProfileSchema.parse({ ...profile, skills: [...new Set(profile.skills.map(skill => skill.trim()).filter(Boolean))] });
    await persist({ ...data, profile: value, profileDirty: true }, generation); await discardRecovery(data.scope, profileRecoveryId.current); profileRecoveryId.current = null; setProfile(value); setFormChanged(false); setPlan(null); setReviewAccepted(false); setNotice({ text: "Profile saved on this phone. This save did not upload your CV." });
  });
  const saveOnlineProfile = () => run("Saving profile online", async generation => {
    if (profileConflicts.length) throw Error("Review conflicting fields before saving.");
    const data = local(), current = online();
    if (profile.revision !== current.profile.revision) { setDialog({ kind: "versions" }); throw Error("Your online profile has changed. Compare the two versions before saving."); }
    if (profile.resume && !profile.resume.dataBase64 && (profile.resume.sha256 !== current.profile.resume?.sha256 || profile.resume.name !== current.profile.resume?.name || profile.resume.size !== current.profile.resume?.size)) throw Error("Choose this CV’s original PDF again before replacing the online CV. A filename alone cannot restore its contents.");
    const request = profileRequest(profile);
    profileSchema.parse({ ...profile, ...request, resume: profile.resume });
    const result = await phoneAPI("/api/phone/profile", { method: "PUT", body: { expectedWorkspaceId: current.workspaceId, expectedRevision: profile.revision, profile: request } });
    assertCurrent(generation, data.scope);
    const confirmed = profileSchema.parse(result.profile);
    const selected = profile.resume, received = confirmed.resume;
    if (selected === null ? received !== null : selected.dataBase64 && (
      received?.name !== selected.name.trim() || received.size !== selected.size || received.sha256 !== selected.sha256
    )) {
      await persist({ ...data, profile, profileDirty: true }, generation);
      throw Error("The service did not confirm the CV change. Refresh the online profile and review your draft.");
    }
    const saved = withPDF(confirmed, profile);
    await putWorkspace({ ...current, profile: saved, activePlanIds: [], recoverablePlans: [] }); assertCurrent(generation, data.scope); setProfile(saved); setFormChanged(false); setPlan(null); setReviewAccepted(false);
    try { await persist({ ...data, profile: saved, profileDirty: false }, generation); }
    catch (error) { throw Error("Your profile was saved online, but this phone could not save its copy. " + message(error)); }
    await discardRecovery(data.scope, profileRecoveryId.current); profileRecoveryId.current = null;
    setNotice({ text: "Profile saved to your private workspace. You can review these details before an application is sent." });
  });
  const refreshWorkspace = () => run("Checking workspace", async generation => {
    if (!account) return;
    const current = workspaceFromResponse(await phoneAPI("/api/phone/workspace")); assertCurrent(generation);
    const previous = workspaceRef.current;
    if (current.accountId !== account.id || previous && current.workspaceId !== previous.workspaceId) { lock(); throw Error("Your account or workspace changed. Reload to open the current one."); }
    await putWorkspace(current); assertCurrent(generation); if (snapshotRef.current) adoptSafety(snapshotRef.current.scope, await phoneSafety.load(snapshotRef.current.scope)); setNotice({ text: "Online records refreshed. Your phone draft is still here." });
  });
  const openWorkspace = () => run("Opening private workspace", async generation => {
    if (!account || loading || !snapshotRef.current || locked || checkingIdentity || identityUnverified.current) throw Error("Confirm this page’s account before opening its workspace.");
    if (formChanged) throw Error("Save your phone draft first so your unfinished profile stays available when the workspace opens.");
    const current = workspaceFromResponse(await phoneAPI("/api/phone/workspace", { method: "POST", expectedWorkspaceId: workspaceRef.current?.workspaceId ?? undefined, body: { expectedAccountId: account.id } })); assertCurrent(generation);
    if (current.accountId !== account.id) { lock(); throw Error("Your account changed. Reload before continuing."); }
    // A newly created workspace gets its own scope. Existing drafts remain recoverable; they are never adopted silently.
    if (current.workspaceId !== workspaceRef.current?.workspaceId) { window.location.reload(); return; }
    await putWorkspace(current); assertCurrent(generation); setNotice({ text: "Connected email confirmed. Compare your phone draft with the online profile before saving." });
  });

  const prepare = () => run("Preparing application review", async generation => {
    const data = local(), current = online();
    if (!current.capabilities.liveEnabled) throw Error("Auto Apply is not available on this service yet. Open the employer’s job page and record your application in Saved.");
    if (formChanged || data.profileDirty || data.profile.revision !== current.profile.revision) throw Error("Save or compare your profile online in Profile before preparing an application.");
    if (hasHistoricalText(current.profile)) throw Error("Some historical text needs repair before it can be sent. Your original information is still here.");
    const essentials = profileEssentials(current.profile); if (!Object.values(essentials).every(Boolean)) throw Error("Add your name, a valid email, and a PDF CV in Profile first.");
    if (!selected.length || selected.length > 20) throw Error("Select between one and twenty saved jobs.");
    const answerKey = profileAnswerKey(current.profile, { accountId: current.accountId, workspaceId: current.workspaceId });
    const previewIds = selected.map((_, index) => `00000000-0000-4000-8000-${String(index + 1).padStart(12, "0")}`);
    const previewJobs = selected.map((identity, index) => {
      const job = data.jobs.find(row => jobIdentity(row.url) === identity);
      if (!job) throw Error("A selected bookmark changed. Select your jobs again.");
      return { remoteId: previewIds[index], url: job.url, company: job.company };
    });
    employerReviewRequest(current.workspaceId, previewJobs, employerAnswers, answerKey);
    for (const identity of selected) { const selectedJob = data.jobs.find(row => jobIdentity(row.url) === identity); if (selectedJob) { if (hasHistoricalText(selectedJob)) throw Error("Some historical text needs repair before it can be sent. Your original information is still here."); publicURL(selectedJob.url); } }
    const jobs: Job[] = [];
    for (const identity of selected) {
      const job = data.jobs.find(row => jobIdentity(row.url) === identity); if (!job) throw Error("A selected bookmark changed. Select your jobs again.");
      if (data.records.some(record => record.identity === identity && record.appliedElsewhere)) throw Error("A selected job is already marked applied. Check its record before applying again.");
      const result = await phoneAPI("/api/phone/jobs", { method: "POST", body: { expectedWorkspaceId: current.workspaceId, url: job.url, title: job.title, company: job.company, location: job.location, country: job.country } });
      const saved = jobSchema.parse(result.job); assertCurrent(generation, data.scope); jobs.push({ ...job, remoteId: saved.id });
    }
    const map = new Map(jobs.map(job => [jobIdentity(job.url), job]));
    const updated = { ...data, jobs: data.jobs.map(job => map.get(jobIdentity(job.url)) ?? job) }; await persist(updated, generation);
    const result = await phoneAPI("/api/phone/prepare", { method: "POST", body: employerReviewRequest(current.workspaceId, jobs.map(job => ({ remoteId: job.remoteId!, url: job.url, company: job.company })), employerAnswers, answerKey) });
    const review = planSchema.parse(result.plan); assertCurrent(generation, data.scope); checkReview(review, current.profile, updated.jobs, updated.records); setPlan(review); setReviewAccepted(false); setNotice({ text: "Review prepared. Nothing has been sent. Check every detail below before approving." });
  });
  async function acceptPlanResult(result: Record<string, unknown>, current: Workspace, generation: number, expectedPlanId: string): Promise<Workspace> {
    const nextPlan = planSchema.parse(result.plan);
    if (nextPlan.id !== expectedPlanId) throw Error("The service returned a different application review. Refresh before continuing.");
    assertCurrent(generation); setPlan(nextPlan); setReviewAccepted(false);
    const refreshed = workspaceFromResponse(await phoneAPI("/api/phone/workspace")); assertCurrent(generation);
    if (refreshed.accountId !== current.accountId || refreshed.workspaceId !== current.workspaceId) { lock(); throw Error("Your workspace changed. Reload to continue."); }
    await putWorkspace(refreshed); assertCurrent(generation); return refreshed;
  }
  async function beginBatch(current: Workspace & { workspaceId: string }, planId: string, generation: number, scope: string, resetStop = true): Promise<BatchContext> {
    const safety = await phoneSafety.checkWritable(scope); assertCurrent(generation, scope); adoptSafety(scope, safety);
    if (heldPlan(safety.holds, planId) || stopHoldsInMemory.current.has(`${scope}:${planId}`)) throw Error("You requested Stop for this review. Confirm Stop with the service, then prepare a new review. Its earlier approval cannot be resumed.");
    if (resetStop) { stopRequestedRef.current = false; setStopRequested(false); }
    setBatchPlanId(planId);
    return { generation, scope, accountId: current.accountId, workspaceId: current.workspaceId, planId, stopAttempted: false };
  }
  async function stopBatchOnce(batch: BatchContext, current: Workspace): Promise<Workspace> {
    return stopCapturedBatch(batch, current, {
      readState: () => ({ generation: epoch.current, workspace: workspaceRef.current, identityUnverified: identityUnverified.current }),
      persistHold: () => holdStop(batch.scope, batch.planId),
      confirmHold: async () => { adoptSafety(batch.scope, await phoneSafety.confirm(batch.scope, batch.planId)); },
      post: body => phoneAPI("/api/phone/stop", { method: "POST", body }),
      accept: response => acceptPlanResult(response, current, batch.generation, batch.planId),
      deferRefresh: () => { identityCheckPending.current = true; },
    });
  }
  async function finishBatch(batch: BatchContext, current: Workspace) {
    try { if (stopRequestedRef.current && !batch.stopAttempted) await stopBatchOnce(batch, current); }
    finally { setBatchPlanId(null); }
  }
  async function runApprovedBatch(current: Workspace, batch: BatchContext) {
    const { generation, scope, planId } = batch;
    const result = await continueApprovedPlan(current, planId, {
      advance: async value => {
        assertCurrent(generation, scope);
        const response = await phoneAPI("/api/phone/advance", { method: "POST", body: { expectedWorkspaceId: value.workspaceId, planId } });
        return acceptPlanResult(response, value, generation, planId);
      },
      stop: value => stopBatchOnce(batch, value),
      validate: value => {
        assertCurrent(generation, scope);
        const data = local(), review = value.recoverablePlans.find(item => item.id === planId);
        if (!review || formChanged || data.profileDirty) throw Error("Open the current application review before continuing.");
        if (!value.capabilities.liveEnabled) throw Error("This employer integration is no longer available. Check the current receipts before trying again.");
        checkReview(review, value.profile, [...data.jobs, ...value.jobs], data.records);
      },
      isVisible: () => document.visibilityState === "visible" && !identityUnverified.current,
      shouldStop: () => stopRequestedRef.current,
    });
    const explanations = {
      complete: "This batch has no more queued work. Check each receipt below; an uncertain or rejected outcome is not a confirmed submission.",
      paused: "Processing paused. Return to Apply, refresh the workspace, and continue the approved review when you are ready.",
      waiting: "Processing is waiting for an outcome or employer cooldown. Check the receipts before taking another action.",
      stopped: "Unsent applications stopped. A request already sent may still finish; its outcome will be recorded.",
      limit: "This processing pass is finished. Check the receipts and choose Continue if approved work remains.",
    };
    setNotice({ text: explanations[result.reason] });
    return result;
  }
  const approve = () => run("Submitting approved applications", async generation => {
    const data = local(), current = online();
    if (!plan || !reviewAccepted || formChanged || data.profileDirty) throw Error("Review the saved profile and the exact application details before approving.");
    if (!current.capabilities.liveEnabled) throw Error("This service does not have an active employer integration.");
    checkReview(plan, current.profile, [...data.jobs, ...current.jobs], data.records);
    const batch = await beginBatch(current, plan.id, generation, data.scope);
    try {
      const result = await phoneAPI("/api/phone/submit", { method: "POST", body: { expectedWorkspaceId: current.workspaceId, planId: plan.id, digest: plan.digest, approved: true, reviewSchema: 3 } });
      assertCurrent(generation, data.scope);
      const refreshed = await acceptPlanResult(result, current, generation, plan.id);
      await runApprovedBatch(refreshed, batch);
    } catch (error) {
      if (error instanceof APIError && (error.status === 401 || ["account_changed", "workspace_changed", "sign_in_required"].includes(error.code))) lock();
      throw error;
    } finally { await finishBatch(batch, current); }
  });
  const approveAutoSearch = () => run("Submitting reviewed current-search applications", async generation => {
    const capture = autoSearchRef.current, data = local(), initial = online();
    if (!capture || capture.phase !== "prepared" || capture.scope !== data.scope || capture.accountId !== initial.accountId || capture.workspaceId !== initial.workspaceId ||
        capture.plans.length === 0 || capture.plans.some(review => !capture.confirmedPlanIds.includes(review.id))) {
      throw Error("Open and confirm every exact current-search review before approving applications.");
    }
    if (formChanged || data.profileDirty || !initial.capabilities.liveEnabled) throw Error("Review the saved profile and exact application details before approving.");
    for (const review of capture.plans) {
      const latest = initial.recoverablePlans.find(row => row.id === review.id);
      if (!latest || latest.digest !== review.digest || latest.profileRevision !== review.profileRevision) throw Error("A prepared review changed. Refresh before approving anything.");
      checkReview(review, initial.profile, [...data.jobs, ...initial.jobs], data.records);
    }
    stopRequestedRef.current = false; setStopRequested(false); setAutoSending(true);
    editAutoSearch(capture.id, value => ({ ...value, phase: "sending" }));
    const submitted = new Set<string>(), stopped = new Set<string>();
    let outcome: "complete" | "paused" | "waiting" | "stopped" | "limit" = "complete";
    try {
      for (const review of capture.plans) {
        assertCurrent(generation, capture.scope);
        if (autoSearchRef.current?.id !== capture.id || stopRequestedRef.current) { outcome = "stopped"; break; }
        if (document.visibilityState !== "visible") { outcome = "paused"; break; }
        if (!review.items.some(item => item.state === "ready")) continue;
        const current = online();
        if (current.accountId !== capture.accountId || current.workspaceId !== capture.workspaceId) throw Error("Your workspace changed. Reload before continuing.");
        const batch = await beginBatch(current, review.id, generation, capture.scope, false);
        try {
          if (stopRequestedRef.current) { outcome = "stopped"; break; }
          const result = await phoneAPI("/api/phone/submit", { method: "POST", body: { expectedWorkspaceId: current.workspaceId,
            planId: review.id, digest: review.digest, approved: true, reviewSchema: 3 } });
          submitted.add(review.id);
          assertCurrent(generation, capture.scope);
          const refreshed = await acceptPlanResult(result, current, generation, review.id);
          const progress = await runApprovedBatch(refreshed, batch);
          outcome = progress.reason;
          if (outcome !== "complete") break;
        } finally { await finishBatch(batch, current); if (batch.stopAttempted) stopped.add(review.id); }
      }
      if (stopRequestedRef.current) {
        outcome = "stopped";
        for (const review of capture.plans.filter(value => !submitted.has(value.id) && !stopped.has(value.id))) {
          assertCurrent(generation, capture.scope);
          await holdStop(capture.scope, review.id);
          const current = online();
          const stopped = await phoneAPI("/api/phone/stop", { method: "POST", body: { expectedWorkspaceId: current.workspaceId,
            planId: review.id, onlyIfUnapproved: false } });
          await confirmStopped(stopped, capture.scope, review.id);
        }
        const refreshed = workspaceFromResponse(await phoneAPI("/api/phone/workspace"));
        assertCurrent(generation, capture.scope);
        if (refreshed.accountId !== capture.accountId || refreshed.workspaceId !== capture.workspaceId) throw Error("Your workspace changed. Reload before continuing.");
        await putWorkspace(refreshed);
      }
      editAutoSearch(capture.id, value => ({ ...value, phase: outcome === "complete" ? "complete" : outcome === "stopped" ? "stopped" : "paused" }));
      setNotice({ text: outcome === "complete" ? "Current-search processing finished. Check each receipt; blocked or uncertain outcomes were not confirmed applications."
        : outcome === "stopped" ? "Remaining unsent current-search applications were stopped. Check receipts for any request already in flight."
          : "Current-search processing paused. Check receipts and continue any approved review in Applications before trying again." });
    } catch (error) {
      editAutoSearch(capture.id, value => ({ ...value, phase: "paused" }));
      throw error;
    } finally { setAutoSending(false); setBatchPlanId(null); }
  });
  const continuePlan = (review: Plan) => run("Continuing approved applications", async generation => {
    const data = local(), current = online(); checkReview(review, current.profile, [...data.jobs, ...current.jobs], data.records);
    if (!current.activePlanIds.includes(review.id)) throw Error("This review needs a new approval. Open it and check the details first.");
    const batch = await beginBatch(current, review.id, generation, data.scope);
    try { await runApprovedBatch(current, batch); }
    catch (error) {
      if (error instanceof APIError && (error.status === 401 || ["account_changed", "workspace_changed", "sign_in_required"].includes(error.code))) lock();
      throw error;
    } finally { await finishBatch(batch, current); }
  });
  const stopPlan = (review: Plan) => run("Stopping unsent applications", async generation => {
    const current = online(), scope = snapshotRef.current?.scope;
    if (!scope) throw Error("Open this workspace before stopping its review.");
    await holdStop(scope, review.id);
    const result = await phoneAPI("/api/phone/stop", { method: "POST", body: { expectedWorkspaceId: current.workspaceId, planId: review.id, onlyIfUnapproved: false } });
    await confirmStopped(result, scope, review.id);
    await acceptPlanResult(result, current, generation, review.id);
    setNotice({ text: "Unsent applications stopped. Any request already in flight will still have its outcome recorded." });
  });
  const stopAndCheckReceipt = (planId: string) => run("Stopping and checking pending work", async generation => {
    const current = online();
    if (!current.attempts.some(receipt => receipt.planId === planId && receipt.state === "dispatching")) throw Error("Refresh the receipts to check the current outcome.");
    const scope = snapshotRef.current?.scope; if (!scope) throw Error("Open this workspace before stopping its pending work."); await holdStop(scope, planId);
    const result = await phoneAPI("/api/phone/stop", { method: "POST", body: { expectedWorkspaceId: current.workspaceId, planId, onlyIfUnapproved: false } });
    await confirmStopped(result, scope, planId);
    await acceptPlanResult(result, current, generation, planId);
    setNotice({ text: "Unsent work stopped. A recent request may still finish. If the service can no longer confirm an older request, its receipt says Outcome needs checking and it will not be resent automatically." });
  });

  const confirmHeldStop = (planId: string) => run("Confirming Stop with the service", async generation => {
    const current = online(), scope = snapshotRef.current?.scope; if (!scope) throw Error("Open this workspace before checking Stop.");
    await holdStop(scope, planId);
    const result = await phoneAPI("/api/phone/stop", { method: "POST", body: { expectedWorkspaceId: current.workspaceId, planId, onlyIfUnapproved: false } });
    await confirmStopped(result, scope, planId); await acceptPlanResult(result, current, generation, planId);
    setNotice({ text: "Stop confirmed for this review. Any previously dispatched request keeps its recorded outcome. Prepare a new review if you later choose to apply." });
  });
  async function exportScope(scope: string) {
    if (identityUnverified.current || locked || (account ? !scope.startsWith(`account:${encodeURIComponent(account.id)}:`) : scope !== "guest")) throw Error("Confirm the owner of this browser draft before exporting it.");
    const read = async (action: () => Promise<string>) => { try { return JSON.parse(await action()); } catch (error) { if (error instanceof PhoneVaultError && error.code === "invalid_snapshot") return null; throw error; } };
    const saved = await read(() => exportPhoneSnapshot(scope)), recovery = await read(() => phoneSafety.export(scope));
    if (!saved && !recovery) throw Error("No saved browser data remains for this workspace.");
    return JSON.stringify({ format: "Career Finder browser records", version: 2, scope, exportedAt: new Date().toISOString(), saved, recovery }, null, 2);
  }
  function assertRecordExport(generation: number, data: PhoneSnapshot) {
    assertCurrent(generation, data.scope);
    const current = local(), owner = workspaceRef.current;
    const expectedScope = account ? `account:${encodeURIComponent(account.id)}:${owner?.workspaceId ?? "new"}` : "guest";
    if (current !== data || data.scope !== expectedScope || account && owner?.accountId !== account.id) throw Error("Confirm this account before exporting its saved application records.");
  }
  const exportRecordsCSV = () => run("Exporting application records", async generation => {
    const data = local(); assertRecordExport(generation, data);
    if (!data.records.length) throw Error("Save an application record before exporting a spreadsheet.");
    if (hasHistoricalText(data.records)) throw Error("Export original text and records to keep these historical characters exactly. Repair them before exporting a spreadsheet or calendar reminder.");
    const value = applicationRecordsCSV(data.records, t);
    assertRecordExport(generation, data);
    download(value, "Career-Finder-application-records.csv", "text/csv;charset=utf-8");
    setNotice({ text: "Spreadsheet download started. It includes private notes; keep it private. Your saved data is unchanged." });
  });
  const exportFollowUp = (record: ApplicationRecord) => run("Preparing calendar reminder", async generation => {
    const data = local(); assertRecordExport(generation, data);
    if (!data.records.includes(record) || !civilDate(record.followUpDate)) throw Error("Open this job’s saved follow-up date again before exporting.");
    if (hasHistoricalText(record)) throw Error("Export original text and records to keep these historical characters exactly. Repair them before exporting a spreadsheet or calendar reminder.");
    const captured = { ...record };
    const value = await followUpCalendar(captured, t);
    assertRecordExport(generation, data);
    if (!same(data.records.find(value => value.identity === captured.identity), captured)) throw Error("This follow-up changed. Open its saved record before exporting again.");
    download(value, "Career-Finder-follow-up.ics", "text/calendar;charset=utf-8");
    setNotice({ text: "Calendar download started. Open the file to import it if you choose. Later date changes do not update it; alerts depend on your calendar settings." });
  });
  const clearPhoneData = () => run("Clearing phone data", async generation => {
    const confirmed = dialog; if (confirmed?.kind !== "clear") return;
    const scope = confirmed.scope;
    const assertClearCurrent = () => {
      assertCurrent(generation);
      // A damaged main vault may have no open snapshot. Keep its explicit reset
      // available, while binding the confirmation to the same account/workspace.
      const currentScope = snapshotRef.current?.scope ?? (account ? `account:${encodeURIComponent(account.id)}:${workspaceRef.current?.workspaceId ?? "new"}` : "guest");
      if (confirmed.generation !== generation || scope !== currentScope || locked || checkingIdentity) throw Error("This page changed while the request was running. Reload before continuing.");
    };
    assertClearCurrent();
    const clearing = { scope }; clearingRecovery.current = clearing;
    let cleared = false;
    try {
      const safety = await phoneSafety.clearRecovery(scope); assertClearCurrent();
      // If the main reset fails, show the completed recovery removal accurately
      // and keep the still-open edits, their dirty flags and recovery identities.
      setSafetyState(safety); setSafetyError("");
      await removePhoneSnapshot(scope);
      cleared = true; assertClearCurrent();
      setFormChanged(false); setEditorDraft(null); profileRecoveryId.current = null; recordRecoveryId.current = null;
      window.location.reload();
    } finally {
      // A committed reset stays fenced even if its UI became stale. Only this
      // attempt may release its guard when storage did not finish clearing.
      if (!cleared && clearingRecovery.current === clearing) clearingRecovery.current = null;
    }
  });
  const restoreRecovery = (draft: RecoveryDraft) => run("Opening recovered edits", async generation => {
    const data = local(); await preserveUnfinished(data.scope, unfinished()); assertCurrent(generation, data.scope);
    // Other tabs may open the same source copy. Only this editor owns the fork,
    // so its later save/discard cannot remove another tab's unfinished edits.
    const recovered = { ...draft, id: crypto.randomUUID(), savedAt: new Date().toISOString() };
    const safety = await phoneSafety.recover(data.scope, recovered); assertCurrent(generation, data.scope); adoptSafety(data.scope, safety);
    recordRecoveryLifecycle.current.editorVersion++;
    if (recovered.profile) {
      profileRecoveryId.current = recovered.id;
      setProfileConflicts(mergeFields(null, recovered.profile, data.profile, profileFields).conflicts);
      setProfile(recovered.profile); setFormChanged(true); setDialog(null); navigate("profile");
    } else if (recovered.record) {
      const { job, original, existed, draft } = recovered.record;
      recordRecoveryId.current = recovered.id;
      refreshRecord({ kind: "record", job, record: original, existed, scope: data.scope, editorId: recovered.id }, draft, data);
    }
    else if (recovered.jobLink) { setEditorDraft(null); setDialog({ kind: "add", draft: recovered.jobLink, scope: data.scope, editorId: recovered.id }); setDialogDirty(true); setConfirmDialogDiscard(false); }
    setReviewAccepted(false); setNotice({ text: "Recovered edits are open. Your saved information is unchanged until you choose Save. Compare the saved version first." });
  });

  // Native dialogs make the rest of the page inert. Keep recovery in the open editor.
  useLayoutEffect(() => {
    if (busy) return;
    const editor = retryEditor.current ?? storageRetryButton.current?.closest("dialog");
    retryEditor.current = null;
    if (!editor?.isConnected || editor.matches("dialog:not([open])") || checkingIdentity || identityUnverified.current || locked) return;
    const owner = editor.ownerDocument, active = owner.activeElement;
    if (!owner.hasFocus() || active?.isConnected && active !== owner.body && active !== owner.documentElement && active !== editor) return;
    // After React removes the chosen action, prefer the next decision, then
    // the active editor. Never steal focus from a control the user selected.
    const target = storageRetryButton.current ?? editor.querySelector<HTMLElement>("[data-merge-choice]") ??
      editor.querySelector<HTMLElement>("dialog form input, dialog form select, dialog form textarea, input[autocomplete='given-name']") ??
      editor.querySelector("h1");
    if (target && editor.contains(target) && !target.matches(":disabled") && !target.closest("[hidden], [inert]")) target.focus();
  }, [busy, storageProblem, checkingIdentity, locked, profileConflicts, dialog]);

  const checkSavedData = storageProblem && !["damaged", "unsupported"].includes(storageCode) && <button className="button secondary" disabled={Boolean(busy)} ref={storageRetryButton} onClick={event => { retryEditor.current = event.currentTarget.closest("dialog, main"); void retryStorage(); }}>{t("Check saved data and keep edits")}</button>;
  const discardConfirmation = confirmDialogDiscard && <section className="phone-warning" role="alert"><h3 ref={discardHeading} tabIndex={-1}>{t("Discard these unsaved changes?")}</h3><p>{t("Your earlier saved information will stay. The unfinished changes in this form will be lost.")}</p><div className="phone-dialog-actions"><button className="button secondary" onClick={keepEditing}>{t("Keep editing")}</button><button className="button danger" onClick={() => void discardDialogEdits()}>{t("Discard changes")}</button></div></section>;

  const jobs = snapshot?.jobs ?? [], records = snapshot?.records ?? [], recordsByID = new Map(records.map(record => [record.identity, record]));
  const recordJobs = records.filter(record => !jobs.some(job => jobIdentity(job.url) === record.identity)).map(jobFromRecord);
  const shownJobs = [...jobs, ...recordJobs].filter(job => {
    const record = recordsByID.get(jobIdentity(job.url));
    return matchesSavedList(job, record, savedQuery, savedFilter, savedStage);
  }).sort((a,b) => savedFilter === "followups" ? (recordsByID.get(jobIdentity(a.url))?.followUpDate ?? "").localeCompare(recordsByID.get(jobIdentity(b.url))?.followUpDate ?? "") : 0);
  const savedEmpty = savedListEmptyMessage({ query: savedQuery, view: savedFilter, stage: savedStage });
  const detailRecord = dialog?.kind === "details" ? recordsByID.get(jobIdentity(dialog.job.url)) : undefined;
  const onlineOnlyJobs = workspace?.jobs.filter(job => !jobs.some(localJob => jobIdentity(localJob.url) === jobIdentity(job.url))) ?? [];
  const recoverableDrafts = safetyState.recovery;
  const due = records.filter(record => record.followUpDate && record.followUpDate <= today() && record.stage !== "closed").length;
  const ready = Object.values(profileEssentials(profile)).every(Boolean);
  const cannotSave = Boolean(busy || loading || locked || checkingIdentity || storageProblem || !snapshot);
  const autoCapacity = autoSearch && workspace?.accountId === autoSearch.accountId && workspace.workspaceId === autoSearch.workspaceId
    ? currentSearchCapacity(autoSearch.selection.eligible, workspace) : null;
  const autoReadyCount = autoSearch?.plans.reduce((count, review) => count + review.items.filter(item => item.state === "ready").length, 0) ?? 0;
  const autoPlanItems = new Map(autoSearch?.plans.flatMap(review => review.items.map(item => [jobIdentity(item.job.url), item] as const)) ?? []);
  const hasLegacyText = useMemo(() => hasHistoricalText({ workspace, profile, snapshot }), [workspace, profile, snapshot]);
  const recoveryURL = readIssue?.recovery?.accountId === account?.id ? readRecoveryURL(readIssue?.recovery ?? null) : null;
  const originalRead = workspace ? readEvidence(workspace)?.read : null;
  const originalRecoveryURL = originalRead?.accountId === account?.id ? readRecoveryURL(originalRead ?? null) : null;
  const profilesDiffer = workspace && (profile.revision !== workspace.profile.revision || snapshot?.profileDirty);
  const searchSources = distinctDiscoverySources(boardsTouched ? filters.sources : filters.sources.length ? filters.sources : catalog?.defaults ?? []);
  const usingSuggestedBoards = !boardsTouched && !filters.sources.length;
  const saudiEmployers = catalog?.sources.filter(source => source.employerCountry === "SA" && discoverySourceKey(source.boardUrl) === source.id) ?? [];
  const searchSourceNames = searchSources.map(id => catalog?.sources.find(source => source.id === discoverySourceKey(id))?.name ?? id);
  const savedRoleSuggestions = [...new Set((snapshot?.profile.targetRoles ?? []).map(role => role.trim()).filter(Boolean))].slice(0, 3);
  const incompleteSearch = Boolean(searchPage && (searchPage.status !== "complete" || searchPage.limited || searchPage.sources.some(source => source.limited || source.error || ["stale", "unavailable"].includes(source.status))));
  const offerSaudiEmployers = Boolean(searchPage && searchPage === freshSearchPage && !restored && !incompleteSearch
    && !searchPage.jobs.length && !searchPage.totalMatches && !searchPage.nextCursor && !boardsTouched && !filters.sources.length
    && ["riyadh", "الرياض"].includes(filters.location.trim().toLowerCase())
    && searchedFilters && same({ ...filters, sources: searchSources }, searchedFilters)
    && catalog?.defaults.length && saudiEmployers.length <= catalog.maxSources
    && saudiEmployers.some(source => !catalog.defaults.includes(source.id))
    && same(searchPage.sources.map(source => source.id), catalog.defaults));
  const localResultLimitReached = Boolean(searchPage?.nextCursor && searchPage.jobs.length >= 200);
  const newSearchIDs = new Set(searchNewResult?.newIds ?? []);
  const shownSearchJobs = (searchPage?.jobs ?? []).filter(job => !showNewOnly || newSearchIDs.has(job.id));
  const newSearchCount = (searchPage?.jobs ?? []).filter(job => newSearchIDs.has(job.id)).length;
  const hasSearchComparison = Boolean(searchNewResult?.comparedSourceIds.length);
  const searchSummary = [
    incompleteSearch ? t("This search is incomplete. Review the source details, or retry the same search.") : localResultLimitReached ? "" : t("Search complete."),
    localResultLimitReached ? t("You have viewed 200 results. Refine the job title, location, or employer boards to narrow your search.") : "",
  ].filter(Boolean).join(" ");

  return <div className="phone-shell">
    <a className="skip-link" href="#phone-main" onClick={event => {
      const main = event.currentTarget.ownerDocument.getElementById("phone-main");
      if (main) { event.preventDefault(); main.focus(); }
    }}>{t("Skip to content")}</a>
    <header className="phone-header"><a className="phone-brand" href="/phone"><span className="brand-icon"><BrandMark /></span><span>{t("Career Finder")}<small>{t("Job search and applications")}</small></span></a><div className="phone-header-actions">{!account && <button className="header-signin" onClick={() => setDialog({ kind: "signin" })}>{t("Sign in")}</button>}<button type="button" className="header-settings" lang={language === "ar" ? "en" : "ar"} aria-label={t(language === "ar" ? "Switch to English" : "Switch to Arabic")} onClick={() => { if (!setLanguagePreference(language === "ar" ? "en" : "ar")) setNotice({ text: "Language changed for this visit, but this browser could not save it for next time.", error: true }); }}>{language === "ar" ? "English" : "العربية"}</button><button className={`header-settings${tab === "settings" ? " is-current" : ""}`} aria-label={t("Open Settings")} aria-current={tab === "settings" ? "page" : undefined} onClick={() => navigate("settings")}><Settings2 size={20} aria-hidden="true" /><span>{t("Settings")}</span></button></div></header>
    <main id="phone-main" tabIndex={-1} className={`phone-main phone-tab-${tab}`}><OAuthFeedback />
      <div className={`phone-page-heading${tab === "saved" && !checkingIdentity && !locked ? " phone-saved-heading" : ""}`}>
        <h1 ref={heading} tabIndex={-1}>{t(titles[tab])}</h1>
        {tab === "saved" && !checkingIdentity && !locked ? <div className="phone-saved-heading-actions">
          <p>{savedJobsLabel(jobs.length, language)}</p>
          <button className="text-button" disabled={cannotSave} onClick={openAddJob}><Plus size={18} aria-hidden="true" />{t("Add job link")}</button>
        </div> : tab !== "apply" && <p>{t(subtitles[tab])}</p>}
      </div>
      {notice && !checkingIdentity && !locked && <div className={`phone-notice ${notice.error ? "is-error" : ""}`} role={notice.error ? "alert" : "status"}><p>{t(notice.text, notice.values?.map(value => formatNumber(value, language)))}</p><button className="icon-button" onClick={() => setNotice(null)} aria-label={t("Dismiss message")}><X size={18} aria-hidden="true" /></button></div>}
      {busy && <div className="phone-progress" role="status"><LoaderCircle className="spin" size={18} aria-hidden="true" /><span>{t(busy)}…{autoCaptureProgress && <> {t("{0} of {1} results checked", [formatNumber(autoCaptureProgress.checked, language), formatNumber(autoCaptureProgress.total, language)])}{autoCaptureProgress.waiting && <> · {t("Waiting for the public search limit")}</>}</>}</span>{batchPlanId || autoSending ? <button className="text-button danger-text" disabled={stopRequested} onClick={() => { stopRequestedRef.current = true; setStopRequested(true); const scope = snapshotRef.current?.scope; if (scope && batchPlanId) void holdStop(scope, batchPlanId).catch(() => undefined); }}>{stopRequested ? t("Stopping after this request…") : t("Stop after current request")}</button> : busy.includes("Searching") || busy.includes("Loading more") || busy === "Checking all current search results" ? <button className="text-button" onClick={() => searchAbort.current?.abort()}>{t("Cancel")}</button> : null}</div>}
      {checkingIdentity && <section className="phone-warning" role="status"><h2>{t("Confirming your account")}</h2><p>{t("Your private details stay hidden while we check this page’s connection. Any unfinished edits remain here.")}</p>{notice?.error && <p role="alert">{t(notice.text)}</p>}<button className="button secondary full" disabled={Boolean(busy)} onClick={() => identityCheckRef.current()}>{t("Check account again")}</button>{recoveryURL && <a className="button secondary full" href={recoveryURL}>{t("Download complete recovery copy")}</a>}</section>}
      {locked && <section className="phone-warning"><h2>{t("Open your current account")}</h2><p>{t("This page is no longer connected to the account it opened with. Its private details are hidden.")}</p><a className="text-button" href="/connect" target="_blank" rel="noopener noreferrer">{t("Open sign-in in another tab")}</a>{recoveryStatus && <p role="status">{t(recoveryStatus)}</p>}{notice?.error && <p role="alert">{t(notice.text)}</p>}{hasQuarantinedEdits && <><p>{t("Sign in with the original account in another tab, then recover or export your unfinished edits here.")}</p><div className="phone-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => void recoverLocked()}>{t("Recover original account edits")}</button><button className="button secondary" disabled={Boolean(busy)} onClick={() => void recoverLocked(true)}>{t("Export original account edits")}</button></div></>}<button className="text-button" onClick={() => window.location.reload()}>{t("Reload current account")}</button></section>}
      {!checkingIdentity && !locked && readIssue && <section className="phone-warning" role="alert"><p>{t(readIssue.message)}</p><div className="phone-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => void refreshWorkspace()}>{t("Refresh online records")}</button>{recoveryURL && <a className="button secondary" href={recoveryURL}>{t("Download complete recovery copy")}</a>}</div></section>}
      {!checkingIdentity && !locked && hasLegacyText && <section className="phone-warning"><HistoricalTextNotice value={{ workspace, profile, snapshot }} /><button className="button secondary" disabled={Boolean(busy)} onClick={() => void run("Exporting recovery copy", async generation => {
        assertCurrent(generation); const current = workspaceRef.current, saved = snapshotRef.current;
        if (account && current?.accountId !== account.id) throw Error("Confirm this account before exporting its saved data.");
        const evidence = current ? readEvidence(current) : null;
        const transport = evidence ? { ...evidence.read, exportCursor: undefined } : null;
        download(JSON.stringify({ format: "Career Finder historical text recovery", version: 1, scope: saved?.scope, transport, legacyText: evidence?.legacyText ?? [], originalWorkspace: current, originalDraft: saved, unfinishedProfile: profile, originalText: historicalTextFields({ current, saved, profile }) }, null, 2), "Career-Finder-historical-recovery.json");
      })}>{t("Export original text and records")}</button>{originalRecoveryURL && <a className="button secondary" href={originalRecoveryURL}>{t("Download complete recovery copy")}</a>}<p className="phone-note">{t("Keep this recovery file private. It includes original saved details.")}</p></section>}
      {!checkingIdentity && !locked && workspace?.deleting && <section className="phone-warning"><h2>{t("Account deletion is in progress")}</h2><p>{t("New online changes are paused. Finish deletion in Account; your phone records stay separate.")}</p><a className="button secondary full" href="/account">{t("Open Account")}</a></section>}
      {storageProblem && !checkingIdentity && !locked && <section className="phone-warning"><h2>{t("Your saved data needs attention")}</h2><p>{t(storageProblem)}</p><p>{t("Any previously saved draft remains unchanged. Unfinished edits are separate. Export a recovery copy and keep this browser’s data until recovery is complete. An encrypted recovery file may still need the key stored in this browser.")}</p><div className="phone-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => void run("Exporting recovery copy", async generation => { assertCurrent(generation); if (locked || account && workspaceRef.current?.accountId !== account.id) throw Error("Confirm this account before exporting its saved data."); const scope = snapshotRef.current?.scope ?? (account ? `account:${encodeURIComponent(account.id)}:${workspaceRef.current?.workspaceId ?? "new"}` : "guest"); const value = await exportPhoneSnapshot(scope); assertCurrent(generation); download(value, "Career-Finder-phone-recovery.json"); })}>{t("Export saved recovery copy")}</button><button className="button secondary" disabled={Boolean(busy)} onClick={() => void run("Exporting unfinished edits", async () => exportUnfinished())}>{t("Export unfinished edits")}</button>{dialog?.kind !== "add" && dialog?.kind !== "record" && checkSavedData}<button className="text-button" onClick={() => window.location.reload()}>{t("Reload page")}</button><button className="text-button danger-text" onClick={() => setDialog({ kind: "clear", scope: snapshotRef.current?.scope ?? (account ? `account:${encodeURIComponent(account.id)}:${workspaceRef.current?.workspaceId ?? "new"}` : "guest"), generation: epoch.current })}>{t("Reset this phone’s data")}</button></div></section>}
      {loading && <p className="phone-note" role="status">{t("Opening your private saved information…")}</p>}
      {!checkingIdentity && !locked && safetyError && <section className="phone-warning" role="alert"><h2>{t("Private recovery needs attention")}</h2><p>{t(safetyError)}</p><div className="phone-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => void run("Exporting unfinished edits", async () => exportUnfinished())}>{t("Export unfinished edits")}</button><button className="button secondary" disabled={Boolean(busy)} onClick={() => void run("Checking private recovery", async generation => { const data = local(); await preserveUnfinished(data.scope, unfinished()); const value = await phoneSafety.load(data.scope); assertCurrent(generation, data.scope); adoptSafety(data.scope, value); })}>{t("Check recovery again")}</button></div></section>}
      {!checkingIdentity && !locked && recoverableDrafts.length > 0 && <details className="phone-card phone-disclosure"><summary>{t("Recover unfinished edits ")}<span>{t("Private recovery drafts kept for this workspace: {0}", [formatNumber(recoverableDrafts.length, language)])}</span></summary><p className="phone-note">{t("Recovery copies do not replace saved records or upload anything. Open one to compare, restore, export, or discard it.")}</p>{recoverableDrafts.map(draft => <button key={draft.id} className="phone-settings-link" disabled={Boolean(busy)} onClick={() => setDialog({ kind: "recover", draft })}><span>{draft.profile ? t("Profile draft") : draft.jobLink ? <><bdi>{displayHistoricalText(draft.jobLink.title) || t("Job link draft")}</bdi>{draft.jobLink.company && <> · <bdi>{displayHistoricalText(draft.jobLink.company)}</bdi></>}</> : <><bdi>{displayHistoricalText(draft.record?.job.title)}</bdi> · <bdi>{displayHistoricalText(draft.record?.job.company)}</bdi></>}<small>{t("Saved ")}<bdi>{displayTime(draft.savedAt)}</bdi></small></span><ChevronRight size={18} aria-hidden="true" /></button>)}</details>}


      {!checkingIdentity && !locked && tab === "search" && <>
        <p className="visually-hidden" role="status" aria-live="polite" aria-atomic="true">{!rightsScope && !busy && searchPage ? t(shownSearchJobs.length === 1 ? "{0} job shown. {1}" : "{0} jobs shown. {1}", [formatNumber(shownSearchJobs.length, language), searchSummary]) : ""}</p>
        <div className="phone-discovery-layout"><div className="phone-search-primary">{rightsScope ? <RightsScopedSearchOptions onAdd={openAddJob} disabled={cannotSave} /> : <form ref={searchForm} className="phone-search-card" onSubmit={event => { event.preventDefault(); void searchJobs("new", true); }}>
          <label>{t("Job title or keyword")}<div className="phone-input-icon"><Search size={19} aria-hidden="true" /><input dir="auto" autoComplete="off" maxLength={120} placeholder={t("e.g. Designer, nurse, sales")} value={filters.query} onChange={event => editFilter("query", event.target.value)} /></div></label>
          {savedRoleSuggestions.length > 0 && <div className="phone-profile-search"><p className="phone-note">{t("Choose a job title from your saved profile")}</p><div className="phone-suggestions">{savedRoleSuggestions.map(role => <button type="button" key={role} onClick={() => editFilter("query", role)}><bdi>{displayHistoricalText(role)}</bdi></button>)}</div><p className="phone-note">{t("This fills the job title only. Choose Search jobs to run the search.")}</p></div>}
          <label>{t("Location ")}<span className="optional">{t("optional")}</span><input dir="auto" maxLength={100} placeholder={t("City, country, or region")} value={filters.location} onChange={event => editFilter("location", event.target.value)} /></label>
          <label className="phone-check"><input type="checkbox" checked={filters.remoteOnly} onChange={event => editFilter("remoteOnly", event.target.checked)} /><span>{t("Remote jobs only")}</span></label>
          <details ref={searchOptions} className="phone-search-options"><summary><span className="phone-search-options-heading"><SlidersHorizontal size={17} aria-hidden="true" /><span>{t(" Search options ")}</span><span className="phone-search-board-count">{t("Boards: {0}", [formatNumber(searchSources.length, language)])}</span></span>
            {searchSourceNames.length > 0 && <span className="phone-search-coverage"><span className="visually-hidden">{t("Selected employer boards:")} </span>{searchSourceNames.map((name, index) => <span key={searchSources[index]}>{index > 0 ? language === "ar" ? "، " : ", " : ""}<bdi>{displayHistoricalText(name)}</bdi></span>)}</span>}
          </summary><p className="phone-note">{t("Searches titles, employers and available summaries.")}</p><p className="phone-note">{t("Search up to four employer boards at a time. These results cover the boards you choose, not every job available.")}</p>
            {catalog && saudiEmployers.length > 0 && saudiEmployers.length <= catalog.maxSources && (
              <button type="button" className="text-button" onClick={() => {
                const next = distinctDiscoverySources([...(usingSuggestedBoards ? [] : searchSources), ...saudiEmployers.map(source => source.id)]);
                if (next.length > catalog.maxSources) {
                  setNotice({ text: "Uncheck other boards to add these employers.", error: true });
                  return;
                }
                setBoardsTouched(true);
                editFilter("sources", next);
                setNotice(null);
              }}>
                <span>{usingSuggestedBoards ? t("Select Saudi employers only") : t("Add Saudi employers")} · {saudiEmployers.map((source, index) => <span key={source.id}>{index > 0 && (language === "ar" ? "، " : ", ")}<bdi>{source.name}</bdi></span>)}</span>
              </button>
            )}
            {catalog?.sources.map(source => <label className="phone-check" key={source.id}><input type="checkbox" checked={searchSources.some(value => discoverySourceKey(value) === source.id)} onChange={event => { const next = event.target.checked ? [...searchSources, source.id] : searchSources.filter(id => discoverySourceKey(id) !== source.id); if (next.length <= 4) { setBoardsTouched(true); editFilter("sources", next); } else setNotice({ text: "Choose up to four employer boards at a time.", error: true }); }} /><span dir="auto">{source.name}</span></label>)}
            {searchSources.filter(source => !catalog?.sources.some(known => known.id === discoverySourceKey(source))).map(source => <label className="phone-check" key={source}><input type="checkbox" checked onChange={() => { setBoardsTouched(true); editFilter("sources", searchSources.filter(value => value !== source)); }} /><span dir="auto">{source}</span></label>)}
            <label>{t("Another employer’s board ")}<span className="optional">{t("optional")}</span><input type="url" dir="ltr" maxLength={2048} value={customBoard} onChange={event => setCustomBoard(event.target.value)} onKeyDown={event => { if (event.key !== "Enter" || event.nativeEvent.isComposing || event.keyCode === 229) return; event.preventDefault(); addEmployerBoard(); }} placeholder="https://jobs.lever.co/employer" autoCapitalize="none" autoCorrect="off" /></label><button type="button" className="button secondary full" onClick={addEmployerBoard}>{t("Add employer board")}</button><p className="phone-note">{t("Use a public Lever or Greenhouse employer board link. Other job pages can be added directly in Saved.")}</p>
          </details>
          <button className="button primary full" type="submit" disabled={Boolean(busy)}><Search size={18} aria-hidden="true" />{t("Search jobs")}</button>
        </form>}
        {!rightsScope && catalogError && <p className="phone-inline-note">{t(catalogError)} {t(" You can still add an employer board link under Search options.")}</p>}
        </div><aside className={`phone-search-aside${!rightsScope && searchPage ? " has-results" : ""}`} aria-label={t("Your search workspace")}><section className="search-companion"><span className="search-companion-icon"><Bookmark size={23} aria-hidden="true" /></span><h2>{t("Saved jobs and profile")}</h2><p>{t("Save jobs, add notes and follow-up dates, and prepare your profile.")}</p><div className="workspace-shortcuts"><button onClick={() => navigate("saved")}><span><strong>{formatNumber(jobs.length, language)}</strong>{t(jobs.length === 1 ? "Saved job" : "Saved jobs")}</span><ArrowRight size={18} aria-hidden="true" /></button><button onClick={() => navigate("profile")}><span>{t("Your profile")}<strong>{ready ? t("Essentials ready") : t("Add your essentials")}</strong></span><ArrowRight size={18} aria-hidden="true" /></button></div></section>
        {!rightsScope && <a className="phone-link-card" href={linkedInSearch(filters)} target="_blank" rel="noopener noreferrer"><div><strong>{t("Search on LinkedIn")}</strong><span>{t("Open the same title and location on LinkedIn")}</span></div><ArrowUpRight size={21} aria-hidden="true" /></a>}
        {due > 0 && <button className="phone-link-card phone-followup-link" onClick={() => { setSavedQuery(""); setSavedFilter("followups"); setSavedStage("all"); navigate("saved"); }}><div><strong>{t("Follow-ups due: {0}", [formatNumber(due, language)])}</strong><span>{t("Review follow-up dates")}</span></div><ChevronRight size={21} aria-hidden="true" /></button>}
        </aside></div>
        {!rightsScope && (!searchPage ? <section className="phone-empty"><p className="phone-kicker">{t("EXAMPLE SEARCHES")}</p><h2>{t("Search by job field")}</h2><p>{t("Choose an example below or enter a job title above.")}</p><div className="phone-suggestions">{["Customer service", "Software", "Healthcare"].map(value => <button key={value} onClick={() => editFilter("query", value)}>{t(value)}</button>)}</div><button type="button" className="text-button" onClick={chooseEmployerBoards}>{t("Choose employer boards")}</button></section> : <section aria-label={t("Job search results")} className="phone-results">
          <div className="phone-section-heading"><h2 ref={searchResultsHeading} tabIndex={-1}>{restored ? t("Previous results") : t("Search results")}</h2><span>{showNewOnly ? t("{0} of {1} shown", [formatNumber(shownSearchJobs.length, language), formatNumber(searchPage.jobs.length, language)]) : t("{0} shown", [formatNumber(searchPage.jobs.length, language)])}</span></div>
          <p className="phone-search-coverage">{t("Results from:")} {searchPage.sources.map((source, index) => <span key={source.id}>{index > 0 ? language === "ar" ? "، " : ", " : ""}<bdi>{source.name}</bdi></span>)}</p>
          {!restored && <div className="phone-inline-note"><strong>{t("Auto Apply for this search")}</strong><p>{t("Check every returned page of this current search, then review exact employer destinations and your saved profile before approving anything. Future jobs are never included.")}</p><button type="button" className="button secondary" disabled={Boolean(busy) || loading || locked || checkingIdentity || !snapshot} onClick={() => void captureCurrentSearch()}>{t("Check all current results")}</button></div>}
          {searchPage.status !== "unavailable" && <p className="phone-note">{t("Search from ")}<bdi>{displayTime(searchPage.generatedAt)}</bdi>. {restored ? t("Search again to check current openings.") : t("An employer may close or change a job after this check.")}</p>}
          {searchedFilters && !same({ ...filters, sources: searchSources }, searchedFilters) && <p className="phone-inline-note">{t("Search again to use your changed filters.")}</p>}
          {hasSearchComparison && <section className="phone-search-updates" aria-label={t("New since my last search")}>
            <div><strong>{t(newSearchCount === 1 ? "{0} role new to this search" : "{0} roles new to this search", [formatNumber(newSearchCount, language)])}</strong><p className="phone-note">{t("First seen in this search, based on history saved on this phone.")}</p></div>
            <div className="phone-segmented" role="group" aria-label={t("Filter search results")}><button type="button" aria-pressed={!showNewOnly} onClick={() => setShowNewOnly(false)}>{t("All results")}</button><button type="button" aria-pressed={showNewOnly} onClick={() => setShowNewOnly(true)}>{t("New only")}</button></div>
            {searchNewResult?.coverageLimited && <p className="phone-note">{t("This count covers the boards we could compare. Other results may need a complete check first.")}</p>}
          </section>}
          {searchNewResult?.baselineReset && <p className="phone-inline-note">{t("Older search history reached this phone’s limit. A fresh baseline is kept without marking old openings as new.")}</p>}
          {incompleteSearch && searchPage.jobs.length > 0 && <div className="phone-inline-note" role="status"><p>{t("This search is incomplete. Review the source details, or retry the same search.")}</p>{searchedFilters && <button className="text-button" disabled={Boolean(busy) || loading || locked || checkingIdentity} onClick={() => void searchJobs("retry")}>{t("Retry this search")}</button>}</div>}
          {searchPage.sources.filter(source => source.error || ["stale", "unavailable"].includes(source.status)).map(source => <div className="phone-source-note" key={source.id}><strong><bdi>{source.name}</bdi></strong><a className="text-button" href={source.boardUrl} target="_blank" rel="noopener noreferrer">{t("Open employer page ")}<span className="visually-hidden"><bdi>{source.name}</bdi></span></a>{source.status === "stale" && <p>{t("Showing an earlier check of this board.")}</p>}{(source.error?.message || source.status !== "stale") && <p>{source.error?.message ? t(source.error.message) : t("This board could not provide current results.")}</p>}</div>)}
          {!searchPage.jobs.length && <DiscoveryEmptyState status={searchPage.status === "complete" && incompleteSearch ? "partial" : searchPage.status} busy={Boolean(busy) || loading || locked || checkingIdentity} onRetry={searchedFilters ? () => void searchJobs("retry") : undefined} onChooseBoards={chooseEmployerBoards} onSearchSaudiEmployers={offerSaudiEmployers ? () => void searchJobs("new", true, saudiEmployers.map(source => source.id)) : undefined} retryComplete={restored} />}
          {showNewOnly && !shownSearchJobs.length && searchPage.jobs.length > 0 && <div className="phone-empty compact"><h3>{t("No openings are new in the results compared.")}</h3><button type="button" className="text-button" onClick={() => setShowNewOnly(false)}>{t("Show all results")}</button></div>}
          {shownSearchJobs.map(job => <JobCard key={jobIdentity(job.url)} newToSearch={newSearchIDs.has(job.id)} job={{ ...job, country: job.country ?? "" }} saved={jobs.some(saved => jobIdentity(saved.url) === jobIdentity(job.url))} onSave={() => void saveJob({ ...job, country: job.country ?? "" })} onDetails={() => setDialog({ kind: "details", job: { ...job, country: job.country ?? "" } })} busy={cannotSave} />)}
          {localResultLimitReached && <p className="phone-inline-note">{t("You have viewed 200 results. Refine the job title, location, or employer boards to narrow your search.")}</p>}
          {restored && !incompleteSearch && searchPage.jobs.length > 0 && searchedFilters && <button className="button secondary full" disabled={Boolean(busy) || loading || locked || checkingIdentity} onClick={() => void searchJobs("retry")}>{t("Retry this search")}</button>}
          {searchPage.nextCursor && !restored && !localResultLimitReached && <button className="button secondary full" disabled={Boolean(busy)} onClick={() => void searchJobs("more")}>{t("Load more jobs")}</button>}
          {searchPage.limited && <p className="phone-note">{t("Some boards have more jobs than can be checked at once. Open an employer’s website for its complete list.")}</p>}
          <p className="phone-note">{discoveryNoticeText(searchPage.notice, t)}</p>
        </section>)}
      </>}

      {!checkingIdentity && !locked && tab === "saved" && <SavedComparison key={snapshot?.scope ?? ""} jobs={jobs} records={records} disabled={Boolean(busy || loading || !snapshot)}>{({ toolbar, choice }) => <>
        {onlineOnlyJobs.length > 0 && <details className="phone-card phone-disclosure"><summary>{t("Saved online, not on this phone ")}<span>{onlineOnlyJobs.length} {onlineOnlyJobs.length === 1 ? t("job") : t("jobs")} {t(" available to copy")}</span></summary><p className="phone-note">{t("Jobs added on another device stay available here. Copy only the bookmarks you want on this phone; previously removed bookmarks are not restored automatically.")}</p>{onlineOnlyJobs.map(job => <div className="phone-recoverable" key={job.id}><h3 dir="auto">{displayHistoricalText(job.title)}</h3><p className="phone-note"><bdi>{displayHistoricalText(job.company)}</bdi> · <bdi>{displayHistoricalText(job.location) || t("Location not specified")}</bdi></p><button className="button secondary" disabled={cannotSave} onClick={() => void saveJob({ ...job, remoteId: job.id })}>{t("Copy bookmark to this phone")}</button></div>)}</details>}

        {(jobs.length > 0 || records.length > 0) && <div className="phone-segmented" aria-label={t("Filter saved jobs")}>{([ ["all","All"], ["applied","Applied"], ["followups","Follow-ups"] ] as const).map(([value,label]) => <button key={value} aria-pressed={savedFilter === value} onClick={() => setSavedFilter(value)}>{t(label)}</button>)}</div>}
        {(jobs.length > 0 || records.length > 0) && <label className="phone-saved-stage"><span>{t("Application stage")}</span><select value={savedStage} onChange={event => { const value = event.target.value; if (value === "all" || (stages as readonly string[]).includes(value)) setSavedStage(value as SavedStage); }}><option value="all">{t("All stages")}</option>{stages.map(stage => <option key={stage} value={stage}>{t(stageNames[stage])}</option>)}</select></label>}
        {(jobs.length > 0 || records.length > 0) && <label className="phone-saved-search"><span className="visually-hidden">{t("Find a saved job, employer or note")}</span><input type="search" dir="auto" maxLength={200} value={savedQuery} onChange={event => setSavedQuery(event.target.value)} placeholder={t("Find a job, employer or note")} /></label>}
        {toolbar}
        {!shownJobs.length ? <section className="phone-empty"><span className="empty-symbol"><Bookmark size={28} aria-hidden="true" /></span><h2>{t(savedEmpty.title)}</h2><p>{t(rightsScope && !savedEmpty.clear ? "Save a job link from any public employer page." : savedEmpty.detail)}</p>{savedEmpty.clear && <button className="button secondary" onClick={() => { setSavedQuery(""); setSavedFilter("all"); setSavedStage("all"); recoverPhoneFocus(heading.current?.closest(".phone-shell") ?? null); }}>{t("Clear search and filters")}</button>}{!savedEmpty.clear && <button className="button primary" disabled={rightsScope && cannotSave} onClick={() => rightsScope ? openAddJob() : navigate("search")}>{t(rightsScope ? "Add job link" : "Explore jobs ")}<ArrowRight size={18} aria-hidden="true" /></button>}</section> : <div className="phone-saved-list">{shownJobs.map(job => {
          const identity = jobIdentity(job.url), record = recordsByID.get(identity), bookmarked = jobs.some(saved => jobIdentity(saved.url) === identity);
          const opening = [job.title, job.company, job.location].map(displayHistoricalText).filter(Boolean).join(" · ");
          return <article className="phone-card phone-saved-card" key={identity}><div className="phone-saved-card-head"><p className="phone-company" dir="auto">{displayHistoricalText(job.company)}</p>{choice(job)}</div><h2 dir="auto"><button className="job-title-button" aria-label={opening} onClick={() => setDialog({ kind: "details", job })}>{displayHistoricalText(job.title)}</button></h2>{job.location && <p className="phone-job-location"><bdi>{displayHistoricalText(job.location)}</bdi></p>}{!bookmarked && <p className="phone-note">{t("Application record · bookmark removed")}</p>}<RecordSummary record={record} />{record?.followUpDate && record.followUpDate <= today() && record.stage !== "closed" && <p className="phone-due">{t("Follow-up due")}</p>}<div className="phone-actions"><button className="button secondary" aria-label={t("Edit application record: {0}", [opening])} disabled={cannotSave} onClick={() => editRecord(job)}>{t("Edit application record")}</button><a className="text-button" aria-label={t("Open job: {0}", [opening])} href={job.url} target="_blank" rel="noopener noreferrer">{t("Open job ")}<ArrowUpRight size={16} aria-hidden="true" /></a></div></article>;
        })}</div>}
        {records.length > 0 && <p className="phone-note">{t("Stages, follow-up dates, and notes stay on this phone. They are your own records; employer-confirmed submissions appear in Apply.")}</p>}
      </>}</SavedComparison>}

      {!checkingIdentity && !locked && tab === "apply" && <>
        {autoSearch && autoSearch.scope === snapshot?.scope && autoSearch.accountId === (account?.id ?? null) && <section className="phone-card phone-auto-search" aria-label={t("Auto Apply for this search")}>
          <div className="phone-section-heading"><h2>{t("Auto Apply for this search")}</h2><button type="button" className="text-button" disabled={Boolean(busy)} onClick={() => setAutoSearch(null)}>{t("Close summary")}</button></div>
          <p className="phone-note">{t("These are the returned results of the search checked at ")}<bdi>{displayTime(autoSearch.frozen.generatedAt)}</bdi>. {t("Future jobs and later searches are not included.")}</p>
          <p className="phone-note">{t("Search terms:")} <bdi>{autoSearch.frozen.filters.query || t("Any job title")}</bdi> · {t("Location:")} <bdi>{autoSearch.frozen.filters.location || t("Any location")}</bdi> · {autoSearch.frozen.filters.remoteOnly ? t("Remote only") : t("Any work mode")}</p>
          <p className="phone-note">{t("Employer boards:")} {autoSearch.frozen.sources.map((source, index) => <span key={source.id}>{index ? language === "ar" ? "، " : ", " : ""}<bdi>{source.name}</bdi></span>)}</p>
          <dl className="phone-review-data"><dt>{t("Matched results reported by boards")}</dt><dd>{formatNumber(autoSearch.frozen.totalMatches, language)}</dd><dt>{t("Unique current results checked")}</dt><dd>{formatNumber(autoSearch.frozen.jobs.length, language)}</dd><dt>{t("Eligible for automatic review")}</dt><dd>{formatNumber(autoSearch.selection.eligible.length, language)}</dd><dt>{t("Stale results")}</dt><dd>{formatNumber(autoSearch.selection.stale, language)}</dd><dt>{t("Need employer-site application")}</dt><dd>{formatNumber(autoSearch.selection.unavailable, language)}</dd><dt>{t("Already applied or pending review")}</dt><dd>{formatNumber(autoSearch.selection.alreadyTracked, language)}</dd><dt>{t("Prior outcomes needing a check")}</dt><dd>{formatNumber(autoSearch.selection.uncertain, language)}</dd>{autoSearch.selection.expiredReviews > 0 && <><dt>{t("Expired reviews needing new approval")}</dt><dd>{formatNumber(autoSearch.selection.expiredReviews, language)}</dd></>}{autoSearch.frozen.duplicateResults > 0 && <><dt>{t("Duplicate links removed")}</dt><dd>{formatNumber(autoSearch.frozen.duplicateResults, language)}</dd></>}</dl>
          <details className="phone-disclosure" onToggle={event => setAutoDispositionsOpen(event.currentTarget.open)}><summary>{t("Disposition of every current result")}</summary>{autoDispositionsOpen && <ul className="phone-auto-dispositions">{autoSearch.selection.dispositions.map(({ job, kind }) => {
            const reviewed = autoPlanItems.get(jobIdentity(job.url));
            const label = kind === "uncertain" ? "Prior outcome needs checking; no automatic resend"
              : kind === "tracked" ? "Already applied or in an earlier active review"
                : kind === "stale" ? "Stale result; open employer page"
                  : kind === "unavailable" ? "Employer-site application required"
                    : reviewed?.state === "blocked" ? "Blocked by exact employer review"
                      : reviewed && ["sending", "paused", "complete", "stopped"].includes(autoSearch.phase) ? "Reviewed; check current receipts"
                        : reviewed ? "Ready only after exact approval"
                          : kind === "expired" ? "Earlier review expired; new approval needed" : "Eligible for exact review";
            return <li key={jobIdentity(job.url)}><a href={job.url} target="_blank" rel="noopener noreferrer"><bdi>{job.title}</bdi> · <bdi>{job.company}</bdi></a><span>{t(label)}</span>{reviewed?.state === "blocked" && reviewed.reason && <small>{presentEmployerRequirement(reviewed.reason, t, language)}</small>}</li>;
          })}</ul>}</details>
          {(autoSearch.frozen.status !== "complete" || autoSearch.frozen.limited) && <p className="phone-inline-note">{t("Some boards were incomplete or limited. These counts cover every result returned for this check, not unseen openings on employer sites.")}</p>}
          {autoSearch.selection.eligible.length === 0 && <p className="phone-inline-note">{t(rightsScope ? "No current result can be sent automatically. Use the employer links in this summary to apply directly." : "No current result can be sent automatically. Open the original job results to apply on employer sites or save jobs for your records.")}</p>}
          {autoSearch.phase === "captured" && autoSearch.selection.eligible.length > 0 && <>
            {workspace?.workspaceId && workspace.accountId === autoSearch.accountId && workspace.workspaceId === autoSearch.workspaceId && !autoCapacity && <p className="phone-inline-note" role="alert">{t("Workspace capacity could not be verified. Refresh online records before preparing reviews; no applications were sent.")}</p>}
            {autoCapacity && !autoCapacity.enough && <div className="phone-inline-note" role="alert"><p>{t("The entire eligible set exceeds this workspace's capacity. Narrow the search deliberately; nothing was sent.")}</p><dl className="phone-review-data"><dt>{t("New online job slots needed / available")}</dt><dd>{formatNumber(autoCapacity.requiredJobs, language)} / {formatNumber(autoCapacity.availableJobs, language)}</dd><dt>{t("Reviews needed / available")}</dt><dd>{formatNumber(autoCapacity.requiredPlans, language)} / {formatNumber(autoCapacity.availablePlans, language)}</dd><dt>{t("Possible attempt slots needed / available")}</dt><dd>{formatNumber(autoCapacity.requiredAttempts, language)} / {formatNumber(autoCapacity.availableAttempts, language)}</dd><dt>{t("Service attempt slots needed / available")}</dt><dd>{formatNumber(autoCapacity.requiredAttempts, language)} / {formatNumber(autoCapacity.availableServiceAttempts, language)}</dd></dl></div>}
            {!workspace?.workspaceId || workspace.accountId !== autoSearch.accountId || workspace.workspaceId !== autoSearch.workspaceId ? <p className="phone-inline-note">{t("Sign in and open your private workspace before preparing these exact results.")}</p>
              : !workspace.capabilities.liveEnabled ? <p className="phone-inline-note">{t("No employer integration is active for automatic applications. Your original results remain available.")}</p>
                : !workspace.confirmedEmail || workspace.emailUpdateRequired ? <p className="phone-inline-note">{t("Automatic applications require a verified account email. Check Profile before preparing reviews.")}</p>
                  : workspace.profile.email.trim().toLowerCase() !== workspace.confirmedEmail.trim().toLowerCase() ? <p className="phone-inline-note">{t("The application email must match your signed-in account.")}</p>
                  : formChanged || snapshot?.profileDirty || !Object.values(profileEssentials(workspace.profile)).every(Boolean) ? <p className="phone-inline-note">{t("Save or compare your complete profile and PDF CV online before preparing these reviews.")}</p>
                    : autoCapacity?.enough && <button type="button" className="button primary full" disabled={cannotSave || Boolean(safetyError)} onClick={() => void prepareAutoSearch()}>{t("Prepare every eligible result for review")}</button>}
          </>}
          {autoSearch.phase === "preparing" && <p className="phone-note">{t("Preparing exact reviews. Nothing has been sent to an employer.")} {t("{0} of {1} eligible jobs checked", [formatNumber(autoSearch.preparedJobs, language), formatNumber(autoSearch.selection.eligible.length, language)])}</p>}
          {autoSearch.phase === "paused" && <p className="phone-inline-note">{t("This current-search sequence paused. No further application will be sent automatically. Check saved reviews and receipts before continuing any approved review.")}</p>}
          {autoSearch.plans.length > 0 && <div className="phone-auto-reviews"><h3>{t("Exact employer reviews")}</h3><p className="phone-note">{t("Open every review to check the employer job page, profile, CV, answers and permissions. Unanswered permission questions stay unanswered. Only choices for the current profile are used, including a deliberate No.")}</p>{autoSearch.plans.map((review, index) => <details className="phone-disclosure" key={review.id} onToggle={event => { const opened = event.currentTarget.open; setAutoOpenReviews(previous => opened ? [...new Set([...previous, review.id])] : previous.filter(id => id !== review.id)); }}><summary>{t("Review {0}: {1} jobs", [formatNumber(index + 1, language), formatNumber(review.items.length, language)])} · {t("{0} ready", [formatNumber(review.items.filter(item => item.state === "ready").length, language)])}</summary>{autoOpenReviews.includes(review.id) && <><ReviewDetails plan={review} />{autoSearch.phase === "prepared" && <label className="phone-check"><input type="checkbox" checked={autoSearch.confirmedPlanIds.includes(review.id)} onChange={event => editAutoSearch(autoSearch.id, value => ({ ...value, confirmedPlanIds: event.target.checked ? [...value.confirmedPlanIds, review.id] : value.confirmedPlanIds.filter(id => id !== review.id) }))} /><span>{t("I checked this exact review, including every destination, profile detail, CV, answer and permission.")}</span></label>}</>}</details>)}</div>}
          {autoSearch.phase === "prepared" && <><p className="phone-note">{t("{0} jobs are ready across all exact reviews. Blocked jobs will not be sent.", [formatNumber(autoReadyCount, language)])}</p>{autoReadyCount > 0 ? <button type="button" className="button primary full" disabled={cannotSave || Boolean(safetyError) || autoSearch.confirmedPlanIds.length !== autoSearch.plans.length} onClick={() => void approveAutoSearch()}>{t("Approve and submit these exact reviews")}</button> : <p className="phone-inline-note">{t("No applications are ready to send from these reviews. Check each blocked reason above.")}</p>}</>}
          {autoSearch.phase === "sending" && <p className="phone-note">{t("Only the approved current-search reviews are processing. Stop prevents remaining unsent work.")}</p>}
          {autoSearch.phase === "complete" && <p className="phone-inline-note">{t("Current-search processing finished. Check each receipt below for its actual outcome.")}</p>}
          {autoSearch.phase === "stopped" && <p className="phone-inline-note">{t("Remaining unsent work was stopped. Check receipts for any request already in flight.")}</p>}
          <div className="phone-actions">{!rightsScope && <button type="button" className="button secondary" disabled={Boolean(busy)} onClick={() => navigate("search")}>{t("View original search results")}</button>}<button type="button" className="text-button" disabled={Boolean(busy)} onClick={() => navigate("profile")}>{t("Review profile and CV")}</button></div>
        </section>}
        {!workspace?.capabilities.liveEnabled && <ApplicationGuide profile={profile} hasJobs={jobs.length > 0 || records.length > 0} searchUnavailable={rightsScope} addDisabled={cannotSave} onJobs={() => { if (rightsScope && jobs.length === 0 && records.length === 0) { openAddJob(); return; } setSavedQuery(""); setSavedFilter("all"); setSavedStage("all"); navigate(jobs.length > 0 || records.length > 0 ? "saved" : "search"); }} onProfile={() => navigate("profile")} />}
        {workspace?.capabilities.liveEnabled && <section className="phone-card phone-apply-intro"><div className="phone-apply-intro-heading"><ShieldCheck size={24} aria-hidden="true" /><h2>{t("Review before applying")}</h2></div><p>{t("Check the job, your CV, and the exact details before anything is sent.")}</p><Readiness profile={profile} /><div className="phone-apply-profile">{profile.resume && <p className="phone-selected-cv"><FileText size={16} aria-hidden="true" /><bdi>{displayHistoricalText(profile.resume.name)}</bdi></p>}<button className="text-button" onClick={() => navigate("profile")}>{t("Review profile and CV")}<ArrowRight size={17} aria-hidden="true" /></button></div></section>}
        {!account ? <details className="phone-card phone-disclosure"><summary>{t("Save your profile online")}</summary><p className="phone-note">{t("Sign in to save a profile online and use available employer integrations. Saving links and keeping your own records work without an account.")}</p><SignInOptions destination="phone" /></details> : !workspace?.workspaceId ? <section className="phone-card"><h2>{t("Open your private workspace")}</h2><p>{t("Your profile is uploaded only when you choose Save profile online.")}</p><button className="button primary full" disabled={Boolean(busy) || loading || locked} onClick={() => void openWorkspace()}>{t("Create private workspace")}</button></section> : <>
          {!workspace.capabilities.liveEnabled && <details className="phone-card phone-disclosure"><summary>{t("Applying from Career Finder")}</summary><p className="phone-note">{t("Sending applications from this app requires an available employer integration. You can still apply on the employer’s website using the steps above.")}</p></details>}
          {workspace.capabilities.liveEnabled && !plan && <section className="phone-card"><h2>{t("Choose jobs to review")}</h2><p className="phone-note">{t("Up to 20 saved jobs. Each employer must support this service before it can receive an application.")}</p>{jobs.map(job => { const identity = jobIdentity(job.url), applied = recordsByID.get(identity)?.appliedElsewhere; return <label key={identity} className="phone-check phone-job-choice"><input type="checkbox" disabled={Boolean(busy) || (Boolean(applied) && !selected.includes(identity))} checked={selected.includes(identity)} onChange={event => { setSelected(previous => event.target.checked ? [...previous, identity] : previous.filter(value => value !== identity)); setReviewAccepted(false); }} /><span><bdi>{displayHistoricalText(job.title)}</bdi><small><bdi>{displayHistoricalText(job.company)}</bdi>{applied ? t(" · Already marked applied") : ""}</small>{job.location && <small className="phone-job-choice-location"><bdi>{displayHistoricalText(job.location)}</bdi></small>}</span></label>; })}{selected.map(identity => { const job = jobs.find(value => jobIdentity(value.url) === identity); if (!job) return null; const answerIdentity = employerAnswerIdentity(job); const stored = employerAnswers.profileKey === activeAnswerKey ? employerAnswers.byIdentity[answerIdentity] : undefined; const answer = stored ?? { comments: "" }; const editAnswer = (change: Partial<SavedEmployerAnswer>) => { setEmployerAnswers(previous => saveEmployerAnswer(previous, activeAnswerKey, answerIdentity, change)); setReviewAccepted(false); }; return <fieldset className="phone-employer-answers" key={identity} disabled={Boolean(busy)}><legend><bdi>{displayHistoricalText(job.company)}</bdi> · <bdi>{displayHistoricalText(job.title)}</bdi>{job.location && <> · <bdi>{displayHistoricalText(job.location)}</bdi></>}</legend><label>{t("Additional information for this employer ")}<span className="optional">{t("optional")}</span><textarea dir="auto" rows={3} maxLength={5000} value={answer.comments} onChange={event => editAnswer({ comments: event.target.value })} /></label><label>{t("Allow this employer to process my application data when it asks for consent.")}<select value={stored?.consentStore === undefined ? "" : stored.consentStore ? "yes" : "no"} onChange={event => editAnswer({ consentStore: event.target.value === "" ? undefined : event.target.value === "yes" })}><option value="">{t("Unanswered")}</option><option value="yes">{t("Yes")}</option><option value="no">{t("No")}</option></select></label><label>{t("Allow this employer to contact me about future opportunities when it asks for that permission.")}<select value={stored?.consentMarketing === undefined ? "" : stored.consentMarketing ? "yes" : "no"} onChange={event => editAnswer({ consentMarketing: event.target.value === "" ? undefined : event.target.value === "yes" })}><option value="">{t("Unanswered")}</option><option value="yes">{t("Yes")}</option><option value="no">{t("No")}</option></select></label></fieldset>; })}<p className="phone-note">{t("Review each employer’s privacy policy and exact answers on the next screen. Sending requires a separate approval.")}</p><button className="button primary full" disabled={cannotSave || Boolean(safetyError) || !selected.length} onClick={() => void prepare()}>{t("Prepare review")}</button></section>}
          {plan && <section className="phone-review"><div className="phone-section-heading"><h2>{t("Review your application")}</h2><button className="text-button" disabled={Boolean(busy)} onClick={() => { setPlan(null); setReviewAccepted(false); }}>{t("Close")}</button></div><p className="phone-note">{plan.stopped ? t("This review was stopped.") : t("Review expires {0}.", [displayTime(plan.expiresAt)])}</p><ReviewDetails plan={plan} />{hasHistoricalText(plan) && <p className="phone-warning">{t("This historical review contains text that needs repair. You can view or stop it. Repair the affected details and prepare a new review before applying.")}</p>}{!plan.stopped && plan.items.some(item => ["ready","rate_limited"].includes(item.state)) && <div className="phone-card"><label className="phone-check"><input type="checkbox" checked={reviewAccepted} onChange={event => setReviewAccepted(event.target.checked)} /><span>{t("I checked each employer, CV, link, answer, and permission above. I approve these exact details being sent.")}</span></label><button className="button primary full" disabled={cannotSave || Boolean(safetyError) || heldPlan(safetyState.holds, plan.id) || !reviewAccepted || !workspace.capabilities.liveEnabled || hasHistoricalText(plan) || hasHistoricalText(workspace.profile)} onClick={() => void approve()}>{t("Approve and submit")}</button><button className="text-button danger-text" disabled={Boolean(busy)} onClick={() => void stopPlan(plan)}>{t("Stop unsent applications")}</button></div>}</section>}
          {safetyState.holds.some(hold => !hold.confirmed) && <section className="phone-warning"><h2>{t("Stop needs confirmation")}</h2><p>{t("You requested Stop for the reviews below. Their earlier approvals are held on this browser, including after reload. Check the service before preparing a new review; a request already sent may still finish.")}</p>{safetyState.holds.filter(hold => !hold.confirmed).map(hold => <div className="phone-recoverable" key={hold.planId}><p>{t("Stop requested ")}<bdi>{displayTime(hold.requestedAt)}</bdi></p><button className="button secondary" disabled={Boolean(busy)} onClick={() => void confirmHeldStop(hold.planId)}>{t("Confirm Stop with the service")}</button></div>)}</section>}
          {workspace.recoverablePlans.length > 0 && <section className="phone-card"><h2>{t("Saved reviews")}</h2>{workspace.recoverablePlans.map(review => <div className="phone-recoverable" key={review.id}><p><strong>{jobsLabel(review.items.length, language)}</strong><span>{t("Prepared ")}<bdi>{displayTime(review.createdAt)}</bdi></span></p><div className="phone-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => { setPlan(review); setReviewAccepted(false); }}>{t("Open review")}</button>{workspace.activePlanIds.includes(review.id) && <button className="button primary" disabled={cannotSave || Boolean(safetyError) || heldPlan(safetyState.holds, review.id) || hasHistoricalText(review) || hasHistoricalText(workspace.profile)} onClick={() => void continuePlan(review)}>{t("Continue approved applications")}</button>}<button className="text-button danger-text" disabled={Boolean(busy)} onClick={() => void stopPlan(review)}>{t("Stop unsent work")}</button></div></div>)}</section>}
          <section className="phone-receipts"><div className="phone-section-heading"><h2>{t("Application history")}</h2><button className="icon-button" disabled={Boolean(busy)} onClick={() => void refreshWorkspace()} aria-label={t("Refresh application history")}><RefreshCw size={19} aria-hidden="true" /></button></div>{!workspace.attempts.length ? <div className="phone-empty compact"><p>{t("No application records yet.")}</p></div> : workspace.attempts.map(receipt => <article className={`phone-card phone-receipt ${receipt.state === "uncertain" ? "needs-attention" : ""}`} key={receipt.id}><p className="phone-receipt-status">{isConfirmedLiveReceipt(receipt) && <Check size={17} aria-hidden="true" />}{t(receiptLabel(receipt))}</p><h3 dir="auto">{displayHistoricalText(receipt.title)}</h3><p dir="auto">{displayHistoricalText(receipt.company)}</p><p className="phone-note"><bdi>{displayTime(receipt.createdAt)}</bdi></p><ApplicationDetails resumeName={receipt.resumeName} profileRevision={receipt.profileRevision} />{receipt.state === "ready" && receipt.dispatchCount === 0 && !receipt.dispatchedAt && <p className="phone-note">{t("Nothing has been submitted from this draft.")}</p>}{receipt.state === "ready" && receipt.profileRevision != null && receipt.profileRevision !== workspace.profile.revision && <p className="phone-inline-note">{t("Your profile has changed since this draft. Prepare a new review before approving.")}</p>}{receipt.state === "confirmed" && receipt.applicationId && receipt.applicationId.trim().length > 0 && !hasUnpairedText(receipt.applicationId) && <p className="phone-note">{t(isConfirmedLiveReceipt(receipt) ? "Employer reference: " : "Test reference (not sent): ")}<bdi>{displayHistoricalText(receipt.applicationId)}</bdi></p>}{receipt.error?.message && <p className="phone-note">{presentEmployerRequirement(receipt.error.message, t, language)}</p>}{receipt.state === "uncertain" && <p className="phone-inline-note">{t("Check with the employer before applying again. Career Finder will not automatically resend an uncertain application.")}</p>}{receipt.retryAt && <p className="phone-note">{t("Review again after ")}<bdi>{formatDateTime(receipt.retryAt, language, "medium")}</bdi>.</p>}{receipt.state === "dispatching" && <div className="phone-inline-note"><p>{t("A request may still be in flight. Stopping prevents other unsent jobs and checks whether an older request needs manual follow-up.")}</p><button className="text-button danger-text" disabled={Boolean(busy)} onClick={() => void stopAndCheckReceipt(receipt.planId)}>{t("Stop unsent work and check")}</button></div>}<a href={receipt.url} target="_blank" rel="noopener noreferrer">{t("Open employer page ")}<ArrowUpRight size={15} aria-hidden="true" /></a></article>)}{workspace.attempts.some(receipt => receipt.state !== "ready") && <button className="button secondary full" disabled={Boolean(busy)} onClick={() => void run("Exporting submission receipts", async generation => { const current = online(); const data = await phoneAPI(`/api/phone/receipts?expectedWorkspaceId=${encodeURIComponent(current.workspaceId)}`); assertCurrent(generation); download(JSON.stringify(data, null, 2), "Career-Finder-submission-receipts.json"); })}><Download size={17} aria-hidden="true" />{t("Export receipts")}</button>}<p className="phone-note">{t("Confirmed means the employer’s system returned an application ID. It does not mean recruiter review, an interview, or a job offer.")}</p></section>
        </>}
      </>}

      {!checkingIdentity && !locked && tab === "profile" && <>
        <div className="profile-context"><ShieldCheck size={19} aria-hidden="true" /><p>{t(!workspace?.workspaceId ? "Phone draft only. Saved drafts stay in this browser after closing the app. Export a copy in Settings before clearing browser data." : profilesDiffer || formChanged ? "This phone draft has changes that are not confirmed online. Compare it with the last checked online profile before saving. Export a copy in Settings before replacing either version." : "The last checked online profile is saved in your workspace. New edits stay in this browser until Save profile online succeeds.")}</p><button className="text-button" onClick={() => navigate("settings")}>{t("Data and recovery settings")}<ChevronRight size={16} aria-hidden="true" /></button></div>
        {account && !workspace?.workspaceId && !locked && <section className="phone-inline-note"><p>{t("Create your workspace before saving a profile online. Any earlier phone draft stays separate until you choose to copy its details.")}</p><button className="button primary full" disabled={Boolean(busy) || loading} onClick={() => void openWorkspace()}>{t("Create private workspace")}</button></section>}
        {workspace?.workspaceId && !workspace.confirmedEmail && <section className="phone-inline-note"><p>{t("LinkedIn did not provide a verified email for this workspace. You can save your own profile and CV, but automatic applications require a verified account email. Typing an address in Profile does not verify it.")}</p></section>}
        {workspace?.emailUpdateRequired && <section className="phone-warning"><h2>{t("Your connected email changed")}</h2><p>{t("Confirm ")}<bdi dir="ltr">{workspace.accountEmail}</bdi> {t(" before preparing another application.")}</p><button className="button primary full" disabled={Boolean(busy) || loading} onClick={() => void openWorkspace()}>{t("Confirm connected email")}</button></section>}
        {(profilesDiffer || formChanged && workspace?.workspaceId) && <section className="phone-inline-note"><p>{profile.revision !== workspace?.profile.revision ? t("Your online profile changed. Compare it with your phone draft before replacing either version.") : t("You have a phone draft. Save it online when you want to use it for applications.")}</p><button className="text-button" disabled={Boolean(busy)} onClick={() => setDialog({ kind: "versions" })}>{t("Compare profile versions")}</button></section>}
        {workspace?.workspaceId && workspace.profileSuggestion && snapshot?.scope && Object.keys(linkedInFillChanges(profile,workspace.profileSuggestion)).length > 0 && <section className="phone-inline-note"><p>{t("LinkedIn has basic details available for empty profile fields. Review them before copying anything into this phone draft.")}</p><button className="button secondary" disabled={cannotSave} onClick={() => setDialog({ kind: "linkedin-suggestion", accountId: workspace.accountId, workspaceId: workspace.workspaceId!, scope: snapshot.scope, suggestion: { ...workspace.profileSuggestion! }, confirmedEmail: workspace.confirmedEmail })}>{t("Review LinkedIn details")}</button></section>}
        {snapshot && profileConflicts.map(key => <FieldConflict key={key} label={profileFields[key]} saved={snapshot.profile[key]} draft={profile[key]} disabled={cannotSave} choose={(saved, trigger) => resolveProfileConflict(key, saved, trigger)} />)}
        <fieldset className="phone-form-fieldset" disabled={cannotSave || profileConflicts.length > 0}><ProfileEditor profile={profile} onChange={value => { setProfile(previous => ({ ...previous, ...value })); setFormChanged(true); setReviewAccepted(false); }} onPDF={readPDF} onSaveLocal={saveLocalProfile} onSaveOnline={saveOnlineProfile} accountEmail={workspace?.accountEmail} hasWorkspace={Boolean(workspace?.workspaceId)} busy={Boolean(busy)} changed={formChanged} /></fieldset>
        <button className="phone-link-card" onClick={() => navigate("settings")}><div><strong>{t("Looking for account or privacy controls?")}</strong><span>{t("Appearance, sign-in connections and data exports are in Settings.")}</span></div><Settings2 size={21} aria-hidden="true" /></button>
      </>}

      {tab === "settings" && <div className="phone-settings-grid">
        <ThemeSettings />
        <LanguageSettings />
        {account && !checkingIdentity && !locked && !loading && workspace?.accountId !== account.id && <section className="phone-warning" role="status"><h2>{t("Confirm your account")}</h2><p>{t("We could not confirm which account is open. Your account details stay hidden until this page checks again.")}</p><div className="phone-actions"><button className="button secondary" onClick={() => window.location.reload()}>{t("Reload and check account")}</button><a className="text-button" href="/connect" target="_blank" rel="noopener noreferrer">{t("Open sign-in in another tab")}</a></div></section>}
        {!checkingIdentity && !locked && !loading && (!account || workspace?.accountId === account.id) && <section className="phone-card settings-account"><div className="settings-section-heading"><span className="settings-section-icon"><UserRound size={21} aria-hidden="true" /></span><div><h2>{t("Account & connections")}</h2><p>{t("One workspace, with the sign-in methods you choose.")}</p></div></div>
          <section className="phone-account-card"><span className="phone-account-icon"><UserRound size={23} aria-hidden="true" /></span><div><strong>{account ? t("Your private workspace") : t("Start on this phone")}</strong><p>{account ? account.email ? <bdi dir="ltr">{account.email}</bdi> : t("LinkedIn email unavailable") : t("No account needed to save links or keep a shortlist.")}</p></div>{account && <a className="icon-button" href="/account" aria-label={t("Manage your account")}><ChevronRight size={21} aria-hidden="true" /></a>}</section>
          {!account && <button className="phone-link-card" onClick={() => setDialog({ kind: "signin" })}><div><strong>{t("Sign in for an online workspace")}</strong><span>{t("Choose an available secure sign-in method")}</span></div><ArrowRight size={20} aria-hidden="true" /></button>}
          {!account && <SignInOptions destination="phone" />}
          {account && <a className="phone-settings-link" href="/account"><span>{t("Manage online workspace")}<small>{t("Connected devices, files and account controls")}</small></span><ChevronRight size={19} aria-hidden="true" /></a>}
        </section>}
        {!checkingIdentity && !locked && !loading && (!account || workspace?.accountId === account.id) && account && <div className="settings-connections"><ProviderConnections accountId={account.id} /></div>}
        {!checkingIdentity && !locked && !loading && (!account || workspace?.accountId === account.id) && <>
        <section className="phone-card phone-data-tools"><h2>{t("Your saved data")}</h2><p>{t("Phone drafts, unfinished recovery copies, and private notes are encrypted in this browser. Clearing browser data can remove them. Export a readable JSON copy for your records; it cannot be automatically restored into the app.")}</p><button className="button secondary full" disabled={Boolean(busy) || loading || locked || checkingIdentity || !snapshot} onClick={() => void run("Exporting phone data", async generation => { const data = snapshotRef.current; if (!data) return; const value = await exportScope(data.scope); assertCurrent(generation, data.scope); download(value, "Career-Finder-phone-data.json"); setNotice({ text: "Your export includes saved and recovery data, including private notes and any CV copies. Keep it private." }); })}><Download size={18} aria-hidden="true" />{t("Export phone data")}</button>{Boolean(snapshot?.records.length) && <details className="phone-disclosure"><summary>{t("Spreadsheet export")}</summary><p className="phone-note">{t("Includes saved application stages, dates, private notes and filename notes, without your profile or PDF contents. Formula-like cells get a Text: marker; the JSON export keeps original text.")}</p><p className="phone-note">{t("To keep leading zeros and number-like text, import quoted fields as text or set text columns to Text. Use JSON for original values.")}</p><button className="button secondary full" disabled={cannotSave} onClick={() => void exportRecordsCSV()}><Download size={18} aria-hidden="true" />{t("Export application records (CSV)")}</button></details>}{formChanged && <button className="button secondary full" disabled={Boolean(busy)} onClick={() => void run("Exporting unfinished edits", async () => exportUnfinished())}>{t("Export current unfinished edits")}</button>}{account && <><a className="phone-settings-link" href="/account"><span>{t("Manage account, PDFs, and online exports")}</span><ChevronRight size={18} aria-hidden="true" /></a><button className="phone-settings-link" disabled={Boolean(busy)} onClick={() => void refreshWorkspace()}><span>{t("Refresh online records")}</span><RefreshCw size={17} aria-hidden="true" /></button></>}{olderDrafts.length > 0 && <details className="phone-old-drafts"><summary>{t("Earlier drafts for this account")}</summary><p className="phone-note">{t("Earlier workspaces stay separate. Export their records or erase their personal browser drafts individually.")}</p>{olderDrafts.map(row => <div className="phone-recoverable" key={row.scope}><p>{t("Draft saved ")}<bdi>{displayTime(row.updatedAt)}</bdi></p><div className="phone-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => void run("Exporting earlier phone draft", async generation => { const value = await exportScope(row.scope); assertCurrent(generation); download(value, "Career-Finder-earlier-phone-draft.json"); })}>{t("Export earlier draft")}</button><button className="text-button danger-text" disabled={Boolean(busy)} onClick={() => setDialog({ kind: "clear-old", scope: row.scope, updatedAt: row.updatedAt })}>{t("Erase earlier draft")}</button></div></div>)}</details>}<button className="phone-settings-link danger-text" disabled={Boolean(busy) || loading || locked} onClick={() => setDialog({ kind: "clear", scope: snapshotRef.current?.scope ?? (account ? `account:${encodeURIComponent(account.id)}:${workspaceRef.current?.workspaceId ?? "new"}` : "guest"), generation: epoch.current })}><span>{t("Clear this phone’s saved data")}</span><Trash2 size={17} aria-hidden="true" /></button></section>
        </>}
        <section className="phone-card phone-install-help"><h2>{t("Add Career Finder to your phone")}</h2>{installPrompt && <button className="button primary full" onClick={async () => { const prompt = installPrompt; setInstallPrompt(null); try { await prompt.prompt(); } catch { setNotice({ text: "Use your browser menu to add Career Finder to the home screen.", error: true }); } }}>{t("Add to home screen")}</button>}<p><strong>{t("iPhone:")}</strong> {t(" open in Safari, tap Share, then Add to Home Screen. Keep Open as Web App on if offered.")}</p><p><strong>{t("Android:")}</strong> {t(" open the browser menu and choose Add to Home screen or Install app, if offered.")}</p><p className="phone-note">{t("An internet connection is needed to confirm your account. You can also build the native apps from source.")}</p><div className="phone-actions"><a className="button primary full" href={IPHONE_SOURCE_URL} target="_blank" rel="noopener noreferrer">{t("View iPhone source")}</a><a className="button secondary full" href={ANDROID_SOURCE_URL} target="_blank" rel="noopener noreferrer">{t("View Android source")}</a></div></section>
        <section className="phone-card settings-help"><div className="settings-section-heading"><span className="settings-section-icon"><HelpCircle size={21} aria-hidden="true" /></span><div><h2>{t("Help and support")}</h2><p>{t("Read setup instructions, recovery steps and privacy information.")}</p></div></div><a className="phone-settings-link" href="/support"><span>{t("Help & support")}<small>{t("Getting started, saving work, and recovery")}</small></span><ArrowUpRight size={18} aria-hidden="true" /></a><a className="phone-settings-link" href="/privacy"><span>{t("Privacy & your data")}<small>{t("What is saved, where it stays, and your choices")}</small></span><ChevronRight size={18} aria-hidden="true" /></a><a className="phone-settings-link" href="/connect"><span>{t("Connect the native app")}<small>{t("Set up another device with a private connection code")}</small></span><ChevronRight size={18} aria-hidden="true" /></a>{account && workspace?.accountId === account.id && !loading && !checkingIdentity && !locked && <div className="settings-signout"><SignOutButton accountId={account.id} className="text-button" /></div>}</section>
      </div>}
    </main>
    <nav ref={navRef} className="phone-bottom-nav" aria-label={t("App sections")}>{tabs.map(item => <button key={item.id} disabled={loading && item.id !== "settings"} aria-current={tab === item.id ? "page" : undefined} onClick={() => navigate(item.id)}><item.icon size={22} strokeWidth={tab === item.id ? 2.3 : 1.7} aria-hidden="true" /><span>{t(item.label)}</span>{item.id === "saved" && due > 0 && <span className="phone-nav-dot" aria-label={t("Follow-ups due: {0}", [formatNumber(due, language)])} />}</button>)}</nav>

    {dialog?.kind === "signin" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Your private workspace")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p>{t("Sign in to save a profile online. Your existing guest shortlist stays on this phone and is not copied into an account automatically.")}</p><SignInOptions destination="phone" /></Modal>}
    {dialog?.kind === "linkedin-suggestion" && workspace?.profileSuggestion && workspace.accountId === dialog.accountId && workspace.workspaceId === dialog.workspaceId && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Review LinkedIn details")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p>{t("Only empty name and email fields can be filled. Your current details and CV stay as they are. Nothing is saved or uploaded until you choose a Save button in Profile.")}</p><dl className="phone-linkedin-review">{([
      ["First or single name",profile.firstName,dialog.suggestion.givenName],
      ["Last name",profile.lastName,dialog.suggestion.familyName],
      ["Email",profile.email,dialog.suggestion.verifiedEmail],
    ] as const).filter(([, , suggestion]) => Boolean(suggestion)).map(([label,current,suggestion]) => <div key={label}><dt>{t(label)}</dt><dd><span>{t("Current:")} </span><bdi>{displayHistoricalText(current) || t("Not added")}</bdi></dd><dd><span>{t("LinkedIn:")} </span><bdi>{suggestion}</bdi>{current.trim() && <small> · {t("Kept as entered")}</small>}</dd></div>)}</dl><div className="phone-dialog-actions"><button type="button" className="button secondary" onClick={() => setDialog(null)}>{t("Cancel")}</button><button type="button" className="button primary" disabled={cannotSave || !Object.keys(linkedInFillChanges(profile,dialog.suggestion)).length} onClick={() => {
      const current=workspaceRef.current;
      if(identityUnverified.current || !current?.profileSuggestion || current.accountId!==dialog.accountId || current.workspaceId!==dialog.workspaceId || snapshotRef.current?.scope!==dialog.scope || !same(current.profileSuggestion,dialog.suggestion) || current.confirmedEmail!==dialog.confirmedEmail || Boolean(dialog.suggestion.verifiedEmail && dialog.suggestion.verifiedEmail!==current.confirmedEmail)){
        setDialog(null);setNotice({text:"Your account, workspace or LinkedIn details changed. Review the current details again.",error:true});return;
      }
      if(!Object.keys(linkedInFillChanges(profile,dialog.suggestion)).length){setDialog(null);return;}
      setProfile(previous=>({...previous,...linkedInFillChanges(previous,dialog.suggestion)}));setFormChanged(true);setReviewAccepted(false);setDialog(null);setNotice({text:"LinkedIn details were copied into empty phone draft fields. Review and save your profile when ready."});
    }}>{t("Fill empty fields")}</button></div></Modal>}
    {dialog?.kind === "details" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={displayHistoricalText(dialog.job.title)} busy={Boolean(busy)} onClose={() => setDialog(null)}><p className="phone-company" dir="auto">{displayHistoricalText(dialog.job.company)}</p><p className="phone-note phone-source-domain">{t("Job page:")} <bdi dir="ltr">{new URL(dialog.job.url).hostname}</bdi></p>{dialog.job.location && <p dir="auto">{displayHistoricalText(dialog.job.location)}</p>}{dialog.job.summary && <p className="phone-detail-summary" dir="auto">{dialog.job.summary}</p>}{dialog.job.checkedAt && <p className="phone-note">{t("Checked ")}<bdi>{displayTime(dialog.job.checkedAt)}</bdi>{t(". Confirm current details on the employer’s page.")}</p>}<RecordSummary record={detailRecord} /><JobShare key={dialog.job.url} job={dialog.job} /><a className="button primary full" href={dialog.job.url} target="_blank" rel="noopener noreferrer">{t("Open employer page ")}<ArrowUpRight size={18} aria-hidden="true" /></a><p className="phone-note">{t("Opening a page does not submit an application. Complete the employer’s form, then record your progress here.")}</p>{detailRecord && civilDate(detailRecord.followUpDate) && <details className="phone-disclosure"><summary>{t("Calendar reminder")}</summary><p className="phone-note">{t("Download the saved follow-up day for your calendar. No private notes are included. You choose whether to import it; alerts and later changes are managed in your calendar.")}</p><button className="button secondary full" disabled={cannotSave} onClick={() => void exportFollowUp(detailRecord)}><Download size={18} aria-hidden="true" />{t("Download follow-up reminder (.ics)")}</button></details>}<div className="phone-dialog-stack"><button className="button secondary full" disabled={cannotSave} onClick={() => editRecord(dialog.job)}>{t("Edit application record")}</button>{!jobs.some(job => jobIdentity(job.url) === jobIdentity(dialog.job.url)) ? <button className="button secondary full" disabled={cannotSave} onClick={() => void saveJob(dialog.job)}>{t("Save job")}</button> : <button className="text-button danger-text" disabled={cannotSave} onClick={() => setDialog({ kind: "remove", job: dialog.job, scope: local().scope })}>{t("Remove bookmark")}</button>}</div></Modal>}
    {dialog?.kind === "record" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Application record")} busy={Boolean(busy)} onClose={requestDialogClose}>{discardConfirmation}{!confirmDialogDiscard && checkSavedData}<p className="phone-detail-summary" dir="auto"><strong><bdi>{displayHistoricalText(dialog.job.title)}</bdi></strong><br /><bdi>{displayHistoricalText(dialog.job.company)}</bdi>{dialog.job.location && <span className="phone-record-location"><MapPin size={15} aria-hidden="true" /><bdi>{displayHistoricalText(dialog.job.location)}</bdi></span>}</p>
      {dialog.removed ? <p className="phone-warning" role="alert" tabIndex={-1} data-merge-choice>{t("This record was removed in another tab. Export your edits or discard them and reopen the job.")}</p>
        : editorDraft && dialog.conflicts?.map(key => <FieldConflict key={key} label={recordFields[key]} saved={dialog.record[key]} draft={editorDraft[key]} disabled={cannotSave} choose={(saved, trigger) => resolveRecordConflict(key, saved, trigger)} />)}
      <fieldset disabled={dialog.removed || Boolean(dialog.conflicts?.length)}>
      <RecordEditor key={dialog.editorId + ":" + (dialog.version ?? 0)} record={dialog.record} initialDraft={dialog.initialDraft} onDraftChange={setEditorDraft} onSave={(value, clear) => void saveRecord(value, clear)} onCancel={requestDialogClose} onDirtyChange={setDialogDirty} busy={Boolean(busy)} /></fieldset>
      {((editorDraft && dialogDirty) || dialog.existed) && <div className="phone-record-actions">{editorDraft && dialogDirty && <button className="text-button" disabled={Boolean(busy)} onClick={exportRecordDraft}>{t("Export unfinished record")}</button>}{dialog.existed && !dialog.removed && <button className="text-button danger-text" disabled={Boolean(busy)} onClick={event => { if (dialogDirty) { rememberDiscardOpener(event.currentTarget); return; } setDialog({ kind: "delete-record", record: dialog.record, scope: dialog.scope }); }}>{t("Delete this private record")}</button>}</div>}</Modal>}
    {dialog?.kind === "remove" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Remove this bookmark?")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p dir="auto">{displayHistoricalText(dialog.job.title)}</p><p className="phone-detail-summary" dir="auto">{t("Your application stage, notes, and follow-up date will stay in Saved as an application record. This does not withdraw an application or delete an online receipt.")}</p><div className="phone-dialog-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => setDialog(null)}>{t("Keep bookmark")}</button><button className="button danger" disabled={Boolean(busy)} onClick={() => void removeBookmark()}>{t("Remove bookmark")}</button></div></Modal>}
    {dialog?.kind === "add" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Save a job link")} busy={Boolean(busy)} onClose={requestDialogClose}>
      {discardConfirmation}{!confirmDialogDiscard && checkSavedData}
      <form onSubmit={event => { event.preventDefault(); void saveAddedJob(); }}>
        <p className="phone-note">{t("Save a public job page from an employer or job board. The link stays on this phone until you prepare an online application.")}</p>
        <label>{t("Job link")}<input name="url" type="url" dir="ltr" required maxLength={2048} placeholder="https://…" autoCapitalize="none" autoCorrect="off" value={dialog.draft.url} onChange={event => editAddedJob({ url: event.target.value })} /></label>
        <label>{t("Job title")}<input name="title" dir="auto" required maxLength={500} value={dialog.draft.title} onChange={event => editAddedJob({ title: event.target.value })} /></label>
        <label>{t("Employer")}<input name="company" dir="auto" required maxLength={250} value={dialog.draft.company} onChange={event => editAddedJob({ company: event.target.value })} /></label>
        <label>{t("Location ")}<span className="optional">{t("optional")}</span><input name="location" dir="auto" maxLength={500} value={dialog.draft.location} onChange={event => editAddedJob({ location: event.target.value })} /></label>
        <button className="button primary full" type="submit" disabled={cannotSave}>{t("Save on this phone")}</button>
      </form>
      {dialogDirty && <div className="phone-record-actions"><button className="text-button" disabled={Boolean(busy)} onClick={exportRecordDraft}>{t("Export unfinished job link")}</button></div>}
    </Modal>}
    {dialog?.kind === "clear" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Clear this phone’s saved data?")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p>{t("This removes this workspace’s phone draft, saved bookmarks, private records, CV copy, and previous search results from this browser. Unfinished recovery copies are also removed. Small Stop locks remain so an earlier approval cannot resume after you clear personal drafts.")}</p>{storageProblem && <p className="phone-warning">{t("Resetting also removes the browser encryption key. An encrypted recovery export alone cannot restore damaged data afterward. Keep the data here until recovery is complete, or choose Clear only if you accept losing it.")}</p>}<p className="phone-detail-summary" dir="auto">{t("Online data and employer-held applications stay in place. You can manage online deletion from Account. If you can still open your saved data, choose Export phone data first to keep a readable JSON copy of your notes. This export cannot be restored into the app.")}</p><div className="phone-dialog-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => setDialog(null)}>{t("Keep my data")}</button><button className="button danger" disabled={Boolean(busy)} onClick={() => void clearPhoneData()}>{t("Clear phone data")}</button></div></Modal>}
    {dialog?.kind === "clear-old" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Erase this earlier browser draft?")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p>{t("Draft saved ")}<bdi>{displayTime(dialog.updatedAt)}</bdi>{t(". This removes that earlier workspace’s profile draft, CV copy, bookmarks, private records, and unfinished recovery copies from this browser. Other workspaces and online data stay in place. Stop locks are retained.")}</p><p>{t("Export this draft before erasing it if you want a readable copy.")}</p><div className="phone-dialog-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => setDialog(null)}>{t("Keep draft")}</button><button className="button danger" disabled={Boolean(busy)} onClick={() => void run("Erasing earlier browser draft", async generation => { if (dialog?.kind !== "clear-old" || !account || !dialog.scope.startsWith(`account:${encodeURIComponent(account.id)}:`) || dialog.scope === snapshotRef.current?.scope || !olderDrafts.some(row => row.scope === dialog.scope)) throw Error("Confirm this earlier draft’s account before erasing it."); const scope = dialog.scope; assertCurrent(generation); await phoneSafety.clearRecovery(scope); assertCurrent(generation); await removePhoneSnapshot(scope); assertCurrent(generation); setOlderDrafts(previous => previous.filter(row => row.scope !== scope)); setDialog(null); setNotice({ text: "That earlier workspace’s personal browser draft was erased. Other drafts and online data were kept." }); })}>{t("Erase earlier draft")}</button></div></Modal>}
    {dialog?.kind === "recover" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={dialog.draft.profile ? t("Recover profile edits") : dialog.draft.jobLink ? t("Recover job-link edits") : t("Recover application-record edits")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p>{t("Recovery copy saved ")}<bdi>{displayTime(dialog.draft.savedAt)}</bdi>{t(". Opening it does not overwrite saved records or upload anything. Any other unfinished profile edits on this page will be kept as a separate recovery copy first.")}</p>{dialog.draft.jobLink && <dl className="phone-review-data">{([["Job link", dialog.draft.jobLink.url], ["Job title", dialog.draft.jobLink.title], ["Employer", dialog.draft.jobLink.company], ["Location", dialog.draft.jobLink.location]] as const).map(([label, value]) => <div key={label}><dt>{t(label)}</dt><dd dir="auto">{displayHistoricalText(value) || t("Not added")}</dd></div>)}</dl>}{dialog.draft.record && <><h3 dir="auto">{displayHistoricalText(dialog.draft.record.job.title)}</h3><p dir="auto">{displayHistoricalText(dialog.draft.record.job.company)}</p><p className="preserve-lines" dir="auto">{displayHistoricalText(dialog.draft.record.draft.note) || t("No private note in this draft.")}</p></>}<div className="phone-dialog-stack"><button className="button primary full" disabled={cannotSave} onClick={() => void restoreRecovery(dialog.draft)}>{t("Open recovered edits")}</button><button className="button secondary full" disabled={Boolean(busy)} onClick={() => download(JSON.stringify(dialog.draft, null, 2), "Career-Finder-recovered-edits.json")}>{t("Export this recovery copy")}</button><button className="text-button danger-text" disabled={Boolean(busy)} onClick={() => void run("Discarding recovery copy", async generation => { const data = local(); const id = dialog.draft.id; adoptSafety(data.scope, await phoneSafety.discard(data.scope, id, dialog.draft.savedAt)); assertCurrent(generation, data.scope); setDialog(null); setNotice({ text: "That unfinished recovery copy was removed. Your saved profile and application records were kept." }); })}>{t("Discard this recovery copy")}</button></div></Modal>}
    {dialog?.kind === "delete-record" && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Delete this private application record?")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p><strong><bdi>{displayHistoricalText(dialog.record.title)}</bdi></strong> · <bdi>{displayHistoricalText(dialog.record.company)}</bdi></p><p>{t("This removes its private notes, dates, stage, and your personal applied mark from this browser. If the job is bookmarked, the bookmark stays. Employer-held applications and online receipts are unchanged. Removing an applied mark may allow another application review, so check the employer’s outcome before applying again.")}</p><div className="phone-dialog-actions"><button className="button secondary" disabled={Boolean(busy)} onClick={() => setDialog(null)}>{t("Keep record")}</button><button className="button danger" disabled={cannotSave} onClick={() => void run("Deleting private application record", async generation => { const data = local(); if (dialog?.kind !== "delete-record" || data.scope !== dialog.scope || !same(data.records.find(value => value.identity === dialog.record.identity), dialog.record)) throw Error("This record changed. Open the current version before deleting it."); if (workspaceRef.current?.activePlanIds.some(id => { const review = workspaceRef.current?.recoverablePlans.find(plan => plan.id === id); return !review || review.items.some(item => jobIdentity(item.job.url) === dialog.record.identity); })) throw Error("Stop its approved review before deleting this private applied mark."); const identity = dialog.record.identity; await persist({ ...data, records: data.records.filter(value => value.identity !== identity) }, generation); setDialog(null); setEditorDraft(null); setNotice({ text: "Private record deleted. Any saved bookmark remains. Online receipts and employer-held applications are unchanged." }); })}>{t("Delete private record")}</button></div></Modal>}
    {dialog?.kind === "versions" && workspace && <Modal notice={notice} checkingIdentity={checkingIdentity} onCheckIdentity={() => identityCheckRef.current()} title={t("Compare profile versions")} busy={Boolean(busy)} onClose={() => setDialog(null)}><p className="phone-note">{t("Compare the essentials, then choose which version to keep editing. Replacing the online profile still requires Save profile online.")}</p><div className="phone-version-grid">{([{ name: "Phone draft", value: profile }, { name: "Online profile", value: workspace.profile }]).map(version => <section key={version.name}><h3>{t(version.name)}</h3><dl><dt>{t("Name")}</dt><dd dir="auto">{displayHistoricalText([version.value.firstName, version.value.lastName].filter(Boolean).join(" ")) || t("Not added")}</dd><dt>{t("Email")}</dt><dd dir="auto">{displayHistoricalText(version.value.email) || t("Not added")}</dd><dt>{t("CV")}</dt><dd dir="auto">{displayHistoricalText(version.value.resume?.name) || t("Not added")}</dd><dt>{t("LinkedIn")}</dt><dd dir="auto">{version.value.linkedin || t("Not added")}</dd><dt>{t("Portfolio")}</dt><dd dir="auto">{version.value.website || t("Not added")}</dd></dl><details><summary>{t("All profile details")}</summary><dl>{[{ label: "Phone", text: version.value.phone }, { label: "City", text: version.value.city }, { label: "Country or region", text: countryName(version.value.country) }, { label: "Headline", text: version.value.headline }, { label: "Skills", text: version.value.skills.join(", ") }, { label: "Target roles", text: version.value.targetRoles.join(", ") }, { label: "Target countries", text: version.value.targetCountries.map(countryName).join(language === "ar" ? "، " : ", ") }, { label: "Work preferences", text: version.value.workModes.map(workModeLabel).join(language === "ar" ? "، " : ", ") }, { label: "Experience level", text: experienceLabel(version.value.experienceLevel) }, { label: "CV size", text: version.value.resume ? t("{0} bytes", [formatNumber(version.value.resume.size, language)]) : "" }, { label: "CV fingerprint", text: version.value.resume?.sha256 ?? "" }].map(field => <div key={field.label}><dt>{t(field.label)}</dt><dd dir="auto">{displayHistoricalText(field.text) || t("Not added")}</dd></div>)}</dl></details></section>)}</div><div className="phone-dialog-stack"><button className="button primary full" disabled={Boolean(busy)} onClick={() => { setProfile(previous => ({ ...previous, revision: workspace.profile.revision })); setFormChanged(true); setDialog(null); setNotice({ text: "Your phone draft is ready to edit. Save profile online only when you want to replace the online version." }); }}>{t("Keep editing phone draft")}</button><button className="button secondary full" disabled={Boolean(busy)} onClick={() => void run("Using online profile", async generation => { const data = local(), value = withPDF(workspace.profile, profile); await persist({ ...data, profile: value, profileDirty: false }, generation); setProfile(value); setProfileConflicts([]); setFormChanged(false); setPlan(null); setDialog(null); setNotice({ text: "Online profile copied to this phone. Your jobs and private notes were kept." }); })}>{t("Replace phone draft with online profile")}</button></div></Modal>}
  </div>;
}
