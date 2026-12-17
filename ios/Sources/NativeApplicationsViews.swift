#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import SafariServices
import CryptoKit
#if DEBUG
import Combine
#endif

private enum ApplyDesign {
    static let actionFill = NativeDesign.actionFill
    static let actionText = NativeDesign.actionText
    static let accent = NativeDesign.accent
    static let canvas = NativeDesign.canvas
    static let card = NativeDesign.surface
    static let accentSurface = NativeDesign.accentSurface
}

struct NativeApplicationRow: Identifiable {
    let id: String
    let value: [String: ApplicationValue]
    init?(_ value: [String: ApplicationValue], idKey: String = "id") {
        guard let id = value[idKey]?.string ?? value["attemptId"]?.string, !id.isEmpty else { return nil }
        self.id = id; self.value = value
    }
}

struct NativeProfileEssentials: View {
    @NativeLocalization private var l10n
    let profile: PhoneApplicationProfile
    private var readiness: ApplicationProfileReadiness { ApplicationProfileReadiness(profile: profile) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            essential(readiness.nameReady ? "Name added" : "Name needed", ready: readiness.nameReady, id: "name")
            essential(readiness.emailEssentialLabel, ready: readiness.emailReady, id: "email")
            essential(readiness.resumeReady ? "PDF CV added" : "PDF CV needed", ready: readiness.resumeReady, id: "resume")
        }
    }
    private func essential(_ label: String, ready: Bool, id: String) -> some View {
        Label(l10n(label), systemImage: ready ? "checkmark.circle" : "circle")
            .font(.subheadline).foregroundStyle(ready ? ApplyDesign.accent : NativeDesign.muted)
            .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
            .accessibilityIdentifier("profile.essential." + id)
    }
}

struct NativeSavedLinkRemoval: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    let context: PhoneLocalRemovalContext
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            NativeList {
                Section {
                    Text(context.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(context.company).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(l10n(context.keepsRecord ? "The saved link will be removed. Your private application record and its notes will stay on this phone." : "This removes the link saved on this phone."))
                    Text(l10n("Applications already sent and provider receipts are kept.")).font(.footnote).foregroundStyle(.secondary)
                }
                if let issue { Section { Text(l10n.message(issue)).foregroundStyle(NativeDesign.danger) } }
                Section {
                    Button(l10n("Remove saved link"), role: .destructive) {
                        if model.removeLocalJob(context) { dismiss() } else { issue = model.message }
                    }.disabled(model.busy).accessibilityIdentifier("opportunity.confirmRemove")
                    Button(l10n("Keep opportunity"), role: .cancel) { dismiss() }
                        .accessibilityIdentifier("opportunity.keepSaved")
                }
            }.navigationTitle(l10n("Remove link")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(l10n("Keep opportunity")) { dismiss() } } }
        }.tint(ApplyDesign.accent)
    }
}

private struct NativeHistoricalRecovery: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    @State private var exportLease: PhoneRecoveryExportLease?
    @State private var sharing = false
    @State private var exporting = false
    @State private var exportTask: Task<Void, Never>?
    private func export(_ reference: PhoneRecoveryReference? = nil) {
        guard exportTask == nil else { return }
        exporting = true
        exportTask = Task {
            let result = await model.exportHistoricalRecovery(reference)
            if Task.isCancelled {
                if let result { PhoneRecoveryStorage.removeTemporaryExport(result) }
            } else if let result {
                exportLease = PhoneRecoveryExportLease(file: result)
                sharing = true
            }
            exporting = false; exportTask = nil
        }
    }
    private func title(_ reference: PhoneRecoveryReference) -> String {
        let names = ["workspace": "Workspace", "profile": "Profile", "job": "Opportunity", "plan": "Review", "plan-state": "Review", "receipts": "Application receipts"]
        return l10n(names[reference.kind] ?? "Workspace") + " · " + reference.asOf
    }
    var body: some View {
        if let notice = model.historicalRecoveryNotice {
            VStack(alignment: .leading, spacing: 12) {
                Label(l10n("Historical data recovery"), systemImage: "doc.badge.clock").font(.headline)
                Text(l10n(notice)).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("applications.historicalRecovery.notice")
                if model.pendingRecovery != nil || model.recoveryExportChoices.count <= 1 {
                    Button(l10n(exporting ? "Preparing recovery file…" : "Export complete recovery file")) { export() }
                        .disabled(exporting || model.busy || !model.hasHistoricalRecovery)
                        .accessibilityIdentifier("applications.historicalRecovery.export")
                } else {
                    Menu(l10n(exporting ? "Preparing recovery file…" : "Export complete recovery file")) {
                        ForEach(model.recoveryExportChoices, id: \.documentFileName) { reference in
                            Button(title(reference)) { export(reference) }
                        }
                    }.disabled(exporting || model.busy).accessibilityIdentifier("applications.historicalRecovery.export")
                }
                if exporting {
                    Button(l10n("Cancel recovery download"), role: .cancel) { exportTask?.cancel() }
                        .accessibilityIdentifier("applications.historicalRecovery.cancel")
                }
                Text(l10n("This file keeps a copy of the original records. It is an archive only: it cannot be imported as a profile or used to approve an application or prove it was sent."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.reconciliationRequired {
                    Button(l10n("Refresh workspace")) { Task { await model.refresh() } }.disabled(model.busy)
                        .accessibilityIdentifier("applications.historicalRecovery.refresh")
                }
            }
            .sheet(isPresented: $sharing, onDismiss: {
                exportLease?.cleanup(); exportLease = nil
            }) {
                if let exportLease {
                    NativeApplicationShare(items: [exportLease.file], onCompletion: { exportLease.cleanup() })
                }
            }
            .onDisappear { exportTask?.cancel() }
        }
    }
}

struct NativeApplicationsScreen: View {
    private enum ProfileDestination: String, Identifiable {
        case editor, pdf
        var id: Self { self }
    }

    @NativeLocalization private var l10n
    @EnvironmentObject private var model: NativeApplicationsStore
    @EnvironmentObject private var career: NativeCareerStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var profileSheet: ProfileDestination?
    @State private var connectionSheet = false
    @State private var addSheet = false
    @State private var reviewSheet = false
    @State private var activity = false
    @State private var exported: URL?
    @State private var recoveryExportLease: PhoneRecoveryExportLease?
    @State private var exportSheet = false
    @State private var removing: PhoneLocalRemovalContext?
    @ObservedObject private var shortcutReviews = CareerApplicationReviewRoutes.shared

    private var hasSavedOpportunities: Bool { !model.savedOpportunities.isEmpty || !career.savedJobs.isEmpty }
    private var reviewProfileSetup: (title: String, choosePDF: Bool)? {
        guard model.submissionAvailable, !model.selected.isEmpty else { return nil }
        return model.preparationProfileSetup
    }
    private var reviewActionTitle: String {
        guard model.connected else { return l10n(hasSavedOpportunities ? "Open saved jobs" : "Find jobs from my CV") }
        if model.mode != "test" && model.liveSubmissionEnabled != true {
            return l10n(model.selected.isEmpty ? "Select opportunities to check" : "Check application options")
        }
        guard !model.selected.isEmpty else { return l10n("Select opportunities to apply") }
        return l10n.format("Review applications: {0}", [CurrentSearchApplicationPolicy.countText(model.selected.count, locale: l10n.locale)])
    }
    private var confirmed: Int { model.displayConfirmedApplicationCount }
    private var uncertain: Int { model.displayUncertainApplicationCount }
    private var appliedURLs: Set<String> { career.manualAppliedApplicationURLs }
    private var reviewControlScrolls: Bool { model.connected && dynamicTypeSize.isAccessibilitySize }

    private var reviewControl: some View {
        let setup = reviewProfileSetup
        let actionTitle = setup.map { l10n($0.title) } ?? reviewActionTitle
        let disabled = model.busy || model.connected && model.selected.isEmpty
        return VStack(spacing: 8) {
            Button {
                if !model.connected {
                    if hasSavedOpportunities { navigation.selectedTab = 3 }
                    else { navigation.requestCVAction() }
                }
                else if let currentSetup = reviewProfileSetup { profileSheet = currentSetup.choosePDF ? .pdf : .editor }
                else { Task { await model.prepare(manualAppliedURLs: appliedURLs); reviewSheet = model.plan != nil } }
            } label: {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            if model.busy { ProgressView().tint(model.connected ? ApplyDesign.actionText : ApplyDesign.accent) }
                            Text(actionTitle)
                                .font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.leading).lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        HStack {
                            if model.busy { ProgressView().tint(model.connected ? ApplyDesign.actionText : ApplyDesign.accent) }
                            Image(systemName: setup == nil ? "paperplane.fill" : "person.crop.rectangle")
                                .accessibilityHidden(true)
                            Text(actionTitle).font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.forward")
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.connected ? ApplyDesign.actionText : ApplyDesign.accent)
            .background(model.connected ? ApplyDesign.actionFill : ApplyDesign.card,
                        in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                if !model.connected {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(NativeDesign.border, lineWidth: 1)
                }
            }
            .accessibilityIdentifier(model.connected ? "applications.review" : "applications.manual")
            .accessibilityLabel(actionTitle)
            .disabled(disabled)
            .opacity(disabled ? 0.65 : 1)
            if model.connected && !dynamicTypeSize.isAccessibilitySize {
                Text(l10n("Confirmed submissions include a provider receipt."))
                    .font(.caption).foregroundStyle(NativeDesign.muted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func openShortcutReview() {
        guard navigation.selectedTab == 2, let id = shortcutReviews.request?.id,
              let request = shortcutReviews.take(id), let review = request.review else { return }
        guard !model.profileEditing else {
            model.message = "Save or close your profile draft before continuing a review."
            return
        }
        if review.open(in: model) {
            activity = false
            reviewSheet = true
        } else if model.message == nil {
            model.message = "This review is no longer current. Refresh your applications."
        }
    }
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.mode == "test" {
                    Label(l10n("TEST WORKSPACE"), systemImage: "testtube.2")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ApplyDesign.accent)
                }
                NativeHistoricalRecovery(model: model)
                if let message = model.message {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(ApplyDesign.accent)
                        Text(l10n(message)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("applications.message")
                        Spacer(minLength: 0)
                        Button { model.message = nil } label: {
                            Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                            .accessibilityLabel(l10n("Dismiss message"))
                    }
                    .padding(15).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityElement(children: .contain)
                }
                if !model.connected { manualApplicationGuide }
                profileCard
                if model.connected && model.mode != "test" && model.liveSubmissionEnabled != true {
                    submissionAvailability
                }
                if model.showsApplicationActivityMetrics {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: 12) { metrics }
                            .padding(16).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 18))
                    } else {
                        HStack(alignment: .top, spacing: 14) { metrics }
                            .padding(16).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 18))
                    }
                }
                if let savedAt = model.applicationHistorySavedAt, let date = ApplicationReviewPolicy.date(savedAt) {
                    Text(l10n.format("Saved history from {0}. Connect and refresh to check the latest status.", [l10n.date(date, includeTime: true)]))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("applications.savedHistoryNotice")
                }
                if !model.activePlanIDs.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l10n(model.hasSubmissionHold ? "Sending paused on this phone" : model.advancingApprovedApplication ? "Sending an approved application" : "Approved applications are processing"))
                                .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                            Text(l10n(model.hasSubmissionHold ? "Your Stop request is kept, including after reopening or reconnecting. Retry Stop to confirm it with the service. A request already sent may still finish." : model.requiresClientContinuation
                                ? "Keep Career Finder open to continue the queue. Closing it pauses further sends; a request already sent may still finish. Receipts stay with the service."
                                : "You can leave this screen. Receipts are saved by the service."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button { Task { await model.stop() } } label: {
                            Text(l10n(model.hasSubmissionHold ? "Retry Stop" : "Stop"))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.disabled(model.busy)
                    }.padding().background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 16))
                }
                ForEach(model.availableReviews) { review in
                    let title = review.items.first?["job"]?.object["title"]?.string ?? l10n("Application review")
                    let count = CurrentSearchApplicationPolicy.countText(review.items.count, locale: l10n.locale)
                    let blocked = review.items.filter { $0["state"]?.string == "blocked" }
                    let needsAnswers = blocked.filter { !OfficialReceiptCopy.requiredApplicationChoices($0["reason"]?.string).isEmpty }.count
                    let needsProfile = blocked.contains { !OfficialReceiptCopy.requiredProfileFields($0["reason"]?.string).isEmpty }
                    let nextAction = needsAnswers > 0
                        ? l10n.format("Jobs needing answers · {0}", [CurrentSearchApplicationPolicy.countText(needsAnswers, locale: l10n.locale)])
                        : (needsProfile ? l10n("Add required profile details") : nil)
                    Button {
                        reviewSheet = model.resumeReview(review.value)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.clockwise.circle").font(.title2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title).font(.subheadline.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(nextAction ?? l10n.format("Continue review · applications: {0}", [count]))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                if let created = ApplicationReviewPolicy.date(review.value["createdAt"]?.string) {
                                    Text(l10n(l10n.date(created, includeTime: true))).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward").font(.caption)
                        }.padding(16).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain).disabled(model.busy)
                        .accessibilityLabel(l10n.format("Continue review for {0}, {1} applications", [title, count])
                            + (nextAction.map { ". " + $0 } ?? ""))
                }
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        Picker(l10n("Show"), selection: $activity) { Text(l10n("Opportunities")).tag(false); Text(l10n("Activity")).tag(true) }
                            .pickerStyle(.menu).accessibilityIdentifier("applications.viewPicker")
                    } else {
                        Picker(l10n("Applications view"), selection: $activity) { Text(l10n("Opportunities")).tag(false); Text(l10n("Activity")).tag(true) }
                            .pickerStyle(.segmented).accessibilityIdentifier("applications.viewPicker")
                    }
                }
                .id("applications.viewPicker")
                if activity {
                    activityList
                } else {
                    opportunities
                    if reviewControlScrolls { reviewControl }
                }
                coverage
            }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
        }
    }

    var body: some View {
        ScrollViewReader { scroll in
            content.task(id: navigation.applicationActivityRequest) {
                guard let request = navigation.applicationActivityRequest, navigation.selectedTab == 2 else { return }
                activity = true
                await Task.yield()
                guard !Task.isCancelled, navigation.applicationActivityRequest == request else { return }
                scroll.scrollTo("applications.viewPicker", anchor: .top)
                navigation.applicationActivityRequest = nil
            }
        }
        .modifier(NativeScrollPalette())
        .accessibilityIdentifier("applications.content")
        .background(ApplyDesign.canvas)
        .navigationTitle(l10n("Applications"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { connectionSheet = true } label: {
                    Image(systemName: model.connected ? "checkmark.shield" : "link")
                }.accessibilityLabel(l10n(model.connected ? "Manage application connection" : "Connect application service"))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !activity && !reviewControlScrolls {
                reviewControl.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 10)
                    .background(ApplyDesign.canvas)
            }
        }
        .sheet(item: $profileSheet) { destination in
            NativeApplicationProfileEditor(model: model, openPickerOnAppear: destination == .pdf)
        }
        .sheet(isPresented: $connectionSheet) { NativeApplicationConnection(model: model) }
        .sheet(isPresented: $addSheet) {
            NativeOpportunityEditor(model: model)
        }
        .sheet(isPresented: $reviewSheet) { NativeApplicationReview(model: model, manualAppliedURLs: appliedURLs) }
        .sheet(item: $removing) { NativeSavedLinkRemoval(model: model, context: $0) }
        .sheet(isPresented: $exportSheet, onDismiss: {
            recoveryExportLease?.cleanup(); recoveryExportLease = nil
        }) {
            if let exported, let recoveryExportLease {
                NativeApplicationShare(items: [exported], onCompletion: { recoveryExportLease.cleanup() })
            } else if let exported { NativeApplicationShare(items: [exported]) }
        }
        .refreshable { await model.refresh() }
        .task(id: shortcutReviews.request?.id) { openShortcutReview() }
        .onChange(of: navigation.selectedTab) { _ in openShortcutReview() }
    }
    private var manualApplicationGuide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(l10n(hasSavedOpportunities ? "Open a saved job" : "Start with a job link"))
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(l10n(hasSavedOpportunities
                 ? "Check the requirements, location and deadline before you apply on the employer’s site."
                 : "Save a job link to check the requirements and apply on the employer’s site."))
                .font(.subheadline).foregroundStyle(NativeDesign.text)
                .fixedSize(horizontal: false, vertical: true)
            if !hasSavedOpportunities {
                Button { addSheet = true } label: {
                    Label(l10n("Add a job link"), systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.borderedProminent).tint(ApplyDesign.actionFill)
                .accessibilityIdentifier("applications.guide.addJob")
                .disabled(model.busy)
            }
            Text(l10n("Only a provider receipt confirms submission. Opening a link or saving a draft won’t send an application."))
                .font(.footnote).foregroundStyle(NativeDesign.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button { connectionSheet = true } label: {
                Text(l10n("Connect application workspace"))
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.disabled(model.busy)
                .accessibilityIdentifier("applications.connect")
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
    }
    private var profileCard: some View {
        VStack(alignment: .leading, spacing: 16) {
          Button { profileSheet = .editor } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "person.crop.rectangle")
                    .font(.title3).foregroundStyle(ApplyDesign.accent)
                    .frame(width: 44, height: 44).background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.profile.firstName.isEmpty ? l10n("Add your profile") : l10n.format("{0}'s application profile", [model.profile.firstName]))
                        .font(.headline).foregroundStyle(.primary)
                    Text(l10n(model.profileHasConflict ? "Phone draft · resolve profile changes" : model.profileNeedsSync ? "Phone draft · save before applying" : model.profileReadiness.nextAction))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).disabled(model.busy).accessibilityIdentifier("applications.profile")
          Label(l10n(!model.connected ? "Phone only · no online check" : model.hasFreshWorkspace ? "Online checked this session" : "Connected · online check pending"),
                systemImage: model.connected ? "checkmark.circle" : "iphone")
              .font(.caption).foregroundStyle(NativeDesign.muted)
              .accessibilityIdentifier("applications.workspaceStatus")
          if model.historicalRecoveryNotice != nil {
              Text(l10n("Recovery needs review before saving or applying"))
                  .font(.caption).foregroundStyle(NativeDesign.danger)
          }
          if !model.profile.resumeName.isEmpty {
              Label {
                  Text(verbatim: "\u{2068}" + model.profile.resumeName + "\u{2069}")
                      .font(.subheadline.weight(.medium))
                      .fixedSize(horizontal: false, vertical: true)
              } icon: {
                  Image(systemName: "doc.text").foregroundStyle(ApplyDesign.accent)
              }
              .accessibilityLabel(model.profile.resumeName)
          }
          Divider()
          NativeProfileEssentials(profile: model.profile)
        }.padding(17).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 20))
    }
    @ViewBuilder private var metrics: some View {
        metric(auditCount(model.jobs.count), "Opportunities", icon: "square.stack")
        metric(auditCount(confirmed), "Confirmed", icon: "checkmark.seal")
        metric(auditCount(uncertain), "To verify", icon: "clock.badge.questionmark")
    }
    /// Same locale digits as the receipt's profile version. Arabic keeps Arabic-Indic numerals.
    private func auditCount(_ value: Int) -> String {
        value.formatted(.number.locale(l10n.locale))
    }
    private func metric(_ value: String, _ label: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.system(.title2, design: .rounded, weight: .semibold)).monospacedDigit()
            Text(l10n(label)).font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
    private func opportunityAccessibilityLabel(for job: [String: ApplicationValue]) -> String {
        let title: String = job["title"]?.string ?? l10n("Opportunity")
        let company: String = job["company"]?.string ?? ""
        let location: String = job["location"]?.string ?? ""
        let titleAndCompany: String = l10n.format("{0} at {1}", [title, company])
        let locationLabel: String = l10n("Location")
        let spokenLocation: String = location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? l10n("Location not specified") : location
        return titleAndCompany + ", " + locationLabel + ": \u{2068}" + spokenLocation + "\u{2069}"
    }
    private var addOpportunityHeaderButton: some View {
        Button { addSheet = true } label: {
            Label(l10n(model.opportunityDraft.hasContent ? "Continue job draft" : "Add"), systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44, alignment: .leading)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
        }
        .disabled(model.busy)
        .accessibilityLabel(l10n(model.opportunityDraft.hasContent ? "Continue job draft" : "Add an opportunity"))
        .accessibilityIdentifier("applications.addOpportunity")
    }
    @ViewBuilder private var opportunitiesHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text(l10n("Your opportunities")).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                addOpportunityHeaderButton.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(spacing: 8) {
                Text(l10n("Your opportunities")).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                addOpportunityHeaderButton
            }
        }
    }
    private func opportunityDetails(_ job: [String: ApplicationValue]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(job["title"]?.string ?? l10n("Opportunity")).font(.headline).foregroundStyle(.primary)
            if let company = job["company"]?.string, !company.isEmpty {
                Text(company).font(.subheadline).foregroundStyle(.secondary)
            }
            if let location = job["location"]?.string, !location.isEmpty {
                Label(location, systemImage: "mappin").font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var opportunities: some View {
        VStack(alignment: .leading, spacing: 12) {
            opportunitiesHeader
            if model.jobs.isEmpty {
                empty(icon: "square.stack.3d.up", title: "No saved jobs yet",
                      detail: "Save a job link from any industry or country to review it later.")
                Button { addSheet = true } label: {
                    Text(l10n(model.opportunityDraft.hasContent ? "Continue job draft" : "Add a job link"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44).padding(14)
                }
                    .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 14)).tint(ApplyDesign.accent)
                    .accessibilityIdentifier("applications.addFirstOpportunity")
            }
            ForEach(model.jobs.compactMap { NativeApplicationRow($0) }) { row in
                let job = row.value, id = row.id
                let needsEmployer = NativeApplicationsStore.needsEmployerBeforeReview(job)
                let companyInitial = job["company"]?.string?.first.map { String($0).uppercased() } ?? "?"
                let selected = model.selected.contains(id)
                let selectionIcon = selected ? "checkmark.circle.fill" : "circle"
                VStack(alignment: .leading, spacing: 12) {
                    if dynamicTypeSize.isAccessibilitySize {
                        opportunityDetails(job).accessibilityHidden(true)
                    }
                    Button {
                        if model.selected.contains(id) { model.selected.remove(id) }
                        else if model.selected.count < 20 { model.selected.insert(id) }
                        else { model.message = "Review up to 20 opportunities in one batch." }
                    } label: {
                        if dynamicTypeSize.isAccessibilitySize {
                            Label(l10n(selected ? "Selected" : "Select for application review"), systemImage: selectionIcon)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(selected ? ApplyDesign.accent : NativeDesign.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        } else {
                            HStack(alignment: .top, spacing: 12) {
                                Text(companyInitial)
                                    .font(.title3.weight(.semibold)).foregroundStyle(ApplyDesign.accent)
                                    .frame(width: 42, height: 42).background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                                    .accessibilityHidden(true)
                                opportunityDetails(job)
                                Image(systemName: selectionIcon)
                                    .font(.title2).foregroundStyle(selected ? ApplyDesign.accent : NativeDesign.muted)
                                    .frame(minWidth: 30, minHeight: 44)
                            }
                        }
                    }.buttonStyle(.plain).disabled(model.busy || (needsEmployer && !selected))
                        .accessibilityLabel(opportunityAccessibilityLabel(for: job))
                        .accessibilityIdentifier("applications.select." + id)
                        .accessibilityValue(l10n(selected ? "Selected" : "Not selected"))
                        .accessibilityHint(l10n(needsEmployer ? "Employer shown on original posting" : "Select for application review"))
                    VStack(alignment: .leading, spacing: 8) {
                        if needsEmployer {
                            Text(l10n("Employer shown on original posting"))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(l10n(job["provider"]?.string == "lever" ? "Lever · eligibility checked at review" : "Employer website"))
                            .font(.caption2).foregroundStyle(.secondary)
                        if let raw = job["url"]?.string, let url = MobileApplicationPolicy.jobURL(raw) {
                            Link(destination: url) {
                                Label(l10n("Apply on the employer’s website"), systemImage: "arrow.up.right")
                                    .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }
                    }
                    if model.hasVisibleAppliedRecord(job) {
                        Label(l10n("You marked this as applied"), systemImage: "person.crop.circle.badge.checkmark")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if job["localOnly"]?.bool == true {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l10n("Saved on this phone")).font(.caption2).foregroundStyle(.secondary)
                            Button(l10n("Remove saved link"), role: .destructive) {
                                if let context = model.removalContext(id) { removing = context }
                                else { model.message = "This opportunity is part of a review or queue. Finish or stop that review before removing the saved link." }
                            }.font(.caption).frame(minHeight: 44).disabled(model.busy)
                        }
                    }
                }.padding(17).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }
    private var activityList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(l10n("Application receipts")).font(.headline)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("applications.receipts")
                if model.canExportApplicationReceipts {
                    Button { Task {
                        let result = await model.exportReceipts()
                        if let result, PhoneRecoveryStorage.isTemporaryExport(result) {
                            recoveryExportLease = PhoneRecoveryExportLease(file: result)
                        } else { recoveryExportLease = nil }
                        exported = result; exportSheet = result != nil
                    } } label: {
                        Image(systemName: "square.and.arrow.up").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel(l10n("Export application receipts"))
                }
            }
            if model.displayAttempts.isEmpty {
                empty(icon: "checkmark.seal", title: "No receipts yet",
                      detail: "Only a provider receipt confirms submission. Opening a link or saving a draft won’t send an application.")
            }
            ForEach(MobileApplicationPolicy.receiptDisplayOrder(model.displayAttempts).compactMap { NativeApplicationRow($0) }) { row in
                NativeApplicationReceipt(attempt: row.value, onStop: model.showingSavedApplicationHistory ? nil : { planID, attemptID in
                    Task { await model.stopAndCheckReceipt(planID: planID, attemptID: attemptID) }
                })
            }
        }
    }
    private var coverage: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(l10n("Job links and applications"), systemImage: "globe").font(.subheadline.weight(.semibold))
            Text(l10n("Save job links from any country or profession and prepare applications. Open employer links to apply manually."))
                .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
            if model.connected && dynamicTypeSize.isAccessibilitySize {
                Text(l10n("Confirmed submissions include a provider receipt."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !model.connected {
                Text(l10n("Your phone workspace remains available while it is disconnected."))
                    .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
            }
        }.padding(.vertical, 6)
    }
    private var submissionAvailability: some View {
        let heading = model.liveSubmissionEnabled == false ? "Auto Apply is not activated" : "Submission availability is unverified"
        return VStack(alignment: .leading, spacing: 10) {
            Label(l10n(heading), systemImage: "info.circle").font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("applications.availability.heading")
            Button { Task { await model.refresh() } } label: {
                Text(l10n("Refresh availability"))
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.disabled(model.busy)
                .accessibilityIdentifier("applications.availability.refresh")
            Text(l10n(model.liveSubmissionEnabled == false
                 ? "You’re connected. Auto Apply needs employer support. You can save jobs and apply on the employer’s site."
                 : "You’re connected. We couldn’t verify that applications can be sent. You can still edit your profile and apply on the employer’s site."))
                .font(.subheadline).foregroundStyle(NativeDesign.muted).fixedSize(horizontal: false, vertical: true)
            Text(l10n("Only a provider receipt confirms submission. Opening a link or saving a draft won’t send an application."))
                .font(.footnote).foregroundStyle(NativeDesign.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 16))
    }
    private func empty(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 23, weight: .regular)).foregroundStyle(ApplyDesign.accent)
                .frame(width: 48, height: 48).background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 15))
            Text(l10n(title)).font(.headline).multilineTextAlignment(.center)
            Text(l10n(detail)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
        }.frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.vertical, 24)
    }
}

/// Keep a field's purpose visible while its saved value replaces the placeholder.
private struct NativeLabeledInput<Content: View>: View {
    let title: String
    let fieldID: String
    private let content: Content
    init(_ title: String, fieldID: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.fieldID = fieldID; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(fieldID + ".label")
            content.textFieldStyle(.roundedBorder).accessibilityLabel(title)
        }
    }
}

private struct ProfilePDFChoiceLabelStyle: LabelStyle {
    var stacksIcon: Bool
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if stacksIcon {
            VStack(alignment: .leading, spacing: 8) {
                configuration.icon
                configuration.title
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                configuration.icon
                configuration.title
            }
        }
    }
}

private struct CVImportPatch {
    private struct Entry {
        let previous: String
        let imported: String
        let previousOrigin: CVFieldOwnership.Origin?
        let importedOrigin: CVFieldOwnership.Origin?
    }

    let fingerprint: String
    private var entries: [CVProfileField: Entry]
    private var importedSections: [CVProfileSection]
    private let previousSourceSHA256: String?
    private var appliedLocation: (city: String, country: String)?

    init(fingerprint: String, before: PhoneApplicationProfile, after: PhoneApplicationProfile,
         fields: Set<CVProfileField>) {
        self.fingerprint = fingerprint
        previousSourceSHA256 = before.cvFieldOwnership.sourceSHA256
        importedSections = before.cvSections.isEmpty ? after.cvSections : []
        entries = Dictionary(uniqueKeysWithValues: fields.compactMap { field in
            let previous = field.current(in: before)
            let imported = field.current(in: after)
            let previousOrigin = before.cvFieldOwnership.fields[field.rawValue]
            let importedOrigin = after.cvFieldOwnership.fields[field.rawValue]
            guard previous != imported || (previousOrigin != importedOrigin && importedOrigin != .legacyBlank) else { return nil }
            return (field, Entry(previous: previous, imported: imported, previousOrigin: previousOrigin, importedOrigin: importedOrigin))
        })
    }

    var hasChanges: Bool { !entries.isEmpty || !importedSections.isEmpty }
    mutating func forget(_ field: CVProfileField) {
        entries[field] = nil
        if appliedLocation != nil && (field == .city || field == .country) {
            entries[.city] = nil
            entries[.country] = nil
            appliedLocation = nil
        }
    }
    mutating func use(_ value: String, for field: CVProfileField, in profile: inout PhoneApplicationProfile) {
        let previous = field.current(in: profile)
        let previousOrigin = profile.cvFieldOwnership.fields[field.rawValue]
        guard previous != value || previousOrigin != .manual else { return }
        field.assign(value, to: &profile)
        let imported = field.current(in: profile)
        // An explicitly chosen field is a user override until this selection is undone.
        profile.cvFieldOwnership.fields[field.rawValue] = .manual
        entries[field] = Entry(previous: previous, imported: imported, previousOrigin: previousOrigin, importedOrigin: .manual)
    }

    mutating func useLocation(city: String, country: String, in profile: inout PhoneApplicationProfile) {
        use(city, for: .city, in: &profile)
        use(country, for: .country, in: &profile)
        appliedLocation = (profile.city, profile.country)
    }

    /// Once a person edits an imported value, later undo/replacement leaves that field alone.
    mutating func forgetEditedFields(in profile: PhoneApplicationProfile) -> Bool {
        let count = entries.count + importedSections.count
        if let appliedLocation, profile.city != appliedLocation.city || profile.country != appliedLocation.country {
            // An edit to either field makes the entire location a manual choice.
            entries[.city] = nil
            entries[.country] = nil
            self.appliedLocation = nil
        }
        entries = entries.filter { field, entry in
            field.current(in: profile) == entry.imported && profile.cvFieldOwnership.fields[field.rawValue] == entry.importedOrigin
        }
        importedSections.removeAll { !profile.cvSections.contains($0) }
        return entries.count + importedSections.count != count
    }

    func revertingUntouched(in profile: PhoneApplicationProfile) -> PhoneApplicationProfile {
        var patch = self
        _ = patch.forgetEditedFields(in: profile)
        var result = profile
        result.cvFieldOwnership.sourceSHA256 = previousSourceSHA256
        result.cvSections.removeAll { patch.importedSections.contains($0) }
        for (field, entry) in patch.entries {
            field.assign(entry.previous, to: &result)
            result.cvFieldOwnership.fields[field.rawValue] = entry.previousOrigin
        }
        return result
    }
}

private struct NativeCountryField: View {
    @NativeLocalization private var l10n
    @Binding var selection: String
    let emptyLabel: String
    let fieldID: String
    let beforeOpening: () -> Void
    @State private var presented = false
    @State private var query = ""

    private func name(_ code: String) -> String {
        code.isEmpty ? emptyLabel : l10n.locale.localizedString(forRegionCode: code) ?? code
    }

    private var choices: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = Locale.Region.isoRegions.map { region in
            (code: region.identifier, title: name(region.identifier))
        }
        return entries.filter { entry in
            term.isEmpty || entry.code.caseInsensitiveCompare(term) == .orderedSame
                || entry.title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: l10n.locale) != nil
        }.sorted { lhs, rhs in
            let leftExact = lhs.code.caseInsensitiveCompare(term) == .orderedSame
            let rightExact = rhs.code.caseInsensitiveCompare(term) == .orderedSame
            if leftExact != rightExact { return leftExact }
            return lhs.title.compare(rhs.title, options: .caseInsensitive, locale: l10n.locale) == .orderedAscending
        }.map(\.code)
    }

    var body: some View {
        let title = l10n("Country or region")
        let value = name(selection)
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(fieldID + ".label")
            Button {
                beforeOpening()
                query = ""
                presented = true
            } label: {
                HStack(spacing: 12) {
                    Text(value)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down").font(.body.weight(.semibold))
                }
                .foregroundStyle(ApplyDesign.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(title + ", " + value)
            .accessibilityIdentifier(fieldID)
        }
        .sheet(isPresented: $presented) {
            NavigationStack {
                let results = choices
                List {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { option("") }
                    if results.isEmpty {
                        Text(l10n("No countries match this search."))
                    }
                    ForEach(results, id: \.self) { code in option(code) }
                }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(l10n("Search")))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n("Cancel")) { presented = false }
                            .accessibilityIdentifier(fieldID + ".cancel")
                    }
                }
            }
        }
    }

    private func option(_ code: String) -> some View {
        Button {
            selection = code
            presented = false
        } label: {
            HStack {
                Text(name(code)).foregroundStyle(Color.primary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if selection == code { Image(systemName: "checkmark") }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selection == code ? .isSelected : [])
        .accessibilityIdentifier(fieldID + ".option." + (code.isEmpty ? "none" : code))
    }
}

struct NativeApplicationProfileEditor: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    @EnvironmentObject private var discovery: CareerDiscoveryStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    private let openPickerOnAppear: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draft: PhoneApplicationProfile
    @State private var original: PhoneApplicationProfile
    @State private var originallyDirty: Bool
    @State private var context: ApplicationProfileEditContext
    @State private var searchCVAtOpen: UUID?
    @State private var pickingPDF = false
    @State private var pickingLinkedInPDF = false
    @State private var resumeFileIssue: String?
    @State private var linkedInPDFFileIssue: String?
    @State private var linkedInPDFMessage: String?
    @State private var linkedInPDFUsedApple = false
    @State private var initialPickerRequested = false
    @State private var savedCVReadRequested = false
    @State private var readingPDF = false
    @State private var saving = false
    @State private var issue: String?
    @State private var dismissalChoice = false
    @State private var replaceChoice = false
    @State private var checkpointed = false
    @State private var closingIntentionally = false
    @FocusState private var focusedField: String?
    @State private var reuseExpanded = false
    @State private var contactCopied = false
    @State private var linkedInStatus: Bool?
    @State private var linkedInStatusChecked = false
    @State private var checkingLinkedInStatus = false
    @State private var linkedInConnection = false
    @State private var linkedInScopeChanged = false
    @State private var reviewingLinkedIn: LinkedInProfileSuggestion?
    @State private var selectedLinkedInFields = Set<LinkedInProfileSuggestion.Field>()
    @State private var cvReadGate = CVReviewGate()
    @State private var cvReview: CVProfileSuggestions?
    @State private var cvReviewExpanded = false
    @State private var cvImportPatch: CVImportPatch?
    @State private var cvReadMessage: String?
    @State private var cvWasScanned = false
    @State private var cvUsedApple = false
    @State private var cvReadCoverage: CVProfileReader.Coverage?
    @State private var freshPDFSearchFingerprint: String?
    @State private var searchCVAtSelection: UUID?
    @State private var selectedPDFSearchReview: CVProfileSuggestions?
    @State private var selectedPDFSearchProfile: PhoneApplicationProfile?
    @State private var canReplaceSearchCVAtOpen: Bool
    @State private var showSearchSaveFailure = false
    private var layoutDirection: LayoutDirection {
        l10n.locale.language.languageCode?.identifier == "ar" ? .rightToLeft : .leftToRight
    }
    private func careerStageTitle(_ level: String) -> String {
        switch level {
        case "entry": return l10n("Entry level")
        case "mid": return l10n("Mid level")
        case "senior": return l10n("Senior")
        default: return l10n("Any / not specified")
        }
    }

    init(model: NativeApplicationsStore, openPickerOnAppear: Bool = false) {
        self.model = model
        self.openPickerOnAppear = openPickerOnAppear
        _draft = State(initialValue: model.profile); _original = State(initialValue: model.profile)
        _originallyDirty = State(initialValue: model.profileNeedsSync); _context = State(initialValue: model.editContext)
        _searchCVAtOpen = State(initialValue: model.searchCVIdentifier)
        _canReplaceSearchCVAtOpen = State(initialValue: model.canUseProfilePDFForSearch(
            originalProfile: model.profile, expectedSearchCV: model.searchCVIdentifier))
    }
    private var changed: Bool {
        draft.hasUserFacingChanges(comparedTo: original) || draft.cvFieldOwnership.manualFields != original.cvFieldOwnership.manualFields
    }
    private func manualBinding<Value: Equatable>(_ path: WritableKeyPath<PhoneApplicationProfile, Value>, _ field: CVProfileField,
                                               recordUnchangedChoice: Bool = false) -> Binding<Value> {
        Binding(get: { draft[keyPath: path] }, set: { value in
            // Text fields can echo their value on focus; explicit choices still own unchanged values.
            guard recordUnchangedChoice || draft[keyPath: path] != value else { return }
            draft[keyPath: path] = value
            draft.cvFieldOwnership.fields[field.rawValue] = .manual
            cvImportPatch?.forget(field)
        })
    }
    // The store acknowledges this editor's new revision before refreshing the workspace.
    private var conflicts: Bool { !saving && model.hasConflict(for: context) }
    private var occupied: Bool { saving || model.busy || readingPDF }
    @ViewBuilder private var suggestedNameButton: some View {
        if let choice = model.currentCVNameChoice(for: context, draft: draft), choice.source == searchCVAtOpen {
            let fullName = choice.first + " " + choice.last
            Button {
                guard !occupied, !closingIntentionally, choice.source == searchCVAtOpen,
                      model.currentCVNameChoice(for: context, draft: draft) == choice else { return }
                manualBinding(\.firstName, .firstName).wrappedValue = choice.first
                manualBinding(\.lastName, .lastName).wrappedValue = choice.last
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l10n("Use this name")).font(.body.weight(.semibold))
                            .foregroundStyle(ApplyDesign.accent)
                        Text(verbatim: fullName).font(.subheadline).foregroundStyle(.primary)
                    }
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3).foregroundStyle(ApplyDesign.accent)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(l10n("Use this name"))
            .accessibilityValue(Text(verbatim: fullName))
            .accessibilityIdentifier("profile.useSuggestedName")
        }
    }
    private func reportPDFSelectionIssue(_ message: String, fromLinkedIn: Bool) {
        if fromLinkedIn { linkedInPDFFileIssue = message }
        else { resumeFileIssue = message }
    }
    private func reportPDFSelectionError(_ error: Error, fromLinkedIn: Bool) {
        guard !MobileApplicationPolicy.isFileSelectionCancelled(error) else { return }
        reportPDFSelectionIssue(error.localizedDescription, fromLinkedIn: fromLinkedIn)
    }
    private func checkpointBackgroundDraftIfReady() {
        guard scenePhase != .active, changed, !occupied, !closingIntentionally else { return }
        if model.keepProfileDraft(draft, context: context) { checkpointed = true }
        else { issue = model.message }
    }
    private func startSavedProfilePDFSearch() -> Bool? {
        let currentContext = model.editContext
        guard context.serviceAddress == currentContext.serviceAddress,
              context.workspaceID == currentContext.workspaceID,
              context.connection == currentContext.connection else { return nil }
        guard let fingerprint = freshPDFSearchFingerprint, draft.resumeSHA256 == fingerprint,
              let bytes = draft.resumeData, let review = selectedPDFSearchReview, review.fingerprint == fingerprint,
              let profile = selectedPDFSearchProfile,
              review.matchesSavedIdentity(in: original), review.matchesSavedIdentity(in: draft),
              model.canUseProfilePDFForSearch(originalProfile: original, expectedSearchCV: searchCVAtSelection) else { return nil }
        guard !profile.headline.isEmpty || !profile.targetRoleShortcuts.isEmpty || review.supportsBroadJobSearch else { return nil }
        guard model.keepProfilePDFForSearch(sourceName: draft.resumeName, sourceBytes: bytes,
            searchProfile: profile, isPartial: cvReadCoverage?.isPartial ?? false,
            originalProfile: original, expectedSearchCV: searchCVAtSelection, context: context),
            let saved = model.savedCVSearch,
            let source = NativeCareerNavigation.CVSource(scope: model.workspaceScope, id: model.searchCVIdentifier) else { return false }
        discovery.attach(to: source.scope)
        let search = navigation.cvSource == source ? navigation.cvJobSearch : nil
        let results = search ?? discovery.cvJobSearch(for: saved.profile,
            includeSaudiBoards: !CareerAppEnvironment.isUIAcceptance)
        navigation.openCVResults(results,
            selectSearch: navigation.selectedTab == 0 && !navigation.showingSettings,
            partialRead: saved.isPartial, source: source)
        return true
    }
    private func finishProfileSave() {
        model.discardCVNameChoice(for: context, source: searchCVAtOpen)
        if startSavedProfilePDFSearch() == false {
            closingIntentionally = true
            saving = false
            showSearchSaveFailure = true
        } else {
            closingIntentionally = true
            dismiss()
        }
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                NativeForm {
                    if let issue { Section { Text(l10n.message(issue)).foregroundStyle(NativeDesign.danger).accessibilityAddTraits(.updatesFrequently) } }
                    if model.hasHistoricalRecovery {
                        Section {
                            NativeHistoricalRecovery(model: model)
                            if model.profileNeedsHistoricalRepair {
                                Text(l10n("Repair replaces unreadable characters with � in this draft. Review every field before saving. Choose a new PDF or remove the current one if its filename is affected."))
                                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                                Button(l10n("Repair displayed text in this draft")) {
                                    var repaired = model.repairedHistoricalProfileDraft(draft)
                                    repaired.recordManualCVChanges(from: draft)
                                    draft = repaired
                                }.disabled(occupied).accessibilityIdentifier("profile.repairHistoricalText")
                            }
                        }
                    }
                    if conflicts {
                        Section {
                            Text(l10n("Your phone draft is kept. The service has a different version, so choose which details to keep before saving."))
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            if let remote = model.latestServerProfile, let version = model.latestServerRevision {
                                DisclosureGroup(l10n("Compare the service profile")) { serverProfile(remote) }
                                Button(l10n("Keep my phone draft against this version")) {
                                    if model.keepDraftAfterReview(draft, context: context, serverRevision: version) { resetFromModel() }
                                    else { issue = model.message }
                                }
                                Button(l10n("Replace phone draft with service version"), role: .destructive) { replaceChoice = true }
                            } else {
                                Button(l10n("Refresh service profile")) { Task { await model.refresh() } }
                            }
                        } header: {
                            Text(l10n("Resolve profile changes")).accessibilityIdentifier("application.profile.conflict")
                        } footer: {
                            Text(l10n("Keeping your draft does not upload it. Review the CV and then tap Save. An unchanged CV will use the current service file."))
                        }
                    }
                    let identitySections = Group {
                        let hasLinkedInSuggestion = model.currentLinkedInSuggestion(for: context) != nil
                        if model.appleUserID == nil && hasLinkedInSuggestion { linkedInAssistSection }
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(l10n("First or single name"))
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("application.firstName.label")
                                TextField("", text: manualBinding(\.firstName, .firstName)).textContentType(.givenName)
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityLabel(l10n("First or single name"))
                                    .accessibilityIdentifier("application.firstName").focused($focusedField, equals: "firstName")
                            }
                            .id("profile.contactDetails")
                            NativeLabeledInput(l10n("Last name (optional)"), fieldID: "application.lastName") {
                                TextField("", text: manualBinding(\.lastName, .lastName)).textContentType(.familyName)
                                    .focused($focusedField, equals: "lastName").accessibilityIdentifier("application.lastName")
                            }
                            suggestedNameButton
                            VStack(alignment: .leading, spacing: 6) {
                                Text(l10n("Email"))
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("application.email.label")
                                TextField("", text: manualBinding(\.email, .email), prompt: Text(verbatim: "name@example.com"))
                                    .textContentType(.emailAddress).keyboardType(.emailAddress)
                                    .textFieldStyle(.roundedBorder)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .environment(\.layoutDirection, .leftToRight)
                                    .accessibilityLabel(l10n("Email"))
                                    .accessibilityIdentifier("application.email").focused($focusedField, equals: "email")
                            }
                            if ApplicationProfileReadiness(profile: draft).emailNeedsCorrection {
                                Text(l10n("Enter an email address employers can reply to."))
                                    .font(.footnote).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("application.email.issue")
                            }
                            NativeLabeledInput(l10n("Phone (optional)"), fieldID: "application.phone") {
                                TextField("", text: manualBinding(\.phone, .phone)).textContentType(.telephoneNumber).keyboardType(.phonePad)
                                    .environment(\.layoutDirection, .leftToRight)
                                    .focused($focusedField, equals: "phone").accessibilityIdentifier("application.phone")
                            }
                            NativeLabeledInput(l10n("City (optional)"), fieldID: "application.city") {
                                TextField("", text: manualBinding(\.city, .city)).textContentType(.addressCity)
                                    .focused($focusedField, equals: "city").accessibilityIdentifier("application.city")
                                    #if DEBUG
                                    .onAppear { recordProfileFocus(.rowAppeared) }
                                    .onDisappear { recordProfileFocus(.rowDisappeared) }
                                    #endif
                            }
                            NativeCountryField(selection: manualBinding(\.country, .country, recordUnchangedChoice: true),
                                               emptyLabel: l10n("Choose (optional)"), fieldID: "application.country") {
                                focusedField = nil
                            }
                        } header: {
                            Text(l10n("About you"))
                        } footer: {
                            Text(l10n("Use your own experience and the CV you want employers to receive. Saving this profile does not submit an application."))
                        }
                        if model.appleUserID == nil && !hasLinkedInSuggestion { linkedInAssistSection }
                        if !contactReuseFields.isEmpty { contactReuseSection }
                    }
                    if !original.resumeName.isEmpty { identitySections }
                    Section {
                        if draft.resumeName.isEmpty {
                            Text(l10n("Choose the PDF you want employers to receive."))
                                .font(.subheadline).foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !draft.resumeName.isEmpty {
                            // Isolate the filename so Arabic and English names keep their own order inside either layout.
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "doc.text.fill")
                                    .foregroundStyle(ApplyDesign.accent)
                                    .frame(width: 36, height: 36)
                                    .background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 10))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: "\u{2068}" + draft.resumeName + "\u{2069}")
                                        .font(.subheadline.weight(.semibold))
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(nil)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityLabel(draft.resumeName)
                                        .accessibilityIdentifier("application.resume.currentFilename")
                                    Text(l10n("Selected for applications"))
                                        .font(.caption).foregroundStyle(NativeDesign.muted)
                                }
                            }.padding(.vertical, 4)
                        }
                        Button { pickingLinkedInPDF = false; resumeFileIssue = nil; pickingPDF = true } label: {
                            Label {
                                Text(draft.resumeName.isEmpty ? l10n("Choose your PDF CV") : l10n("Replace PDF CV"))
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(nil)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } icon: {
                                Image(systemName: "doc.badge.plus")
                            }
                            .labelStyle(ProfilePDFChoiceLabelStyle(stacksIcon: dynamicTypeSize.isAccessibilitySize))
                            .padding(.vertical, 8)
                        }.disabled(occupied).accessibilityIdentifier("application.resume.picker")
                        if let resumeFileIssue {
                            Text(l10n.message(resumeFileIssue)).font(.footnote).foregroundStyle(NativeDesign.danger)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.updatesFrequently)
                                .accessibilityIdentifier("application.resume.fileIssue")
                        }
                        Text(l10n(canReplaceSearchCVAtOpen
                            ? "Choose a new PDF with job details to start matching after Save or Save draft. Your iPhone reads it. Career Finder sends job titles to Headcount Labs. If connected, Save also syncs your profile and PDF."
                            : "This PDF fills your profile on this iPhone and stays ready for applications. Your search CV stays the same. If connected, Save syncs your profile and PDF."))
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("profile.cvSearchDisclosure")
                        if original.resumeName.isEmpty && draft.resumeName.isEmpty {
                            Button {
                                scroll.scrollTo("profile.contactDetails", anchor: .top)
                            } label: {
                                Text(l10n("Enter contact details"))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }.accessibilityIdentifier("profile.enterContactDetails")
                        }
                        if readingPDF {
                            ProgressView {
                                Text(l10n("Reading your selected PDF"))
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(nil)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if !draft.resumeName.isEmpty {
                            if let cvReadMessage {
                                Text(l10n(cvReadMessage)).font(.footnote).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("profile.cvReview.message")
                                if cvUsedApple {
                                    Text(l10n("Analyzed on this iPhone")).font(.caption).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("profile.cvReview.engine")
                                }
                            }
                            if let review = selectedPDFSearchReview, review.fingerprint == freshPDFSearchFingerprint,
                               !review.matchesSavedIdentity(in: original) || !review.matchesSavedIdentity(in: draft) {
                                Text(l10n("Search paused. The name or email in this PDF differs from your profile. Check your details, save any changes and choose the matching PDF again."))
                                    .font(.footnote).foregroundStyle(NativeDesign.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("profile.cvSearchIdentityWarning")
                            }
                            if let review = selectedPDFSearchReview, review.fingerprint == freshPDFSearchFingerprint,
                               let profile = selectedPDFSearchProfile, profile.headline.isEmpty,
                               profile.targetRoleShortcuts.isEmpty,
                               !review.supportsBroadJobSearch {
                                Text(l10n("No job title could be identified in this CV. Choose a CV that includes a job title."))
                                    .font(.footnote).foregroundStyle(NativeDesign.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("profile.cvSearchNoTitle")
                            }
                            if let coverage = cvReadCoverage, coverage.isPartial {
                                Text(l10n("Only part of this CV could be read on this device. Check details against the PDF yourself."))
                                    .font(.footnote).foregroundStyle(NativeDesign.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("profile.cvReview.partial")
                                if coverage.limitations.contains(.pageLimit), let total = coverage.totalPages {
                                    Text(l10n.format("Read {0} of {1} PDF pages on this device. Check the remaining pages yourself.", [
                                        coverage.pagesInspected.formatted(.number.locale(l10n.locale)),
                                        total.formatted(.number.locale(l10n.locale))
                                    ]))
                                        .font(.footnote).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("profile.cvReview.partialPages")
                                }
                            }
                            if let bytes = draft.resumeData, let fingerprint = draft.resumeSHA256 {
                                if cvReview == nil && !readingPDF {
                                    Button(l10n("Review details from this CV")) {
                                        Task {
                                            readingPDF = true
                                            defer { readingPDF = false; checkpointBackgroundDraftIfReady() }
                                            await readCVDetails(bytes, fingerprint: fingerprint, explicitReview: true)
                                        }
                                    }.disabled(occupied || conflicts)
                                        .accessibilityIdentifier("profile.cvReview.read")
                                }
                                if let review = cvReview, review.fingerprint == fingerprint {
                                    Button(l10n("Review details found in CV")) {
                                        focusedField = nil
                                        cvReviewExpanded.toggle()
                                    }.disabled(occupied || conflicts)
                                        .accessibilityIdentifier("profile.cvReview.expand")
                                    if cvReviewExpanded {
                                        Text(l10n(cvWasScanned
                                            ? "Scanned PDF details were read on this device. Check the profile fields before saving."
                                            : "PDF text was read on this device. Check the profile fields before saving."))
                                            .font(.footnote).foregroundStyle(.secondary)
                                        ForEach(CVProfileSuggestions.Field.allCases, id: \.self) { field in
                                            if let value = review.values[field], field != .country || review.values[.city] == nil {
                                                cvReviewChoice(field, value: value, fingerprint: fingerprint,
                                                               country: field == .city ? review.values[.country] : nil)
                                            }
                                        }
                                    }
                                }
                                if let patch = cvImportPatch, patch.fingerprint == fingerprint, patch.hasChanges {
                                    Button(l10n("Undo CV-filled details")) {
                                        guard !conflicts, patch.fingerprint == draft.resumeSHA256 else { return }
                                        draft = patch.revertingUntouched(in: draft)
                                        cvImportPatch = nil; cvReview = nil; cvReviewExpanded = false
                                        cvUsedApple = false
                                        cvReadMessage = "CV-filled details were removed. Your other edits were kept."
                                        persistReadMarkerIfOnlyChange()
                                    }.disabled(occupied || conflicts)
                                        .accessibilityIdentifier("profile.cvImport.undo")
                                }
                            } else {
                                Text(l10n("Only this saved CV's name and fingerprint are available on this phone. Choose the PDF again to review its details."))
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("profile.cvReview.reselect")
                            }
                            if !draft.cvSections.isEmpty {
                                NavigationLink {
                                    cvSectionsEditor
                                } label: {
                                    Label {
                                        VStack(alignment: .leading) {
                                            Text(l10n("CV sections"))
                                            Text(l10n("On this phone")).font(.caption).foregroundStyle(.secondary)
                                        }
                                    } icon: {
                                        Image(systemName: "text.alignleading")
                                    }
                                }.accessibilityIdentifier("profile.cvSections")
                            }
                            DisclosureGroup(l10n("PDF details")) {
                                if let size = draft.resumeSize, let text = ApplicationCVDetails.sizeText(size, locale: l10n.locale) {
                                    Text(text).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(l10n(draft.resumeData == nil ? "CV stored in this application workspace." : "Exact file bytes saved with your phone draft."))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let hash = draft.resumeSHA256 {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(l10n("CV fingerprint")).font(.caption)
                                        Text(verbatim: hash).environment(\.layoutDirection, .leftToRight)
                                            .font(.caption.monospaced()).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel(l10n("CV fingerprint"))
                                    .accessibilityValue(Text(verbatim: hash))
                                    .accessibilityIdentifier("profile.cvFingerprint")
                                }
                            }
                        }
                        linkedInPDFImport
                        if !draft.resumeName.isEmpty {
                            if model.searchCVIdentifier != nil {
                                Text(l10n("Removing this PDF keeps your saved search CV."))
                                    .font(.footnote).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("profile.removePDFHint")
                            }
                            Button(l10n("Remove application PDF"), role: .destructive) {
                                _ = cvReadGate.next(); cvReview = nil; cvReadMessage = nil; cvReadCoverage = nil
                                resumeFileIssue = nil
                                freshPDFSearchFingerprint = nil; searchCVAtSelection = nil
                                selectedPDFSearchReview = nil; selectedPDFSearchProfile = nil
                                if let patch = cvImportPatch, patch.fingerprint == draft.resumeSHA256 {
                                    draft = patch.revertingUntouched(in: draft)
                                }
                                cvImportPatch = nil
                                draft.removeResume()
                            }.disabled(occupied).accessibilityIdentifier("application.resume.remove")
                        }
                    } header: { Text(l10n("PDF for applications")) } footer: {
                        Text(l10n("PDF up to 5 MB. We keep a copy. Choose the file again after editing the original."))
                    }
                    if original.resumeName.isEmpty { identitySections }
                    Section(l10n("Your experience")) {
                        NativeLabeledInput(l10n("Professional headline (optional)"), fieldID: "application.headline") {
                            TextField("", text: manualBinding(\.headline, .headline), axis: .vertical)
                                .focused($focusedField, equals: "headline").accessibilityIdentifier("application.headline")
                        }
                        NativeLabeledInput(l10n("Skills, separated by commas"), fieldID: "application.skills") {
                            TextField(l10n("Add skills"), text: manualBinding(\.skills, .skills), axis: .vertical)
                                .focused($focusedField, equals: "skills").accessibilityIdentifier("application.skills")
                        }
                        NativeLabeledInput(l10n("Portfolio HTTPS link (optional)"), fieldID: "application.website") {
                            TextField("https://", text: manualBinding(\.website, .website))
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .environment(\.layoutDirection, .leftToRight)
                                .focused($focusedField, equals: "website").accessibilityIdentifier("application.website")
                        }
                        if dynamicTypeSize.isAccessibilitySize {
                            NativeLabeledInput(l10n("Career stage"), fieldID: "application.experienceLevel") {
                                Menu {
                                    ForEach(["any", "entry", "mid", "senior"], id: \.self) { level in
                                        Button { manualBinding(\.experienceLevel, .experienceLevel, recordUnchangedChoice: true).wrappedValue = level } label: {
                                            if level == draft.experienceLevel {
                                                Label(careerStageTitle(level), systemImage: "checkmark")
                                            } else {
                                                Text(careerStageTitle(level))
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(careerStageTitle(draft.experienceLevel))
                                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "chevron.up.chevron.down").font(.body.weight(.semibold))
                                    }
                                    .foregroundStyle(ApplyDesign.accent)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityValue(careerStageTitle(draft.experienceLevel))
                                .accessibilityIdentifier("application.experienceLevel")
                            }
                        } else {
                            Picker(l10n("Career stage"), selection: manualBinding(\.experienceLevel, .experienceLevel, recordUnchangedChoice: true)) {
                                Text(l10n("Any / not specified")).tag("any"); Text(l10n("Entry level")).tag("entry")
                                Text(l10n("Mid level")).tag("mid"); Text(l10n("Senior")).tag("senior")
                            }
                        }
                    }
                    Section {
                        NativeLabeledInput(l10n("LinkedIn profile (optional)"), fieldID: "application.linkedin") {
                            TextField("https://www.linkedin.com/in/…", text: manualBinding(\.linkedin, .linkedin))
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .environment(\.layoutDirection, .leftToRight)
                                .focused($focusedField, equals: "linkedin").accessibilityIdentifier("application.linkedin")
                        }
                        if let url = MobileApplicationPolicy.linkedInProfileURL(draft.linkedin) {
                            Link(destination: url) {
                                Label { linkedInActionLabel("Open LinkedIn profile") } icon: { Image(systemName: "arrow.up.right.square") }
                            }
                                .accessibilityIdentifier("application.openLinkedIn")
                        }
                    } header: { Text(l10n("LinkedIn")) } footer: {
                        Text(l10n("Review your link before sharing it. Saving it won’t connect or verify your account. It opens in LinkedIn’s app or website."))
                            .foregroundStyle(Color.primary).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("application.linkedinExplanation")
                    }
                    Section {
                        NativeLabeledInput(l10n("Target roles, separated by commas"), fieldID: "application.targetRoles") {
                            TextField("", text: manualBinding(\.targetRoles, .targetRoles), axis: .vertical)
                                .focused($focusedField, equals: "roles").accessibilityIdentifier("application.targetRoles")
                        }
                        NativeLabeledInput(l10n("Target country codes (optional)"), fieldID: "application.targetCountries") {
                            TextField("", text: manualBinding(\.targetCountries, .targetCountries))
                                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                                .environment(\.layoutDirection, .leftToRight)
                                .focused($focusedField, equals: "countries").accessibilityIdentifier("application.targetCountries")
                        }
                        Toggle(l10n("Remote"), isOn: manualBinding(\.remote, .workModes, recordUnchangedChoice: true)); Toggle(l10n("Hybrid"), isOn: manualBinding(\.hybrid, .workModes, recordUnchangedChoice: true)); Toggle(l10n("On site"), isOn: manualBinding(\.onsite, .workModes, recordUnchangedChoice: true))
                    } header: { Text(l10n("Job preferences")) } footer: {
                        Text(l10n("Use two-letter codes separated by commas, like SA, GB. Or leave this blank. A new CV may start a search. Preferences don’t filter jobs or confirm work eligibility."))
                    }
                    Section {
                        Text(l10n(model.connected ? "Save synchronizes these details with your connected application service." :
                                "Your draft is stored privately on this phone. You can copy these details when applying on an employer’s website."))
                            .font(.caption).foregroundStyle(.secondary)
                        if changed {
                            Text(l10n("Use Cancel to save a phone draft, keep editing, or discard changes. Backgrounding the app keeps a local draft without uploading it."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { profileKeyboardActions }
            .disabled(occupied)
            .onChange(of: draft) { _ in
                contactCopied = false
                model.discardCVNameChoice(for: context, source: searchCVAtOpen)
                if var patch = cvImportPatch, patch.forgetEditedFields(in: draft) {
                    cvImportPatch = patch.hasChanges ? patch : nil
                }
                persistReadMarkerIfOnlyChange()
            }
            .navigationTitle(l10n("Application profile")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        focusedField = nil
                        if changed { dismissalChoice = true }
                        else { closingIntentionally = true; dismiss() }
                    } label: {
                        if dynamicTypeSize.isAccessibilitySize {
                            Label(l10n("Cancel"), systemImage: "xmark").labelStyle(.iconOnly)
                        } else {
                            Text(l10n("Cancel"))
                        }
                    }
                    .accessibilityLabel(l10n("Cancel"))
                    .disabled(occupied)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saving = true
                        Task {
                            if await model.saveProfile(draft, context: context) { finishProfileSave() }
                            else { issue = model.message; saving = false }
                        }
                    } label: {
                        if dynamicTypeSize.isAccessibilitySize {
                            Label(l10n("Save"), systemImage: "checkmark").labelStyle(.iconOnly)
                        } else {
                            Text(l10n("Save"))
                        }
                    }
                    .accessibilityLabel(l10n("Save"))
                    .disabled(occupied || conflicts)
                }
            }
            .fileImporter(isPresented: $pickingPDF, allowedContentTypes: [.pdf]) { result in
                let fromLinkedIn = pickingLinkedInPDF
                pickingLinkedInPDF = false
                do {
                    let url = try result.get()
                    let selectionContext = context
                    Task {
                        readingPDF = true
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer {
                            if scoped { url.stopAccessingSecurityScopedResource() }
                            readingPDF = false
                            checkpointBackgroundDraftIfReady()
                        }
                        do {
                            let bytes = try await Task.detached(priority: .userInitiated) { try MobileApplicationPolicy.readResume(at: url) }.value
                            guard selectionContext == context, selectionContext == model.editContext,
                                  !closingIntentionally else {
                                reportPDFSelectionIssue("The application workspace changed while reading this PDF. Choose it again in the current profile.", fromLinkedIn: fromLinkedIn)
                                return
                            }
                            if fromLinkedIn {
                                await readLinkedInPDF(bytes)
                                return
                            }
                            let candidateFingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                            let locale = l10n.locale
                            let useApple = !CareerAppEnvironment.isUIAcceptance
                            let prepared = await Task.detached(priority: .userInitiated) {
                                await CVProfileReader.inspectForAutofill(bytes, fingerprint: candidateFingerprint,
                                    locale: locale, useAppleIntelligence: useApple)
                            }.value
                            guard selectionContext == context, selectionContext == model.editContext,
                                  !closingIntentionally else { return }
                            if case .suggestions(let details, _) = prepared.outcome,
                               details.isObviousBlankTemplate {
                                reportPDFSelectionIssue("This looks like a blank CV. Choose a filled copy.", fromLinkedIn: false)
                                return
                            }
                            let previousProfile = draft
                            var replacement = draft
                            if let patch = cvImportPatch, patch.fingerprint == draft.resumeSHA256 {
                                replacement = patch.revertingUntouched(in: replacement)
                            }
                            // Validate the new snapshot before changing either the old CV or its imported fields.
                            try replacement.selectResume(bytes, filename: url.lastPathComponent)
                            _ = cvReadGate.next(); cvReview = nil; cvReviewExpanded = false
                            cvImportPatch = nil; cvReadMessage = nil; cvReadCoverage = nil
                            freshPDFSearchFingerprint = replacement.resumeSHA256
                            searchCVAtSelection = model.searchCVIdentifier
                            selectedPDFSearchReview = nil; selectedPDFSearchProfile = nil
                            draft = replacement; resumeFileIssue = nil
                            if let fingerprint = replacement.resumeSHA256 {
                                await readCVDetails(bytes, fingerprint: fingerprint, identityProfile: previousProfile,
                                                    preparedResult: prepared)
                            }
                        } catch {
                            reportPDFSelectionError(error, fromLinkedIn: fromLinkedIn)
                        }
                    }
                } catch {
                    reportPDFSelectionError(error, fromLinkedIn: fromLinkedIn)
                }
            }
            .confirmationDialog(l10n("Keep your profile changes?"), isPresented: $dismissalChoice, titleVisibility: .visible) {
                Button(l10n("Save draft on this phone")) {
                    if model.keepProfileDraft(draft, context: context) {
                        finishProfileSave()
                    }
                    else { issue = model.message }
                }
                Button(l10n("Discard changes"), role: .destructive) {
                    if !checkpointed || model.discardCheckpoint(restoring: original, wasDirty: originallyDirty, context: context) {
                        closingIntentionally = true; dismiss()
                    } else { issue = model.message }
                }
                Button(l10n("Keep editing")) { dismissalChoice = false }
            } message: { Text(l10n("Saving a phone draft does not upload details or submit an application.")) }
            .confirmationDialog(l10n("Replace this phone draft?"), isPresented: $replaceChoice, titleVisibility: .visible) {
                Button(l10n("Use service version"), role: .destructive) {
                    if model.useLatestProfile(context: context) { resetFromModel() }
                    else { issue = model.message }
                }
                Button(l10n("Keep editing")) { replaceChoice = false }
            } message: { Text(l10n("This replaces the phone draft and any PDF selected only on this phone.")) }
            .sheet(isPresented: $linkedInConnection, onDismiss: finishLinkedInPairing) {
                NativeApplicationConnection(model: model)
            }
            .alert(l10n("Job matching could not start"), isPresented: $showSearchSaveFailure) {
                Button(l10n("Done")) { dismiss() }
            } message: {
                Text(l10n.message(model.savedCVSearchIssue ?? "Your profile was saved, but job matching could not start. Choose the CV again from Start."))
            }
        }
        .environment(\.layoutDirection, layoutDirection)
        .tint(ApplyDesign.accent).interactiveDismissDisabled(occupied || changed)
        #if DEBUG
        .modifier(ProfileCityFocusObservation(binding: focusedField, occupied: occupied, record: recordProfileFocus))
        #endif
        .onAppear {
            model.profileEditing = true
            startSavedCVReadIfNeeded()
        }
        .task {
            if openPickerOnAppear && !initialPickerRequested {
                initialPickerRequested = true
                pickingLinkedInPDF = false
                pickingPDF = true
            }
        }
        .task(id: model.offersHostedLinkedInSignIn) {
            await checkLinkedInAvailability()
        }
        .onChange(of: model.busy) { busy in
            if !busy { startSavedCVReadIfNeeded() }
        }
        .onDisappear {
            _ = cvReadGate.next()
            model.profileEditing = false
            if changed && !closingIntentionally && !saving && !model.busy {
                _ = model.keepProfileDraft(draft, context: context)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { checkpointBackgroundDraftIfReady() }
        }
    }
    private var linkedInAssistSection: some View {
        Section {
            if model.currentLinkedInSuggestion(for: context) == nil {
                Text(l10n("LinkedIn can suggest your name and verified email after you connect its Career Finder workspace. Review the details before adding them to your draft."))
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if linkedInScopeChanged {
                Text(l10n("Your previous profile and PDF remain in their separate phone workspace. To copy them into this account, close this editor and review Settings, Phone data and recovery."))
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile.linkedinSuggestion.previousWorkspace")
            }
            if !model.offersHostedLinkedInSignIn {
                Text(l10n("LinkedIn profile suggestions require a paired Career Finder workspace. Your custom service and its profile stay separate."))
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile.linkedinSuggestion.customService")
                if !model.connected {
                    Button {
                        if checkpointBeforeLinkedIn() { linkedInConnection = true }
                    } label: {
                        linkedInActionLabel("Connect this phone with your code")
                    }.disabled(occupied || conflicts)
                        .accessibilityIdentifier("profile.linkedinSuggestion.reconnect")
                }
            } else {
                if let suggestion = model.currentLinkedInSuggestion(for: context) {
                    Button {
                        focusedField = nil
                        selectedLinkedInFields = suggestion.defaultFields(in: draft)
                        reviewingLinkedIn = suggestion
                    } label: {
                        linkedInActionLabel("Review LinkedIn suggestions")
                    }.disabled(occupied || conflicts).accessibilityIdentifier("profile.linkedinSuggestion.review")
                    if reviewingLinkedIn == suggestion {
                        ForEach(LinkedInProfileSuggestion.Field.allCases, id: \.self) { field in
                            if let value = suggestion.value(for: field) {
                                Toggle(isOn: Binding(
                                    get: { selectedLinkedInFields.contains(field) },
                                    set: { selected in
                                        if selected { selectedLinkedInFields.insert(field) }
                                        else { selectedLinkedInFields.remove(field) }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(l10n(field.label)).font(.subheadline.weight(.semibold))
                                        Text(l10n.format("LinkedIn suggests: {0}", [value]))
                                        Text(l10n.format("Current draft: {0}", [
                                            suggestion.current(field, in: draft).isEmpty ? l10n("Not provided") : suggestion.current(field, in: draft)
                                        ])).foregroundStyle(.secondary)
                                    }.fixedSize(horizontal: false, vertical: true)
                                }.accessibilityIdentifier("profile.linkedinSuggestion.\(field.rawValue)")
                            }
                        }
                        Text(l10n("Only selected fields change in this phone draft. Your PDF and other details stay as they are; tap Save after reviewing."))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button {
                            guard let current = model.currentLinkedInSuggestion(for: context), current == reviewingLinkedIn else {
                                reviewingLinkedIn = nil
                                issue = "The connected workspace changed. Refresh its LinkedIn details before using them."
                                return
                            }
                            draft = current.applying(selectedLinkedInFields, to: draft)
                            for field in selectedLinkedInFields { cvImportPatch?.forget(field.profileField) }
                            reviewingLinkedIn = nil; selectedLinkedInFields = []; issue = nil
                        } label: {
                            linkedInActionLabel("Use selected details in my draft")
                        }.disabled(occupied || conflicts || selectedLinkedInFields.isEmpty)
                            .accessibilityIdentifier("profile.linkedinSuggestion.apply")
                    }
                } else if model.connected {
                    Text(l10n("No LinkedIn suggestions are available for this workspace yet. Link LinkedIn in your browser, then refresh here."))
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                if model.connected {
                    Button {
                        Task { if !(await model.refresh()) { issue = model.message } }
                    } label: {
                        linkedInActionLabel("Refresh LinkedIn details")
                    }.disabled(occupied).accessibilityIdentifier("profile.linkedinSuggestion.refresh")
                    if linkedInStatus == true,
                       let account = MobileApplicationPolicy.servicePageURL(.account, address: model.serviceAddress) {
                        NativeHostedServiceLink(url: account, prepare: { focusedField = nil },
                                                allowed: { checkpointBeforeLinkedIn() }) {
                            Label { linkedInActionLabel("Link LinkedIn in your browser") } icon: { Image(systemName: "safari") }
                        }.disabled(occupied || conflicts).accessibilityIdentifier("profile.linkedinSuggestion.account")
                    }
                } else {
                    if checkingLinkedInStatus {
                        ProgressView(l10n("Checking LinkedIn sign-in availability"))
                    } else if linkedInStatus == true {
                        NativeHostedServiceLink(url: LinkedInSignInStatus.signInURL, prepare: { focusedField = nil },
                                                allowed: { checkpointBeforeLinkedIn() }) {
                            Label { linkedInActionLabel("Sign in with LinkedIn") } icon: { Image(systemName: "safari") }
                        }.disabled(occupied || conflicts).accessibilityIdentifier("profile.linkedinSuggestion.signIn")
                        Button {
                            if checkpointBeforeLinkedIn() { linkedInConnection = true }
                        } label: {
                            linkedInActionLabel("Connect this phone with your code")
                        }.disabled(occupied || conflicts).accessibilityIdentifier("profile.linkedinSuggestion.connect")
                    } else if linkedInStatusChecked && linkedInStatus == false {
                        Text(l10n("LinkedIn sign-in is not enabled on Career Finder yet. Enter your details manually or check again later."))
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(l10n("LinkedIn sign-in availability could not be checked. Enter your details manually or try again."))
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        Task { await checkLinkedInAvailability() }
                    } label: {
                        linkedInActionLabel("Check LinkedIn availability again")
                    }.disabled(checkingLinkedInStatus || occupied)
                        .accessibilityIdentifier("profile.linkedinSuggestion.checkAvailability")
                }
            }
        } header: { Text(l10n("Fill from LinkedIn")) } footer: {
            Text(l10n("LinkedIn sign-in shares basic contact details. Import your LinkedIn profile PDF to add your work and education history."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var linkedInPDFImport: some View {
        Button {
            pickingLinkedInPDF = true
            linkedInPDFFileIssue = nil
            linkedInPDFMessage = nil
            linkedInPDFUsedApple = false
            pickingPDF = true
        } label: {
            Label(l10n("Import LinkedIn profile PDF"), systemImage: "doc.text")
                .fixedSize(horizontal: false, vertical: true)
        }.disabled(occupied || conflicts).accessibilityIdentifier("profile.linkedinPDF")
        if let linkedInPDFFileIssue {
            Text(l10n.message(linkedInPDFFileIssue)).font(.footnote).foregroundStyle(NativeDesign.danger)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityIdentifier("profile.linkedinPDF.fileIssue")
        }
        if let linkedInPDFMessage {
            Text(l10n(linkedInPDFMessage)).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("profile.linkedinPDF.message")
            if linkedInPDFUsedApple { Text(l10n("Analyzed on this iPhone")).font(.caption).foregroundStyle(.secondary) }
        }
        if !draft.linkedInSections.isEmpty {
            NavigationLink {
                NativeForm {
                    ForEach(Array(draft.linkedInSections.enumerated()), id: \.offset) { _, section in
                        Section {
                            Text(verbatim: section.text).textSelection(.enabled)
                        } header: {
                            Text(verbatim: section.title)
                        }
                    }
                    Button(l10n("Remove imported LinkedIn sections"), role: .destructive) {
                        draft.linkedInSections.removeAll()
                    }.disabled(occupied || conflicts)
                }.navigationTitle(l10n("LinkedIn profile sections"))
            } label: {
                Label(l10n("LinkedIn profile sections"), systemImage: "text.alignleading")
            }.accessibilityIdentifier("profile.linkedinPDF.sections")
        }
    }
    private func linkedInActionLabel(_ title: String) -> some View {
        Text(l10n(title))
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func checkpointBeforeLinkedIn() -> Bool {
        guard !occupied, !conflicts else { return false }
        focusedField = nil
        guard changed else { return true }
        guard model.keepProfileDraft(draft, context: context) else { issue = model.message; return false }
        checkpointed = true
        return true
    }
    private func finishLinkedInPairing() {
        let current = model.editContext
        if current.serviceAddress != context.serviceAddress || current.workspaceID != context.workspaceID {
            resetFromModel()
            reviewingLinkedIn = nil; selectedLinkedInFields = []
            linkedInScopeChanged = true
        } else if current.revision != context.revision {
            resetFromModel()
        }
    }
    private func checkLinkedInAvailability() async {
        guard model.offersHostedLinkedInSignIn else {
            linkedInStatus = nil; linkedInStatusChecked = false; checkingLinkedInStatus = false
            return
        }
        guard !checkingLinkedInStatus else { return }
        checkingLinkedInStatus = true
        #if DEBUG
        if CareerAppEnvironment.isUIAcceptance {
            let fixture = ProcessInfo.processInfo.environment["CAREER_UI_LINKEDIN_STATUS"]
            linkedInStatus = fixture == "available" ? true : fixture == "disabled" ? false : nil
            linkedInStatusChecked = fixture != nil; checkingLinkedInStatus = false
            return
        }
        #endif
        let available = await LinkedInSignInStatus.fetch()
        guard !Task.isCancelled else { checkingLinkedInStatus = false; return }
        linkedInStatus = available; linkedInStatusChecked = true; checkingLinkedInStatus = false
    }
    private var contactReuseFields: [(id: String, label: String, value: String, leftToRight: Bool)] {
        [
            ("firstName", "First or single name", draft.firstName, false),
            ("lastName", "Last name", draft.lastName, false),
            ("email", "Email", draft.email, true),
            ("phone", "Phone", draft.phone, true),
            ("city", "City", draft.city, false),
            ("website", "Website or portfolio", draft.website, true),
            ("linkedin", "LinkedIn profile", draft.linkedin, true)
        ].filter { !$0.2.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private var contactReuseSection: some View {
        Section {
            Button { focusedField = nil; reuseExpanded.toggle() } label: {
                Label(l10n("Reuse your contact details"), systemImage: reuseExpanded ? "chevron.up" : "chevron.down")
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }.accessibilityIdentifier("profile.reuse")
                .accessibilityValue(l10n(reuseExpanded ? "Expanded" : "Collapsed"))
            if reuseExpanded {
                ForEach(contactReuseFields, id: \.id) { field in
                    Button {
                        // The chosen field only; no account, form or network operation.
                        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: field.value]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                        contactCopied = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l10n.format("Copy {0}", [l10n(field.label)]))
                            Text(field.value).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .environment(\.layoutDirection, field.leftToRight ? .leftToRight : layoutDirection)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.accessibilityIdentifier("profile.copy.\(field.id)")
                        .accessibilityLabel(l10n.format("Copy {0}", [l10n(field.label)]))
                        .accessibilityValue(field.value)
                }
                if contactCopied {
                    Text(l10n("Copied. Paste it into the employer’s form and check it before submitting."))
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("profile.copy.confirmation")
                }
            }
        }
    }
    private func resetFromModel() {
        _ = cvReadGate.next(); cvReview = nil; cvReadMessage = nil; cvReadCoverage = nil
        cvReviewExpanded = false; cvImportPatch = nil; cvUsedApple = false
        freshPDFSearchFingerprint = nil; searchCVAtSelection = nil
        selectedPDFSearchReview = nil; selectedPDFSearchProfile = nil
        resumeFileIssue = nil; linkedInPDFFileIssue = nil
        linkedInPDFMessage = nil; linkedInPDFUsedApple = false
        draft = model.profile; original = draft; originallyDirty = model.profileNeedsSync
        context = model.editContext; checkpointed = false; issue = nil
        canReplaceSearchCVAtOpen = model.canUseProfilePDFForSearch(originalProfile: original,
            expectedSearchCV: model.searchCVIdentifier)
        savedCVReadRequested = false
        startSavedCVReadIfNeeded()
    }
    #if DEBUG
    private func recordProfileFocus(_ event: CareerAppEnvironment.ProfileFocusEvent, native: UITextField? = nil) {
        CareerAppEnvironment.recordProfileFocus(event, binding: focusedField, occupied: occupied,
            sceneActive: scenePhase == .active, nativeCity: native?.accessibilityIdentifier == "application.city",
            nativeHasIdentifier: native?.accessibilityIdentifier?.isEmpty == false,
            nativeFirstResponder: native?.isFirstResponder == true)
    }
    #endif

    @ViewBuilder private var profileKeyboardActions: some View {
        if let focusedField {
            HStack(spacing: 12) {
                if focusedField == "email" {
                    Button {
                        manualBinding(\.email, .email, recordUnchangedChoice: true).wrappedValue = ""
                    } label: {
                        Label {
                            if !dynamicTypeSize.isAccessibilitySize { Text(l10n("Clear email")) }
                        } icon: {
                            Image(systemName: "xmark.circle")
                        }
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(l10n("Clear email"))
                    .accessibilityIdentifier("profile.email.clear")
                    .disabled(draft.email.isEmpty && draft.cvFieldOwnership.fields[CVProfileField.email.rawValue] == .manual)
                }
                Spacer()
                Button {
                    self.focusedField = nil
                } label: {
                    Text(l10n("Done"))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(l10n("Done typing"))
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    private var cvSectionsEditor: some View {
        NativeForm {
            ForEach(draft.cvSections.indices, id: \.self) { index in
                let section = draft.cvSections[index]
                let title = section.title.isEmpty ? l10n("Additional information") : section.title
                Section {
                    TextField(title, text: Binding(
                        get: { draft.cvSections.indices.contains(index) ? draft.cvSections[index].text : "" },
                        set: { if draft.cvSections.indices.contains(index) { draft.cvSections[index].text = $0 } }
                    ), axis: .vertical)
                    .lineLimit(1...12)
                    .focused($focusedField, equals: "cvSection.\(index)")
                    .disabled(occupied || conflicts)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("profile.cvSection.\(index)")
                } header: {
                    Text(verbatim: title)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { profileKeyboardActions }
        .navigationTitle(l10n("CV sections"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func startSavedCVReadIfNeeded() {
        guard !openPickerOnAppear, !savedCVReadRequested, !occupied, !conflicts,
              context == model.editContext, draft.needsCVAutofill,
              let bytes = draft.resumeData, let fingerprint = draft.resumeSHA256 else { return }
        savedCVReadRequested = true
        readingPDF = true
        Task {
            defer { readingPDF = false; checkpointBackgroundDraftIfReady() }
            await readCVDetails(bytes, fingerprint: fingerprint)
        }
    }
    private func persistReadMarkerIfOnlyChange() {
        guard !changed, draft.cvAutofillMarker != original.cvAutofillMarker || draft.cvFieldOwnership != original.cvFieldOwnership,
              !draft.needsCVAutofill, let fingerprint = draft.resumeSHA256 else { return }
        if model.completeLocalCVAutofill(for: fingerprint, context: context, originalProfile: original, ownership: draft.cvFieldOwnership) {
            original.cvAutofillMarker = draft.cvAutofillMarker
            original.cvFieldOwnership = draft.cvFieldOwnership
        }
    }
    private func readCVDetails(_ bytes: Data, fingerprint: String, explicitReview: Bool = false,
                               identityProfile: PhoneApplicationProfile? = nil,
                               preparedResult: CVProfileReader.ReadResult? = nil) async {
        let ticket = cvReadGate.next()
        cvReview = nil; cvReviewExpanded = false; cvReadMessage = nil; cvReadCoverage = nil; cvUsedApple = false
        let locale = l10n.locale
        let useApple = !CareerAppEnvironment.isUIAcceptance
        let result: CVProfileReader.ReadResult?
        if let preparedResult {
            result = SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == fingerprint.lowercased()
                ? preparedResult : nil
        } else {
            result = await Task.detached(priority: .userInitiated) { () -> CVProfileReader.ReadResult? in
                guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == fingerprint.lowercased() else { return nil }
                return await CVProfileReader.inspectForAutofill(bytes, fingerprint: fingerprint,
                    locale: locale, useAppleIntelligence: useApple)
            }.value
        }
        guard cvReadGate.accepts(ticket, expectedFingerprint: fingerprint, profile: draft),
              context == model.editContext, !conflicts else { return }
        guard let result else {
            cvReadMessage = "This saved PDF snapshot could not be verified. Choose the PDF again to read its details."
            return
        }
        cvReadCoverage = result.coverage
        cvUsedApple = result.usedAppleIntelligence
        var allowLinkedInFill = true
        switch result.outcome {
        case .suggestions(let suggestion, let scanned):
            if suggestion.isObviousBlankTemplate {
                if freshPDFSearchFingerprint == fingerprint {
                    selectedPDFSearchReview = nil; selectedPDFSearchProfile = nil
                }
                cvReadMessage = "This looks like a blank CV. Choose a filled copy."
                return
            }
            if freshPDFSearchFingerprint == fingerprint {
                selectedPDFSearchReview = suggestion
                selectedPDFSearchProfile = CVProfileReader.jobSearchProfile(from: suggestion)
            }
            cvWasScanned = scanned
            let before = draft
            // A retained PDF can belong to someone else. Check the draft as it stands after the read.
            if freshPDFSearchFingerprint != fingerprint, !canAutofillRetainedCV(suggestion, into: before) {
                cvReview = suggestion
                cvReadMessage = "Some CV details differ from your profile. Review them to choose which values to use."
                allowLinkedInFill = false
                break
            }
            var after = suggestion.fillingApplicationProfile(before, identityProfile: identityProfile ?? before,
                explicitReview: explicitReview, legacySearchFingerprint: model.legacySeparateSearchFingerprint,
                legacyPrimaryApplicationPDF: model.legacyPrimaryApplicationPDF)
            if before.cvSections.isEmpty { after.cvSections = suggestion.sections }
            let patch = CVImportPatch(fingerprint: fingerprint, before: before, after: after, fields: Set(CVProfileField.allCases))
            draft = after
            if !patch.hasChanges {
                let differs = suggestion.values.contains { field, value in field.current(in: draft) != value }
                cvReadMessage = differs
                    ? "Some CV details differ from your profile. Review them to choose which values to use."
                    : "Details found in the CV are already filled in your profile. Your entries were kept."
            } else {
                cvImportPatch = patch
                cvReadMessage = !before.skills.isEmpty && before.skills != after.skills
                    ? "Skills updated from this CV. Review your profile before saving."
                    : "Empty profile fields were filled from this CV on your phone. Check them before Save."
            }
            cvReview = suggestion
        case .noRecognizableDetails(let scanned):
            if freshPDFSearchFingerprint == fingerprint { selectedPDFSearchReview = nil; selectedPDFSearchProfile = nil }
            cvReadMessage = scanned
                ? "No reliable details were found in this scanned PDF. Try a clearer or text-based PDF, or enter details yourself."
                : "No reliable profile details were found in this PDF. Enter details yourself or choose another PDF."
        case .scanLanguageUnavailable:
            if freshPDFSearchFingerprint == fingerprint { selectedPDFSearchReview = nil; selectedPDFSearchProfile = nil }
            cvReadMessage = "This device cannot read the language in this scanned PDF. Choose a text-based PDF or enter details yourself."
        }
        if allowLinkedInFill, let linkedin = model.currentLinkedInSuggestion(for: context) {
            let combined = linkedin.fillingAfterCV(into: draft)
            if combined.hasUserFacingChanges(comparedTo: draft) {
                draft = combined
                cvReadMessage = "LinkedIn filled missing contact details. Check your profile before Save."
            }
        }
        if !result.coverage.limitations.contains(.cancelled) {
            draft.completeCVAutofill(for: fingerprint)
            persistReadMarkerIfOnlyChange()
        }
    }

    private func canAutofillRetainedCV(_ suggestion: CVProfileSuggestions, into profile: PhoneApplicationProfile) -> Bool {
        guard suggestion.matchesSavedIdentity(in: profile) else { return false }
        // A saved name and a printed email alone cannot establish a match.
        let identity: Set<CVProfileField> = [.firstName, .lastName, .email]
        let saved = identity.filter { !$0.current(in: profile).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let parsed = identity.filter { !(suggestion.values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return saved.isEmpty || parsed.isEmpty || !saved.isDisjoint(with: parsed)
    }

    private func readLinkedInPDF(_ bytes: Data) async {
        let expectedContext = context
        let ticket = cvReadGate.next()
        let locale = l10n.locale
        let useApple = !CareerAppEnvironment.isUIAcceptance
        let result = await Task.detached(priority: .userInitiated) {
            let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            return await CVProfileReader.inspectForAutofill(bytes, fingerprint: fingerprint, locale: locale, useAppleIntelligence: useApple)
        }.value
        guard cvReadGate.generation == ticket, expectedContext == context, expectedContext == model.editContext,
              !closingIntentionally, !conflicts else { return }
        guard case .suggestions(let extracted, _) = result.outcome else {
            linkedInPDFMessage = "No profile details could be read from this PDF."
            return
        }
        guard let combined = extracted.fillingFromLinkedInExport(into: draft) else {
            linkedInPDFMessage = "This LinkedIn PDF has a different name or email. Check that it is your profile."
            return
        }
        let changed = combined.hasUserFacingChanges(comparedTo: draft)
        draft = combined
        linkedInPDFUsedApple = result.usedAppleIntelligence
        linkedInPDFMessage = result.coverage.isPartial
            ? "Part of the LinkedIn PDF could be read. Check the draft against your export."
            : changed ? "Your profile was filled from the LinkedIn PDF. Review it before Save."
                : "The LinkedIn PDF did not add any new details."
    }
    private func serverProfile(_ profile: PhoneApplicationProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            profileField("Name", [profile.firstName, profile.lastName].filter { !$0.isEmpty }.joined(separator: " "))
            profileField("Email", profile.email); profileField("Phone", profile.phone)
            profileField("Location", [profile.city, profile.country].filter { !$0.isEmpty }.joined(separator: ", "))
            profileField("Headline", profile.headline); profileField("Skills", profile.skills)
            profileField("Portfolio", profile.website); profileField("LinkedIn profile", profile.linkedin)
            profileField("Career stage", displayedExperience(profile.experienceLevel))
            profileField("Target roles", profile.targetRoles); profileField("Target countries", profile.targetCountries)
            profileField("Work preferences", displayedWorkPreferences(profile))
            profileField("CV", profile.resumeName)
            if let hash = profile.resumeSHA256 { profileField("CV fingerprint", hash) }
        }.padding(.vertical, 8)
    }
    private func profileField(_ title: String, _ value: String) -> some View {
        let leftToRight = ["Email", "Phone", "Portfolio", "LinkedIn profile", "Target countries", "CV fingerprint"].contains(title)
        return VStack(alignment: .leading, spacing: 3) {
            Text(l10n(title)).font(.caption).foregroundStyle(.secondary)
            Text(value.isEmpty ? l10n("Not provided") : value).font(.subheadline).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.layoutDirection, leftToRight ? .leftToRight : layoutDirection)
        }.accessibilityElement(children: .combine)
    }
    private func displayedExperience(_ stored: String) -> String {
        if let label = PhoneProfileDisplay.experienceLabel(for: stored) { return l10n(label) }
        return stored
    }
    private func displayedWorkPreferences(_ profile: PhoneApplicationProfile) -> String {
        PhoneProfileDisplay.workPreferenceLabels(remote: profile.remote, hybrid: profile.hybrid, onsite: profile.onsite)
            .map { l10n($0) }.joined(separator: ", ")
    }
    private func cvReviewChoice(_ field: CVProfileSuggestions.Field, value: String, fingerprint: String,
                                country: String?) -> some View {
        let label = l10n(country == nil ? field.label : "Location")
        let displayed = cvDisplayValue(value, for: field)
        let current = field.current(in: draft)
        let currentValues = [current.isEmpty ? nil : cvDisplayValue(current, for: field),
                             country != nil && !draft.country.isEmpty ? countryName(draft.country) : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let countryDisplay = country.map(countryName)
        let suggestion = [displayed, countryDisplay].compactMap { $0 }.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.weight(.semibold))
            Text(displayed)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("profile.cvReview.\(field.rawValue)")
            if let countryDisplay {
                Text(countryDisplay)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("profile.cvReview.country")
            }
            if current != value || country.map({ $0 != draft.country }) == true {
                if !currentValues.isEmpty {
                    Text(l10n.format("Current draft: {0}", [currentValues]))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    guard !occupied, !conflicts, fingerprint == draft.resumeSHA256 else { return }
                    var patch = cvImportPatch ?? CVImportPatch(fingerprint: fingerprint, before: draft, after: draft, fields: [])
                    var updated = draft
                    if let country {
                        patch.useLocation(city: value, country: country, in: &updated)
                    } else {
                        patch.use(value, for: field, in: &updated)
                    }
                    draft = updated
                    cvImportPatch = patch
                } label: {
                    Text(l10n(country == nil ? "Use CV value" : "Use city and country from CV"))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(occupied || conflicts)
                .accessibilityLabel(l10n.format("Use {0} from CV: {1}", [label, suggestion]))
                .accessibilityIdentifier(country == nil ? "profile.cvReview.use.\(field.rawValue)" : "profile.cvReview.use.location")
            }
        }
    }

    private func countryName(_ code: String) -> String { l10n.locale.localizedString(forRegionCode: code) ?? code }
    private func cvDisplayValue(_ value: String, for field: CVProfileSuggestions.Field) -> String {
        switch field {
        case .country: return countryName(value)
        case .experienceLevel: return careerStageTitle(value)
        case .workModes:
            var display = PhoneApplicationProfile()
            field.assign(value, to: &display)
            return displayedWorkPreferences(display)
        case .targetCountries:
            return MobileApplicationPolicy.profileListItems(value).map(countryName).joined(separator: ", ")
        default: return value
        }
    }
}

#if DEBUG
@MainActor
private struct ProfileCityFocusObservation: ViewModifier {
    let binding: String?
    let occupied: Bool
    let record: (CareerAppEnvironment.ProfileFocusEvent, UITextField?) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if CareerAppEnvironment.observesProfileFocus {
            content
                .onChange(of: binding) { _ in record(.bindingChanged, nil) }
                .onChange(of: occupied) { _ in record(.occupiedChanged, nil) }
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) {
                    if let field = $0.object as? UITextField { record(.editingBegan, field) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) {
                    if let field = $0.object as? UITextField { record(.editingEnded, field) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in record(.keyboardWillShow, nil) }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in record(.keyboardDidShow, nil) }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in record(.keyboardWillHide, nil) }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in record(.keyboardDidHide, nil) }
        } else {
            content
        }
    }
}

/// These subscriptions observe only while this editor is mounted. Native field
/// identity is classified from its exact allowlisted identifier, never inferred
/// from the binding or a text value. Separate observations are not atomic.
@MainActor
private struct NativeOpportunityFocusObservation: ViewModifier {
    let focusedField: String?
    let busy: Bool
    let sceneActive: Bool

    static func record(_ event: CareerAppEnvironment.OpportunityFocusEvent, binding: String?,
                       busy: Bool, sceneActive: Bool, nativeField: UITextField? = nil) {
        guard CareerAppEnvironment.isUIAcceptance else { return }
        let current = CareerAppEnvironment.OpportunityFocusField(binding: binding)
        let isNativeEvent = event == .textEditingBegan || event == .textEditingEnded
        let observed = nativeField.map {
            CareerAppEnvironment.OpportunityFocusField(nativeIdentifier: $0.accessibilityIdentifier)
        } ?? (isNativeEvent ? .unknown : current)
        CareerAppEnvironment.recordOpportunityFocus(event, field: observed, flags: [
            .bindingNone: current == .none, .bindingURL: current == .url,
            .bindingTitle: current == .title, .bindingCompany: current == .company,
            .bindingLocation: current == .location, .bindingUnknown: current == .unknown,
            .busy: busy, .sceneActive: sceneActive,
            .hasNativeField: nativeField != nil,
            .nativeIsFirstResponder: nativeField?.isFirstResponder ?? false,
            .nativeHasWindow: nativeField?.window != nil,
            .nativeEnabled: nativeField?.isEnabled ?? false,
            .nativeUserInteractionEnabled: nativeField?.isUserInteractionEnabled ?? false,
            .nativeIdentifierKnown: nativeField != nil && observed != .unknown
        ])
    }
    private func observe(_ event: CareerAppEnvironment.OpportunityFocusEvent, nativeField: UITextField? = nil) {
        Self.record(event, binding: focusedField, busy: busy, sceneActive: sceneActive, nativeField: nativeField)
    }
    func body(content: Content) -> some View {
        content
            .onAppear { observe(.editorAppeared) }
            .onDisappear { observe(.editorDisappeared) }
            .onChange(of: focusedField) { value in
                Self.record(.focusBindingChanged, binding: value, busy: busy, sceneActive: sceneActive)
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { notification in
                observe(.textEditingBegan, nativeField: notification.object as? UITextField)
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { notification in
                observe(.textEditingEnded, nativeField: notification.object as? UITextField)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in observe(.keyboardWillShow) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in observe(.keyboardDidShow) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in observe(.keyboardWillHide) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in observe(.keyboardDidHide) }
    }
}
#endif

struct NativeOpportunityEditor: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft: PhoneOpportunityDraft
    @State private var original: PhoneOpportunityDraft
    @State private var dismissalChoice = false
    @State private var closingIntentionally = false
    /// Set before the add task starts, so a second tap cannot save the draft again.
    @State private var adding = false
    @State private var issue: String?
    /// Pins the role-and-employer correction to the field that still needs it.
    @State private var detailsAnchor: String?
    /// Pins the length correction to the first field that is still too long.
    @State private var lengthAnchor: String?
    @FocusState private var focusedField: String?
    init(model: NativeApplicationsStore, initialDraft: PhoneOpportunityDraft? = nil) {
        self.model = model
        let startingDraft = model.opportunityDraft.hasContent ? model.opportunityDraft : initialDraft ?? model.opportunityDraft
        _draft = State(initialValue: startingDraft)
        _original = State(initialValue: startingDraft)
    }
    private var changed: Bool { draft != original }
    private var invalidLink: Bool { issue == MobileApplicationPolicy.invalidJobLinkMessage }
    private var duplicateLink: Bool { issue == MobileApplicationPolicy.duplicateOpportunityMessage }
    private var linkCorrection: Bool { invalidLink || duplicateLink }
    private var missingDetails: Bool { issue == MobileApplicationPolicy.missingOpportunityDetailsMessage }
    private var overLimit: Bool { issue == PhoneOpportunityDraft.storageLimitMessage }
    private var correctionField: String? {
        if linkCorrection { return "url" }
        if missingDetails { return detailsAnchor }
        if overLimit { return lengthAnchor }
        return nil
    }
    private func moveToField(_ target: String, using scroll: ScrollViewProxy) {
        focusedField = nil
        scroll.scrollTo(target, anchor: .top)
        DispatchQueue.main.async { focusedField = target }
    }
    private func keepFocusedDetailAboveKeyboard(using scroll: ScrollViewProxy) {
        guard scenePhase == .active, !model.busy,
              let focusedField, focusedField == "company" || focusedField == "location" else { return }
        scroll.scrollTo(focusedField, anchor: .center)
    }
    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func refreshMissingDetails() {
        guard missingDetails, !trimmed(draft.title).isEmpty, !trimmed(draft.company).isEmpty else { return }
        issue = nil
        detailsAnchor = nil
    }
    private func lengthField() -> String? {
        if draft.url.count > 4_096 { return "url" }
        if draft.title.count > 500 { return "title" }
        if draft.company.count > 500 { return "company" }
        if draft.location.count > 500 { return "location" }
        if draft.country.count > 2 { return "country" }
        return nil
    }
    private func refreshLength() {
        guard overLimit else { return }
        guard let field = lengthField() else { issue = nil; lengthAnchor = nil; return }
        lengthAnchor = field
    }
    private func showKeptIssue(_ reported: String?) {
        issue = reported
        if reported == PhoneOpportunityDraft.storageLimitMessage {
            detailsAnchor = nil
            let field = lengthField()
            lengthAnchor = field
        } else {
            lengthAnchor = nil
        }
    }

    private func correction(_ message: String) -> some View {
        Text(l10n.message(message))
            .foregroundStyle(NativeDesign.danger)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("opportunity.error")
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            NativeForm {
                Section {
                    NativeLabeledInput(l10n("Public HTTPS job link"), fieldID: "opportunity.url") {
                        TextField("https://…", text: $draft.url)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                            .accessibilityIdentifier("opportunity.url")
                            .focused($focusedField, equals: "url").submitLabel(.next)
                            .onSubmit { moveToField("title", using: scroll) }
                    }.id("url")
                    if linkCorrection || (overLimit && lengthAnchor == "url"), let issue { correction(issue) }
                } header: {
                    Text(l10n("Job link"))
                } footer: {
                    Text(l10n("Paste a public HTTPS job link. Connected Lever postings can fill in the details. This draft stays on your iPhone until you add the job."))
                }
                Section(l10n("Opportunity details")) {
                    NativeLabeledInput(l10n("Role title"), fieldID: "opportunity.title") {
                        TextField("", text: $draft.title).accessibilityIdentifier("opportunity.title")
                            .focused($focusedField, equals: "title").submitLabel(.next)
                            .onSubmit { moveToField("company", using: scroll) }
                    }.id("title")
                    if (detailsAnchor == "title" && missingDetails) || (overLimit && lengthAnchor == "title"), let issue { correction(issue) }
                    NativeLabeledInput(l10n("Employer"), fieldID: "opportunity.company") {
                        TextField("", text: $draft.company).accessibilityIdentifier("opportunity.company")
                            .focused($focusedField, equals: "company").submitLabel(.next)
                            .onSubmit { moveToField("location", using: scroll) }
                    }.id("company")
                    if (detailsAnchor == "company" && missingDetails) || (overLimit && lengthAnchor == "company"), let issue { correction(issue) }
                    NativeLabeledInput(l10n("Location or remote"), fieldID: "opportunity.location") {
                        TextField("", text: $draft.location)
                            .focused($focusedField, equals: "location").submitLabel(.done).onSubmit { focusedField = nil }
                            .accessibilityIdentifier("opportunity.location")
                    }.id("location")
                    if overLimit, lengthAnchor == "location", let issue { correction(issue) }
                    NativeCountryField(selection: $draft.country, emptyLabel: l10n("Not specified"),
                                       fieldID: "opportunity.country") {
                        focusedField = nil
                    }.id("country")
                    if overLimit, lengthAnchor == "country", let issue { correction(issue) }
                }
                if let issue, !linkCorrection, !missingDetails, !overLimit { Section { correction(issue) } }
                Section {
                    Text(l10n("Saving a job won’t send an application. We check Auto Apply eligibility during review."))
                        .font(.footnote).foregroundStyle(NativeDesign.muted)
                }
            }.disabled(model.busy)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if focusedField != nil {
                        NativeKeyboardDoneBar {
                            #if DEBUG
                            NativeOpportunityFocusObservation.record(.doneActionEntered, binding: focusedField,
                                busy: model.busy, sceneActive: scenePhase == .active)
                            #endif
                            focusedField = nil
                        }
                    }
                }
                .navigationTitle(l10n("Add opportunity")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n("Cancel")) {
                            focusedField = nil
                            if changed { dismissalChoice = true }
                            else { closingIntentionally = true; dismiss() }
                        }.disabled(model.busy)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(l10n("Add")) {
                            guard !adding else { return }
                            adding = true
                            Task {
                            guard model.keepOpportunityDraft(draft) else { adding = false; showKeptIssue(model.message); return }
                            // A linked add clears this draft, then waits. Leaving the sheet marked
                            // intentional stops a background from writing the open form back on top.
                            closingIntentionally = true
                            if await model.addJob(url: draft.url, title: draft.title, company: draft.company, location: draft.location, country: draft.country) {
                                dismiss()
                            }
                            else {
                                adding = false
                                closingIntentionally = false
                                let reported = model.message
                                issue = reported
                                lengthAnchor = nil
                                if reported == MobileApplicationPolicy.invalidJobLinkMessage
                                    || reported == MobileApplicationPolicy.duplicateOpportunityMessage {
                                    detailsAnchor = nil
                                } else if reported == MobileApplicationPolicy.missingOpportunityDetailsMessage {
                                    let anchor = trimmed(draft.title).isEmpty ? "title" : "company"
                                    detailsAnchor = anchor
                                } else {
                                    detailsAnchor = nil
                                }
                            }
                            }
                        }.disabled(model.busy || adding || draft.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("opportunity.save")
                    }
                }
                .confirmationDialog(l10n("Keep this opportunity draft?"), isPresented: $dismissalChoice, titleVisibility: .visible) {
                    Button(l10n("Save draft on this phone")) {
                        if model.keepOpportunityDraft(draft) { closingIntentionally = true; dismiss() }
                        else { showKeptIssue(model.message) }
                    }
                    Button(l10n("Discard draft"), role: .destructive) {
                        closingIntentionally = true
                        if model.keepOpportunityDraft(PhoneOpportunityDraft()) { dismiss() }
                        else { closingIntentionally = false; issue = model.message }
                    }
                    Button(l10n("Keep editing")) { dismissalChoice = false }
                        .accessibilityIdentifier("opportunity.keepEditing")
                } message: { Text(l10n("Saving a draft does not add it to the service or submit an application.")) }
                .onChange(of: correctionField) { target in
                    guard let target else { return }
                    if target == "country" { focusedField = nil; scroll.scrollTo(target, anchor: .top) }
                    else { moveToField(target, using: scroll) }
                }
                .onChange(of: focusedField) { _ in keepFocusedDetailAboveKeyboard(using: scroll) }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    keepFocusedDetailAboveKeyboard(using: scroll)
                }
            }
        }.tint(ApplyDesign.accent).interactiveDismissDisabled(model.busy || changed)
            .onChange(of: scenePhase) { phase in
                guard phase != .active, changed, !closingIntentionally else { return }
                if !model.keepOpportunityDraft(draft) { showKeptIssue(model.message) }
            }
            .onDisappear {
                if changed && !closingIntentionally { model.keepOpportunityDraft(draft) }
            }
            .onChange(of: draft.url) { _ in
                if linkCorrection { issue = nil }
                refreshLength()
            }
            .onChange(of: draft.title) { _ in refreshMissingDetails(); refreshLength() }
            .onChange(of: draft.company) { _ in refreshMissingDetails(); refreshLength() }
            .onChange(of: draft.location) { _ in refreshLength() }
            .onChange(of: draft.country) { _ in refreshLength() }
            #if DEBUG
            .modifier(NativeOpportunityFocusObservation(focusedField: focusedField,
                busy: model.busy, sceneActive: scenePhase == .active))
            #endif
    }
}

private struct ConnectionNextAction: ViewModifier {
    let active: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content.buttonStyle(.plain).listRowBackground(ApplyDesign.actionFill)
        } else {
            content
        }
    }
}

private extension MobileApplicationPolicy {
    // Initial setup resolves the default address. Clearing an edit must not select it again.
    static func isExplicitHostedService(_ address: String) -> Bool {
        serviceURL(address)?.absoluteString == hostedServiceOrigin
    }
}

/// Shared entry from Apply and Settings; connection fields remain private view state.
struct NativeApplicationConnection: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    let showCodeFirst: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var issue: String?
    @State private var advanced = false
    @State private var disconnecting = false
    @State private var disconnectContext: ApplicationProfileEditContext?
    @FocusState private var focusedField: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    init(model: NativeApplicationsStore, showCodeFirst: Bool = false) {
        self.model = model; self.showCodeFirst = showCodeFirst
        _address = State(initialValue: model.connectionSetupAddress)
        _advanced = State(initialValue: !MobileApplicationPolicy.hasHostedService || !MobileApplicationPolicy.isExplicitHostedService(model.connectionSetupAddress))
    }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Model messages stay in English until this view localizes them.
    private var endedSessionNotice: String? {
        NativeApplicationsStore.endedConnectionNotice(connected: model.connected, message: model.message)
    }
    private var hostedSignInAvailable: Bool {
        MobileApplicationPolicy.hasHostedService && MobileApplicationPolicy.isExplicitHostedService(address)
    }
    private var canConnect: Bool {
        !model.busy && MobileApplicationPolicy.serviceURL(address) != nil
            && NativeApplicationsStore.acceptedPairingCode(code) != nil
    }
    private var signInIsNextAction: Bool {
        endedSessionNotice != nil && trimmedCode.isEmpty && hostedSignInAvailable
    }
    private var connectIsNextAction: Bool { endedSessionNotice != nil && !signInIsNextAction }
    private func wrappedAddress(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .textSelection(.enabled)
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, .leftToRight)
    }
    private var codeEntrySection: some View {
        Section {
            SecureField(l10n("One-time connection code"), text: $code).keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .environment(\.layoutDirection, .leftToRight)
                .focused($focusedField, equals: "code").submitLabel(.done).onSubmit { focusedField = nil }
                .accessibilityIdentifier("connection.code")
            Button {
                Task {
                    if await model.connect(address: address, code: code) { code = ""; dismiss() }
                    else {
                        code = ""
                        issue = NativeApplicationsStore.connectionFailureIssue(connected: model.connected, message: model.message)
                    }
                }
            } label: {
                HStack {
                    if model.busy { ProgressView().tint(connectIsNextAction ? ApplyDesign.actionText : ApplyDesign.accent) }
                    Text(l10n("Connect this phone"))
                        .font(connectIsNextAction ? .headline : .body)
                        .foregroundStyle(connectIsNextAction ? ApplyDesign.actionText : Color.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                }
                .frame(maxWidth: .infinity, minHeight: connectIsNextAction ? 44 : 0, alignment: .leading)
                .opacity(connectIsNextAction && !canConnect ? 0.55 : 1)
            }.disabled(!canConnect)
                .accessibilityIdentifier("connection.connect")
                .modifier(ConnectionNextAction(active: connectIsNextAction))
        } header: {
            Text(l10n(showCodeFirst ? "Enter a connection code" : (connectIsNextAction ? "Connect this phone" : (hostedSignInAvailable ? "Paste your code" : "2. Paste your code"))))
        } footer: {
            Text(l10n("Enter the code you just created. Connecting alone does not upload your profile or apply for a job."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        NavigationStack {
            NativeForm {
                if !model.connected && MobileApplicationPolicy.isPlaceholder(MobileApplicationPolicy.serviceURL(address)) {
                    Text("service.configuration.required").font(.subheadline)
                }
                if showCodeFirst && !model.connected { codeEntrySection }
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: model.connected ? "checkmark.shield.fill" : "lock.shield")
                                .font(.title3).foregroundStyle(ApplyDesign.accent)
                                .frame(width: 44, height: 44)
                                .background(ApplyDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityHidden(true)
                            Group {
                                if let notice = endedSessionNotice {
                                    Text(l10n(notice)).accessibilityIdentifier("connection.status")
                                } else {
                                    Text(l10n(model.connected ? "Your application workspace is connected." : "Connect your workspace"))
                                }
                            }
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(l10n("Your phone draft is uploaded only when you choose to save it to the connected service."))
                            .font(.subheadline).foregroundStyle(NativeDesign.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(.vertical, 6)
                }
                if model.connected {
                    Section(l10n("Connected service")) {
                        Text(l10n(MobileApplicationPolicy.isHostedService(model.serviceAddress) ? "Career Finder" : "Your custom service")).font(.headline)
                        Button(l10n("Refresh applications")) { Task { await model.refresh() } }
                        Button(role: .destructive) { disconnectContext = model.editContext; disconnecting = true } label: {
                            Text(l10n("Disconnect this phone"))
                                .multilineTextAlignment(.leading)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        DisclosureGroup(l10n("Connection details")) {
                            wrappedAddress(model.serviceAddress).accessibilityIdentifier("connection.serviceAddress")
                            Text(l10n("The connection token stays in this phone's Keychain. Disconnecting keeps your phone draft and service history."))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    if model.needsDisconnectCleanup {
                        Section {
                            Button(role: .destructive) {
                                Task { await model.disconnect() }
                            } label: {
                                Text(l10n("Disconnect this phone"))
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                    .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .accessibilityIdentifier("connection.retryDisconnect")
                        } footer: {
                            Text(l10n("The connection token stays in this phone's Keychain. Disconnecting keeps your phone draft and service history."))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if hostedSignInAvailable,
                       let setup = MobileApplicationPolicy.servicePageURL(.connect, address: address) {
                        Section {
                            AppleWorkspaceAction(model: model, purpose: .login, identifier: "connection.apple")
                        } footer: {
                            Text(l10n("Apple connects directly. You can keep your email private."))
                        }
                        Section(l10n("Google, LinkedIn or ChatGPT")) {
                            Text(l10n("Career Finder")).font(.headline)
                            NativeHostedServiceLink(url: setup, prepare: { focusedField = nil }) {
                                Label {
                                    Text(l10n("Sign in and get a code"))
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                                } icon: {
                                    Image(systemName: "safari")
                                }
                                .font(signInIsNextAction ? .headline : .body)
                                .foregroundStyle(signInIsNextAction ? ApplyDesign.actionText : ApplyDesign.accent)
                                .frame(maxWidth: .infinity, minHeight: signInIsNextAction ? 44 : 0, alignment: .leading)
                            }
                                .accessibilityIdentifier("connection.signIn")
                                .disabled(model.busy)
                                .modifier(ConnectionNextAction(active: signInIsNextAction))
                            Text(l10n("Open your browser to sign in and create a code. Use the same sign-in method each time. Matching emails never merge accounts."))
                                .font(.footnote).foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Section(l10n("1. Get a code")) {
                            Text(l10n(MobileApplicationPolicy.serviceURL(address) == nil
                                      ? "Enter the HTTPS address from your application-service invitation."
                                      : "Ask your custom service operator for a one-time connection code."))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("connection.serviceInstructions")
                            Text(l10n("Check the address under Use another service before connecting.")).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !showCodeFirst { codeEntrySection }
                    Section {
                        DisclosureGroup(l10n("Use another service"), isExpanded: $advanced) {
                            HStack(alignment: .top, spacing: 8) {
                                TextField("https://service.example", text: $address, axis: .vertical)
                                    .lineLimit(1...6)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .focused($focusedField, equals: "address").submitLabel(.done).onSubmit { focusedField = nil }
                                    .environment(\.layoutDirection, .leftToRight)
                                    .accessibilityLabel(l10n("Application service HTTPS address")).accessibilityIdentifier("connection.address")
                                if !address.isEmpty {
                                    Button {
                                        address = ""
                                        focusedField = "address"
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                    }.buttonStyle(.plain).disabled(model.busy)
                                        .accessibilityLabel(l10n("Clear service address"))
                                        .accessibilityIdentifier("connection.clearAddress")
                                }
                            }
                            Text(l10n("Advanced: use the HTTPS address from your own service operator. Its account, privacy and submission features may differ."))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !hostedSignInAvailable {
                                Button(l10n("Use Career Finder")) {
                                    focusedField = nil
                                    address = MobileApplicationPolicy.hostedServiceOrigin
                                    advanced = false
                                }.disabled(model.busy)
                            }
                        }
                    }
                }
                if let issue {
                    Section {
                        Text(l10n.message(issue)).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("connection.issue")
                    }
                } else if let notice = model.message, endedSessionNotice == nil {
                    Section { Text(l10n(notice)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                if model.connected ? model.appleUserID != nil : hostedSignInAvailable {
                    Section {
                        NavigationLink {
                            AppleAccountSettings(model: model)
                        } label: {
                            Label(l10n("Manage Apple sign-in"), systemImage: "person.badge.key")
                        }
                        .accessibilityIdentifier("connection.apple.account")
                    }
                }
                Section(l10n("Account and privacy")) {
                    let destination = model.connected ? model.serviceAddress : address
                    NativeApplicationServiceLinks(address: destination, includeConnection: model.connected,
                                                  appleAccount: model.appleUserID != nil)
                    if MobileApplicationPolicy.isExplicitHostedService(destination) {
                        DisclosureGroup(l10n("How your data is kept")) {
                            Text(l10n("The service keeps application attempts and provider receipts. Auto Apply needs an activated employer integration; other jobs still open on the employer website."))
                            Text(l10n("Disconnecting keeps your drafts and online account. Deleting your account is a separate step. Employers keep their own copies."))
                        }.font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(model.deletingAppleAccount)
            .navigationTitle(l10n("Application connection")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n("Done")) { dismiss() }.disabled(model.deletingAppleAccount)
                    }
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button(l10n("Done typing")) { focusedField = nil } }
                }
        }.tint(ApplyDesign.accent).interactiveDismissDisabled(model.busy || model.deletingAppleAccount)
            .alert(l10n("Account deleted"), isPresented: Binding(
                get: { model.appleDeletionNotice != nil },
                set: { if !$0 { model.appleDeletionNotice = nil } }
            )) {
                Button(l10n("OK")) { model.appleDeletionNotice = nil }
            } message: { Text(l10n(model.appleDeletionNotice ?? "")) }
            .onChange(of: address) { value in
                let singleLine = value.replacingOccurrences(of: "\n", with: "")
                if singleLine != value { address = singleLine; return }
                code = ""; issue = nil
            }
            .confirmationDialog(l10n("Disconnect this phone?"), isPresented: $disconnecting, titleVisibility: .visible) {
                Button(l10n("Disconnect this phone"), role: .destructive) {
                    guard let captured = disconnectContext,
                          captured.workspaceID == model.editContext.workspaceID,
                          captured.serviceAddress == model.editContext.serviceAddress else { issue = "The connection changed. It has been kept."; return }
                    Task {
                        await model.disconnect()
                        if !model.connected && !model.needsDisconnectCleanup { dismiss() }
                    }
                }
                Button(l10n("Keep connected"), role: .cancel) { disconnectContext = nil }
            } message: { Text(l10n("Your phone draft and service application history will be kept. You can reconnect with a new code.")) }
    }
}

struct NativeApplicationServiceLinks: View {
    @NativeLocalization private var l10n
    let address: String
    var includeConnection = true
    var appleAccount = false
    var body: some View {
        if MobileApplicationPolicy.isExplicitHostedService(address) {
            if includeConnection, !appleAccount, let url = MobileApplicationPolicy.servicePageURL(.connect, address: address) {
                NativeHostedServiceLink(url: url) { Text(l10n("Set up or recover workspace access")) }
            }
            if let url = MobileApplicationPolicy.servicePageURL(.privacy, address: address) {
                Link(l10n("Hosted service privacy policy"), destination: url)
            }
            if let url = MobileApplicationPolicy.servicePageURL(.support, address: address) {
                Link(l10n("Get application-service support"), destination: url)
            }
            if !appleAccount, let url = MobileApplicationPolicy.servicePageURL(.account, address: address) {
                NativeHostedServiceLink(url: url) { Text(l10n("Manage account and delete hosted data")) }
            }
        } else if MobileApplicationPolicy.serviceURL(address) != nil {
            Text(l10n("For this custom service, ask its operator for a new workspace invitation, its privacy policy, support and account deletion. Its connection and data practices are separate from the hosted Career Finder service."))
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text(l10n("Use the HTTPS address without a page path, query or sign-in details."))
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("connection.addressHint")
        }
    }
}

struct NativeStartLogin: View {
    @ObservedObject var model: NativeApplicationsStore
    @NativeLocalization private var l10n
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let enterCode: () -> Void
    @State private var availability: [PhoneLoginProvider: Bool] = [:]
    @State private var checkFailed = false
    @State private var checking = false
    @State private var checkAttempt = 0

    var body: some View {
        let unavailable = PhoneLoginProvider.allCases.filter { availability[$0] == false }
        Section {
            AppleWorkspaceAction(model: model, purpose: .login, identifier: "home.login.apple")
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 2, trailing: 6))
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 6) {
                    ForEach(PhoneLoginProvider.allCases, id: \.self) { provider in
                        providerButton(provider)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 6, bottom: 2, trailing: 6))
            } else {
                HStack(spacing: 8) {
                    ForEach(PhoneLoginProvider.allCases, id: \.self) { provider in
                        providerButton(provider)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 6, bottom: 2, trailing: 6))
            }
            Button(action: enterCode) {
                HStack(spacing: 9) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "number.square").accessibilityHidden(true)
                    }
                    Text(l10n(dynamicTypeSize.isAccessibilitySize ? "Enter code" : "Enter a connection code"))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ApplyDesign.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityLabel(l10n("Enter a connection code"))
                .accessibilityIdentifier("home.login.code")
            if checkFailed || !unavailable.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(unavailable, id: \.self) { provider in
                        Text(unavailableMessage(for: provider))
                            .accessibilityIdentifier("home.login.unavailable." + provider.rawValue)
                    }
                    if checkFailed {
                        Text(l10n("Couldn’t check sign-in availability."))
                            .accessibilityIdentifier("home.login.checkFailed")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Button {
                    checking = true
                    checkAttempt += 1
                } label: {
                    Text(l10n(checking ? "Checking sign-in availability…" : "Check sign-in again"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .disabled(checking)
                .accessibilityIdentifier("home.login.retry")
            }
        } header: {
            Text(l10n("Optional sign-in"))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("home.login.optional")
        } footer: {
            Text(l10n("Search without an account. Apple connects directly. Google and LinkedIn use a browser code."))
                .font(.footnote)
        }
        .task(id: checkAttempt) {
            await checkAvailability(attempt: checkAttempt)
        }
    }

    private func providerButton(_ provider: PhoneLoginProvider) -> some View {
        let disabled = availability[provider] == false
        let google = provider == .google
        return NativeHostedServiceLink(url: provider.loginURL) {
            HStack(spacing: 8) {
                Text(provider.name)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityLabel(l10n(provider.title))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
            .foregroundStyle(google ? Color(white: 0.12) : .white)
            .background(google ? Color.white : Color(red: 10/255, green: 102/255, blue: 194/255),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if google {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color(white: 0.46), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityHint(disabled ? unavailableMessage(for: provider) : "")
        .accessibilityIdentifier("home.login." + provider.rawValue)
    }

    private func unavailableMessage(for provider: PhoneLoginProvider) -> String {
        l10n.format("{0} sign-in is currently unavailable.", [provider.name])
    }

    private func checkAvailability(attempt: Int) async {
        checking = true
        let status = await signInStatus(attempt: attempt)
        guard !Task.isCancelled, attempt == checkAttempt else { return }
        var incomplete = false
        for provider in PhoneLoginProvider.allCases {
            if let available = provider.isAvailable(in: status) {
                availability[provider] = available
            } else {
                // A failed retry leaves the last confirmed provider state in place.
                incomplete = true
            }
        }
        checkFailed = incomplete
        checking = false
    }

    private func signInStatus(attempt: Int) async -> [String: ApplicationValue]? {
        #if DEBUG
        if CareerAppEnvironment.isUIAcceptance {
            let fixtures = (ProcessInfo.processInfo.environment["CAREER_UI_HOME_SIGN_IN_STATUS"] ?? "").split(separator: ",")
            let fixture = fixtures.indices.contains(attempt) ? fixtures[attempt] : "available"
            guard fixture != "failed" else { return nil }
            return ["ok": .bool(true), "providers": .object([
                "google": .object(["configured": .bool(fixture != "google")]),
                "linkedin": .object(["configured": .bool(fixture != "linkedin"), "signInSupported": .bool(true)])
            ])]
        }
        #endif
        return await LinkedInSignInStatus.fetchStatus()
    }
}

/// The hosted service still creates a code that the person copies and pastes.
/// This presentation does not receive an authentication callback or read web data.
@MainActor
private struct NativeHostedServiceLink<Label: View>: View {
    let url: URL
    private let prepare: () -> Void
    private let allowed: () -> Bool
    private let label: Label
    @State private var presented = false

    init(url: URL, prepare: @escaping () -> Void = {}, allowed: @escaping () -> Bool = { true },
         @ViewBuilder label: () -> Label) {
        self.url = url
        self.prepare = prepare
        self.allowed = allowed
        self.label = label()
    }

    var body: some View {
        Button {
            prepare()
            guard allowed() else { return }
            presented = true
        } label: {
            label
        }
        .disabled(presented || MobileApplicationPolicy.isPlaceholder(url))
        .background {
            NativeHostedServicePresenter(url: url, isPresented: $presented)
                .frame(width: 0, height: 0)
        }
    }
}

/// An empty, attached presentation anchor. Safari is presented directly with
/// UIKit's default Safari transition; it is never embedded as a child controller.
@MainActor
private struct NativeHostedServicePresenter: UIViewControllerRepresentable {
    let url: URL
    @Binding var isPresented: Bool

    func makeUIViewController(context: Context) -> Presenter {
        let controller = Presenter()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: Presenter, context: Context) {
        controller.update(requestedURL: isPresented ? url : nil) {
            isPresented = false
            #if DEBUG
            CareerAppEnvironment.recordBrowserLifecycle(.bindingAssignedFalse, flags: [.bindingPresented: isPresented])
            #endif
        }
    }

    static func dismantleUIViewController(_ controller: Presenter, coordinator: ()) {
        controller.dismantle()
    }

    @MainActor
    final class Presenter: UIViewController, @MainActor SFSafariViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
        private var requestedURL: URL?
        private var browser: SFSafariViewController?
        private var onDismiss: (() -> Void)?
        private var dismissalReported = false
        private var dismantled = false

        func update(requestedURL: URL?, onDismiss: @escaping () -> Void) {
            self.requestedURL = requestedURL
            self.onDismiss = onDismiss
            #if DEBUG
            traceBrowserLifecycle(.bindingUpdate)
            #endif
            presentIfReady()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            #if DEBUG
            traceBrowserLifecycle(.presenterDidAppear)
            #endif
            presentIfReady()
        }

        private func presentIfReady() {
            // UIKit can retain a dismissed controller briefly. Reopening is
            // allowed only once that exact controller has left presentation.
            if let current = browser, current.presentingViewController == nil,
               !current.isBeingPresented, !current.isBeingDismissed {
                #if DEBUG
                traceBrowserLifecycle(.detachedBrowserObserved, controller: current)
                #endif
                reportDismissal(of: current)
                browser = nil
            }
            guard !dismantled, let url = requestedURL, viewIfLoaded?.window != nil,
                  browser == nil, presentedViewController == nil,
                  !isBeingPresented, !isBeingDismissed else { return }
            let controller = SFSafariViewController(url: url)
            controller.delegate = self
            controller.dismissButtonStyle = .done
            controller.view.accessibilityIdentifier = "hostedService.browser"
            browser = controller
            dismissalReported = false
            // Keep Safari's default modal presentation and transitioning delegate.
            #if DEBUG
            traceBrowserLifecycle(.presentRequested, controller: controller)
            present(controller, animated: true) { [weak self, weak controller] in
                guard let self, let controller else { return }
                self.traceBrowserLifecycle(.presentCompleted, controller: controller)
            }
            #else
            present(controller, animated: true)
            #endif
            controller.presentationController?.delegate = self
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            #if DEBUG
            traceBrowserLifecycle(.delegateDidFinish, controller: controller)
            #endif
            reportDismissal(of: controller)
            // Safari dismisses itself after this callback. Do not begin a
            // competing dismiss transition when the binding becomes false.
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard let controller = presentationController.presentedViewController as? SFSafariViewController else { return }
            #if DEBUG
            traceBrowserLifecycle(.presentationDidDismiss, controller: controller)
            #endif
            reportDismissal(of: controller)
        }

        private func reportDismissal(of controller: SFSafariViewController) {
            #if DEBUG
            traceBrowserLifecycle(.reportDismissalEntered, controller: controller)
            #endif
            guard browser === controller, !dismissalReported else { return }
            dismissalReported = true
            requestedURL = nil
            onDismiss?()
            #if DEBUG
            traceBrowserLifecycle(.reportDismissalApplied, controller: controller)
            #endif
        }

        #if DEBUG
        private func traceBrowserLifecycle(_ event: CareerAppEnvironment.BrowserLifecycleEvent,
                                           controller: SFSafariViewController? = nil) {
            guard CareerAppEnvironment.isUIAcceptance else { return }
            let observed = controller ?? browser
            CareerAppEnvironment.recordBrowserLifecycle(event, flags: [
                .requestedPresentation: requestedURL != nil,
                .hasTrackedBrowser: browser != nil,
                .hasObservedController: observed != nil,
                .matchesTrackedBrowser: observed != nil && browser === observed,
                .dismissalReported: dismissalReported,
                .dismantled: dismantled,
                .hasDismissCallback: onDismiss != nil,
                .presenterInWindow: viewIfLoaded?.window != nil,
                .presenterIsBeingPresented: isBeingPresented,
                .presenterIsBeingDismissed: isBeingDismissed,
                .presentedControllerIsObserved: observed != nil && presentedViewController === observed,
                .observedHasPresenter: observed?.presentingViewController != nil,
                .observedIsBeingPresented: observed?.isBeingPresented ?? false,
                .observedIsBeingDismissed: observed?.isBeingDismissed ?? false,
                .observedViewInWindow: observed?.viewIfLoaded?.window != nil
            ])
        }
        #endif

        func dismantle() {
            #if DEBUG
            traceBrowserLifecycle(.dismantleEntered)
            #endif
            dismantled = true
            requestedURL = nil
            onDismiss = nil
            // Teardown only the exact browser this anchor created. Never
            // dismiss a different controller or a parent connection sheet.
            if let current = browser, current.presentingViewController != nil,
               !current.isBeingDismissed {
                #if DEBUG
                traceBrowserLifecycle(.teardownDismissRequested, controller: current)
                current.dismiss(animated: false) { [weak current] in
                    CareerAppEnvironment.recordBrowserLifecycle(.teardownDismissCompleted, flags: [
                        .hasObservedController: current != nil,
                        .observedHasPresenter: current?.presentingViewController != nil,
                        .observedIsBeingPresented: current?.isBeingPresented ?? false,
                        .observedIsBeingDismissed: current?.isBeingDismissed ?? false,
                        .observedViewInWindow: current?.viewIfLoaded?.window != nil
                    ])
                }
                #else
                current.dismiss(animated: false)
                #endif
            }
            browser = nil
            #if DEBUG
            traceBrowserLifecycle(.dismantleFinished)
            #endif
        }
    }
}

struct NativeKeyboardDoneBar: View {
    @NativeLocalization private var l10n
    let dismissKeyboard: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: dismissKeyboard) {
                Text(l10n("Done")).frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(l10n("Done typing"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

struct NativeApplicationReview: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    let manualAppliedURLs: Set<String>
    var onSubmitted: ((String, Set<String>, [String: String]) -> Void)? = nil
    var onRequiredProfileEdit: (() -> Void)? = nil
    var onInterruptedReplacement: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var approved: ApplicationReviewPolicy.Approval?
    @State private var changed = false
    @State private var updateIssue: String?
    @State private var checkingUpdateStatus = false
    @State private var checkedUpdateStatus = false
    @State private var discardChoices = false
    @State private var discardContext: (id: String, digest: String, workspace: PhoneWorkspaceActionContext)?
    @State private var expandedChoices: [String: Bool] = [:]
    @State private var showingRequiredProfile = false
    @FocusState private var focusedMessage: String?
    private var items: [[String: ApplicationValue]] { model.plan?["items"]?.array.map(\.object) ?? [] }
    private var previouslyApproved: Bool { model.plan?["approvedAt"]?.string != nil }
    private var reviewIsHeld: Bool {
        guard let id = model.plan?["id"]?.string else { return false }
        return model.heldPlanIDs.contains(id)
    }
    private var updateNeedsStatusCheck: Bool {
        updateIssue != nil && (model.reconciliationRequired || (reviewIsHeld && !checkedUpdateStatus))
    }
    private var missingProfileDetails: String {
        let fields = Set(items.filter { $0["state"]?.string == "blocked" }.flatMap {
            OfficialReceiptCopy.requiredProfileFields($0["reason"]?.string)
        })
        let labels = fields.sorted().compactMap { OfficialReceiptCopy.fieldLabels[$0] }.map { l10n($0) }
        return labels.joined(separator: l10n.locale.language.languageCode?.identifier == "ar" ? "، " : ", ")
    }
    private let answerOrder = ["comments", "consentStore", "consentMarketing"]
    private let profileOrder = ["name", "email", "phone", "website", "linkedin"]
    private let fieldLabels = ["name": "Name", "email": "Email", "phone": "Phone", "website": "Portfolio", "linkedin": "LinkedIn profile", "comments": "Message",
                               "consentStore": "Application data permission", "consentMarketing": "Future opportunities"]
    var body: some View {
        let expiry = ApplicationReviewPolicy.date(model.plan?["expiresAt"]?.string)
        let deadlines = (ApplicationReviewPolicy.retryDates(items) + [expiry].compactMap { $0 }).sorted()
        return ScrollViewReader { scroll in
            TimelineView(.explicit([.distantPast] + deadlines)) { _ in
                review(at: Date(), scroll: scroll)
            }
        }
    }

    private func requiredChoices(for item: [String: ApplicationValue]) -> [String] {
        guard item["state"]?.string == "blocked" else { return [] }
        return OfficialReceiptCopy.requiredApplicationChoices(item["reason"]?.string)
    }

    private func review(at now: Date, scroll: ScrollViewProxy) -> some View {
        let scope = model.plan.flatMap { ApplicationReviewPolicy.approval(for: $0, revision: model.revision, at: now, requireGeneration: model.supportsApprovedJobIDs) }
        let postingSplit = ApplicationPostingIdentity.reviewSplit(items, jobs: model.jobs, at: now)
        let ready = items.filter { ApplicationReviewPolicy.eligible($0, at: now) }.count
        let rows = items.compactMap { NativeApplicationRow($0, idKey: "jobId") }
        let needsAnswers = previouslyApproved ? [] : rows.filter { !requiredChoices(for: $0.value).isEmpty }
        let needsAnswersIDs = Set(needsAnswers.map(\.id))
        let reviewRows = needsAnswers + rows.filter { !needsAnswersIDs.contains($0.id) }
        let legacyWait = !model.supportsApprovedJobIDs && ApplicationReviewPolicy.retryDates(items).contains { $0 > now }
        let canApprove = scope != nil && !legacyWait && model.submissionAvailable && !changed && !model.profileNeedsSync && !reviewIsHeld
        let consent = Binding<Bool>(
            get: { canApprove && approved != nil && approved == scope },
            set: { approved = $0 && canApprove ? scope : nil })
        return NavigationStack {
            NativeList {
                #if DEBUG
                if ProcessInfo.processInfo.environment["CAREER_UI_CURRENT_SEARCH_APPLY"] == "cv-rereview",
                   model.plan?["profileRevision"]?.integer == 0 {
                    Section {
                        Button("Replace CV with synthetic CV-B") {
                            Task {
                                var replacement = model.profile
                                guard (try? replacement.selectResume(AcceptanceCVPDF.onePage, filename: "CV-B.pdf")) != nil else { return }
                                _ = await model.saveProfile(replacement, context: model.editContext)
                            }
                        }
                        .accessibilityIdentifier("acceptance.replaceCV")
                    }
                }
                #endif
                if model.approvalResultUnconfirmed {
                    Section {
                        Label(l10n("Outcome uncertain"), systemImage: "exclamationmark.triangle.fill")
                            .font(.title2.weight(.bold)).foregroundStyle(NativeDesign.danger)
                            .accessibilityAddTraits(.isHeader)
                        Text(l10n("The service did not confirm whether your approval was accepted. The pending review was closed on this phone, and this approval will not be retried automatically. Refresh applications and verify its status before approving again; only a provider receipt confirms a submission."))
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        if let message = model.message {
                            Text(l10n.message(message)).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(l10n("Refresh applications")) { Task { await model.refresh() } }
                            .accessibilityIdentifier("application.review.uncertain.refresh")
                        Button(l10n("I understand — return to Apply")) {
                            model.acknowledgeUnconfirmedApproval()
                            dismiss()
                        }.accessibilityIdentifier("application.review.uncertain.acknowledge")
                    }.accessibilityIdentifier("application.review.uncertain")
                } else {
                Section {
                    Group {
                        if needsAnswers.isEmpty {
                            Text(l10n("Review application details")).font(.largeTitle.weight(.bold))
                        } else {
                            Label(l10n.format("Jobs needing answers · {0}", [CurrentSearchApplicationPolicy.countText(needsAnswers.count, locale: l10n.locale)]),
                                  systemImage: "questionmark.bubble")
                                .font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("application.review.requiredAnswers")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .id("application.review.start")
                    Text(l10n("Review the exact details below. Only eligible applications in this review will be sent."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.mode == "test" {
                        Label(l10n("Test workspace — no real employer application"), systemImage: "testtube.2").foregroundStyle(NativeDesign.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let missingDetails = missingProfileDetails
                    if !previouslyApproved && !missingDetails.isEmpty {
                        Button {
                            onRequiredProfileEdit?()
                            showingRequiredProfile = true
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(l10n("Add required profile details"), systemImage: "person.crop.rectangle")
                                Text(missingDetails).font(.footnote).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("application.review.editRequiredProfile")
                    }
                }
                if model.reviewNeedsHistoricalRepair
                    || (model.reconciliationRequired && (!changed || !reviewIsHeld || model.hasHistoricalRecovery)) {
                    Section { NativeHistoricalRecovery(model: model) }
                }
                ForEach(reviewRows) { row in
                    let item = row.value
                    let job = item["job"]?.object ?? [:]
                    let jobID = item["jobId"]?.string ?? ""
                    let jobTitle = job["title"]?.string ?? l10n("Opportunity")
                    let jobCompany = job["company"]?.string ?? l10n("Not recorded")
                    let companyLine = job["company"]?.string ?? ""
                    let jobContext = l10n.format("{0} at {1}", [jobTitle, jobCompany])
                    let requiredChoices = self.requiredChoices(for: item)
                    let messageTitle = requiredChoices.contains("comments") ? "Additional information" : "Message to this employer (optional)"
                    Section {
                        Text(verbatim: isolated(jobTitle)).font(.headline).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(jobTitle).accessibilityAddTraits(.isHeader)
                        Text(verbatim: isolated(companyLine)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(companyLine)
                            .accessibilityHidden(companyLine.isEmpty)
                        if ApplicationReviewPolicy.eligible(item, at: now) {
                            Label(l10n("Ready for your approval"), systemImage: "checkmark.circle").foregroundStyle(ApplyDesign.accent)
                        } else {
                            let reason = OfficialReceiptCopy.display(item["reason"]?.string ?? "Complete this application on the employer's website.", arabic: l10n.locale.language.languageCode?.identifier == "ar", translate: { l10n($0) }, format: { l10n.format($0, $1) }, fallback: { l10n.message($0) })
                            Label {
                                Text(reason).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "exclamationmark.circle")
                            }.font(.subheadline).foregroundStyle(NativeDesign.warning).accessibilityElement(children: .combine)
                            if let raw = job["url"]?.string, let url = MobileApplicationPolicy.jobURL(raw) {
                                Link(destination: url) {
                                    Label(l10n("Apply on the employer’s website"), systemImage: "arrow.up.right")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(minHeight: 44)
                                }.accessibilityIdentifier("application.review.employerLink." + jobID)
                            }
                        }
                        let summary = item["payloadSummary"]?.object ?? [:]
                        let grouped = groupedSummary(summary)
                        ForEach(grouped.answers, id: \.self) { key in
                            recordedAnswer(fieldLabels[key] ?? key, value: summary[key], jobContext: jobContext)
                        }
                        if !grouped.answers.isEmpty && !grouped.details.isEmpty { Divider() }
                        ForEach(grouped.details, id: \.self) { key in
                            recordedAnswer(fieldLabels[key] ?? key, value: summary[key], jobContext: jobContext)
                        }
                        let cvDetails = ApplicationCVDetails(reviewItem: item, plan: model.plan ?? [:])
                        NativeApplicationDetails(resumeName: cvDetails.resumeName, profileRevision: cvDetails.profileRevision,
                            contextID: "review." + (model.plan?["id"]?.string ?? "") + "." + jobID)
                        if cvDetails.resumeName != nil {
                            if let size = item["resume"]?.object["size"]?.integer, let text = ApplicationCVDetails.sizeText(size, locale: l10n.locale) {
                                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if let hash = item["resume"]?.object["sha256"]?.string {
                                DisclosureGroup(l10n("CV fingerprint")) {
                                    Text(hash).environment(\.layoutDirection, .leftToRight).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        if let raw = item["privacyPolicyUrl"]?.string, let url = MobileApplicationPolicy.jobURL(raw) {
                            Link(l10n("Read this employer's privacy policy"), destination: url)
                        }
                        if !previouslyApproved { DisclosureGroup(isExpanded: Binding(
                            get: { expandedChoices[jobID] ?? !requiredChoices.isEmpty },
                            set: { expandedChoices[jobID] = $0 }
                        )) {
                            TextField(l10n(messageTitle), text: Binding(
                                get: { model.answers[jobID]?["comments"]?.string ?? "" },
                                set: { model.answers[jobID, default: [:]]["comments"] = .string($0); changed = true; approved = nil }
                            ), prompt: Text(l10n(messageTitle)).foregroundColor(NativeDesign.muted), axis: .vertical)
                                .focused($focusedMessage, equals: jobID)
                                .multilineTextAlignment(.leading)
                                .accessibilityLabel(l10n(messageTitle) + " · " + jobContext)
                                .accessibilityIdentifier("application.review.message." + jobID)
                            if !(model.answers[jobID]?["comments"]?.string ?? "").isEmpty {
                                Button(l10n.format("Clear {0}", [l10n("Message")])) {
                                    model.answers[jobID, default: [:]]["comments"] = .string("")
                                    changed = true; approved = nil; focusedMessage = nil
                                }
                                .frame(minHeight: 44)
                                .accessibilityLabel(l10n.format("Clear {0}", [l10n("Message")]) + " · " + jobContext)
                                .accessibilityIdentifier("application.review.clearMessage." + jobID)
                            }
                            choiceMenu("Store and process this application", jobID: jobID, field: "consentStore", jobContext: jobContext, yes: "I agree", no: "I do not agree")
                            choiceMenu("Contact me about future roles", jobID: jobID, field: "consentMarketing", jobContext: jobContext, yes: "Yes", no: "No")
                            Text(l10n("Review this employer's policy before choosing. You can explicitly decline future-role contact. Changed choices are included only after you update the review."))
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        } label: {
                            Text(l10n("Application choices")).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(l10n("Application choices") + " · " + jobContext)
                        } }
                        if item["state"]?.string == "rate_limited", let retry = ApplicationReviewPolicy.date(item["retryAt"]?.string), retry > now {
                            Text(l10n.format("Retry becomes available after {0}.", [String(describing: l10n.date(retry, includeTime: true))]))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Section {
                    if !model.submissionAvailable {
                        Text(l10n("Automatic submission is unavailable for this connection. Return to the application workspace to refresh availability, or use the employer's website."))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle(l10n("I approve sending these details and my selected CV to the listed eligible employers."), isOn: consent)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .disabled(!canApprove || postingSplit.unidentifiedEligible > 0)
                        .accessibilityIdentifier("application.review.approval")
                    if legacyWait {
                        Text(l10n("This connection can approve these jobs after the remaining retry wait ends."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if let expiry = ApplicationReviewPolicy.date(model.plan?["expiresAt"]?.string), expiry <= now {
                        Text(l10n("Refresh this review before approving it."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let message = model.message, message == "This review changed. Check the jobs and approve again." {
                        Text(l10n(message)).font(.caption).foregroundStyle(.secondary)
                    }
                    if model.profileNeedsSync {
                        Text(l10n("Save your current application details before approving this review."))
                            .font(.caption).foregroundStyle(NativeDesign.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(l10n("An uncertain result will stay paused for verification. Opening an employer link does not count as a submission."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if previouslyApproved {
                        Text(l10n("This restores the same reviewed details. Stop this review first if you need to change them."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section {
                    if postingSplit.unidentifiedEligible > 0 {
                        Text(l10n("This review no longer matches the prepared jobs. No application was sent."))
                            .font(.subheadline).foregroundStyle(NativeDesign.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("application.review.unidentified")
                    }
                    Button {
                        guard let captured = approved, captured == scope, postingSplit.unidentifiedEligible == 0 else { return }
                        approved = nil
                        Task {
                            if await model.submitReviewed(approval: captured) {
                                onSubmitted?(captured.planID, postingSplit.ready, postingSplit.blocked)
                                dismiss()
                            }
                        }
                    } label: {
                        Label(l10n.format("Auto Apply · jobs: {0}", [CurrentSearchApplicationPolicy.countText(ready, locale: l10n.locale)]), systemImage: "paperplane.fill")
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                    }.buttonStyle(.borderedProminent).tint(ApplyDesign.actionFill)
                        .disabled(!consent.wrappedValue || ready == 0 || postingSplit.unidentifiedEligible > 0 || model.busy || model.profileNeedsSync || !model.submissionAvailable
                            || model.reviewNeedsHistoricalRepair || model.profileNeedsHistoricalRepair || model.reconciliationRequired || model.recoveryIntegrityFailed)
                        .accessibilityIdentifier("application.review.submit")
                }
                if let id = model.plan?["id"]?.string {
                    Section {
                        Button(l10n("Stop this review"), role: .destructive) {
                            Task { await model.stopReview(id); if model.plan == nil { dismiss() } }
                        }.disabled(model.busy)
                    }
                }
                }
            }.accessibilityIdentifier("application.review.content").disabled(model.busy)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if focusedMessage != nil {
                        NativeKeyboardDoneBar { focusedMessage = nil }
                    } else if changed && !model.approvalResultUnconfirmed {
                        reviewUpdateControls(scroll: scroll, hasUnansweredJobs: !needsAnswers.isEmpty)
                    }
                }
                .navigationTitle(l10n(model.approvalResultUnconfirmed ? "Outcome uncertain" : "Review applications"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n(model.approvalResultUnconfirmed ? "I understand — return to Apply" : "Back")) {
                            if model.approvalResultUnconfirmed {
                                model.acknowledgeUnconfirmedApproval()
                                dismiss()
                            } else if changed, let id = model.plan?["id"]?.string, let digest = model.plan?["digest"]?.string {
                                discardContext = (id, digest, model.workspaceActionContext)
                                discardChoices = true
                            } else { dismiss() }
                        }.disabled(model.busy)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task {
                                if changed && updateNeedsStatusCheck { await checkReviewUpdate() }
                                else { await model.refresh() }
                            }
                        } label: {
                            Label(l10n("Refresh"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                        }.disabled(model.busy || checkingUpdateStatus)
                    }
                }
            .confirmationDialog(l10n("Discard changes to this review?"), isPresented: $discardChoices,
                                titleVisibility: .visible, presenting: discardContext) { captured in
                Button(l10n("Discard changes and go back"), role: .destructive) {
                    if model.discardReviewAnswerEdits(planID: captured.id, digest: captured.digest, context: captured.workspace) {
                        dismiss()
                    } else {
                        updateIssue = model.message
                    }
                }
                // Anchored iPhone dialogs can hide cancel-role buttons.
                Button(l10n("Keep editing")) { discardChoices = false }
            }
        }.tint(ApplyDesign.accent).interactiveDismissDisabled(model.busy || checkingUpdateStatus || changed || model.approvalResultUnconfirmed)
            .onChange(of: scope) { current in
                if approved != current { approved = nil }
            }
            .onChange(of: model.plan?["digest"]?.string) { _ in approved = nil }
            .onChange(of: model.plan?["approvedAt"]?.string) { _ in
                approved = nil
                changed = false
                updateIssue = nil
                checkedUpdateStatus = false
            }
            .sheet(isPresented: $showingRequiredProfile, onDismiss: {
                if model.plan == nil && !model.approvalResultUnconfirmed { dismiss() }
            }) {
                NativeApplicationProfileEditor(model: model)
            }
            .onChange(of: model.plan?["id"]?.string) { id in
                if id == nil && !model.approvalResultUnconfirmed && !showingRequiredProfile { dismiss() }
            }
            .onChange(of: scenePhase) { phase in
                if phase != .active && changed && !model.keepReviewAnswerDraft() {
                    updateIssue = model.message
                }
            }
            .onAppear {
                let editedJobs = model.editedReviewAnswerJobIDs
                if !editedJobs.isEmpty {
                    changed = true
                    for jobID in editedJobs { expandedChoices[jobID] = true }
                }
            }
    }

    private func reviewUpdateControls(scroll: ScrollViewProxy, hasUnansweredJobs: Bool) -> some View {
        let needsCheck = updateNeedsStatusCheck
        let checkRequired = l10n("The review update could not be confirmed. Check its status to keep going.")
        let checked = l10n("Review status checked. You can update with your answers.")
        let updateTitle = l10n("Update review with my choices")
        let checkTitle = l10n("Check review status")
        return VStack(alignment: .leading, spacing: 8) {
            if needsCheck || checkedUpdateStatus {
                ZStack(alignment: .leading) {
                    Text(checkRequired)
                        .opacity(needsCheck ? 1 : 0).accessibilityHidden(!needsCheck)
                        .accessibilityIdentifier("application.review.updateIssue")
                    Text(checked)
                        .opacity(needsCheck ? 0 : 1).accessibilityHidden(needsCheck)
                        .accessibilityIdentifier("application.review.updateChecked")
                }
                .font(.footnote).fixedSize(horizontal: false, vertical: true)
            } else if let updateIssue {
                Text(l10n.message(updateIssue))
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("application.review.updateIssue")
            }
            Button {
                Task {
                    if updateNeedsStatusCheck { await checkReviewUpdate(); return }
                    let previous = model.plan?["digest"]?.string
                    checkedUpdateStatus = false
                    updateIssue = nil
                    await model.prepare(manualAppliedURLs: manualAppliedURLs, replacingUnapprovedReview: true,
                                        onInterruptedReplacement: onInterruptedReplacement)
                    guard let current = model.plan?["digest"]?.string, current != previous else {
                        updateIssue = model.message ?? "The review update did not finish. You can retry with your answers."
                        return
                    }
                    changed = false
                    approved = nil
                    if hasUnansweredJobs { scroll.scrollTo("application.review.start", anchor: .top) }
                }
            } label: {
                ZStack {
                    Text(updateTitle).opacity(needsCheck ? 0 : 1)
                    Text(checkTitle).opacity(needsCheck ? 1 : 0)
                }
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(ApplyDesign.actionText)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).tint(ApplyDesign.actionFill)
            .disabled(model.busy || checkingUpdateStatus || model.plan == nil)
            .accessibilityLabel(needsCheck ? checkTitle : updateTitle)
            .accessibilityIdentifier(needsCheck ? "application.review.checkUpdate" : "application.review.updateChoices")
        }
        .padding(.vertical, 6).padding(.horizontal, 16)
        .background(.bar)
    }

    @MainActor private func checkReviewUpdate() async {
        guard !checkingUpdateStatus else { return }
        checkingUpdateStatus = true
        defer { checkingUpdateStatus = false }
        let refreshed = await model.refresh(onVerifiedStoppedReviewUpdate: { id in
            onInterruptedReplacement?(id)
        })
        if refreshed && !model.reconciliationRequired { checkedUpdateStatus = model.plan != nil && changed }
    }

    private func isolated(_ text: String) -> String { text.isEmpty ? "" : "\u{2068}" + text + "\u{2069}" }
    private func groupedSummary(_ summary: [String: ApplicationValue]) -> (answers: [String], details: [String]) {
        let reserved = Set(answerOrder + profileOrder)
        return (answerOrder.filter { summary[$0] != nil },
                profileOrder.filter { summary[$0] != nil } + summary.keys.filter { !reserved.contains($0) }.sorted())
    }
    private func recordedAnswer(_ caption: String, value: ApplicationValue?, jobContext: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(l10n(caption)).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: isolated(l10n.displayValue(value))).font(.subheadline)
                .multilineTextAlignment(.leading).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
            .accessibilityLabel(l10n(caption) + ". " + l10n.displayValue(value) + ". " + jobContext)
    }
    private func choiceCaption(_ caption: String) -> some View {
        Text(l10n(caption)).font(.subheadline).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
    }
    private func choiceMenu(_ caption: String, jobID: String, field: String, jobContext: String, yes: String, no: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            choiceCaption(caption)
            Picker(l10n(caption), selection: consentBinding(jobID, field)) {
                Text(l10n("Not answered")).tag("")
                Text(l10n(yes)).tag("yes")
                Text(l10n(no)).tag("no")
            }.labelsHidden().pickerStyle(.menu)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityLabel(l10n(caption) + " · " + jobContext)
                .accessibilityIdentifier("application.review." + field + "." + jobID)
        }
    }
    private func consentBinding(_ jobID: String, _ field: String) -> Binding<String> {
        Binding(get: {
            guard let value = model.answers[jobID]?[field] else { return "" }
            return value.bool ? "yes" : "no"
        }, set: { choice in
            if choice.isEmpty { model.answers[jobID, default: [:]].removeValue(forKey: field) }
            else { model.answers[jobID, default: [:]][field] = .bool(choice == "yes") }
            changed = true; approved = nil
        })
    }
}

/// A filename is historical context, not proof that an employer received an application.
struct NativeApplicationDetails: View {
    @NativeLocalization private var l10n
    let resumeName: String?
    let profileRevision: Int?
    let contextID: String
    var manual = false
    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n(manual ? "Filename you recorded" : "Reviewed CV")).foregroundStyle(.secondary)
                    let recordedName: String? = manual
                        ? resumeName.flatMap { name in name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name }
                        : MobileApplicationPolicy.receiptResumeName(resumeName)
                    if let name = recordedName {
                        Text(verbatim: "\u{2068}" + name + "\u{2069}")
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    } else { Text(l10n("CV not recorded")) }
                }.accessibilityElement(children: .combine)
                    .accessibilityIdentifier("application.details." + contextID + ".resume")
                if !manual, let revision = profileRevision {
                    LabeledContent(l10n("Profile version"), value: revision.formatted(.number.locale(l10n.locale)))
                        .accessibilityIdentifier("application.details." + contextID + ".revision")
                }
                if manual {
                    Text(l10n("Self-entered information. This is not a submission receipt."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.font(.caption).padding(.top, 6)
        } label: {
            Text(l10n("Application details"))
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("application.details." + contextID)
        }.font(.subheadline)
    }
}

private struct NativeApplicationReceipt: View {
    @NativeLocalization private var l10n
    let attempt: [String: ApplicationValue]
    var onStop: ((_ planID: String, _ attemptID: String) -> Void)? = nil
    var posting: DiscoveryJob? = nil
    private var test: Bool { attempt["evidenceMode"]?.string == "test" }
    private var verified: Bool { MobileApplicationPolicy.isVerified(attempt) }
    private var contextID: String { "attempt." + (attempt["id"]?.string ?? attempt["attemptId"]?.string ?? "") }
    private var state: String { MobileApplicationPolicy.displayState(attempt) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(l10n(MobileApplicationPolicy.stateTitle(state, test: test))).font(.caption.weight(.semibold))
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(verified && !test ? ApplyDesign.accentSurface : Color.secondary.opacity(0.09), in: Capsule())
                .accessibilityIdentifier("application.state." + contextID)
            VStack(alignment: .leading, spacing: 5) {
                Text(attempt["title"]?.string ?? attempt["job"]?.object["title"]?.string ?? posting?.title ?? l10n("Application"))
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(attempt["company"]?.string ?? attempt["job"]?.object["company"]?.string ?? posting?.company ?? "")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if state == "uncertain" {
                Text(l10n("The service could not establish whether the employer accepted this application. It will not be sent again automatically."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let reasonSource = (attempt["error"]?.object["message"]?.string ?? attempt["reason"]?.string)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let renderedReason = reasonSource.isEmpty ? "" : OfficialReceiptCopy.display(
                reasonSource, arabic: l10n.locale.language.languageCode?.identifier == "ar",
                translate: { l10n($0) }, format: { l10n.format($0, $1) }, fallback: { l10n($0) })
            if MobileApplicationPolicy.showsStoppedBeforeSendSentence(attempt, renderedReason: renderedReason) {
                Text(l10n(MobileApplicationPolicy.stoppedBeforeSendMessage))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("application.stoppedBeforeSend." + contextID)
            }
            if state == "dispatching", let onStop,
               let planID = attempt["planId"]?.string, !planID.isEmpty, planID.utf16.count <= 200,
               let attemptID = attempt["attemptId"]?.string ?? attempt["id"]?.string, !attemptID.isEmpty, attemptID.utf16.count <= 200 {
                Button(l10n("Stop")) { onStop(planID, attemptID) }.frame(minHeight: 44)
            }
            if MobileApplicationPolicy.showsRenderedReason(attempt, renderedReason: renderedReason) {
                Text(renderedReason).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let cvDetails = ApplicationCVDetails(attempt: attempt)
            NativeApplicationDetails(resumeName: cvDetails.resumeName, profileRevision: cvDetails.profileRevision, contextID: contextID)
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    if let id = attempt["applicationId"]?.string, verified {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(l10n("Provider application ID")).foregroundStyle(.secondary)
                            Text(id).environment(\.layoutDirection, .leftToRight).font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let at = attempt["confirmedAt"]?.string ?? attempt["dispatchedAt"]?.string {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(l10n("Recorded at")).foregroundStyle(.secondary)
                            Text(ApplicationReviewPolicy.date(at).map { l10n.date($0, includeTime: true) } ?? at)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ForEach(["attemptId", "resumeSHA256", "payloadSHA256", "requirementsRevision"], id: \.self) { key in
                        if let value = attempt[key]?.string {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(l10n(key == "resumeSHA256" ? "CV fingerprint" : key == "payloadSHA256" ? "Application fingerprint" :
                                        key == "attemptId" ? "Attempt ID" : "Employer requirements version")).foregroundStyle(.secondary)
                                Text(value).environment(\.layoutDirection, .leftToRight).font(.caption.monospaced()).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if test { Text(l10n("Synthetic test evidence. This is not a real employer receipt.")).foregroundStyle(NativeDesign.warning) }
                }.font(.caption).padding(.top, 10)
            } label: {
                Text(l10n(verified ? "Receipt details" : state == "ready" ? "Draft details" : "Attempt details"))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(17).background(ApplyDesign.card, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct NativeSearchBatchActivity: View {
    private struct Row: Identifiable {
        let receipt: NativeApplicationRow
        let posting: DiscoveryJob
        var id: String { receipt.id }
    }

    @NativeLocalization private var l10n
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: NativeApplicationsStore
    let scope: PhoneRecordScope
    let submittedBatches: [String: Set<String>]
    let latestPlanID: String
    let postings: [DiscoveryJob]
    @State private var checking = false
    @State private var checkFailed = false

    private var inScope: Bool { model.workspaceScope == scope }
    private func identity(_ posting: DiscoveryJob) -> String { MobileApplicationPolicy.jobIdentity(posting.url) }

    private var rows: [Row] {
        guard inScope else { return [] }
        let byIdentity = Dictionary(postings.map { (identity($0), $0) }, uniquingKeysWith: { first, _ in first })
        let batchAttempts = model.displayAttempts.filter { attempt in
            attempt["planId"]?.string.map { submittedBatches[$0] != nil } ?? false
        }
        let latest = batchAttempts.filter { $0["planId"]?.string == latestPlanID }
        let earlier = batchAttempts.filter { $0["planId"]?.string != latestPlanID }
        let ordered = MobileApplicationPolicy.receiptDisplayOrder(latest) + MobileApplicationPolicy.receiptDisplayOrder(earlier)
        return ordered.compactMap { attempt in
            guard let identity = ApplicationPostingIdentity.approvedReceiptIdentity(attempt, jobs: model.jobs,
                    submittedBatches: submittedBatches),
                  let posting = byIdentity[identity], let receipt = NativeApplicationRow(attempt) else { return nil }
            return Row(receipt: receipt, posting: posting)
        }
    }

    var body: some View {
        let visible = rows
        let awaiting = Set(submittedBatches.values.flatMap { $0 }).subtracting(visible.map { identity($0.posting) }).count
        let savedAt = ApplicationReviewPolicy.date(model.applicationHistorySavedAt)
        NavigationStack {
            NativeList {
                if inScope {
                    if awaiting > 0 || savedAt != nil || checkFailed {
                        Section {
                            if awaiting > 0 {
                                Text(l10n.format("Awaiting a status · {0}", [awaiting.formatted(.number.locale(l10n.locale))]))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let savedAt {
                                Text(l10n.format("Saved history from {0}. Connect and refresh to check the latest status.",
                                                 [l10n.date(savedAt, includeTime: true)]))
                                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if checkFailed {
                                Text(l10n("Couldn’t refresh application status."))
                                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    ForEach(visible) { row in
                        NativeApplicationReceipt(attempt: row.receipt.value, posting: row.posting)
                            .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Text(l10n("Application receipts are unavailable. Open Apply to check your workspace."))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .navigationTitle(l10n("Batch activity"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if inScope && model.connected {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: refreshStatus) {
                            if checking { ProgressView() }
                            else { Image(systemName: "arrow.clockwise") }
                        }
                        .accessibilityLabel(l10n(checking ? "Checking application status…" : "Refresh application status"))
                        .accessibilityIdentifier("applications.batchActivity.refresh")
                        .disabled(checking || model.busy)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n("Done")) { dismiss() }
                        .accessibilityIdentifier("applications.batchActivity.done")
                }
            }
        }
    }

    private func refreshStatus() {
        checking = true
        checkFailed = false
        Task {
            defer { checking = false }
            guard inScope else { return }
            let refreshed = await model.refresh()
            if inScope { checkFailed = !refreshed }
        }
    }
}

struct NativePhoneDataScreen: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    @EnvironmentObject private var discovery: CareerDiscoveryStore
    @State private var exported: URL?
    @State private var sharing = false
    @State private var selecting = false
    @State private var reading = false
    @State private var pending: PhoneWorkspaceBackup?
    @State private var context: PhoneWorkspaceActionContext?
    @State private var importing = false
    @State private var clearing = false
    @State private var copyingUnpaired = false
    @State private var unpairedCopyMessage = ""
    @State private var issue: String?
    private var target: String {
        model.workspaceScope.isLocal ? l10n("Unpaired phone workspace") : model.workspaceScope.origin + " · " + String(model.workspaceScope.workspaceID.suffix(8))
    }
    var body: some View {
        NativeList {
            Section(l10n("Current phone workspace")) {
                Text(target).font(.subheadline).textSelection(.enabled)
                Text(l10n("Your local profile, selected PDF, saved links, private records, their history and unfinished record drafts are kept separately for each workspace."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let issue { Section { Text(l10n.message(issue)).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true) } }
            if let notice = model.message { Section { Text(l10n(notice)).font(.footnote).fixedSize(horizontal: false, vertical: true) } }
            if model.hasHistoricalRecovery || model.reconciliationRequired { Section { NativeHistoricalRecovery(model: model) } }
            Section(l10n("Export and recovery")) {
                Button(l10n("Export this phone workspace")) {
                    do {
                        if let file = model.exportWorkspace(context: model.workspaceActionContext, discoverySnapshot: try discovery.exportSnapshot()) { exported = file; sharing = true; issue = nil }
                        else { issue = model.message }
                    } catch { issue = error.localizedDescription }
                }.accessibilityIdentifier("phoneData.export")
                Button(l10n(reading ? "Reading backup…" : "Import a phone workspace backup")) {
                    context = model.workspaceActionContext; selecting = true
                }.disabled(reading).accessibilityIdentifier("phoneData.import")
                Text(l10n("The JSON backup contains readable personal information, including your selected PDF when it is on this phone and this workspace's search draft/results. Keep it private. It does not contain connection credentials, online application approvals, provider receipts, or the separate planning notes."))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(l10n("Import replaces this phone's profile draft and merges saved links and private record history. Existing record versions are retained for comparison. It does not upload data or approve applications."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !model.unfinishedRecordDrafts.isEmpty || !model.recoveredRecordDrafts.isEmpty {
                Section(l10n("Unfinished record edits")) {
                    ForEach(Array(model.unfinishedRecordDrafts.enumerated()), id: \.offset) { _, draft in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.job.title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            if !draft.draft.followUpOn.isEmpty {
                                Text(l10n.format("Follow-up date · {0}", [l10n.civilDate(draft.draft.followUpOn)]))
                                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Text(draft.draft.note.isEmpty ? l10n("No private note") : draft.draft.note)
                                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if model.recoverableRecordDraft(for: draft.job.applicationJob(id: draft.identity)) == draft {
                                Button {
                                    if model.useRecoveredRecordDraft(draft) { issue = nil } else { issue = model.message }
                                } label: {
                                    Text(l10n("Use this unfinished edit"))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                }
                                .accessibilityIdentifier("phoneData.useKeptDraft")
                            }
                        }
                    }
                    if !model.recoveredRecordDrafts.isEmpty {
                        Text(l10n("Other recovered edit versions")).font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(model.recoveredRecordDrafts.enumerated()), id: \.offset) { _, draft in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(draft.job.title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                if !draft.draft.followUpOn.isEmpty {
                                    Text(l10n.format("Follow-up date · {0}", [l10n.civilDate(draft.draft.followUpOn)]))
                                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Text(draft.draft.note.isEmpty ? l10n("No private note") : draft.draft.note)
                                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button {
                                    if model.useRecoveredRecordDraft(draft) { issue = nil } else { issue = model.message }
                                } label: {
                                    Text(l10n("Use this unfinished edit"))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
            if !model.recoveredOpportunityDrafts.isEmpty {
                Section(l10n("Recovered opportunity drafts")) {
                    ForEach(Array(model.recoveredOpportunityDrafts.enumerated()), id: \.offset) { _, draft in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.title.isEmpty ? l10n("Unfinished opportunity") : draft.title).font(.subheadline)
                            if !draft.company.isEmpty { Text(draft.company).font(.footnote).foregroundStyle(.secondary) }
                            if !draft.url.isEmpty { Text(draft.url).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
                            Button(l10n("Continue this opportunity")) {
                                if model.restoreRecoveredOpportunityDraft(draft) { issue = nil } else { issue = model.message }
                            }.frame(minHeight: 44)
                        }
                    }
                }
            }
            Section(l10n("Earlier local planning records")) {
                NavigationLink { NativeLegacyBackupScreen() } label: {
                    Label(l10n("Review earlier records and backups"),systemImage:"archivebox")
                }.accessibilityIdentifier("phoneData.legacyPlanning")
                Text(l10n("Separate planning notes and older backup files stay local. They are never adopted by a connected account automatically."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let source = model.unpairedDraftSummary {
                Section(l10n("Separate unpaired draft")) {
                    Button(l10n("Review copying my unpaired draft here")) {
                        let destination = model.workspaceScope.origin + " · " + model.workspaceScope.workspaceID
                        var lines = source.hasProfile
                            ? [l10n.format("Destination: {0}. Review whose information this is. The local profile will be replaced, saved records merged, and the original unpaired draft kept. Nothing will be uploaded.", [destination])]
                            : [l10n.format("Destination: {0}", [destination]),
                               l10n("Connecting kept your earlier phone draft separate. Copy it only if it belongs to the person using this workspace; the original remains available.")]
                        if let filename = source.searchCVFilename {
                            if let current = model.searchCVFilename {
                                lines.append(l10n.format("{0} · {1}", [l10n("Keep separate on this phone"), filename]))
                                lines.append(l10n.format("{0} · {1}", [l10n("Keep current data"), current]))
                            } else {
                                lines.append(l10n.format("Copy {0}", [filename]))
                            }
                        }
                        context = model.workspaceActionContext
                        unpairedCopyMessage = lines.joined(separator: "\n")
                        copyingUnpaired = true
                    }
                    Text(l10n("Connecting kept your earlier phone draft separate. Copy it only if it belongs to the person using this workspace; the original remains available."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !model.savedWorkspaceScopes.isEmpty {
                Section(l10n("Other workspaces on this phone")) {
                    ForEach(Array(model.savedWorkspaceScopes.enumerated()), id: \.offset) { _, scope in
                        Button(scope.isLocal ? l10n("Open unpaired phone workspace") : l10n.format("Open saved workspace · {0}", [String(scope.workspaceID.suffix(8))])) {
                            if !model.openPhoneWorkspace(scope, context: model.workspaceActionContext) { issue = model.message }
                            else { issue = nil }
                        }
                    }
                    Text(l10n("Opening another saved workspace disconnects this phone first. It does not move a profile, CV or note into another account."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Button(l10n("Clear this workspace from this phone"), role: .destructive) { context = model.workspaceActionContext; clearing = true }
                    .accessibilityIdentifier("phoneData.clear")
            } header: { Text(l10n("Local data")) } footer: {
                Text(l10n("Export first if you need a copy. Clearing removes this workspace's local profile, PDF, saved links and private notes/history, and disables this phone connection. Other workspaces and cloud/employer records remain. Restrictive Stop holds remain so an old approved plan cannot silently resume."))
            }
        }.navigationTitle(l10n("Phone data")).navigationBarTitleDisplayMode(.inline).tint(ApplyDesign.accent)
            .disabled(model.busy || reading)
            .sheet(isPresented: $sharing) { if let exported { NativeApplicationShare(items: [exported]) } }
            .fileImporter(isPresented: $selecting, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    Task {
                        reading = true; let access = url.startAccessingSecurityScopedResource()
                        defer { reading = false; if access { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let backup = try await Task.detached(priority: .userInitiated) { try NativeApplicationsStore.readWorkspaceBackup(at: url) }.value
                            if let search = backup.discoverySnapshot { try CareerDiscoveryStore.validateBackup(search) }
                            pending = backup
                            importing = true; issue = nil
                        } catch { issue = error.localizedDescription }
                    }
                } catch { if !MobileApplicationPolicy.isFileSelectionCancelled(error) { issue = error.localizedDescription } }
            }
            .alert(l10n("Import into this phone workspace?"), isPresented: $importing) {
                Button(l10n("Replace draft and merge records")) {
                    if let pending, let context {
                        if model.mergeBackup(pending, context: context) {
                            if let search = pending.discoverySnapshot {
                                do { try discovery.importSnapshot(search) }
                                catch { issue = "Your phone profile and records were imported, but the previous search was preserved: " + error.localizedDescription }
                            }
                        } else { issue = model.message }
                    }
                    self.pending = nil
                }
                Button(l10n("Keep current data"), role: .cancel) { pending = nil }
            } message: {
                Text(l10n.format("Destination: {0}. The backup's profile replaces the local draft; links and history are merged. A cloud-only PDF must be selected again. Nothing is uploaded or submitted.", [String(describing: target)]))
            }
            .alert(l10n("Copy your unpaired draft here?"), isPresented: $copyingUnpaired) {
                Button(l10n("Copy draft and merge records")) {
                    if let context, !model.importUnpairedDraft(context: context) { issue = model.message }
                }
                Button(l10n("Keep separate"), role: .cancel) {}
            } message: { Text(unpairedCopyMessage) }
            .alert(l10n("Clear this phone workspace?"), isPresented: $clearing) {
                Button(l10n("Clear phone data"), role: .destructive) {
                    if let context {
                        if model.clearWorkspaceOnPhone(context: context) {
                            do { try discovery.clearCurrentScope() }
                            catch { issue = "The profile and records were cleared, but the search file could not be cleared: " + error.localizedDescription }
                        } else { issue = model.message }
                    }
                }
                Button(l10n("Keep phone data"), role: .cancel) {}
            } message: { Text(l10n.format("This removes the local profile, PDF, links, search and private notes/history for {0}. An exported backup can restore them. Cloud/employer records and safety holds remain.", [String(describing: target)])) }
    }
}

private struct NativeApplicationShare: UIViewControllerRepresentable {
    let items: [Any]
    var onCompletion: (() -> Void)? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onCompletion?() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
