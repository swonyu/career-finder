package org.example.careerfinder

import org.example.careerfinder.HistoricalDisplayText as Text

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import java.time.LocalDate
import java.util.Locale

@Composable
internal fun WorkspaceDataDialog(state: CareerUiState, model: CareerViewModel, editOpportunity: () -> Unit, close: () -> Unit) {
    val l10n = rememberCareerStrings()
    val scope = state.privateScope
    var includePDF by rememberSaveable(scope) { mutableStateOf(false) }
    var exportingScope by rememberSaveable { mutableStateOf<String?>(null) }
    var exportingPDF by rememberSaveable { mutableStateOf(false) }
    var importingScope by rememberSaveable { mutableStateOf<String?>(null) }
    var deletingScope by remember { mutableStateOf<String?>(null) }
    var deletingRecovery by remember { mutableStateOf<PreservedWorkspace?>(null) }
    var recoveryExportScope by rememberSaveable { mutableStateOf<String?>(null) }
    var recoveryExportArea by rememberSaveable { mutableStateOf<String?>(null) }
    var recoveryExportRecord by rememberSaveable { mutableStateOf<String?>(null) }
    val recoveryExport = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        val capturedScope = recoveryExportScope; val area = recoveryExportArea; val record = recoveryExportRecord
        recoveryExportScope = null; recoveryExportArea = null; recoveryExportRecord = null
        if (uri != null && capturedScope != null && area != null && record != null)
            model.exportPreservedHistoricalRecovery(uri, PreservedWorkspace(area, record), capturedScope)
    }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        val captured = exportingScope
        exportingScope = null
        if (uri != null && captured != null) model.exportWorkspace(uri, captured, exportingPDF)
    }
    val importLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val captured = importingScope
        importingScope = null
        if (uri != null && captured != null) model.inspectWorkspaceImport(uri, captured)
    }
    FullScreenForm("Phone data and recovery", { if (!state.busy) close() }) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            item {
                Heading("Your private workspace", if (state.connection == null) "Separate phone draft" else "Connected to ${state.connection.origin}")
                Text(l10n("These actions apply to the workspace currently open on this phone."))
                Text(l10n.format("{0} saved jobs · {1} private application records · {2} unfinished record edits", listOf((state.jobs.size).toString(), (state.applicationRecords.size).toString(), (state.recordDrafts.size + state.recordDraftAlternatives.size).toString())))
            }
            if (state.error != null) item { Text(l10n.message(state.error), color = MaterialTheme.colorScheme.error, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) }
            item { Panel {
                Text(l10n("Export a phone backup"), style = MaterialTheme.typography.titleLarge)
                Text(l10n("Includes your profile, saved jobs, notes, dates, history, unfinished edits, receipt copies and last search. This JSON file is readable by anyone who has it. Store it somewhere you trust."))
                Text(l10n("Connection tokens, account passwords and application approval authority are excluded. Only PDF bytes already held by this phone can be included."), style = MaterialTheme.typography.bodySmall)
                CheckLine("Include PDF résumé bytes", includePDF, { includePDF = it }, !state.busy && state.profile.resume?.dataBase64 != null)
                Action("Export phone workspace", !state.busy) {
                    exportingScope = scope; exportingPDF = includePDF
                    export.launch("Career-Finder-Phone-" + LocalDate.now() + ".json")
                }
            } }
            item { Panel {
                Text(l10n("Recover or merge a backup"), style = MaterialTheme.typography.titleLarge)
                Text(l10n("Review a Career Finder iPhone or Android backup before merging it here. You choose whether to replace profile fields or the last search. Existing notes and conflicting history versions are kept."))
                Action("Choose phone backup", !state.busy) { importingScope = scope; importLauncher.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) }
            } }
            if (state.preservedWorkspaceCopies.isNotEmpty()) item { Text(l10n("Earlier connection address copies"), style = MaterialTheme.typography.titleLarge) }
            items(state.preservedWorkspaceCopies, key = { it }) { name ->
                Panel {
                    Text(l10n("Preserved private workspace copy"))
                    Text(l10n("An earlier equivalent service address used a separate storage name. Review and merge its data; the original copy is kept."), style = MaterialTheme.typography.bodySmall)
                    Action("Review preserved copy", !state.busy) { model.inspectPreservedWorkspace(name, scope) }
                }
            }
            if (state.preservedRecoveryWorkspaces.isNotEmpty()) item { Text(l10n("Earlier recovery areas"), style = MaterialTheme.typography.titleLarge) }
            items(state.preservedRecoveryWorkspaces, key = { it.id }) { copy -> Panel {
                Text(l10n(if (copy.record == "workspace-unpaired") "Earlier phone draft" else "Earlier connected workspace"), style = MaterialTheme.typography.titleMedium)
                Text(l10n("Kept when a new private storage area was created. Review it before merging; the earlier encrypted file stays preserved until you explicitly delete this copy."))
                Action("Review earlier recovery copy", !state.busy) { model.inspectRecoveryWorkspace(copy, scope) }
                Action("Export original historical records", !state.busy) {
                    recoveryExportScope = scope; recoveryExportArea = copy.area; recoveryExportRecord = copy.record
                    recoveryExport.launch("Career-Finder-Original-Recovery-" + LocalDate.now() + ".json")
                }
                TextButton(onClick = { deletingRecovery = copy }, enabled = !state.busy, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text(l10n("Delete this earlier copy…")) }
            } }
            if (state.recordDrafts.isNotEmpty()) item { Text(l10n("Unfinished record edits"), style = MaterialTheme.typography.titleLarge) }
            items(state.recordDrafts.values.toList(), key = { "draft-" + it.identity }) { checkpoint -> Panel {
                Text(checkpoint.job.title, style = MaterialTheme.typography.titleMedium)
                Text(checkpoint.job.company)
                Text(l10n.format("{0} · unfinished; saved status unchanged", listOf(l10n(checkpoint.draft.stage.label))))
                Action("Resume record edit", !state.busy) { model.openApplicationRecord(checkpoint.job, scope); close() }
            } }
            if (state.recordDraftAlternatives.isNotEmpty()) item { Text(l10n("Other recovered edit versions"), style = MaterialTheme.typography.titleLarge) }
            items(state.recordDraftAlternatives) { checkpoint -> Panel {
                Text(checkpoint.job.title, style = MaterialTheme.typography.titleMedium)
                Text(l10n(checkpoint.draft.stage.label))
                if (checkpoint.draft.appliedDate.isNotEmpty()) Text(l10n.format("Applied date: {0}", listOf((l10n.civilDate(checkpoint.draft.appliedDate)).toString())))
                if (checkpoint.draft.followUpDate.isNotEmpty()) Text(l10n.format("Follow-up: {0}", listOf((l10n.civilDate(checkpoint.draft.followUpDate)).toString())))
                Text(checkpoint.draft.note.ifBlank { l10n("No private note") })
                Action("Use this unfinished edit", !state.busy) { model.useRecoveredRecordDraft(checkpoint, scope) }
                Text(l10n("The current unfinished edit is kept as another version."), style = MaterialTheme.typography.bodySmall)
            } }
            if (state.recoveredOpportunityDrafts.isNotEmpty()) item { Text(l10n("Recovered opportunity drafts"), style = MaterialTheme.typography.titleLarge) }
            items(state.recoveredOpportunityDrafts.indices.toList()) { index ->
                val draft = state.recoveredOpportunityDrafts[index]
                Panel {
                    Text(draft.title.ifBlank { l10n("Unfinished opportunity") }, style = MaterialTheme.typography.titleMedium)
                    Text(draft.company); Text(draft.url)
                    Action("Continue this opportunity", !state.busy) { model.restoreOpportunityDraft(index, scope) { close(); editOpportunity() } }
                }
            }
            if (state.importedReceipts.isNotEmpty()) item { Panel {
                Text(l10n("Imported receipt copies"), style = MaterialTheme.typography.titleLarge)
                Text(l10n.format("{0} file records are kept for reference. They are not counted as verified applications. Connect to the original account and refresh service receipts to recover provider evidence.", listOf((state.importedReceipts.size).toString())))
            } }
            items(state.importedReceipts, key = { "archive-" + it.id + "|" + it.applicationId }) { receipt -> Panel {
                Text(l10n("Unverified imported copy"), color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(receipt.title, style = MaterialTheme.typography.titleMedium); Text(receipt.company)
                Text(l10n.format("Recorded state: {0}", listOf(l10n(when (receipt.state) { "confirmed" -> "Confirmed"; "uncertain" -> "Needs verification"; "dispatching" -> "Sending"; "rate_limited" -> "Provider cooldown"; "cancelled" -> "Stopped"; "ready" -> "Ready"; "rejected" -> "Rejected"; else -> receipt.state }))))
                if (receipt.applicationId.isNotBlank()) Text(l10n.format("Recorded reference: {0}", listOf((receipt.applicationId).toString())))
                Text(l10n(l10n.dateTime(receipt.date)))
                ApplicationCvDetails("imported-${state.privateScope}-${receipt.id}", receipt.resumeName, receipt.profileRevision)
            } }
            item { Panel {
                Text(l10n("Delete this workspace from this phone"), style = MaterialTheme.typography.titleLarge)
                Text(l10n("Deletes this scope's phone profile, résumé, saved jobs, notes, drafts, local receipt copies, search and known equivalent-address copies. Export a backup first if you want to keep them."))
                Text(l10n("Other phone workspaces, older preserved recovery areas, exported files, cloud records and employer applications are separate. Manage cloud account deletion in the account page."), style = MaterialTheme.typography.bodySmall)
                if (state.activePlans.isNotEmpty()) Text(l10n("Stop active Auto Apply work and refresh receipts before deleting this phone workspace."), color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                OutlinedButton(onClick = { deletingScope = scope }, enabled = !state.busy && state.activePlans.isEmpty(),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text(l10n("Delete this phone workspace…")) }
            } }
        }
    }
    deletingRecovery?.let { copy -> AlertDialog(onDismissRequest = { deletingRecovery = null },
        title = { Text(l10n("Delete this earlier recovery copy?")) },
        text = { Text(l10n("This removes the selected earlier phone workspace, its saved search and its known equivalent-address copies from the earlier storage area. It cannot be undone without a backup. The current workspace, other recovery copies and cloud records are kept."), Modifier.verticalScroll(rememberScrollState())) },
        confirmButton = { TextButton(onClick = { deletingRecovery = null; model.deleteRecoveryWorkspace(copy, scope) }, enabled = !state.busy,
            modifier = Modifier.heightIn(min = 48.dp)) { Text(l10n("Delete earlier copy")) } },
        dismissButton = { TextButton(onClick = { deletingRecovery = null }, modifier = Modifier.heightIn(min = 48.dp)) { Text(l10n("Keep copy")) } }) }
    deletingScope?.let { captured -> AlertDialog(onDismissRequest = { deletingScope = null },
        title = { Text(l10n("Delete this phone workspace?")) },
        text = { Text(l10n("This removes the selected workspace's local files and connection from this phone. It cannot be undone without an exported backup. Other workspaces, older preserved recovery areas, cloud data and employer applications remain separate."), Modifier.verticalScroll(rememberScrollState())) },
        confirmButton = { TextButton(onClick = { deletingScope = null; model.deleteLocalWorkspace(captured) }, enabled = !state.busy,
            modifier = Modifier.heightIn(min = 48.dp)) { Text(l10n("Delete local workspace")) } },
        dismissButton = { TextButton(onClick = { deletingScope = null }, modifier = Modifier.heightIn(min = 48.dp)) { Text(l10n("Keep workspace")) } }) }
}

@Composable
internal fun WorkspaceImportDialog(state: CareerUiState, model: CareerViewModel) {
    val l10n = rememberCareerStrings()
    val preview = state.workspaceImport ?: return
    val countryNames = remember(l10n.locale.toLanguageTag()) {
        ProfileContract.COUNTRIES.associateWith { code ->
            Locale.Builder().setRegion(code).build().getDisplayCountry(l10n.locale).ifBlank { code }
        }
    }
    val incoming = preview.snapshot
    var profile by remember(preview.token) { mutableStateOf(false) }
    var pdf by remember(preview.token) { mutableStateOf(false) }
    var records by remember(preview.token) { mutableStateOf(true) }
    var search by remember(preview.token) { mutableStateOf(false) }
    var details by remember(preview.token) { mutableStateOf(false) }
    FullScreenForm("Review phone backup", model::closeWorkspaceImport) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            item { Heading("Merge into this workspace?", spokenBackupOrigin(preview.sourceLabel, preview.sourcePlatform, l10n)) }
            item { Text(l10n.format("Destination: {0}", listOf(((state.connection?.origin ?: l10n("Separate phone draft"))).toString()))) }
            item { Text(l10n.format("{0} saved jobs · {1} application records · {2} unfinished record edits. No employer application will be submitted.", listOf((incoming.jobs.size).toString(), (incoming.applicationRecords.size).toString(), (incoming.recordDrafts.size + incoming.recordDraftAlternatives.size).toString()))) }
            item { Panel {
                CheckLine("Merge saved jobs, records, drafts and receipt copies", records, { records = it }, !state.busy)
                Text(l10n("Existing history is kept. Conflicting saved versions need your review. Imported receipt copies remain unverified. Employer consent checkboxes are cleared."), style = MaterialTheme.typography.bodySmall)
                CheckLine("Replace profile fields with this private draft", profile, { profile = it; if (!it) pdf = false }, !state.busy)
                Text(l10n("The current résumé stays selected unless you also choose to replace its bytes. Cloud profiles are not changed until you explicitly save."), style = MaterialTheme.typography.bodySmall)
                CheckLine("Replace résumé with the backup PDF", pdf, { pdf = it }, !state.busy && profile && incoming.profile.resume?.dataBase64 != null && preview.pdfProblem == null)
                preview.pdfProblem?.let { problem ->
                    Text(l10n(problem), color = MaterialTheme.colorScheme.error, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
                if (incoming.profile.resume != null && incoming.profile.resume.dataBase64 == null) Text(l10n("The backup has résumé metadata only. Choose the actual PDF again if needed."))
                if (preview.search != null) CheckLine("Replace this workspace's last search", search, { search = it }, !state.busy)
            } }
            item { Panel {
                Text(l10n("Incoming profile"), style = MaterialTheme.typography.titleLarge)
                Text(listOf(incoming.profile.firstName, incoming.profile.lastName).filter(String::isNotBlank).joinToString(" ").ifBlank { l10n("Blank individual profile") })
                Text(incoming.profile.email.ifBlank { l10n("No email entered") })
                Text(incoming.profile.resume?.name ?: l10n("No résumé in backup"))
                TextButton(onClick = { details = !details }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text(l10n(if (details) "Hide incoming details" else "Review all incoming details")) }
                if (details) {
                    listOf("Phone" to incoming.profile.phone, "City" to incoming.profile.city, "Country" to spokenRegion(incoming.profile.country, countryNames),
                        "Headline" to incoming.profile.headline, "Skills" to incoming.profile.skills, "Roles" to incoming.profile.targetRoles,
                        "Target countries" to spokenRegions(incoming.profile.targetCountries, countryNames),
                        "Work preferences" to spokenWorkModes(incoming.profile.workModes, l10n),
                        "Experience" to spokenExperience(incoming.profile.experienceLevel, l10n),
                        "Website" to incoming.profile.website, "LinkedIn profile link" to incoming.profile.linkedin)
                        .forEach { (label, value) -> Text(l10n(label) + ": " + value.ifBlank { l10n("Not entered") }) }
                }
            } }
            if (details) items(incoming.applicationRecords.values.toList(), key = { it.identity }) { record -> Panel {
                Text(record.job.title, style = MaterialTheme.typography.titleMedium); Text(record.job.company)
                Text(l10n.format("{0} · self-reported", listOf(l10n(record.displayStage.label))))
                Text(record.current.record.note.ifBlank { l10n("No private note") })
                Text(l10n.format("{0} conflicting versions · {1} history versions", listOf((record.alternatives.size).toString(), (record.history.size).toString())))
            } }
            if (state.error != null) item {
                Text(l10n.message(state.error), color = MaterialTheme.colorScheme.error, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            }
            item {
                if (!profile && !records && !search) Text(l10n("Choose what to import."), color = MaterialTheme.colorScheme.error, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                Action("Merge selected data on this phone", !state.busy && (profile || records || search)) {
                    model.importWorkspace(preview.token, profile, pdf, records, search)
                }
            }
            item { TextButton(onClick = model::closeWorkspaceImport, enabled = !state.busy,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)) { Text(l10n("Keep current workspace")) } }
        }
    }
}

/** Closed profile choices use the same words as the profile editor. Free text stays as entered. */
private fun spokenExperience(level: String, l10n: CareerStrings): String {
    val label = when (level) {
        "any" -> "Any"
        "entry" -> "Entry"
        "mid" -> "Mid"
        "senior" -> "Senior"
        else -> return level
    }
    return l10n(label)
}

private fun spokenWorkModes(modes: Set<String>, l10n: CareerStrings): String = modes.joinToString(", ") { token ->
    when (token) {
        "on-site" -> l10n("On site")
        "hybrid" -> l10n("Hybrid")
        "remote" -> l10n("Remote")
        else -> token
    }
}

private fun spokenRegion(code: String, names: Map<String, String>): String = names[code] ?: code

private fun spokenRegions(codes: String, names: Map<String, String>): String =
    codes.parts().joinToString(", ") { names[it] ?: it }

/** The private-draft name is a catalog phrase. A service address and the platform token stay as stored. */
private fun spokenBackupOrigin(label: String, platform: String, l10n: CareerStrings): String {
    val named = if (label == "Private phone draft") l10n(label) else label
    return l10n.format("From {0} · {1}", listOf(named, platform))
}
