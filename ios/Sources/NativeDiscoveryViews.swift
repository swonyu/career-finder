import Foundation

/// A decorative initial from the supplied name, never an identity or verification badge.
enum NativeEmployerInitial {
    static func glyph(for company: String) -> String? {
        let initial = company.first { character in
            character.unicodeScalars.contains { scalar in
                // Tatweel and standalone vowel marks must not become initials.
                guard scalar.value != 0x0640 else { return false }
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter,
                     .modifierLetter, .otherLetter, .decimalNumber:
                    return true
                default:
                    return false
                }
            }
        }
        return initial.map(String.init)
    }
}

/// Keep the translated credit and its direction controls intact while making
/// the data provider and licence available from both results and job details.
enum NativeJobSourceCredit {
    static let key = "Job data: Headcount Labs (https://headcountlabs.com), ODbL 1.0. Job descriptions belong to their employers. Location data © OpenStreetMap contributors and Overture Maps."

    static func headcount(localize: (String) -> String) -> AttributedString {
        // Keep the provider URL in one isolate so its display and link range agree.
        var credit = AttributedString(localize(key).replacingOccurrences(of: "\u{2069}://\u{2068}", with: "://"))
        let destinations = [
            ("Headcount Labs", "https://headcountlabs.com/"),
            ("https://headcountlabs.com", "https://headcountlabs.com/"),
            ("ODbL 1.0", "https://opendatacommons.org/licenses/odbl/1-0/"),
            ("OpenStreetMap", "https://www.openstreetmap.org/copyright"),
            ("Overture Maps", "https://overturemaps.org/")
        ]
        for (label, address) in destinations {
            if let range = credit.range(of: label), let url = URL(string: address) {
                credit[range].link = url
            }
        }
        return credit
    }
}

/// Localize app-owned defaults only. Explicit search text is user content, even
/// when it happens to equal an English label used for an empty field.
func nativeDiscoverySummary(_ query: DiscoveryQuery, appCopy: (String) -> String) -> String {
    [query.keywords.isEmpty ? appCopy("All roles") : query.keywords,
     query.location.isEmpty ? appCopy("Any location") : query.location,
     appCopy(query.remoteOnly ? "Remote evidence" : "Any work arrangement")].joined(separator: " · ")
}

/// An optional restriction over already accepted Saudi CV results. The CV city
/// still affects ranking only; no selected cities keeps every accepted Saudi location visible.
struct NativeCVResultCityFilter {
    let selectedCities: [String]
    private let matchers: [NSRegularExpression]
    var isActive: Bool { !selectedCities.isEmpty }

    init(city: String? = nil) {
        self.init(cities: city.map { [$0] } ?? [])
    }

    init(cities: [String]) {
        var seen = Set<String>()
        selectedCities = cities.filter { seen.insert($0).inserted }
        matchers = selectedCities.compactMap { SaudiJobLocation.preferredCityMatcher(for: $0) }
    }

    mutating func toggle(_ city: String) {
        self = Self(cities: selectedCities.contains(city)
            ? selectedCities.filter { $0 != city } : selectedCities + [city])
    }

    func includes(_ job: DiscoveryJob) -> Bool {
        includes(location: job.location, country: job.country)
    }

    func includes(location: String, country: String?) -> Bool {
        guard isActive else { return true }
        return includes(worksites: SaudiJobLocation.saudiWorksites(location, country: country))
    }

    private func includes(worksites: [String]) -> Bool {
        matchers.contains { SaudiJobLocation.matchesCity(worksites, using: $0) }
    }

    // City labels only: province/region and nationwide postings stay under All Saudi cities.
    private static let cityOptions = [
        "Riyadh", "Jeddah", "Dammam", "Khobar", "Dhahran", "Makkah", "Madinah", "Taif",
        "Tabuk", "Abha", "Jubail", "Yanbu", "Buraidah", "Hail", "Jazan", "Najran",
        "Hofuf", "Al Ula", "Al Kharj", "Khafji", "Hafar Al Batin"
    ].map { NativeCVResultCityFilter(city: $0) }

    static func choices(jobs: [DiscoveryJob], cvCity: String?) -> [String] {
        choices(locations: jobs.map { ($0.location, $0.country) }, cvCity: cvCity)
    }

    static func choices(locations: [(location: String, country: String?)], cvCity: String? = nil) -> [String] {
        // Derive options from the same eligible worksite segments used by CV matching.
        // A foreign or excluded alternative in an accepted posting must not add a city.
        var seen: [String: Set<String>] = [:]
        let worksites = locations.flatMap { entry -> [String] in
            guard seen[entry.location, default: []].insert(entry.country ?? "").inserted else { return [] }
            return SaudiJobLocation.saudiWorksites(entry.location, country: entry.country)
        }
        let cvWorksites = cvCity.map { SaudiJobLocation.saudiWorksites($0, country: "SA") } ?? []
        let cvMatcher = cvWorksites.isEmpty ? nil : SaudiJobLocation.preferredCityMatcher(for: cvCity)
        func isCVCity(_ name: String) -> Bool {
            cvMatcher.map {
                SaudiJobLocation.matchesCity(SaudiJobLocation.saudiWorksites(name, country: "SA"), using: $0)
            } ?? false
        }
        var choices = cityOptions.compactMap { choice -> String? in
            guard let name = choice.selectedCities.first else { return nil }
            return choice.includes(worksites: worksites) || isCVCity(name) ? name : nil
        }
        // Keep an existing raw CV-city action such as Arar without guessing cities
        // from a job's region text. Known/combined CV aliases use canonical choices.
        if let cvCity, cvMatcher != nil, !cityOptions.compactMap({ $0.selectedCities.first }).contains(where: isCVCity) {
            choices.insert(cvCity, at: 0)
        }
        return choices
    }
}

enum NativeCVResultSector: String, CaseIterable {
    case all = "All sectors"
    case government = "Government"
    case privateSector = "Private sector"

    func includes(_ employer: DiscoveryEmployerType?) -> Bool {
        switch self {
        case .all: return true
        case .government: return employer == .government
        case .privateSector: return employer == .privateSector
        }
    }

    @MainActor
    static func choices(for search: CVJobSearch, selected: Self) -> [Self] {
        if search.isAwaitingInitialSearch || search.isLoading || search.canLoadMore { return allCases }
        return allCases.filter { option in
            option == .all || option == selected || search.results.contains { option.includes($0.employerType) }
        }
    }
}

/// These choices narrow the current response without changing the CV search or its ranking.
struct NativeCVResultFilters {
    enum Posted: String, CaseIterable {
        case all, today, week
        var title: String {
            switch self {
            case .all: return "All listings"
            case .today: return "Today"
            case .week: return "Past 7 days"
            }
        }
    }

    var sector = NativeCVResultSector.all
    var cityFilter = NativeCVResultCityFilter()
    var posted = Posted.all
    var hideSaved = false
    var isActive: Bool { sector != .all || cityFilter.isActive || posted != .all || hideSaved }

    @MainActor
    func apply(_ rows: [CVJobSearch.Result], savedJobs: [[String: ApplicationValue]],
               now: Date) -> (visible: [CVJobSearch.Result], hasCurrentJobs: Bool) {
        let first = CVJobSearch.saudiDayStart(relativeTo: now, offset: 1 - CVJobSearch.postingWindowDays)
        let current = rows.filter { $0.publishedAt >= first && $0.publishedAt <= now }
        guard isActive else { return (current, !current.isEmpty) }
        let cutoff: Date
        switch posted {
        case .all: cutoff = first
        case .today: cutoff = CVJobSearch.saudiDayStart(relativeTo: now)
        case .week: cutoff = CVJobSearch.saudiDayStart(relativeTo: now, offset: -6)
        }
        // Match the bookmark button's workspace and URL identity. Index saved links once per pass.
        let hidden = hideSaved ? Set(savedJobs.compactMap { $0["url"]?.string }.map(MobileApplicationPolicy.jobIdentity)) : []
        let visible = current.filter {
            $0.publishedAt >= cutoff && sector.includes($0.employerType) && cityFilter.includes($0.job)
                && (hidden.isEmpty || !hidden.contains(MobileApplicationPolicy.jobIdentity($0.job.url)))
        }
        return (visible, !current.isEmpty)
    }
}

extension CVJobSearch.Result {
    var allowsInlineAd: Bool {
        job.provider == "headcount" && job.sourceId == "headcount:sa" && job.country == "SA"
            && !job.stale && job.company.isEmpty && job.summary.isEmpty && job.autoApplySupported == false
    }
}

#if os(iOS)
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

private func nativeDiscoveryFilterSummary(_ query: DiscoveryQuery, appCopy: (String) -> String) -> String {
    let filters = [query.keywords, query.location, query.remoteOnly ? appCopy("Remote evidence") : ""]
        .filter { !$0.isEmpty }
    return filters.isEmpty ? appCopy("All roles") : filters.joined(separator: " · ")
}

/// Provider seam for one loaded Search unit. `render` must invoke the callback
/// only for an actual rendered impression and must not refresh this unit while
/// it remains mounted. The required report action receives no search or profile
/// payload from the host. A nil candidate produces no ad UI.
struct SearchAdCandidate {
    var width: CGFloat? = nil
    let render: (@escaping () -> Void) -> AnyView
    let report: () -> Void
}

private struct SearchAdCandidateKey: EnvironmentKey {
    static let defaultValue: SearchAdCandidate? = nil
}

private struct SearchAdRowWidthPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension EnvironmentValues {
    var searchAdCandidate: SearchAdCandidate? {
        get { self[SearchAdCandidateKey.self] }
        set { self[SearchAdCandidateKey.self] = newValue }
    }
}

private struct NativeSearchInlineAdCard: View {
    static let horizontalPadding: CGFloat = 8
    @NativeLocalization private var l10n
    let candidate: SearchAdCandidate
    let onImpression: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(l10n("Ad"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("discovery.ad.label")
                Spacer(minLength: 8)
                Button(action: candidate.report) {
                    Text(l10n("Report ad"))
                        .font(.caption)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("discovery.ad.report")
            }
            candidate.render(onImpression)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, Self.horizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(NativeDesign.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(NativeDesign.border, lineWidth: 1))
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("discovery.ad.inline")
    }
}

struct NativeCVJobResults: View {
    @ObservedObject var search: CVJobSearch
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @EnvironmentObject private var searchAds: SearchAdMobProvider
    @Environment(\.searchAdCandidate) private var syntheticAd
    @State private var adSlot: (session: CVSearchAdSession, token: UUID)?
    @State private var adWidth: CGFloat = 0
    @State private var listVisibleBottom: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @NativeLocalization private var l10n
    @State private var selection = NativeCVResultFilters()
    @State private var displayClock = Date()
    @State private var refreshRequested = false
    @State private var openedResultID: String?
    @State private var hiddenSaveMessage: String?
    @State private var showsFilters = false
    @State private var showsProfileReview = false
    @State private var resultsHeight: CGFloat?
    private var filtersActive: Bool { selection.isActive }
    private var coolingDown: Bool { (search.retryAfter ?? .distantPast) > displayClock }

    var body: some View {
        let autofilledCount = applications.profile.autofilledFieldCount
        let (visible, hasCurrentJobs) = selection.apply(search.results, savedJobs: applications.jobs, now: Date())
        let matches = visible.filter(\.basis.direct)
        let otherJobs = visible.filter { !$0.basis.direct }
        let savePositions = QuickSavePosition.duplicates(in: (matches + otherJobs).map(\.job))
        let searching = search.isAwaitingInitialSearch || search.isLoading || (visible.isEmpty && search.canLoadMore)
        let session = navigation.cvSearchAdSession
        let adAfter = SearchInlineAdPlacement.precedingCVJob(matches: matches, related: otherJobs,
            current: !searching && !refreshRequested && search.retryAfter == nil && navigation.cvJobSearch === search,
            licensed: \.allowsInlineAd)?.id
        let adRequest = CVAdRequest(session: session.id, width: adWidth,
            active: adAfter != nil && navigation.selectedTab == 1 && !navigation.showingSettings
                && !showsProfileReview && !showsFilters && openedResultID == nil,
            permitted: offlineAd ? syntheticAd != nil : searchAds.canRequest,
            loaded: candidate(for: session) != nil)
        let needsDisclosure = visible.contains { $0.job.provider == "headcount" && $0.job.company.isEmpty }
        let canRefresh = !searching && !search.incomplete && hasCurrentJobs
        let sourceScope = search.hasCVRole
            ? "We check Saudi jobs from the past 30 days through Headcount Labs. Results may be limited."
            : "Open roles are Saudi listings from the past 30 days supplied by Headcount Labs when available. Coverage may be limited."
        VStack(spacing: 0) {
            if filtersActive {
                ViewThatFits(in: .vertical) {
                    activeFilterControls
                    ScrollView { activeFilterControls }
                }
                .frame(maxHeight: resultsHeight.map { $0 * 0.55 })
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            NativeList {
                if !MobileApplicationPolicy.hasHostedService && !CareerAppEnvironment.isUIAcceptance {
                    Text("service.configuration.required").font(.subheadline)
                }
                if autofilledCount > 0 { reviewAutofillButton(count: autofilledCount) }
                if !search.hasCVRole {
                    Text(l10n("We couldn’t identify a job title in your CV."))
                        .font(.subheadline)
                        .foregroundStyle(NativeDesign.muted)
                }
                if !searching, let warning = search.coverageWarning {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(l10n(coolingDown ? DiscoveryFailure.searchBusyMessage : warning), systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(NativeDesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cvResults.coverageWarning")
                        if coolingDown, let deadline = search.retryAfter {
                            Text(retryTime(deadline))
                                .font(.footnote).foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("cvResults.retryDeadline")
                        }
                        Button { refreshRequested = true } label: {
                            Text(l10n("Retry this search"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NativeDesign.accent)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(coolingDown || refreshRequested)
                        .accessibilityIdentifier("cvResults.coverageRetry")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.surface, in: RoundedRectangle(cornerRadius: 16))
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                if search.hasCVRole, !search.isLoading, !search.canLoadMore, matches.isEmpty, !otherJobs.isEmpty {
                    Text(l10n(noDirectMatchMessage))
                        .font(.subheadline)
                        .foregroundStyle(NativeDesign.muted)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("cvResults.matchStatus")
                }
                if needsDisclosure || canRefresh {
                    resultActions(discloseEmployer: needsDisclosure, canRefresh: canRefresh)
                }
                if !matches.isEmpty {
                    jobs(matches, title: "Jobs matching your CV", savePositions: savePositions,
                         adAfter: adAfter, session: session)
                }
                if !otherJobs.isEmpty {
                    jobs(otherJobs, title: search.hasCVRole ? "Related jobs in Saudi Arabia" : "Open jobs in Saudi Arabia",
                         savePositions: savePositions, adAfter: adAfter, session: session)
                }
                if searching {
                    ProgressView(l10n("Checking Saudi job listings…"))
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .accessibilityIdentifier("cvResults.loading")
                } else {
                    if visible.isEmpty && filtersActive && hasCurrentJobs {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(l10n("No loaded jobs match these filters."))
                                .font(.subheadline)
                                .foregroundStyle(NativeDesign.muted)
                            Button(l10n("Clear search filters"), action: clearFilters)
                                .frame(minHeight: 44, alignment: .leading)
                                .accessibilityIdentifier("cvResults.empty.clearFilters")
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NativeDesign.surface, in: RoundedRectangle(cornerRadius: 16))
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if visible.isEmpty && !search.incomplete {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n(search.emptyMessage))
                                .font(.subheadline)
                                .foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            retrySearchButton
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NativeDesign.surface, in: RoundedRectangle(cornerRadius: 16))
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                // Keep the pagination task mounted while its request holds the pending cursor.
                if search.canLoadMore || search.isLoading {
                    Color.clear.frame(height: 1)
                        .accessibilityHidden(true)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .task(id: search.paginationRevision) { await search.loadMore() }
                }
                if visible.contains(where: { $0.job.provider == "headcount" }) {
                    Text(NativeJobSourceCredit.headcount { l10n($0) })
                        .font(.caption)
                        .foregroundStyle(NativeDesign.muted)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("cvResults.sourceCredit")
                }
                Text(l10n(sourceScope))
                    .font(.footnote)
                    .foregroundStyle(NativeDesign.muted)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("cvResults.sourceScope")
            }
            .listStyle(.plain)
            .accessibilityIdentifier("cvResults.list")
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .global).maxY - proxy.safeAreaInsets.bottom
            } action: { bottom in
                listVisibleBottom = bottom
            }
            .task(id: adRequest) {
                guard !Task.isCancelled else { return }
                updateAd(adRequest, session: session)
            }
            .onDisappear {
                adSlot?.session.releasePending(in: CareerAppEnvironment.searchAdLedger)
                adSlot = nil
            }
            .refreshable { await search.retry() }
            .task(id: refreshRequested) {
                guard refreshRequested else { return }
                defer { refreshRequested = false }
                await search.retry()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let hiddenSaveMessage {
                    saveNotice(hiddenSaveMessage)
                } else {
                    Color.clear.frame(height: 12).accessibilityHidden(true).allowsHitTesting(false)
                }
            }
            .scrollContentBackground(.hidden)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            resultsHeight = height
        }
        .background(NativeDesign.canvas)
        .onChange(of: selection.hideSaved) { _ in hiddenSaveMessage = nil }
        .onChange(of: search.isLoading) { loading in
            if loading { openedResultID = nil; hiddenSaveMessage = nil }
        }
        // Saving can remove a filtered row immediately. Keep its destination outside the row.
        .navigationDestination(isPresented: Binding(get: { openedResultID != nil },
                                                   set: { if !$0 { openedResultID = nil } })) {
            if let result = search.results.first(where: { $0.id == openedResultID }) {
                NativeDiscoveryJobDetail(job: result.job, restored: false, cvMatch: result.basis,
                                         cvCity: result.inCVCity ? search.cvCity : nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            displayClock = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            displayClock = Date()
        }
        .task(id: [Optional(displayClock), search.retryAfter]) {
            // Re-evaluate the active day filter at Saudi midnight, even if the phone is elsewhere.
            let midnight = CVJobSearch.saudiDayStart(relativeTo: displayClock, offset: 1)
            let deadline = search.retryAfter.flatMap { $0 > displayClock ? $0 : nil } ?? midnight
            let wait = min(midnight, deadline).timeIntervalSinceNow
            if wait > 0 {
                do { try await Task.sleep(for: .seconds(min(wait, 86_400))) } catch { return }
            }
            if !Task.isCancelled { displayClock = Date() }
        }
        .navigationTitle(l10n("Saudi jobs"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { filters }
        }
        .sheet(isPresented: $showsFilters) { filterSheet }
        .sheet(isPresented: $showsProfileReview) {
            NativeApplicationProfileEditor(model: applications)
        }
    }

    private func retryTime(_ deadline: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = l10n.locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return l10n.format("Try again after {0}.", [formatter.string(from: deadline)])
    }

    private func saveNotice(_ message: String) -> some View {
        let notice = Text(l10n.message(message))
            .font(.footnote)
            .foregroundStyle(NativeDesign.text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("cvResults.saveNotice")
        return HStack(alignment: .top) {
            ViewThatFits(in: .vertical) {
                notice
                ScrollView { notice }
            }
            .frame(maxHeight: resultsHeight.map { max(44, $0 * 0.2) }, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: !dynamicTypeSize.isAccessibilitySize)
            Button { hiddenSaveMessage = nil } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel(l10n("Close"))
            .accessibilityIdentifier("cvResults.saveNotice.close")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(NativeDesign.accentSurface)
    }

    private func resultActions(discloseEmployer: Bool, canRefresh: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if discloseEmployer {
                Text(l10n("Employer shown on original posting"))
                    .font(dynamicTypeSize.isAccessibilitySize ? .caption : .footnote)
                    .foregroundStyle(NativeDesign.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("cvResults.employerDisclosure")
            }
            if canRefresh {
                Button { refreshRequested = true } label: {
                    let label = Label(l10n("Refresh jobs"), systemImage: "arrow.clockwise")
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            label.labelStyle(.iconOnly)
                        } else {
                            label
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(NativeDesign.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(refreshRequested)
                .accessibilityIdentifier("cvResults.refresh")
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func reviewAutofillButton(count: Int) -> some View {
        let number = CurrentSearchApplicationPolicy.countText(count, locale: l10n.locale)
        let fullTitle = l10n("Review autofilled fields")
        let visibleTitle = dynamicTypeSize.isAccessibilitySize ? l10n("Review CV fields") : fullTitle
        let inputTitles = visibleTitle == fullTitle ? [fullTitle] : [visibleTitle, fullTitle]
        return Button { showsProfileReview = true } label: {
            HStack(spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "person.crop.circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NativeDesign.accent)
                        .accessibilityHidden(true)
                }
                Text(visibleTitle + " (" + number + ")")
                    .font((dynamicTypeSize.isAccessibilitySize ? Font.footnote : .subheadline).weight(.semibold))
                    .foregroundStyle(NativeDesign.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(NativeDesign.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fullTitle)
        .accessibilityInputLabels(inputTitles.map { Text(verbatim: $0) })
        .accessibilityValue(number)
        .accessibilityIdentifier("cvResults.reviewAutofill")
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 4, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private var noDirectMatchMessage: String {
        if filtersActive { return "No direct CV matches with these filters." }
        if search.incomplete { return "No direct CV matches from the sources checked so far." }
        return "No direct CV matches from the past 30 days in the sources we checked."
    }

    private var retrySearchButton: some View {
        Button { refreshRequested = true } label: {
            Text(l10n("Retry this search"))
                .foregroundStyle(NativeDesign.actionText)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.borderedProminent)
        .tint(NativeDesign.actionFill)
    }

    private var selectedCityNames: String {
        let cityFilter = selection.cityFilter
        return cityFilter.isActive ? cityFilter.selectedCities.map { l10n($0) }.joined(separator: " · ")
            : l10n("All Saudi cities")
    }

    private var filterSummary: String {
        var values = [l10n(selection.sector.rawValue), selectedCityNames, l10n(selection.posted.title)]
        if selection.hideSaved { values.append(l10n("Hide saved jobs")) }
        return values.joined(separator: " · ")
    }

    private var activeFilterControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                activeFilterButtons
                filterActions
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) { activeFilterButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { activeFilterButtons }
                }
                filterActions
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cvResults.activeFilters")
    }

    private var filterActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: dynamicTypeSize.isAccessibilitySize ? 8 : 16) {
                editFiltersButton
                clearFiltersButton
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                editFiltersButton
                clearFiltersButton
            }
        }
    }

    private var editFiltersButton: some View {
        Button { showsFilters = true } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(l10n("Edit"))
                } else {
                    Label(l10n("Edit"), systemImage: "slider.horizontal.3")
                }
            }
            .font(.subheadline)
            .foregroundStyle(NativeDesign.accent)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel(l10n("Edit search filters"))
        .accessibilityValue(filterSummary)
        .accessibilityIdentifier("cvResults.editFilters")
    }

    @ViewBuilder
    private var activeFilterButtons: some View {
        if selection.cityFilter.isActive {
            activeFilterButton("City", value: selectedCityNames, identifier: "cvResults.removeCityFilter",
                               showsCaption: selection.cityFilter.selectedCities.count == 1) {
                selection.cityFilter = NativeCVResultCityFilter()
            }
        }
        if selection.sector != .all {
            activeFilterButton("Employer sector", value: l10n(selection.sector.rawValue),
                               identifier: "cvResults.removeSectorFilter") {
                selection.sector = .all
            }
        }
        if selection.posted != .all {
            activeFilterButton("Date posted", value: l10n(selection.posted.title),
                               identifier: "cvResults.removeDateFilter") {
                selection.posted = .all
            }
        }
        if selection.hideSaved {
            activeFilterButton("Hide saved jobs", value: l10n("Hide saved jobs"),
                               identifier: "cvResults.removeSavedFilter", showsCaption: false,
                               removalLabel: l10n("Show saved jobs")) {
                selection.hideSaved = false
            }
        }
    }

    private func activeFilterButton(_ title: String, value: String, identifier: String,
                                    showsCaption: Bool = true, removalLabel: String? = nil,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if showsCaption && !dynamicTypeSize.isAccessibilitySize {
                        Text(l10n(title)).font(.caption).foregroundStyle(NativeDesign.muted)
                    }
                    Text(value)
                        .font((dynamicTypeSize.isAccessibilitySize ? Font.caption : .subheadline).weight(.semibold))
                        .foregroundStyle(NativeDesign.accent)
                }
                .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(NativeDesign.accent)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44)
            .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(removalLabel ?? l10n.format("Clear {0}", [l10n(title)]))
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    private var clearFiltersButton: some View {
        Button(action: clearFilters) {
            Text(l10n.format("Clear {0}", [l10n("All")]))
                .font(dynamicTypeSize.isAccessibilitySize ? .caption : .subheadline)
                .foregroundStyle(NativeDesign.accent)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 10)
                .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(l10n("Clear search filters"))
        .accessibilityIdentifier("cvResults.clearFilters")
    }

    private var filters: some View {
        Button { showsFilters = true } label: {
            Label(l10n("Search filters"), systemImage: filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel(l10n("Search filters") + " · " + filterSummary)
        .accessibilityIdentifier("cvResults.filters")
    }

    private var filterSheet: some View {
        NavigationStack {
            NativeForm {
                Button(l10n("Clear search filters"), action: clearFilters)
                    .disabled(!filtersActive)
                    .accessibilityIdentifier("cvResults.filters.clear")
                let sectorChoices = NativeCVResultSector.choices(for: search, selected: selection.sector)
                if sectorChoices.count > 1 {
                    Section(l10n("Employer sector")) {
                        ForEach(sectorChoices, id: \.self) { option in
                            filterRow(option.rawValue, selected: selection.sector == option) { selection.sector = option }
                                .accessibilityIdentifier("cvResults.sector." + option.rawValue)
                        }
                    }
                }
                Section(l10n("Date posted")) {
                    ForEach(NativeCVResultFilters.Posted.allCases, id: \.self) { choice in
                        filterRow(choice.title, selected: selection.posted == choice) { selection.posted = choice }
                            .accessibilityIdentifier("cvResults.date." + choice.rawValue)
                    }
                }
                Section {
                    Toggle(l10n("Hide saved jobs"), isOn: $selection.hideSaved)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cvResults.hideSaved")
                }
                Section(l10n("City")) {
                    filterRow("All Saudi cities", selected: !selection.cityFilter.isActive) {
                        selection.cityFilter = NativeCVResultCityFilter()
                    }
                    .accessibilityIdentifier("cvResults.city.all")
                    ForEach(cityChoices, id: \.self) { city in
                        filterRow(city, selected: selection.cityFilter.selectedCities.contains(city)) { selection.cityFilter.toggle(city) }
                            .accessibilityIdentifier("cvResults.city." + city)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(NativeDesign.canvas)
            .navigationTitle(l10n("Search filters"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n("Done")) { showsFilters = false }
                        .accessibilityIdentifier("cvResults.filters.done")
                }
            }
        }
    }

    private func filterRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(l10n(title))
                    .font(selected ? .body.weight(.semibold) : .body)
                    .foregroundStyle(selected ? NativeDesign.accent : NativeDesign.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(NativeDesign.accent)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityValue(l10n(selected ? "Selected" : "Not selected"))
    }

    private var cityChoices: [String] {
        var choices = NativeCVResultCityFilter.choices(jobs: search.results.map(\.job), cvCity: search.cvCity)
        for selected in selection.cityFilter.selectedCities where !choices.contains(selected) { choices.append(selected) }
        return choices
    }

    private func clearFilters() {
        selection = NativeCVResultFilters()
    }

    private struct CVAdRequest: Equatable {
        let session: UUID
        let width: CGFloat
        let active: Bool
        let permitted: Bool
        let loaded: Bool
    }

    private var adInset: CGFloat { dynamicTypeSize.isAccessibilitySize ? 4 : 16 }
    private var offlineAd: Bool { CareerAppEnvironment.isUIAcceptance && !CareerAppEnvironment.isAdMobUIAcceptance }

    private func candidate(for session: CVSearchAdSession) -> SearchAdCandidate? {
        if offlineAd { return syntheticAd }
        guard searchAds.canRequest, searchAds.candidateReady(for: session.id) else { return nil }
        return searchAds.candidate
    }

    private func updateAd(_ request: CVAdRequest, session: CVSearchAdSession) {
        let ledger = CareerAppEnvironment.searchAdLedger
        guard navigation.cvSearchAdSession === session else { return }
        // A new CV can replace this search without the containing tab disappearing.
        if let slot = adSlot, slot.session !== session || !request.active || !request.permitted || !request.loaded {
            slot.session.releasePending(in: ledger)
            adSlot = nil
        }
        guard request.active, request.permitted else { return }
        if !offlineAd, !request.loaded, session.canPrepare, ledger.canReserve() {
            searchAds.prepare(for: session.id, width: request.width)
        }
        guard let unit = candidate(for: session) else { return }
        guard session.accepts(creativeWidth: unit.width, available: adWidth, in: ledger) else {
            adSlot = nil
            return
        }
        guard adSlot == nil, let token = session.reserve(in: ledger) else { return }
        adSlot = (session, token)
    }

    // The provider can retain this closure after navigation or a replacement search.
    // Keep only the reservation alive. Recheck both owners when the SDK calls back.
    private func impressionHandler(_ session: CVSearchAdSession, _ token: UUID) -> () -> Void {
        { [weak navigation, weak search] in
            let current = navigation?.cvSearchAdSession === session && search != nil && navigation?.cvJobSearch === search
            session.confirm(token, current: current, in: CareerAppEnvironment.searchAdLedger)
        }
    }

    private func jobs(_ results: [CVJobSearch.Result], title: String, savePositions: [String: QuickSavePosition],
                      adAfter: String?, session: CVSearchAdSession) -> some View {
        let count = CurrentSearchApplicationPolicy.countText(results.count, locale: l10n.locale)
        let shortTitle = dynamicTypeSize.isAccessibilitySize && title == "Jobs matching your CV"
        let heading = Text(l10n(shortTitle ? "CV matches" : title))
            .accessibilityLabel(l10n(title))
            .font(dynamicTypeSize.isAccessibilitySize ? .footnote.weight(.bold) : .headline)
            .foregroundStyle(NativeDesign.text)
            .textCase(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(count)
            .accessibilityIdentifier("cvResults.section." + title)
        let headingWithCount = HStack(alignment: .firstTextBaseline, spacing: 6) {
            heading
            Text(verbatim: "(\(count))")
                .font((dynamicTypeSize.isAccessibilitySize ? Font.footnote : .subheadline).weight(.semibold))
                .foregroundStyle(NativeDesign.muted)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        return Section {
            if dynamicTypeSize.isAccessibilitySize {
                // A pinned, multiline heading can cover the entire readable portion of a result.
                headingWithCount
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            ForEach(results) { result in
                let job = result.job
                let sector = result.employerType
                let matchLabel = l10n(result.basis.labelKey)
                let matchCaption = l10n(result.basis.shortLabelKey)
                // Standard-size section headers already identify direct matches.
                // Keep the row caption when large text makes that heading unpinned.
                let showMatchCaption = !result.basis.direct || dynamicTypeSize.isAccessibilitySize
                let postingAge = l10n.postingAge(result.publishedAt)
                let sectorCaption = sector.map { l10n($0.shortLabelKey) }
                    ?? l10n("Sector not listed")
                let sectorBadge = Text(sectorCaption)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NativeDesign.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cvResults.job.sector.\(job.id)")

                NativeDiscoveryListingRow(job: job, restored: false, savePosition: savePositions[job.id],
                                          cvMatch: result.basis, cvCity: result.inCVCity ? search.cvCity : nil,
                                          cvMatchAccessibilityValue: showMatchCaption ? nil : matchLabel,
                                          openDetail: selection.hideSaved ? { openedResultID = result.id } : nil,
                                          onSaved: { message in
                                              guard selection.hideSaved else { return }
                                              hiddenSaveMessage = message
                                              UIAccessibility.post(notification: .announcement, argument: l10n.message(message))
                                          }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.title)
                            .font(.headline)
                            .foregroundStyle(NativeDesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cvResults.job.title.\(job.id)")
                        if !job.company.isEmpty {
                            Text(job.company)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(NativeDesign.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("cvResults.job.employer.\(job.id)")
                        }
                        if !job.location.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Image(systemName: "mappin")
                                    .font(.caption)
                                    .foregroundStyle(NativeDesign.muted)
                                    .accessibilityHidden(true)
                                Text(job.location)
                                    .font(.subheadline)
                                    .foregroundStyle(NativeDesign.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("cvResults.job.city.\(job.id)")
                            }
                        }
                        if job.remote == true {
                            Label(l10n("Remote wording found"), systemImage: "globe")
                                .font(.caption)
                                .foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("cvResults.job.remote.\(job.id)")
                        }
                        if showMatchCaption {
                            Text(matchCaption)
                                .accessibilityLabel(matchLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NativeDesign.accent)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("cvResults.job.match.\(job.id)")
                        }
                        let age = Text(postingAge)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(NativeDesign.muted)
                            .accessibilityIdentifier("cvResults.job.postingAge.\(job.id)")
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .center, spacing: 6) {
                                age
                                Circle()
                                    .fill(NativeDesign.muted)
                                    .frame(width: 2, height: 2)
                                    .accessibilityHidden(true)
                                sectorBadge
                            }
                            .fixedSize()
                            VStack(alignment: .leading, spacing: 5) {
                                age
                                sectorBadge
                            }
                        }
                        if job.publishedEmploymentType != nil || job.publishedExperience != nil || job.publishedSeniority != nil {
                            NativePublishedJobTerms(job: job)
                        }
                        if job.stale {
                            Text(l10n("Earlier result · confirm the posting is still open"))
                                .font(.caption)
                                .foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("cvResults.job.freshness.\(job.id)")
                        }
                        if let program = result.program {
                            Text(l10n(program.rawValue))
                                .font(.caption)
                                .foregroundStyle(NativeDesign.muted)
                        }
                        if let pay = l10n.publishedPay(job.publishedPay) {
                            Label(pay, systemImage: "banknote")
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("cvResults.pay.\(job.id)")
                        }
                    }
                }
                // Use the job's actual row width, including the landscape safe-area insets.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    guard navigation.cvSearchAdSession === session, navigation.cvJobSearch === search else { return }
                    adWidth = width - 2 * NativeSearchInlineAdCard.horizontalPadding
                }
                .background {
                    // Prefetch is not a view. Suppress a late insertion only when a
                    // reader can see the insertion point, including after a filter change.
                    if result.id == adAfter {
                        let bottom = listVisibleBottom
                        Color.clear.onGeometryChange(for: Bool.self) { proxy in
                            let frame = proxy.frame(in: .global)
                            return frame.height > 0 && frame.width > 0 &&
                                SearchInlineAdPlacement.reachedSlot(rowBottom: frame.maxY, visibleBottom: bottom)
                        } action: { reached in
                            guard reached, navigation.cvSearchAdSession === session, navigation.cvJobSearch === search else { return }
                            session.passedUnfilledPlacement()
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 5, leading: dynamicTypeSize.isAccessibilitySize ? 4 : 16,
                                          bottom: 5, trailing: dynamicTypeSize.isAccessibilitySize ? 4 : 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if result.id == adAfter, let slot = adSlot, slot.session === session,
                   navigation.cvSearchAdSession === session, session.token == slot.token,
                   let unit = candidate(for: session), SearchInlineAdPlacement.fits(creativeWidth: unit.width, available: adWidth) {
                    NativeSearchInlineAdCard(candidate: unit, onImpression: impressionHandler(session, slot.token))
                    .listRowInsets(EdgeInsets(top: 8, leading: adInset, bottom: 8, trailing: adInset))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        } header: {
            if !dynamicTypeSize.isAccessibilitySize { headingWithCount }
        }
    }
}

private struct NativePublishedJobTerms: View {
    enum Presentation: Equatable { case result, manualResult, detail }

    let job: DiscoveryJob
    var presentation: Presentation = .result
    @NativeLocalization private var l10n
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var employment: String? {
        guard let type = job.publishedEmploymentType,
              ["Full-time", "Part-time", "Contract", "Temporary", "Seasonal", "Internship", "Permanent"].contains(type) else { return nil }
        return l10n(type)
    }

    private var experience: String? {
        guard let fact = job.publishedExperience, let duration = l10n.publishedExperience(fact) else { return nil }
        switch fact.kind {
        case "required": return l10n.format("Required experience: {0}", [duration])
        case "preferred": return l10n.format("Preferred experience: {0}", [duration])
        case "minimum": return l10n.format("Minimum experience: {0}", [duration])
        default: return nil
        }
    }

    private var seniority: String? {
        guard experience == nil, let level = job.publishedSeniority,
              ["Entry level", "Associate level", "Mid to senior", "Director level", "Executive level", "Internship"].contains(level) else { return nil }
        return l10n.format("Experience level: {0}", [l10n(level)])
    }

    private var accessibilityPrefix: String {
        switch presentation {
        case .result: "cvResults.job"
        case .manualResult: "discovery.job"
        case .detail: "discovery.detail"
        }
    }

    @ViewBuilder private var terms: some View {
        if let employment {
            Text(verbatim: employment).accessibilityIdentifier(accessibilityPrefix + ".employment." + job.id)
        }
        if let experience {
            Text(verbatim: experience).accessibilityIdentifier(accessibilityPrefix + ".experience." + job.id)
        }
        if let seniority {
            Text(verbatim: seniority).accessibilityIdentifier(accessibilityPrefix + ".seniority." + job.id)
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 4) { terms }.fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        Group {
            if employment != nil || experience != nil || seniority != nil {
                if presentation == .detail || dynamicTypeSize.isAccessibilitySize {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { terms }.fixedSize()
                        stacked
                    }
                }
            }
        }
        .font(presentation == .detail ? .body : .caption)
        .foregroundStyle(presentation == .detail ? NativeDesign.text : NativeDesign.muted)
    }
}

// Count displayed jobs across sections, excluding ads and rows removed by filters.
private struct QuickSavePosition {
    let number: Int
    let total: Int

    static func details(for job: DiscoveryJob) -> [String] {
        [job.title, job.location].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func duplicates(in jobs: [DiscoveryJob]) -> [String: Self] {
        let groups = Dictionary(grouping: jobs.indices) { index in
            details(for: jobs[index]).joined(separator: " · ").lowercased()
        }
        var positions: [String: Self] = [:]
        for group in groups.values where group.count > 1 {
            for index in group {
                positions[jobs[index].id] = Self(number: index + 1, total: jobs.count)
            }
        }
        return positions
    }
}

private struct NativeDiscoveryListingRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @NativeLocalization private var l10n
    @EnvironmentObject private var applications: NativeApplicationsStore
    @State private var feedback: String?
    let job: DiscoveryJob
    let restored: Bool
    let savePosition: QuickSavePosition?
    var cvMatch: CVJobSearch.MatchBasis? = nil
    var cvCity: String? = nil
    var cvMatchAccessibilityValue: String? = nil
    var openDetail: (() -> Void)? = nil
    var onSaved: ((String) -> Void)? = nil
    @ViewBuilder let content: () -> Content

    private func quickSaveLabel(_ action: String) -> String {
        let arabic = l10n.locale.language.languageCode?.identifier == "ar"
        var parts = [action] + QuickSavePosition.details(for: job).map {
            arabic ? "\u{2068}" + $0 + "\u{2069}" : $0
        }
        if let savePosition {
            let counts = [savePosition.number, savePosition.total].map {
                CurrentSearchApplicationPolicy.countText($0, locale: l10n.locale)
            }
            parts.append(l10n.format("{0} of {1}", counts))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let bookmark = applications.savedBookmark(for: job.url)
        let saved = bookmark != nil
        let needsEmployer = bookmark.map(NativeApplicationsStore.needsEmployerBeforeReview) == true
        let saveAction = saved ? l10n.contextualLabel("Saved status") : l10n("Save")
        let saveLabel = quickSaveLabel(saveAction)
        let saveValue = saved ? l10n(needsEmployer ? "Saved on this phone only. Employer not shown here. Check the original posting before applying." : "Saved for application review") : ""
        let largeText = dynamicTypeSize.isAccessibilitySize
        let rowLayout = largeText ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                  : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        VStack(alignment: .leading, spacing: 8) {
            rowLayout {
                let label = content()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                let jobLink = Group {
                    if let openDetail {
                        Button(action: openDetail) { label }
                    } else {
                        NavigationLink { NativeDiscoveryJobDetail(job: job, restored: restored, cvMatch: cvMatch, cvCity: cvCity) } label: { label }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("discovery.job.\(job.id)")
                .accessibilityHint(cvMatch != nil && job.provider == "headcount" && job.company.isEmpty
                                   ? l10n("Employer shown on original posting") : "")
                if #available(iOS 18.0, *) {
                    jobLink.accessibilityValue(cvMatchAccessibilityValue ?? "", isEnabled: cvMatchAccessibilityValue != nil)
                } else if let cvMatchAccessibilityValue {
                    jobLink.accessibilityValue(cvMatchAccessibilityValue)
                } else {
                    jobLink
                }
                Button {
                    feedback = nil
                    let scope = applications.workspaceScope
                    Task {
                        let persisted = await applications.saveDiscoveredOpportunity(job)
                        guard applications.workspaceScope == scope else { return }
                        if persisted, let message = applications.message { onSaved?(message) }
                        if !persisted || (applications.connected &&
                            applications.savedBookmark(for: job.url)?["localOnly"]?.bool == true) {
                            feedback = applications.message
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: saved ? "bookmark.fill" : "bookmark")
                            .font(.caption.weight(.semibold))
                        Text(saveAction)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 8)
                    .frame(minWidth: 64, minHeight: 44)
                    .foregroundStyle(NativeDesign.accent)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(saved || applications.busy)
                .accessibilityLabel(saveLabel)
                .accessibilityInputLabels([Text(verbatim: saveLabel), Text(verbatim: saveAction)])
                .accessibilityValue(saveValue)
                .accessibilityAddTraits(saved ? .isSelected : [])
                .accessibilityIdentifier("discovery.quickSave.\(job.id)")
            }
            if let feedback {
                Text(l10n.message(feedback))
                    .font(.footnote)
                    .foregroundStyle(saved ? NativeDesign.muted : NativeDesign.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("discovery.quickSaveFeedback.\(job.id)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeDesign.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(NativeDesign.border, lineWidth: 0.5))
        .listRowInsets(EdgeInsets(top: 5, leading: largeText ? 4 : 16,
                                  bottom: 5, trailing: largeText ? 4 : 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .onChange(of: applications.workspaceScope) { _ in feedback = nil }
    }
}

struct NativeDiscoveryScreen: View {
    let navigationID: UUID
    // Public employer-board display remains closed until each source's rights are cleared.
    private var employerBoardSearchUnavailable: Bool { CareerDiscoveryStore.publicEmployerBoardSearchUnavailable }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.careerToolOptions) private var tools
    @NativeLocalization private var l10n
    @EnvironmentObject private var discovery: CareerDiscoveryStore
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @ObservedObject private var searchAlerts = CareerSearchAlerts.shared
    @EnvironmentObject private var searchAds: SearchAdMobProvider
    @Environment(\.searchAdCandidate) private var searchAdCandidate
    @State private var choosingBoards = false
    @State private var profileRolesExpanded = false
    @State private var searchClock = Date()
    @State private var showingCurrentSearchApply = false
    @State private var openedChatResult: DiscoveryJob?
    @State private var coverageExpanded = false
    @State private var openedCoverageToken: String?
    @State private var searchPrivacyExpanded = false
    @State private var manualAlertStatus: (watchID: UUID, checkedAt: Date, copy: String)?
    @State private var searchAdReservation: UUID?
    @State private var presentedSearchAd: SearchAdCandidate?
    @State private var searchAdImpressed = false
    @State private var searchAdRowWidth: CGFloat = 0
    private enum SearchField: Hashable { case keywords, location }
    @FocusState private var focusedField: SearchField?
    var body: some View {
      ScrollViewReader { scroll in
        NativeList {
            if !employerBoardSearchUnavailable,
               let opened = searchAlerts.openedAlert,
               let openedWatch = searchAlerts.watch(forNotification: opened.id) {
                Section {
                    if let roles = opened.roles {
                        Text(l10n("These roles matched when this alert was sent. The employer may have changed or closed a posting."))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ForEach(roles, id: \.id) { role in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(role.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.alert.role.\(role.id)")
                                Text(role.company).font(.subheadline).foregroundStyle(.secondary)
                                if let job = discovery.jobs.first(where: { $0.id == role.id }),
                                   !discovery.restoredResults,
                                   discovery.lastQuery == openedWatch.query,
                                   discovery.query == openedWatch.query {
                                    NavigationLink {
                                        NativeDiscoveryJobDetail(job: job, restored: false)
                                    } label: {
                                        Label(l10n("Opportunity details"), systemImage: "doc.text.magnifyingglass")
                                            .frame(minHeight: 44, alignment: .leading)
                                    }
                                    .accessibilityIdentifier("discovery.alert.detail.\(role.id)")
                                }
                                if let raw = role.url, let url = DiscoveryPolicy.supportedBoardURL(raw) {
                                    Link(l10n("Check original employer posting"), destination: url)
                                        .font(.subheadline).frame(minHeight: 44, alignment: .leading)
                                        .accessibilityIdentifier("discovery.alert.originalLink.\(role.id)")
                                }
                            }
                            .padding(.vertical, 5)
                        }
                    } else {
                        Text(l10n("This older alert’s original roles are no longer saved. Review the watched search’s current results."))
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.alert.rolesUnavailable")
                    }
                } header: {
                    Text(l10n("Roles from this alert"))
                }
                .id("discovery.alert.original")
            }
            if employerBoardSearchUnavailable {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        Button { navigation.requestCVAction() } label: {
                            NativeCVActionLabel(title: l10n("Find jobs from my CV"), icon: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("discovery.addCV")
                        Text(l10n("PDF, DOCX, image or text. Your iPhone fills in details it finds and searches Saudi jobs. Only job titles and related or translated terms go to Headcount Labs."))
                            .font(.footnote)
                            .foregroundStyle(NativeDesign.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.cvFirstUse")
                        Label(l10n("Company site search is unavailable while display rights are reviewed."), systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(NativeDesign.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.sourceScope")
                        Button { navigation.openSaved() } label: {
                            Label(l10n("Open Saved"), systemImage: "bookmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .foregroundStyle(NativeDesign.accent)
                        if let notice = discovery.storageNotice {
                            Text(l10n(notice)).font(.footnote).foregroundStyle(NativeDesign.muted)
                                .accessibilityIdentifier("discovery.storageNotice")
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.surface, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(NativeDesign.border, lineWidth: 0.5))
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
            Section {
                if discovery.page == nil && discovery.query.keywords.isEmpty && discovery.query.location.isEmpty && applications.profile.hasContent {
                    Text(l10n("Your saved profile and CV do not start a search. Choose how to search below."))
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.profileSearchExplanation")
                }
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "magnifyingglass").foregroundStyle(NativeDesign.muted).accessibilityHidden(true)
                    }
                    TextField(l10n("Job title or keyword"), text: $discovery.query.keywords,
                              prompt: Text(l10n(dynamicTypeSize.isAccessibilitySize ? "Jobs" : "Job title or keyword"))
                                  .foregroundColor(NativeDesign.muted),
                              axis: dynamicTypeSize.isAccessibilitySize ? .vertical : .horizontal)
                        .lineLimit(1...4)
                        .focused($focusedField, equals: .keywords).submitLabel(.search).onSubmit { beginSearch() }
                        .onChange(of: discovery.query.keywords) { [previous = discovery.query.keywords] value in
                            handleWrappedKeywordEdit(value, previous: previous)
                        }
                        .accessibilityLabel(l10n("Job title or keyword"))
                        .accessibilityIdentifier("discovery.keywords")
                }
                .id("discovery.searchForm")
                if !profileRoleShortcuts.isEmpty && profileRoleShortcuts != [discovery.query.keywords] {
                    Button { focusedField = nil; profileRolesExpanded.toggle() } label: {
                        Label(l10n("Choose a job title from your saved profile"), systemImage: profileRolesExpanded ? "chevron.up" : "chevron.down")
                            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                    }.accessibilityIdentifier("discovery.profileRoles")
                        .accessibilityValue(l10n(profileRolesExpanded ? "Expanded" : "Collapsed"))
                    if profileRolesExpanded {
                        ForEach(Array(profileRoleShortcuts.enumerated()), id: \.offset) { index, role in
                            Button(role) { discovery.query.keywords = role; focusedField = nil }
                                .frame(minHeight: 44).accessibilityIdentifier("discovery.profileRole.\(index)")
                        }
                        Text(l10n("This fills the job title only. Choose Search jobs to run the search."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "location").foregroundStyle(NativeDesign.muted).accessibilityHidden(true)
                    }
                    TextField(l10n("Location text (optional)"), text: $discovery.query.location,
                              prompt: Text(l10n(dynamicTypeSize.isAccessibilitySize ? "Location" : "Location text (optional)"))
                                  .foregroundColor(NativeDesign.muted))
                        .focused($focusedField, equals: .location).submitLabel(.search).onSubmit { beginSearch() }
                        .accessibilityLabel(l10n("Location text (optional)"))
                        .accessibilityIdentifier("discovery.location")
                }
                if discovery.query.location.isEmpty, let city = applications.profile.searchCity {
                    let saudiChoice = discovery.savedSaudiCitySearchChoice(city: city, country: applications.profile.country)
                    Button {
                        focusedField = nil
                        if saudiChoice != nil {
                            Task { await discovery.searchSavedSaudiCity(city: city, country: applications.profile.country) }
                        } else {
                            discovery.query.location = city
                        }
                    } label: {
                        Label(l10n.format(saudiChoice == nil ? "Use saved city: {0}"
                            : "Search listed Saudi employer boards in {0}", [city]),
                            systemImage: saudiChoice == nil ? "location.circle" : "magnifyingglass")
                            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("discovery.profileCity")
                }
                Toggle(l10n(dynamicTypeSize.isAccessibilitySize ? "Remote" : "Remote roles only"), isOn: $discovery.query.remoteOnly)
                    .accessibilityLabel(l10n("Remote roles only"))
                    .accessibilityIdentifier("discovery.remote")
                if !discovery.query.keywords.isEmpty || !discovery.query.location.isEmpty || discovery.query.remoteOnly {
                    Button {
                        clearResultCriteria()
                    } label: {
                        Label(l10n("Clear title, location and remote filter"), systemImage: "xmark.circle")
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                    .disabled(discovery.isSearching)
                    .accessibilityIdentifier("discovery.clearCriteria")
                }
                if discovery.isSearching {
                    ProgressView(l10n("Checking your employer boards…"))
                    Button(l10n("Cancel search"), role: .cancel) { discovery.cancelSearch() }
                        .accessibilityIdentifier("discovery.cancel")
                } else {
                    Button(action: beginSearch) {
                        Label(searchTitle, systemImage: "magnifyingglass")
                            .font(.headline)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .foregroundStyle(NativeDesign.actionText)
                            .background(NativeDesign.actionFill, in: RoundedRectangle(cornerRadius: 13))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(waitingForRetry || employerBoardSearchUnavailable)
                    .opacity(waitingForRetry || employerBoardSearchUnavailable ? 0.65 : 1)
                    .accessibilityLabel(l10n("Search jobs"))
                    .accessibilityIdentifier("discovery.search")
                    if waitingForRetry, let retry = discovery.retryAfter {
                        Text(l10n.format("Try again after {0}.", [String(describing: l10n.time(retry))]))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.retryDeadline")
                    }
                    if let page = discovery.page, !discovery.restoredResults, !discovery.criteriaChanged, discovery.error == nil {
                        let complete = page.status == "complete"
                        let title = complete
                            ? (discovery.jobs.isEmpty ? l10n("No matches · View search options")
                               : l10n.format("View results · {0}", [resultCount]))
                            : l10n("View employer board status")
                        Button {
                            focusedField = nil
                            if complete {
                                if showsResultFilters && !discovery.jobs.isEmpty {
                                    scroll.scrollTo("discovery.resultFilters", anchor: .top)
                                } else {
                                    openSearchResults(in: scroll)
                                }
                            } else {
                                coverageExpanded = true
                                scroll.scrollTo("discovery.coverageStart", anchor: .top)
                            }
                        } label: {
                            Label(title, systemImage: "arrow.down").frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("discovery.searchOutcome")
                    }
                }
                Button { focusedField = nil; choosingBoards = true } label: {
                    Label(l10n(boardLabel), systemImage: "building.2")
                }.accessibilityIdentifier("discovery.chooseBoards")
            }
            Section {
                if let url = MobileApplicationPolicy.linkedInJobSearchURL(keywords: discovery.query.keywords, location: discovery.query.location) {
                    Link(destination: url) { Label(l10n("Search LinkedIn"), systemImage: "arrow.up.right.square") }
                        .accessibilityIdentifier("discovery.linkedin")
                } else {
                    Text(l10n("Shorten your search to 120 characters and location to 100 characters to open LinkedIn."))
                        .font(.footnote).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.linkedinIssue")
                }
            }
            Section {
                Text(l10n("This search sends the remote filter, location, words, and chosen boards. The LinkedIn link contains only the keyword and location."))
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("discovery.searchLeavesPhone")
                DisclosureGroup(isExpanded: $searchPrivacyExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n("Search sends the remote filter, location, these words, and the chosen boards to the public discovery service. No account, application profile or CV is sent. Remote wording does not establish where you can legally work."))
                        Text(l10n("Search LinkedIn opens its public job search with only the keyword and location text you entered. No application profile, CV or Career Finder connection token is included in that link. Applications completed on LinkedIn remain manual records in Career Finder unless a supported employer provider independently returns a receipt."))
                        Text(l10n("Optional LinkedIn sign-in is separate from this search."))
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("discovery.searchPrivacy.body")
                } label: {
                    Text(l10n("Search privacy and data use"))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("discovery.searchPrivacy")
                .accessibilityValue(l10n(searchPrivacyExpanded ? "Expanded" : "Collapsed"))
            }
            if let error = discovery.error {
                Section {
                    Label(l10n.message(error), systemImage: "exclamationmark.circle")
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .ignore).accessibilityLabel(l10n.message(error))
                        .accessibilityAddTraits(.isStaticText).accessibilityIdentifier("discovery.error")
                    Button(l10n("Search again"), action: beginSearch)
                        .frame(minHeight: 44)
                        .disabled(waitingForRetry)
                        .accessibilityIdentifier("discovery.retrySearch")
                    if discovery.catalog == nil && !discovery.loadingCatalog && discovery.catalogError == nil {
                        Button(l10n("Retry employer directory")) { Task { await discovery.loadCatalog() } }
                    }
                    if discovery.canRetrySubmittedSearch {
                        Button(l10n("Retry this search")) { Task { await discovery.retrySubmittedSearch() } }
                            .frame(minHeight: 44)
                            .disabled(waitingForRetry)
                            .accessibilityIdentifier("discovery.retry")
                    }
                    if discovery.page == nil {
                        ForEach(discovery.recoveryBoardFallbacks) { identity in
                            boardFallback(identity, label: DiscoveryPresentation.directBoardLinkLabel(
                                employer: discovery.recoveryBoardEmployerName(identity), identity: identity) { l10n.format($0, $1) })
                        }
                    }
                }
            }
            if let issue = discovery.catalogError {
                Section {
                    Label(l10n(issue), systemImage: "exclamationmark.circle")
                        .font(.subheadline).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.catalogError")
                    Button(l10n("Retry employer directory")) { Task { await discovery.loadCatalog() } }
                        .frame(minHeight: 44)
                        .disabled(discovery.loadingCatalog)
                        .accessibilityIdentifier("discovery.retryCatalog")
                }
            }
            if let notice = discovery.storageNotice {
                Section {
                    Label(l10n(notice), systemImage: "exclamationmark.triangle")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.storageNotice")
                    if !discovery.hasHiddenLegacySearch {
                        Button(l10n(discovery.savedSearchRestoreBlocked ? "Retry previous search" : "Retry saving search"),
                               action: discovery.retrySavedSearch)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("discovery.retrySavedSearch")
                    }
                }
            }
            if let page = discovery.page {
                Section {
                    if discovery.restoredResults || discovery.criteriaChanged {
                        Label(l10n(discovery.criteriaChanged ? "Previous search — update the search to use your current fields." : "Previous results — search again to check availability."), systemImage: "clock.arrow.circlepath")
                            .font(.footnote).foregroundStyle(Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.previousSearchScope")
                    }
                    if let criteria = discovery.lastQuery {
                        Text(nativeDiscoverySummary(criteria, appCopy: { l10n($0) }))
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.summary")
                    }
                    if discovery.hasSearchComparison {
                        let compactZero = discovery.showsCompactZeroNewComparison
                        VStack(alignment: .leading, spacing: 8) {
                            if !compactZero { Text(l10n("New since my last search")).font(.headline) }
                            Text(l10n.format(discovery.newJobCount == 1 ? "{0} role new to this search" : "{0} roles new to this search", [String(discovery.newJobCount)]))
                                .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("discovery.newCount")
                            if !compactZero {
                                Text(l10n("First seen in this search, based on history saved on this phone."))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button { discovery.showNewOnly.toggle() } label: {
                                    HStack {
                                        Text(l10n("New only"))
                                        Spacer(minLength: 8)
                                        Image(systemName: discovery.showNewOnly ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(NativeDesign.accent)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(l10n("New only"))
                                .accessibilityValue(l10n(discovery.showNewOnly ? "Selected" : "Not selected"))
                                .accessibilityAddTraits(discovery.showNewOnly ? .isSelected : [])
                                .accessibilityIdentifier("discovery.newOnly")
                                if discovery.searchNewResult?.coverageLimited == true {
                                    Text(l10n("This count covers the boards we could compare. Other results may need a complete check first."))
                                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    if discovery.searchNewResult?.baselineReset == true {
                        Text(l10n("Older search history reached this phone’s limit. A fresh baseline is kept without marking old openings as new."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if discovery.error == nil && discovery.canRetrySubmittedSearch && DiscoveryPresentation.offersSubmittedRetry(status: page.status) {
                        Button(l10n("Retry this search")) { Task { await discovery.retrySubmittedSearch() } }
                            .frame(minHeight: 44)
                            .disabled(waitingForRetry)
                            .accessibilityIdentifier("discovery.retry")
                    }
                    DisclosureGroup(isExpanded: $coverageExpanded) {
                        ForEach(page.sources) { source in
                            VStack(alignment: .leading, spacing: 5) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(source.name, systemImage: source.status == "unavailable" ? "exclamationmark.circle" : source.status == "stale" ? "clock" : "building.2")
                                        .font(.subheadline.weight(.semibold))
                                    Text(sourceLine(source)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    if let message = source.error?.message { Text(l10n(message)).font(.caption).fixedSize(horizontal: false, vertical: true) }
                                }.accessibilityElement(children: .combine)
                                if let identity = DiscoveryPolicy.canonicalBoard(source.boardUrl) {
                                    boardFallback(identity, label: DiscoveryPresentation.directBoardLinkLabel(employer: source.name, identity: identity) { l10n.format($0, $1) })
                                }
                            }.padding(.vertical, 4)
                        }
                        Text(l10n(page.notice)).font(.footnote).foregroundStyle(.secondary)
                    } label: {
                        Text(l10n("Employer coverage and freshness"))
                    }
                    .id("discovery.coverageStart")
                } header: {
                    Text(discovery.showNewOnly ? l10n.format("{0} of {1} shown", [String(discovery.visibleJobs.count), String(discovery.jobs.count)])
                         : l10n.format("Opportunities to review · {0}", [resultCount]))
                }
            }
            Section {
                if showsResultFilters {
                    resultFilters
                        .id("discovery.resultFilters")
                }
                if discovery.jobs.isEmpty {
                    emptyState.id("discovery.resultsStart")
                    if let choice = discovery.suggestedSaudiEmployerChoice {
                        let arabic = l10n.locale.language.languageCode?.identifier == "ar"
                        let boardURLs = choice.sourceIDs.map { id in discovery.catalog?.sources.first { $0.id == id }?.boardUrl ?? "" }
                        let names = DiscoveryPresentation.compactEmployerSummary(
                            names: choice.names, boardURLs: boardURLs, separator: arabic ? "، " : ", ", isolate: arabic)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l10n("The suggested boards found no matches. This searches the listed employer boards while keeping your words, location and remote setting."))
                                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Text(names).font(.footnote).fixedSize(horizontal: false, vertical: true)
                            Button {
                                focusedField = nil
                                Task { await discovery.searchSuggestedSaudiEmployers() }
                            } label: {
                                Label(l10n("Search listed Saudi employer boards"), systemImage: "building.2")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("discovery.saudiBoardSuggestion")
                        }
                    }
                    if discovery.canBroadenWithoutRoleWords {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l10n("Clear only the job title or keywords; keep the same boards, location and remote setting."))
                                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button {
                                focusedField = nil
                                Task { await discovery.searchWithoutRoleWords() }
                            } label: {
                                Label(l10n("Search without job title or keywords"), systemImage: "magnifyingglass")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("discovery.broadenRoleWords")
                        }
                    }
                    if displayedEmptyStatus != nil && !discovery.isSearching {
                        Button(l10n("Choose employer boards")) { choosingBoards = true }
                            .accessibilityIdentifier("discovery.empty.chooseBoards")
                    }
                } else {
                    if (discovery.reviewMatchCount(at: discovery.searchRevision) ?? 0) > 0 {
                        Button(action: openCurrentSearchReview) {
                            Label(l10n(applications.submissionAvailable ? "Auto Apply to current results" : "Review current results"),
                                  systemImage: applications.submissionAvailable ? "paperplane" : "list.bullet.rectangle")
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.accessibilityIdentifier("discovery.currentSearchApply")
                    }
                    let showingEarlierResults = discovery.currentSearchQuery == nil
                    let visibleJobs = discovery.visibleJobs
                    let savePositions = QuickSavePosition.duplicates(in: visibleJobs)
                    let arabicResults = l10n.locale.language.languageCode?.identifier == "ar"
                    let boardCaptions = DiscoveryPresentation.ResultBoardCaptions(
                        companies: visibleJobs.map(\.company), urls: visibleJobs.map(\.url))
                    let adIndex = SearchInlineAdPlacement.insertionIndex(
                        visibleJobCount: visibleJobs.count, currentResults: canShowSearchAd)
                    let adSession = discovery.searchAdSessionID
                    if discovery.showNewOnly && visibleJobs.isEmpty {
                        Text(l10n("No openings are new in the results compared.")).fixedSize(horizontal: false, vertical: true)
                        Button(l10n("Show all results")) { discovery.showNewOnly = false }
                            .frame(minHeight: 44).accessibilityIdentifier("discovery.showAll")
                            .id("discovery.resultsStart")
                    }
                    ForEach(Array(visibleJobs.enumerated()), id: \.element.id) { index, job in
                        if index == adIndex, let token = searchAdReservation, let presentedSearchAd {
                            NativeSearchInlineAdCard(candidate: presentedSearchAd,
                                                     onImpression: { confirmSearchAdImpression(token, session: adSession) })
                        }
                        NativeDiscoveryListingRow(job: job, restored: showingEarlierResults, savePosition: savePositions[job.id]) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(job.title).font(.headline).foregroundStyle(NativeDesign.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(job.company).font(.subheadline).foregroundStyle(NativeDesign.muted)
                                if discovery.newJobIDs.contains(job.id) {
                                    Label(l10n("New to this search"), systemImage: "sparkle")
                                        .font(.caption.weight(.semibold)).foregroundStyle(NativeDesign.accent)
                                        .accessibilityIdentifier("discovery.new.\(job.id)")
                                }
                                if tools.employerLabels.wrappedValue, let employerType = DiscoveryPresentation.employerType(job) {
                                    Label(l10n(employerType.labelKey), systemImage: employerType.symbolName)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("discovery.employerType.\(job.id)")
                                }
                                if let board = boardCaptions.caption(at: index, isolate: arabicResults) {
                                    Text(board).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                let location = job.location.isEmpty ? l10n("Location not specified") : job.location
                                let displayLocation = arabicResults ? "\u{2068}" + location + "\u{2069}" : location
                                let date = DiscoveryPresentation.employerDate(job)
                                Text(displayLocation + (date.map { " · " + l10n($0.published ? "Posted" : "Employer updated") + " " + l10n.postingAge($0.date) } ?? ""))
                                    .font(.caption).foregroundStyle(NativeDesign.muted).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.job.metadata.\(job.id)")
                                NativePublishedJobTerms(job: job, presentation: .manualResult)
                                if job.remote == true { Label(l10n("Remote wording found"), systemImage: "globe").font(.caption) }
                                if job.stale || showingEarlierResults { Label(l10n("Previous result · check employer"), systemImage: "clock").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .background {
                            if index == 0 {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: SearchAdRowWidthPreferenceKey.self,
                                                           value: geometry.size.width)
                                }
                            }
                        }
                        .id("discovery.result." + job.id)
                    }
                    if discovery.canLoadMore {
                        Button(l10n("Load more results")) { Task { await discovery.search(more: true) } }
                            .frame(minHeight: 44)
                            .disabled(waitingForRetry)
                            .accessibilityIdentifier("discovery.loadMore")
                    }
                }
            }
            }
            if discovery.page != nil || searchAlerts.watch != nil || searchAlerts.storageProblem || searchAlerts.statusKey != nil {
                Section {
                    ForEach(searchAlerts.watches) { watch in
                        watchedSearchRows(watch)
                    }
                    if !employerBoardSearchUnavailable,
                       let query = discovery.watchableQuery, let sources = discovery.lastSearchSources,
                       currentWatchID == nil, !searchAlerts.storageProblem {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(nativeDiscoveryFilterSummary(query, appCopy: { l10n($0) }))
                            Text(searchAlertEmployerNames(sources))
                        }
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("discovery.alerts.searchPreview")
                        if searchAlerts.canAddWatch {
                            let adding = !searchAlerts.watches.isEmpty
                            let action = adding ? "Watch this search too" : "Notify me about new matches"
                            let title = dynamicTypeSize.isAccessibilitySize && !adding ? "Enable alerts" : action
                            Button {
                                Task { await searchAlerts.startWatching(discovery) }
                            } label: {
                                Label(l10n(title), systemImage: "bell.badge").frame(minHeight: 44)
                            }
                            .disabled(searchAlerts.busy)
                            .accessibilityLabel(l10n(action))
                            .accessibilityIdentifier(adding ? "discovery.alerts.add" : "discovery.alerts.enable")
                        } else {
                            Text(l10n("Stop watching one search to add another."))
                                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else if !employerBoardSearchUnavailable && searchAlerts.watch == nil && !searchAlerts.storageProblem {
                        Text(l10n("Complete a successful search before turning on job alerts."))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if searchAlerts.busy {
                        ProgressView(l10n("Checking watched search for new matches…"))
                    }
                    let hasCurrentManualStatus = searchAlerts.watch.map { manualAlertCopy(for: $0) != nil } ?? false
                    if searchAlerts.watches.count == 1, !hasCurrentManualStatus, let count = searchAlerts.newCount, count > 0 {
                        Text(alertMatchText(count))
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.alerts.newCount")
                    }
                    if let status = searchAlerts.statusKey,
                       !hasCurrentManualStatus || status != "No new matches in the latest complete check." {
                        Text(l10n(status)).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.alerts.status")
                    }
                    if searchAlerts.storageProblem {
                        Button(l10n("Clear unreadable alerts"), role: .destructive) {
                            Task { await searchAlerts.stopWatching() }
                        }.accessibilityIdentifier("discovery.alerts.clear")
                    }
                    if searchAlerts.permission == .denied {
                        Text(l10n("Notifications are off in iPhone Settings. Scheduled alerts are paused."))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button(l10n("Open iPhone Settings")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.accessibilityIdentifier("discovery.alerts.settings")
                    }
                } header: {
                    Text(l10n("New job alerts"))
                } footer: {
                    if !employerBoardSearchUnavailable {
                        Text(l10n("Checks are eligible about every six hours. iPhone may refresh in the background, or the app checks when you reopen it. Timing is not guaranteed. Only your search words and selected public boards are sent."))
                    }
                }.id("discovery.alerts.section")
            }
        }
        .listStyle(.insetGrouped).scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { searchKeyboardActions }
        .navigationTitle(searchTitle).navigationBarTitleDisplayMode(.inline)
        .task { if !employerBoardSearchUnavailable { await discovery.loadCatalog() } }
        .task(id: navigation.selectedTab == 1 ? navigation.searchRevealRequest : nil) {
            await Task.yield()
            guard !Task.isCancelled, navigation.selectedTab == 1, let request = navigation.searchRevealRequest,
                  request.id == navigationID else { return }
            switch request.destination {
            case .results(let revision):
                if revision == discovery.searchRevision, !discovery.criteriaChanged {
                    openSearchResults(in: scroll)
                }
            case .firstJob(let id):
                openSearchResults(in: scroll)
                if discovery.currentSearchQuery != nil,
                   let job = discovery.visibleJobs.first, job.id == id, !job.stale {
                    openedChatResult = job
                }
            case .applicationReview(let revision):
                if (discovery.reviewMatchCount(at: revision) ?? 0) > 0 { openCurrentSearchReview() }
            case .jobAlerts(let revision):
                if discovery.canOpenSearchAlerts(at: revision) { openJobAlerts(in: scroll) }
            case .savedJobAlerts(let id):
                if let watch = searchAlerts.watch(id: id), watch.scope == discovery.currentScope {
                    openJobAlerts(in: scroll)
                }
            }
            navigation.searchRevealRequest = nil
        }
        .sheet(isPresented: $choosingBoards) { NativeDiscoveryBoards() }
        .navigationDestination(isPresented: $showingCurrentSearchApply) {
            NativeCurrentSearchApply(discovery: discovery, applications: applications)
        }
        .navigationDestination(isPresented: Binding(get: { openedChatResult != nil }, set: { if !$0 { openedChatResult = nil } })) {
            if let job = openedChatResult { NativeDiscoveryJobDetail(job: job, restored: false) }
        }
        .toolbar {
            if discovery.page != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        focusedField = nil
                        scroll.scrollTo("discovery.searchForm", anchor: .top)
                    } label: {
                        Label(l10n("Edit search filters"), systemImage: "slider.horizontal.3")
                            .labelStyle(.iconOnly)
                    }.accessibilityIdentifier("discovery.editFilters")
                }
            }
            if discovery.page != nil || searchAlerts.watch != nil || searchAlerts.storageProblem || searchAlerts.statusKey != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        openJobAlerts(in: scroll)
                    } label: {
                        Label(l10n("New job alerts"), systemImage: "bell.badge")
                    }.accessibilityIdentifier("discovery.alerts.shortcut")
                }
            }
        }
        .onChange(of: discovery.error) { _ in updateSearchAd() }
        .onChange(of: navigation.siriResultsScrollRequest) { request in
            guard request != nil else { return }
            let firstJob = discovery.visibleJobs.first.map { "discovery.result." + $0.id }
            scroll.scrollTo(firstJob ?? "discovery.resultsStart", anchor: .top)
        }
        .onAppear {
            openPartialCoverage()
            updateSearchAd()
        }
        .onDisappear {
            // Returning from a job should keep the banner that already counted for these results.
            if !searchAdImpressed { releaseSearchAd() }
        }
        .onChange(of: discovery.searchSessionID) { _ in
            releaseSearchAd()
            updateSearchAd()
        }
        .onChange(of: discovery.visibleJobs.count) { _ in updateSearchAd() }
        .onChange(of: discovery.isSearching) { _ in updateSearchAd() }
        .onChange(of: discovery.restoredResults) { _ in updateSearchAd() }
        .onChange(of: discovery.criteriaChanged) { _ in updateSearchAd() }
        .onChange(of: searchAdCandidate != nil) { _ in updateSearchAd() }
        .onChange(of: searchAds.candidate != nil) { _ in updateSearchAd() }
        .onChange(of: searchAds.canRequest) { _ in updateSearchAd() }
        .onPreferenceChange(SearchAdRowWidthPreferenceKey.self) { width in
            guard width.isFinite, width > 0, abs(width - searchAdRowWidth) > 1 else { return }
            searchAdRowWidth = width
            updateSearchAd()
        }
        .onChange(of: coverageOpenToken) { _ in openPartialCoverage() }
        .task(id: discovery.retryAfter) {
            searchClock = Date()
            guard let retry = discovery.retryAfter else { return }
            while !Task.isCancelled {
                let remaining = retry.timeIntervalSince(searchClock)
                guard remaining > 0 else { return }
                // Bound each sleep, not the service's deadline. A long valid wait
                // must never overflow UInt64 or enable retry before it expires.
                let seconds = min(remaining, 60)
                do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
                catch { return }
                guard !Task.isCancelled, discovery.retryAfter == retry else { return }
                searchClock = Date()
            }
        }
      }
    }
    private var searchTitle: String {
        l10n(dynamicTypeSize.isAccessibilitySize ? "Search" : "Search jobs")
    }
    @ViewBuilder private var searchKeyboardActions: some View {
        if focusedField != nil {
            HStack(spacing: 12) {
                Button(action: beginSearch) {
                    Text(searchTitle)
                        .foregroundStyle(NativeDesign.actionText)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(discovery.isSearching || waitingForRetry)
                .accessibilityLabel(l10n("Search jobs"))
                .accessibilityIdentifier("discovery.keyboardSearch")
                Spacer()
                Button { focusedField = nil } label: {
                    Label(l10n("Done typing"), systemImage: "keyboard.chevron.compact.down")
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                }.buttonStyle(.borderless)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }
    private func searchAlertEmployerNames(_ sources: [String]) -> String {
        let names = sources.map { id in
            let name = discovery.catalog?.sources.first { $0.id == id }?.name
                ?? discovery.page?.sources.first { $0.id == id }?.name
            return "\u{2068}" + (name ?? discovery.boardDisplay(id)) + "\u{2069}"
        }
        return names.formatted(.list(type: .and).locale(l10n.locale))
    }
    private var currentWatchID: UUID? {
        guard let query = discovery.watchableQuery, let sources = discovery.lastSearchSources else { return nil }
        return searchAlerts.watch(matching: query, sources: sources)?.id
    }

    @ViewBuilder
    private func watchedSearchRows(_ watch: SearchAlertWatch) -> some View {
        let summary = nativeDiscoveryFilterSummary(watch.query, appCopy: { l10n($0) })
        let multiple = searchAlerts.watches.count > 1
        let suffix = multiple ? "." + watch.id.uuidString : ""
        VStack(alignment: .leading, spacing: 4) {
            Label(l10n(currentWatchID == watch.id ? "Watching this search" : "Watching a previous search"), systemImage: "bell.badge")
                .font(.subheadline.weight(.semibold))
            Text(summary)
            Text(searchAlertEmployerNames(watch.sources))
        }
        .font(.footnote).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("discovery.alerts.watchedSummary" + suffix)
        if !employerBoardSearchUnavailable {
        Button(l10n(dynamicTypeSize.isAccessibilitySize ? "View search" : "View watched search")) {
            Task { await searchAlerts.openWatchedSearch(in: discovery, watchID: watch.id) }
        }
        .accessibilityLabel(l10n("View watched search"))
        .accessibilityHint(multiple ? summary : "")
        .accessibilityIdentifier("discovery.alerts.view" + suffix)
        Button(l10n("Check now")) {
            Task { await checkAlert(watch) }
        }
        .disabled(searchAlerts.busy || searchAlerts.storageProblem)
        .accessibilityHint(multiple ? summary : "")
        .accessibilityIdentifier("discovery.alerts.check" + suffix)
        if let copy = manualAlertCopy(for: watch) {
            Text(copy).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("discovery.alerts.manualStatus" + suffix)
        } else if multiple, let latest = watch.alertRecords?.last, latest.checkedAt == watch.lastCheckedAt {
            Text(alertMatchText(latest.roles.count)).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("discovery.alerts.newCount" + suffix)
        }
        }
        Button(l10n("Stop watching"), role: .destructive) {
            if manualAlertStatus?.watchID == watch.id { manualAlertStatus = nil }
            Task { await searchAlerts.stopWatching(id: watch.id) }
        }
        .disabled(searchAlerts.busy)
        .accessibilityHint(multiple ? summary : "")
        .accessibilityIdentifier("discovery.alerts.disable" + suffix)
    }

    private func manualAlertCopy(for watch: SearchAlertWatch) -> String? {
        guard let status = manualAlertStatus, status.watchID == watch.id, status.checkedAt == watch.lastCheckedAt else { return nil }
        return status.copy
    }

    private func alertMatchText(_ count: Int) -> String {
        if count == 0 { return l10n("No new matches in the latest complete check.") }
        if count == 1 { return l10n("One new match found in the latest complete check.") }
        return l10n.format("{0} new matches found in the latest complete check.", [count.formatted(.number.locale(l10n.locale))])
    }

    private func checkAlert(_ watch: SearchAlertWatch) async {
        manualAlertStatus = nil
        let result = await searchAlerts.checkNow(watchID: watch.id)
        guard let current = searchAlerts.watch(id: watch.id), !Task.isCancelled else { return }
        let copy: String
        switch result {
        case .complete(let count, _, _):
            copy = alertMatchText(count)
        case .incomplete:
            copy = CareerAutomationFailure.incompleteWatch.localizedMessage(locale: l10n.locale)
        case .rateLimited(let deadline):
            copy = CareerAutomationFailure.watchedSearchRateLimited(deadline).localizedMessage(locale: l10n.locale)
        case .unreadable:
            copy = CareerAutomationFailure.unreadableWatch.localizedMessage(locale: l10n.locale)
        case .busy:
            copy = CareerAutomationFailure.checkInProgress.localizedMessage(locale: l10n.locale)
        case .noSavedSearch, .chooseWatch:
            return
        }
        manualAlertStatus = (current.id, current.lastCheckedAt, copy)
    }
    private var profileRoleShortcuts: [String] {
        applications.profile.targetRoleShortcuts
    }
    private var waitingForRetry: Bool {
        (discovery.retryAfter ?? .distantPast) > searchClock
    }
    private var boardLabel: String {
        discovery.query.sources.isEmpty ? "Employer boards · suggested selection" : "Employer boards · \(discovery.query.sources.count) selected"
    }
    private var resultFilterCount: Int {
        [!discovery.query.keywords.isEmpty, !discovery.query.location.isEmpty, discovery.query.remoteOnly]
            .filter { $0 }.count
    }
    private var showsResultFilters: Bool {
        discovery.lastQuery != nil && (resultFilterCount > 0 || discovery.criteriaChanged)
    }
    private var resultFilters: some View {
        let headerLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return VStack(alignment: .leading, spacing: 6) {
            headerLayout {
                let count = CurrentSearchApplicationPolicy.countText(resultFilterCount, locale: l10n.locale)
                let title = l10n(discovery.criteriaChanged ? "Pending filter changes" : "Search filters")
                HStack(spacing: 5) {
                    Text(title)
                    Text("(\(count))").fixedSize()
                }
                .font(.subheadline.weight(.semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(count)
                .accessibilityAddTraits([.isStaticText, .isHeader])
                .accessibilityIdentifier("discovery.resultFilters.count")
                if resultFilterCount > 0 {
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Button(action: clearResultCriteria) {
                        Text(l10n.format("Clear {0}", [l10n("All")]))
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(NativeDesign.accent)
                    .disabled(discovery.isSearching)
                    .accessibilityLabel(l10n("Clear title, location and remote filter"))
                    .accessibilityIdentifier("discovery.resultFilters.clear")
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    resultTextFilters
                    resultRemoteFilter
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { resultTextFilters }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 6) { resultTextFilters }
                    }
                    resultRemoteFilter
                }
            }
            if discovery.criteriaChanged {
                Text(l10n("Previous search — update the search to use your current fields."))
                    .font(.footnote)
                    .foregroundStyle(NativeDesign.muted)
                    .accessibilityIdentifier("discovery.resultFilters.pending")
                Button(action: beginSearch) {
                    Text(l10n("Update results"))
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(discovery.isSearching || waitingForRetry)
                .accessibilityIdentifier("discovery.resultFilters.update")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder
    private var resultTextFilters: some View {
        if !discovery.query.keywords.isEmpty {
            resultFilterButton("Job title or keyword", value: discovery.query.keywords, id: "keywords") {
                discovery.query.keywords = ""
            }
        }
        if !discovery.query.location.isEmpty {
            resultFilterButton("Location", value: discovery.query.location, id: "location") {
                discovery.query.location = ""
            }
        }
    }
    @ViewBuilder
    private var resultRemoteFilter: some View {
        if discovery.query.remoteOnly {
            resultFilterButton("Remote roles only", id: "remote") {
                discovery.query.remoteOnly = false
            }
        }
    }
    private func resultFilterButton(_ key: String, value: String? = nil, id: String,
                                    action: @escaping () -> Void) -> some View {
        Button {
            focusedField = nil
            action()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let value {
                        Text(l10n(key)).font(.caption).foregroundStyle(NativeDesign.muted)
                        Text(value).font(.subheadline.weight(.semibold))
                    } else {
                        Text(l10n(key)).font(.subheadline.weight(.semibold))
                    }
                }
                .multilineTextAlignment(.leading)
                Image(systemName: "xmark").font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(NativeDesign.accent)
            .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(discovery.isSearching)
        .accessibilityLabel(l10n.format("Clear {0}", [l10n(key)]))
        .accessibilityValue(value ?? "")
        .accessibilityIdentifier("discovery.resultFilters." + id)
    }
    private func clearResultCriteria() {
        focusedField = nil
        discovery.query = DiscoveryQuery(sources: discovery.query.sources)
    }
    private func handleWrappedKeywordEdit(_ value: String, previous: String) {
        guard dynamicTypeSize.isAccessibilitySize, focusedField == .keywords, value.contains(where: \.isNewline) else { return }
        // SwiftUI inserts Return into a vertical TextField instead of calling onSubmit.
        if value.count == previous.count + 1, value.filter({ !$0.isNewline }) == previous {
            discovery.query.keywords = previous
            beginSearch()
        } else {
            discovery.query.keywords = value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .joined(separator: " ")
        }
    }

    private func beginSearch() {
        focusedField = nil
        guard !employerBoardSearchUnavailable, !waitingForRetry,
              discovery.catalog?.sources.isEmpty != true else { return }
        searchAlerts.clearOpenedAlert()
        Task { await discovery.search() }
    }
    private func openCurrentSearchReview() {
        guard (discovery.reviewMatchCount(at: discovery.searchRevision) ?? 0) > 0 else { return }
        focusedField = nil
        showingCurrentSearchApply = true
    }
    private func openSearchResults(in scroll: ScrollViewProxy) {
        let firstJob = discovery.visibleJobs.first.map { "discovery.result." + $0.id }
        scroll.scrollTo(firstJob ?? "discovery.resultsStart", anchor: .top)
    }
    private func openJobAlerts(in scroll: ScrollViewProxy) {
        focusedField = nil
        withAnimation { scroll.scrollTo("discovery.alerts.section", anchor: .top) }
    }
    private var resultCount: String {
        let loaded = discovery.jobs.count
        let shown = discovery.showNewOnly ? discovery.visibleJobs.count : loaded
        let displayed = CurrentSearchApplicationPolicy.countText(shown, locale: l10n.locale)
        guard !discovery.showNewOnly, discovery.canLoadMore,
              let total = discovery.reviewMatchCount(at: discovery.searchRevision), total > loaded else { return displayed }
        return l10n.format("{0} of {1}", [displayed, CurrentSearchApplicationPolicy.countText(total, locale: l10n.locale)])
    }
    private var canShowSearchAd: Bool {
        !discovery.restoredResults && !discovery.criteriaChanged && discovery.error == nil
    }
    private func updateSearchAd() {
        guard !discovery.isSearching else { return }
        guard SearchInlineAdPlacement.insertionIndex(visibleJobCount: discovery.visibleJobs.count,
                  currentResults: canShowSearchAd) != nil else {
            if !searchAdImpressed && searchAdReservation != nil { releaseSearchAd() }
            return
        }
        let session = discovery.searchAdSessionID
        let offlineSynthetic = CareerAppEnvironment.isUIAcceptance && !CareerAppEnvironment.isAdMobUIAcceptance
        let activeCandidate = offlineSynthetic ? searchAdCandidate : searchAds.candidate
        if !offlineSynthetic && (!searchAds.canRequest ||
            (searchAdReservation != nil && !searchAds.candidateReady(for: session))) {
            if searchAdReservation != nil { releaseSearchAd() }
            if !searchAds.canRequest { return }
        }
        guard !discovery.currentSearchAdWasImpressed else { return }
        if searchAdReservation == nil, !offlineSynthetic,
           CareerAppEnvironment.searchAdLedger.canReserve() {
            searchAds.prepare(for: session,
                              width: searchAdRowWidth - 2 * NativeSearchInlineAdCard.horizontalPadding)
        }
        guard offlineSynthetic || searchAds.candidateReady(for: session) else { return }
        guard searchAdReservation == nil, !searchAdImpressed, let activeCandidate,
              let token = CareerAppEnvironment.searchAdLedger.reserve() else { return }
        presentedSearchAd = activeCandidate
        searchAdReservation = token
    }
    private func confirmSearchAdImpression(_ token: UUID, session: UUID) {
        guard !searchAdImpressed, searchAdReservation == token,
              discovery.searchAdSessionID == session else { return }
        if CareerAppEnvironment.searchAdLedger.confirmRenderedImpression(token) {
            // Keep this particular card mounted and tappable. The provider must
            // keep its rendered unit fixed; a later Search session gets a new gate.
            searchAdImpressed = true
            discovery.markSearchAdImpressed(for: session)
        } else {
            releaseSearchAd()
        }
    }
    private func releaseSearchAd() {
        if let token = searchAdReservation { CareerAppEnvironment.searchAdLedger.release(token) }
        searchAdReservation = nil
        presentedSearchAd = nil
        searchAdImpressed = false
    }
    private var coverageOpenToken: String {
        DiscoveryPresentation.coverageOpenToken(status: discovery.page?.status, jobIDs: discovery.jobs.map(\.id),
            sourceKeys: discovery.page?.sources.map { $0.id + ":" + $0.status } ?? []) ?? ""
    }
    /// A partial or unavailable result hides its board links until this group is open.
    /// Open each distinct result once, then leave a later collapse alone.
    private func openPartialCoverage() {
        let token = coverageOpenToken
        guard !token.isEmpty, openedCoverageToken != token else { return }
        openedCoverageToken = token
        coverageExpanded = true
    }
    private var displayedEmptyStatus: String? {
        if let status = discovery.page?.status { return status }
        if discovery.page == nil, discovery.error != nil, discovery.canRetrySubmittedSearch { return "unavailable" }
        return nil
    }
    private func sourceLine(_ source: DiscoverySourceStatus) -> String {
        let availability = DiscoveryPresentation.sourceAvailabilityKey(status: source.status, restored: discovery.restoredResults)
        var line = l10n(availability) + l10n.format(" · {0} matched", [String(source.matchedCount)])
        if source.limited { line += l10n(" · bounded sample") }
        let stamp = source.checkedAt ?? (discovery.restoredResults ? discovery.page?.generatedAt : nil)
        if let stamp, let parsed = ApplicationReviewPolicy.date(stamp) {
            line += "\n" + l10n.format("Last checked: {0}", [l10n.date(parsed, includeTime: true)])
        }
        return line
    }
    @ViewBuilder private func boardFallback(_ identity: DiscoveryBoardIdentity, label: String) -> some View {
        if let url = URL(string: identity.boardUrl) {
            Link(destination: url) { Label(label, systemImage: "arrow.up.right.square") }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(label)
                .accessibilityIdentifier("discovery.board.\(identity.id)")
            Text(identity.boardUrl).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(l10n("Opening this public board in your browser does not submit an application or confirm the listings are still open."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "magnifyingglass").font(.title).accessibilityHidden(true)
            Text(l10n(DiscoveryPresentation.emptyTitle(searching: discovery.isSearching, pageStatus: displayedEmptyStatus)))
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(l10n(DiscoveryPresentation.emptyDetail(pageStatus: displayedEmptyStatus)))
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 16).accessibilityElement(children: .combine).accessibilityIdentifier("discovery.empty")
    }
}

struct NativeDiscoveryBoards: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var discovery: CareerDiscoveryStore
    @Environment(\.dismiss) private var dismiss
    @State private var boardURL = ""
    @FocusState private var enteringBoard: Bool

    private func addBoard() {
        enteringBoard = false
        if !boardURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, discovery.addBoard(boardURL) {
            boardURL = ""
        }
    }

    var body: some View {
        NavigationStack {
            NativeForm {
                Section {
                    Button { discovery.useDefaultSources() } label: {
                        Label(l10n("Use suggested boards"), systemImage: discovery.query.sources.isEmpty ? "checkmark.circle.fill" : "circle")
                    }
                    if let choice = discovery.saudiEmployerChoice() {
                        let title = l10n(discovery.query.sources.isEmpty ? "Select Saudi employers only" : "Add Saudi employers")
                        let arabic = l10n.locale.language.languageCode?.identifier == "ar"
                        let boardURLs = choice.sourceIDs.map { id in discovery.catalog?.sources.first { $0.id == id }?.boardUrl ?? "" }
                        let names = DiscoveryPresentation.compactEmployerSummary(
                            names: choice.names, boardURLs: boardURLs, separator: arabic ? "، " : ", ", isolate: arabic)
                        Button { discovery.selectSaudiEmployers() } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title)
                                Text(names).font(.footnote).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(title + " · " + names)
                        .accessibilityIdentifier("discovery.saudiEmployers")
                    }
                    Text(l10n("Select up to four boards to replace the suggestions."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let catalog = discovery.catalog {
                    Section(l10n("Choose employers")) {
                        ForEach(catalog.sources) { source in
                            Button { discovery.toggleSource(source.id) } label: {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(source.name).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                                        Text(l10n(source.provider == "greenhouse" ? "Greenhouse board" : "Lever board")).font(.caption).foregroundStyle(.secondary)
                                        let caption = DiscoveryPresentation.directoryBoardLine(name: "", boardUrl: source.boardUrl)
                                        if !caption.isEmpty {
                                            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: discovery.boardSelected(source.id) ? "checkmark.circle.fill" : "circle")
                                }.padding(.vertical, 4)
                            }.accessibilityValue(l10n(discovery.boardSelected(source.id) ? "Selected" : "Not selected"))
                        }
                    }
                } else if discovery.loadingCatalog { ProgressView(l10n("Loading employer directory")) }
                let known = Set(discovery.catalog?.sources.map(\.id) ?? [])
                let custom = discovery.query.sources.filter { !known.contains($0) }
                if !custom.isEmpty {
                    Section(l10n("Your added boards")) {
                        ForEach(custom, id: \.self) { source in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(discovery.boardDisplay(source)).font(.footnote).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                Button(l10n("Remove board"), role: .destructive) { discovery.toggleSource(source) }
                            }
                        }
                    }
                }
                Section {
                    TextField(l10n("Public employer board URL"), text: $boardURL).keyboardType(.URL)
                        .focused($enteringBoard).submitLabel(.done).onSubmit(addBoard)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("discovery.boardURL")
                    Button(l10n("Add this board"), action: addBoard)
                        .disabled(boardURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: { Text(l10n("Add an employer board")) } footer: {
                    Text(l10n("Paste a Greenhouse or Lever board or job link, then tap Search jobs."))
                }
                if let issue = discovery.catalogError, discovery.catalog == nil {
                    Section {
                        Text(l10n(issue)).font(.footnote).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.catalogError")
                        Button(l10n("Retry employer directory")) { Task { await discovery.loadCatalog() } }
                            .frame(minHeight: 44)
                            .disabled(discovery.loadingCatalog)
                            .accessibilityIdentifier("discovery.retryCatalog")
                    }
                }
                if let issue = discovery.error {
                    Section {
                        Text(l10n.message(issue)).font(.footnote).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.boardIssue")
                    }
                }
            }.navigationTitle(l10n("Employer boards")).navigationBarTitleDisplayMode(.inline)
                .task { await discovery.loadCatalog() }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(l10n("Done")) { dismiss() } } }
        }
    }
}

private struct NativeDiscoveryJobDetail: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.careerToolOptions) private var tools
    @Environment(\.openURL) private var openURL
    @NativeLocalization private var l10n
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var discovery: CareerDiscoveryStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    let job: DiscoveryJob
    /// The whole visible search was kept from an earlier check. Individual rows
    /// stay unmarked unless their own board was weakened.
    let restored: Bool
    var cvMatch: CVJobSearch.MatchBasis? = nil
    var cvCity: String? = nil
    @State private var postingEvidence: (job: DiscoveryJob, facts: [JobPostingAnalysis.PostingFact])?
    @State private var saveMessage: String?
    @State private var saveFailed = false
    @State private var saveFocusRequest = 0
    @State private var showingEmployerPosting = false
    @AccessibilityFocusState private var saveFocused: Bool
    private var savedBookmark: [String: ApplicationValue]? { applications.savedBookmark(for: job.url) }
    private var savedStatus: String {
        if let saveMessage { return l10n.message(saveMessage) }
        let needsEmployer = savedBookmark.map(NativeApplicationsStore.needsEmployerBeforeReview) == true
        return l10n(needsEmployer ? "Saved on this phone only. Employer not shown here. Check the original posting before applying." : "Saved for application review")
    }
    private var savesOnPhoneOnly: Bool {
        savedBookmark.map(NativeApplicationsStore.needsEmployerBeforeReview)
            ?? (job.provider == "headcount" && job.sourceName == "Headcount Labs" && job.company.isEmpty)
    }
    private var actionShape: ButtonBorderShape {
        dynamicTypeSize.isAccessibilitySize ? .roundedRectangle(radius: 14) : .automatic
    }
    private var actionInsets: EdgeInsets? {
        dynamicTypeSize.isAccessibilitySize ? EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8) : nil
    }

    @ViewBuilder
    private func actionLabel(_ title: String, systemImage: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Give long words the full button width and keep wrapped lines clear of the corners.
            Text(verbatim: title)
                .lineLimit(nil)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    private var externalPostingTitle: String {
        let title = DiscoveryPresentation.detailExternalLinkKey(job: job, restored: restored)
        return job.provider == "headcount" && title != "Open official government posting"
            ? "Open original posting" : title
    }
    private var currentPosting: Bool {
        !job.stale && !restored && discovery.currentScope == applications.workspaceScope
            && discovery.currentSearchQuery != nil && discovery.jobs.contains(job)
    }
    var body: some View {
        NativeList {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(job.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(NativeDesign.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(job.company.isEmpty ? l10n("Employer shown on original posting") : job.company)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NativeDesign.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(job.location.isEmpty ? l10n("Location not specified") : job.location, systemImage: "mappin")
                        .font(.subheadline)
                        .foregroundStyle(NativeDesign.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let employerDate = DiscoveryPresentation.employerDate(job) {
                        let label = l10n(employerDate.published ? "Published" : "Employer updated")
                        Text(verbatim: label + " · " + l10n.date(employerDate.date))
                            .font(.caption)
                            .foregroundStyle(NativeDesign.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.detail.employerDate")
                    }
                }
                .padding(.vertical, 6)
                if cvMatch != nil || tools.employerLabels.wrappedValue, let employerType = DiscoveryPresentation.employerType(job) {
                    let label = l10n(employerType.labelKey)
                    Label(label, systemImage: employerType.symbolName)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label)
                        .accessibilityIdentifier("discovery.detail.employerType")
                }
                if job.remote == true {
                    Label(l10n("Remote wording found · confirm eligible locations"), systemImage: "globe")
                        .font(.subheadline)
                        .foregroundStyle(NativeDesign.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let freshness = DiscoveryPresentation.detailFreshnessKey(stale: job.stale, restored: restored, provider: job.provider) {
                    let warning = l10n(freshness)
                    Label(warning, systemImage: "clock")
                        .font(.subheadline)
                        .foregroundStyle(NativeDesign.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(warning)
                        .accessibilityIdentifier("discovery.detail.freshness")
                }
                if let url = MobileApplicationPolicy.jobURL(job.url) {
                    Button {
                        #if DEBUG
                        if CareerAppEnvironment.isUIAcceptance && ProcessInfo.processInfo.environment["CAREER_UI_INTERCEPT_EXTERNAL_POSTING"] == "1" {
                            openURL(url)
                            return
                        }
                        #endif
                        showingEmployerPosting = true
                    } label: {
                        actionLabel(l10n(externalPostingTitle), systemImage: "arrow.up.right.square")
                            .font(.headline)
                            .foregroundStyle(NativeDesign.actionText)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(actionShape)
                    .listRowInsets(actionInsets)
                    .tint(NativeDesign.actionFill)
                    .accessibilityIdentifier("discovery.externalPosting")
                }
                if let savedBookmark {
                    Label(savedStatus, systemImage: "checkmark.circle")
                        .accessibilityIdentifier("discovery.saved")
                        .accessibilityFocused($saveFocused)
                    if let id = savedBookmark["id"]?.string {
                        NavigationLink(l10n("Track this opportunity")) { NativeSavedApplicationDetail(id: id) }
                            .accessibilityIdentifier("discovery.trackOpportunity")
                    }
                } else {
                    Button {
                        Task { await saveCurrentJob() }
                    } label: {
                        actionLabel(l10n("Save opportunity"), systemImage: "bookmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(actionShape)
                    .listRowInsets(actionInsets)
                    .tint(NativeDesign.accent)
                    .disabled(applications.busy)
                    .accessibilityIdentifier("discovery.saveOpportunity")
                }
                if saveFailed, let saveMessage {
                    Text(l10n.message(saveMessage))
                        .font(.footnote)
                        .foregroundStyle(NativeDesign.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.saveFeedback")
                }
                if let pay = l10n.publishedPay(job.publishedPay) {
                    LabeledContent(l10n("Published pay"), value: pay)
                        .accessibilityIdentifier("discovery.detail.publishedPay")
                }
                if job.publishedEmploymentType != nil || job.publishedExperience != nil || job.publishedSeniority != nil {
                    NativePublishedJobTerms(job: job, presentation: .detail)
                }
            }
            if let cvMatch {
                Section(l10n("Why this job")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(matchExplanation(cvMatch))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.detail.cvMatch")
                        if let cvCity {
                            Text(reasonWithValue("Your search city", cvCity))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("discovery.detail.cvCity")
                        }
                    }
                }
            }
            if let evidence = postingEvidence, evidence.job == job, !evidence.facts.isEmpty {
                Section {
                    factRow(.experience, title: l10n("Experience"), facts: evidence.facts)
                    factRow(.workArrangement, title: l10n("Work arrangement"), facts: evidence.facts)
                    factRow(.eligibility, title: l10n("Eligibility"), facts: evidence.facts)
                } header: {
                    Text(l10n("Employer-stated details"))
                        .accessibilityIdentifier("discovery.detail.facts")
                }
            }
            if !job.summary.isEmpty {
                Section(l10n("From the employer posting")) {
                    Text(job.summary)
                        .foregroundStyle(NativeDesign.text)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("discovery.detail.description")
                }
            }
            Section {
                if MobileApplicationPolicy.jobURL(job.url) != nil {
                    NativeJobShare(title: job.title, company: job.company, sourceName: job.sourceName, link: job.url)
                }
            } footer: {
                Text(l10n(savesOnPhoneOnly
                    ? "Saving keeps this job link and its details on this phone only. It doesn’t send your profile or apply for you. Check qualifications, pay, work authorization and location with the employer."
                    : "Saving copies this public link and role details into your application workspace. It does not send your profile or submit an application. Confirm qualifications, pay, work authorization and location with the employer."))
                    .accessibilityIdentifier("discovery.saveDisclosure")
            }
            if let program = CVJobSearch.trainingProgram(for: job) {
                Section {
                    Text(l10n.format("The title mentions {0}. Your eligibility is unverified.", [l10n(program.rawValue)]))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.detail.program.eligibility")
                    if let guidance = DiscoveryPresentation.trainingGuidance(for: program) {
                        Link(destination: guidance.url) {
                            Label(l10n(guidance.titleKey), systemImage: "arrow.up.right.square")
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.accessibilityIdentifier("discovery.detail.program.guidance")
                    }
                }
            }
            if tools.postingAnalysis.wrappedValue && !job.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let source = JobPostingAnalysis.Source(title: job.title, employer: job.company, description: job.summary)
                NativeJobPostingAnalysis(source: source, currentPosting: currentPosting)
                    .id(source).id(l10n.locale).id(applications.workspaceScope)
            }
            Section(l10n("Source and freshness")) {
                if job.provider != "headcount" {
                    LabeledContent(l10n("Employer board"), value: DiscoveryPresentation.directoryBoardLine(name: job.sourceName, boardUrl: job.url, isolate: l10n.locale.language.languageCode?.identifier == "ar"))
                }
                let providers = ["greenhouse": "Greenhouse", "lever": "Lever", "workable": "Workable", "oracle": "Oracle",
                                 "smartrecruiters": "SmartRecruiters", "sap": "SAP SuccessFactors"]
                LabeledContent(l10n("Provider"), value: providers[job.provider] ?? job.sourceName)
                if job.provider == "headcount" {
                    Text(NativeJobSourceCredit.headcount { l10n($0) })
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discovery.detail.sourceCredit")
                }
                if let checked = ApplicationReviewPolicy.date(job.checkedAt) {
                    LabeledContent(l10n("Checked"), value: l10n.date(checked, includeTime: true))
                }
                Text(l10n("A listing may change or close after it was checked."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.listStyle(.insetGrouped).navigationTitle(l10n("Opportunity")).navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(colorScheme, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showingEmployerPosting) {
                if let url = MobileApplicationPolicy.jobURL(job.url) {
                    NativeSafariBrowser(url: url)
                        .ignoresSafeArea()
                }
            }
            .task(id: job) {
                // Employer-board results without a feed summary stay metadata-only.
                let source = job.summary
                guard !source.isEmpty else { postingEvidence = nil; return }
                // The public Lever adapter returns at most 300 Unicode scalars of the description.
                let limit = job.provider == "lever" ? 300 : nil
                let facts = await Task.detached(priority: .userInitiated) {
                    JobPostingAnalysis.extractPostingFacts(from: source, upstreamCharacterLimit: limit)
                }.value
                guard !Task.isCancelled else { return }
                postingEvidence = (job, facts)
            }
            .onChange(of: saveFocusRequest) { request in
                guard request > 0 else { return }
                Task { @MainActor in
                    guard request == saveFocusRequest else { return }
                    saveFocused = true
                }
            }
    }

    @ViewBuilder
    private func factRow(_ kind: JobPostingAnalysis.PostingFactKind, title: String,
                         facts: [JobPostingAnalysis.PostingFact]) -> some View {
        let excerpts = facts.filter { $0.kind == kind }
        if !excerpts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                ForEach(excerpts, id: \.self) { fact in
                    Text(verbatim: fact.excerpt).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("discovery.detail.fact." + kind.rawValue)
        }
    }

    private func reasonWithValue(_ key: String, _ value: String) -> String {
        let visibleValue = l10n.locale.language.languageCode?.identifier == "ar"
            ? "\u{2068}" + value + "\u{2069}" : value
        return l10n(key) + " · " + visibleValue
    }

    private func matchExplanation(_ reason: CVJobSearch.MatchBasis) -> String {
        switch reason {
        case .title(let role): return reasonWithValue("Matching role", role)
        case .equivalentTitle(let role): return reasonWithValue("Equivalent role", role)
        case .healthcareOperations: return l10n("Matches your search for healthcare operations.")
        case .healthcareSupply: return l10n("Matches your search for healthcare supply roles.")
        case .relatedRole: return l10n("Related to the role you searched for.")
        case .saudiOpening: return l10n("This job was posted recently in Saudi Arabia.")
        }
    }

    private func saveCurrentJob() async {
        let succeeded = await applications.saveDiscoveredOpportunity(job)
        let feedback = applications.message
        guard succeeded || feedback != nil else { return }
        saveFailed = !succeeded
        saveMessage = feedback
        if succeeded {
            saveFocusRequest += 1
        }
    }
}

private struct NativeJobPostingAnalysis: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var applications: NativeApplicationsStore

    private enum Request: Equatable { case posting, comparison }
    let source: JobPostingAnalysis.Source
    let currentPosting: Bool
    @State private var request: Request?
    @State private var result: JobPostingAnalysis.Result?
    private var skills: [String] { MobileApplicationPolicy.profileListItems(applications.profile.skills) }

    var body: some View {
        Section(l10n("Posting analysis")) {
            if let result {
                if request == .comparison && (!result.excerpts.isEmpty || !result.skillEvidence.isEmpty) {
                    Text(l10n(result.skillEvidence.isEmpty ? "No exact skill names overlap in the available posting text."
                                                         : "Skills in your profile and this posting"))
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(result.skillEvidence, id: \.self) { evidence in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: evidence.skill).font(.headline)
                            Text(verbatim: evidence.excerpt).fixedSize(horizontal: false, vertical: true)
                        }.accessibilityElement(children: .combine)
                            .accessibilityIdentifier("discovery.profileSkillEvidence")
                    }
                }
                if !result.excerpts.isEmpty {
                    let heading = request == .comparison ? "Other details to review"
                        : result.usedModel ? "Highlights selected on this iPhone" : "Excerpts from the posting"
                    Text(l10n(heading)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(result.excerpts, id: \.self) { excerpt in
                        Text(verbatim: excerpt).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                } else if result.skillEvidence.isEmpty {
                    Text(l10n("This posting has no description to analyze.")).foregroundStyle(.secondary)
                }
                if request == .comparison && result.usedModel {
                    Text(l10n("Highlights selected on this iPhone")).font(.footnote).foregroundStyle(.secondary)
                }
            } else if request != nil {
                ProgressView(l10n("Analyzing posting…"))
            }
            if request == nil || result != nil {
                if request != .posting {
                    Button {
                        result = nil
                        request = .posting
                    } label: {
                        Label(l10n("Analyze posting"), systemImage: "text.magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.accessibilityIdentifier("discovery.analyzePosting")
                }
                if currentPosting, !skills.isEmpty, request != .comparison {
                    Button {
                        result = nil
                        request = .comparison
                    } label: {
                        Label(l10n("Compare with my skills"), systemImage: "doc.text.magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.accessibilityIdentifier("discovery.compareProfile")
                }
            }
        }
        .task(id: request) {
            guard let request, result == nil, request != .comparison || currentPosting else { return }
            let capturedSkills = request == .comparison ? skills : []
            let analysis = await JobPostingAnalysis.analyze(source, locale: l10n.locale, comparing: capturedSkills,
                                                            useAppleIntelligence: !CareerAppEnvironment.isUIAcceptance)
            guard !Task.isCancelled, self.request == request,
                  request != .comparison || (currentPosting && capturedSkills == skills) else { return }
            result = analysis
        }
        .onChange(of: applications.profile.skills) { _ in
            if request == .comparison { request = nil; result = nil }
        }
        .onChange(of: currentPosting) { valid in
            if !valid && request == .comparison { request = nil; result = nil }
        }
    }
}

struct NativeJobShare: View {
    @NativeLocalization private var l10n
    let title: String
    let company: String
    let sourceName: String?
    let link: String

    var body: some View {
        if let text = MobileApplicationPolicy.jobShareText(title: title, company: company, sourceName: sourceName, link: link) {
            DisclosureGroup {
                sharePreview(text)
                ShareLink(item: text) {
                    Label(l10n("Share job link"), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.accessibilityIdentifier("jobShare.send")
            } label: {
                Text(l10n("Share job with a friend")).accessibilityIdentifier("jobShare.disclosure")
            }
        } else {
            Text(l10n("Sharing is disabled for this link. Use a public job posting link without private access details."))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func sharePreview(_ text: String) -> some View {
        // The last line is the canonical URL. Keep the share sheet payload untouched.
        let lines = text.components(separatedBy: "\n")
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let isURL = index == lines.count - 1
                Text(verbatim: line)
                    .font(.subheadline).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection,
                                 !isURL && MobileApplicationPolicy.startsRightToLeft(line) ? .rightToLeft : .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(isURL ? "jobShare.url" : "jobShare.line.\(index)")
            }
        }.accessibilityElement(children: .contain)
    }
}

@MainActor private final class CurrentSearchReviewOwner {
    private(set) var token = UUID()
    func invalidate() { token = UUID() }
}

/// The user's consent binds to one captured result set. Every batch still gets the
/// existing immutable payload review and its own explicit approval.
private struct NativeCurrentSearchApply: View {
    private struct PreparationSelection: Equatable {
        let profile: PhoneApplicationProfile
        let revision: Int?
        let connection: UUID
        let jobIdentities: [String]
    }

    private struct CVIdentity: Equatable {
        let scope: PhoneRecordScope
        let connection: UUID
        let name: String
        let size: Int
        let fingerprint: String
    }

    private struct CVPreview: Identifiable {
        let id = UUID()
        let name: String
        let document: PDFDocument
    }

    @NativeLocalization private var l10n
    @ObservedObject var discovery: CareerDiscoveryStore
    @ObservedObject var applications: NativeApplicationsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @State private var snapshot: CurrentSearchApplicationSnapshot?
    @State private var collectionTask: Task<Void, Never>?
    @State private var reviewOwner = CurrentSearchReviewOwner()
    @State private var collecting = false
    @State private var preparing = false
    @State private var issue: String?
    @State private var consentedSelection: PreparationSelection?
    @State private var stopped = false
    @State private var frozenTargets: [DiscoveryJob] = []
    @State private var capturedProfile: PhoneApplicationProfile?
    @State private var capturedRevision: Int?
    @State private var capturedContext: PhoneWorkspaceActionContext?
    @State private var completedIdentities = Set<String>()
    @State private var skippedIdentities = Set<String>()
    @State private var blockedReasons: [String: String] = [:]
    @State private var submittedBatches: [String: Set<String>] = [:]
    @State private var latestSubmittedPlanID: String?
    @State private var activeBatch: [DiscoveryJob] = []
    @State private var reviewSheet = false
    @State private var showingBatchActivity = false
    @State private var rereviewChoices = false
    @State private var continueRereviewOnDismiss = false
    @State private var rereviewPreparationConsent = false
    @State private var restarting = false
    @State private var activePlanID: String?
    @State private var profileRepairPlanID: String?
    @State private var stoppedPlanForRereview: String?
    @State private var interruptedUpdatePlanID: String?
    @State private var activeJobIDs: [String] = []
    @State private var activeReadyIdentities = Set<String>()
    @State private var showingCVProfile = false
    @State private var pickingCV = false
    @State private var selectedCV: CVIdentity?
    @State private var cvCheckTask: Task<Void, Never>?
    @State private var cvPreview: CVPreview?
    @State private var cvIssue: String?

    private var reviewSurface: Color {
        colorScheme == .dark ? Color(red: 21 / 255, green: 29 / 255, blue: 50 / 255) : NativeDesign.surface
    }
    private var reviewLine: Color {
        colorScheme == .dark ? Color(red: 58 / 255, green: 69 / 255, blue: 99 / 255) : NativeDesign.border
    }
    private var reviewAccent: Color {
        colorScheme == .dark ? Color(red: 169 / 255, green: 142 / 255, blue: 245 / 255) : NativeDesign.accent
    }
    private var reviewMuted: Color { colorScheme == .dark ? NativeDesign.muted : .secondary }
    private var currentCV: CVIdentity? {
        let profile = applications.profile
        guard !applications.profileNeedsSync, !profile.resumeName.isEmpty,
              let size = profile.resumeSize, let fingerprint = profile.resumeSHA256 else { return nil }
        return CVIdentity(scope: applications.workspaceScope, connection: applications.workspaceActionContext.connection,
            name: profile.resumeName, size: size, fingerprint: fingerprint.lowercased())
    }

    private var cvCard: some View {
        let name = applications.profile.resumeName
        let subtitle = cvCheckTask != nil ? "Reading your selected PDF" :
            (currentCV != nil ? "Verify a copy from Files" : name.isEmpty ? "Choose your PDF CV" : "CV in your profile")
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if let cv = currentCV {
                    selectedCV = cv; pickingCV = true
                } else {
                    showingCVProfile = true
                }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "doc.richtext")
                        .font(.title2)
                        .foregroundStyle(reviewAccent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name.isEmpty ? l10n("No PDF selected") : name)
                            .font(.headline)
                            .foregroundStyle(NativeDesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(l10n(subtitle))
                            .font(.footnote)
                            .foregroundStyle(reviewMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if cvCheckTask != nil {
                        ProgressView().accessibilityHidden(true)
                    } else {
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(reviewAccent)
                            .accessibilityHidden(true)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .background(reviewSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(reviewLine, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(preparing || cvCheckTask != nil)
            .accessibilityIdentifier("discovery.currentSearchApply.profileCV")
            if let cvIssue {
                Text(l10n.message(cvIssue)).font(.footnote).foregroundStyle(NativeDesign.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("discovery.currentSearchApply.cvIssue")
            }
        }
    }

    private var metricPair: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    private func countText(_ value: Int) -> String {
        CurrentSearchApplicationPolicy.countText(value, locale: l10n.locale)
    }
    private func metric(_ count: Int, title: String, spoken: String, icon: String, identifier: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(.title2, design: .rounded))
                .frame(width: 34)
                .foregroundStyle(reviewAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(countText(count))
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .foregroundStyle(NativeDesign.text)
                Text(l10n(title))
                    .font(.subheadline)
                    .foregroundStyle(reviewMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 76, maxHeight: .infinity, alignment: .leading)
        .background(reviewSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(reviewLine, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(identifier)
    }

    private func identity(_ job: DiscoveryJob) -> String { MobileApplicationPolicy.jobIdentity(job.url) }
    private func unique(_ jobs: [DiscoveryJob]) -> [DiscoveryJob] {
        var seen = Set<String>()
        return jobs.filter { seen.insert(identity($0)).inserted }
    }
    private var uniqueSupported: [DiscoveryJob] { unique(snapshot?.supported ?? []) }
    private var uniqueJobs: [DiscoveryJob] {
        let supported = uniqueSupported
        let supportedIDs = Set(supported.map(identity))
        return supported + unique((snapshot?.jobs ?? []).filter { !supportedIDs.contains(identity($0)) })
    }
    private func savedJob(_ job: DiscoveryJob) -> [String: ApplicationValue]? {
        applications.jobs.first { MobileApplicationPolicy.jobIdentity($0["url"]?.string ?? "") == identity(job) }
    }
    private func needsHostedSave(_ job: DiscoveryJob) -> Bool {
        guard let saved = savedJob(job) else { return true }
        return saved["localOnly"]?.bool == true
    }
    private var candidates: [DiscoveryJob] {
        uniqueSupported.filter { !applications.hasPriorApplicationOrMarked(url: $0.url) }
    }
    private var preparationSelection: PreparationSelection? {
        guard snapshot != nil, frozenTargets.isEmpty, applications.preparationProfileSetup == nil else { return nil }
        return PreparationSelection(profile: applications.profile, revision: applications.revision,
            connection: applications.workspaceActionContext.connection, jobIdentities: candidates.map(identity))
    }
    private var consent: Bool {
        guard let consentedSelection else { return false }
        return !frozenTargets.isEmpty || consentedSelection == preparationSelection
    }
    private var preparationConsent: Binding<Bool> {
        Binding(get: { consent }, set: {
            consentedSelection = $0 ? preparationSelection : nil
            if $0 { issue = nil }
        })
    }
    private var preflightTargets: [DiscoveryJob] { frozenTargets.isEmpty ? candidates : pending }
    private var preflightNewJobs: Int { preflightTargets.filter(needsHostedSave).count }
    private var newPhoneJobs: Int { preflightTargets.filter { savedJob($0) == nil }.count }
    private var capacityReady: Bool {
        guard applications.hasFreshWorkspace, let usage = applications.currentSearchWorkspaceUsage else { return false }
        return newPhoneJobs <= applications.remainingPhoneJobSlots
            && usage.fits(newJobs: preflightNewJobs, candidates: preflightTargets.count)
    }
    private var effectiveSupportedCount: Int {
        guard applications.submissionAvailable, applications.hasFreshWorkspace else { return 0 }
        return uniqueSupported.count
    }
    private var duplicateCount: Int {
        guard let snapshot else { return 0 }
        return snapshot.jobs.count - uniqueJobs.count
    }
    private var pending: [DiscoveryJob] {
        frozenTargets.filter { !completedIdentities.contains(identity($0)) }
    }
    private var nextBatch: [DiscoveryJob] {
        CurrentSearchApplicationPolicy.nextBatch(preflightTargets, excluding: [])
    }
    private var frozenContextCurrent: Bool {
        guard let capturedProfile else { return false }
        return searchStillHeld && applications.profile == capturedProfile && applications.revision == capturedRevision
            && applications.preparationProfileSetup == nil
    }
    private var searchStillHeld: Bool {
        guard let snapshot, let capturedContext else { return false }
        return discovery.currentScope == snapshot.scope && discovery.query == snapshot.query
            && discovery.searchRevision == snapshot.searchRevision
            && applications.workspaceScope == snapshot.scope
            && applications.workspaceActionContext.connection == capturedContext.connection
    }
    private var profileUnsaved: Bool { applications.profileNeedsSync || applications.profileEditing }
    private var savedProfileDiffers: Bool {
        guard let capturedProfile else { return false }
        return !profileUnsaved && (applications.profile != capturedProfile || applications.revision != capturedRevision)
    }
    private var submissionBlocked: Bool {
        !applications.submissionAvailable || !applications.hasFreshWorkspace || !capacityReady
            || !applications.activePlanIDs.isEmpty || applications.approvalResultUnconfirmed
            || applications.reconciliationRequired || applications.recoveryIntegrityFailed
            || unresolvedSubmission || !applications.availableReviews.isEmpty
    }
    private var canRereview: Bool {
        applications.preparationProfileSetup == nil && CurrentSearchApplicationPolicy.offersPreparedBatchRereview(
            searchHeld: searchStillHeld, savedProfileDiffers: savedProfileDiffers,
            batchPrepared: !activeBatch.isEmpty, planOpen: applications.plan != nil,
            runStopped: stopped, submissionBlocked: submissionBlocked)
    }
    private var canRetryInterruptedUpdate: Bool {
        interruptedUpdatePlanID != nil && interruptedUpdatePlanID == activePlanID
            && !activeBatch.isEmpty && applications.plan == nil && frozenContextCurrent && !profileUnsaved && !stopped
    }
    private var mustCheckApplyBeforeRetry: Bool {
        applications.availableReviews.contains { $0.id != interruptedUpdatePlanID } || unresolvedSubmission
    }
    private var repairingRequiredProfile: Bool {
        guard let activePlanID else { return false }
        return activePlanID == profileRepairPlanID
    }
    private var rereviewPreparationConfirmed: Bool {
        rereviewPreparationConsent && activeJobIDs.count == activeBatch.count && !activeJobIDs.isEmpty
            && (repairingRequiredProfile || activeJobIDs.allSatisfy { id in
                applications.answers[id]?["consentStore"]?.bool == true
                    && applications.answers[id]?["consentMarketing"]?.bool != nil
            })
    }
    private var submittedIdentities: Set<String> { Set(submittedBatches.values.flatMap { $0 }) }
    private var unresolvedSubmission: Bool {
        if !applications.activePlanIDs.isEmpty || applications.approvalResultUnconfirmed { return true }
        guard !submittedIdentities.isEmpty else { return false }
        return !ApplicationPostingIdentity.everyAcceptedPostingSettled(
            accepted: submittedIdentities, receipts: applications.attempts, jobs: applications.jobs,
            planIDs: Set(submittedBatches.keys))
    }
    private var canPrepare: Bool {
        consent && !stopped && !preparing && !applications.busy && frozenContextCurrent
            && applications.hasFreshWorkspace && applications.submissionAvailable
            && applications.plan == nil && applications.availableReviews.isEmpty
            && applications.selected.isEmpty && !unresolvedSubmission && capacityReady && !nextBatch.isEmpty
            && !applications.reconciliationRequired && !applications.recoveryIntegrityFailed
    }
    private var manualLinkJobs: [DiscoveryJob] {
        guard snapshot != nil else { return [] }
        if !frozenTargets.isEmpty && pending.isEmpty {
            return uniqueJobs.filter { !CurrentSearchApplicationPolicy.canPrepare($0)
                || skippedIdentities.contains(identity($0)) }
        }
        if !applications.submissionAvailable || !capacityReady { return uniqueJobs }
        return uniqueJobs.filter { !CurrentSearchApplicationPolicy.canPrepare($0)
            || skippedIdentities.contains(identity($0)) }
    }

    var body: some View {
        NativeList {
                if collecting {
                    Section {
                        ProgressView(l10n("Collecting every page of this search…"))
                        Button(l10n("Stop collecting"), role: .cancel) { collectionTask?.cancel() }
                            .accessibilityIdentifier("discovery.currentSearchApply.cancelCollect")
                    }
                } else if snapshot == nil {
                    Section {
                        Button(l10n("Collect results again")) { beginCollection() }
                            .accessibilityIdentifier("discovery.currentSearchApply.retryCollect")
                    }
                }
                if let issue, snapshot == nil {
                    Section {
                        Label(l10n.message(issue), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("discovery.currentSearchApply.issue")
                    }
                }
                if let snapshot {
                    let prior = applications.applicationHistoryIdentities
                    let priorCount = uniqueJobs.filter { prior.contains(identity($0)) }.count
                    let fullSummary = nativeDiscoverySummary(snapshot.query, appCopy: { l10n($0) })
                    let batch = nextBatch
                    let setupAction = applications.preparationProfileSetup
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            if !dynamicTypeSize.isAccessibilitySize {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 38, weight: .light))
                                    .foregroundStyle(reviewAccent)
                                    .accessibilityHidden(true)
                            }
                            Text(l10n("Review this search"))
                                .font(.largeTitle.weight(.bold))
                                .foregroundStyle(NativeDesign.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text(dynamicTypeSize.isAccessibilitySize
                                 ? nativeDiscoveryFilterSummary(snapshot.query, appCopy: { l10n($0) }) : fullSummary)
                                .font(.subheadline)
                                .foregroundStyle(reviewMuted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(fullSummary)
                            metricPair {
                                metric(snapshot.totalMatches, title: "Results",
                                       spoken: l10n.format("Current search · {0} results", [countText(snapshot.totalMatches)]),
                                       icon: "magnifyingglass", identifier: "discovery.currentSearchApply.results")
                                metric(effectiveSupportedCount, title: "Auto Apply support",
                                       spoken: l10n.format("{0} with verified Auto Apply support", [countText(effectiveSupportedCount)]),
                                       icon: "checkmark.circle", identifier: "discovery.currentSearchApply.supported")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            metricPair {
                                metric(uniqueJobs.count - effectiveSupportedCount, title: "Employer website",
                                       spoken: l10n.format("{0} need the employer website", [countText(uniqueJobs.count - effectiveSupportedCount)]),
                                       icon: "person.crop.circle", identifier: "discovery.currentSearchApply.manual")
                                metric(priorCount, title: "Prior attempts",
                                       spoken: l10n.format("{0} already applied or attempted", [countText(priorCount)]),
                                       icon: "clock.arrow.circlepath", identifier: "discovery.currentSearchApply.prior")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            if effectiveSupportedCount > 0 && !applications.profileNeedsSync {
                                cvCard
                            }
                            Text(l10n("Only the results in this search are included."))
                                .font(.footnote)
                                .foregroundStyle(reviewMuted)
                                .fixedSize(horizontal: false, vertical: true)
                            if duplicateCount > 0 {
                                Text(l10n.format("Duplicate postings in this search · {0}", [countText(duplicateCount)]))
                                    .font(.footnote)
                                    .foregroundStyle(reviewMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
                        .listRowBackground(Color.clear)
                    }
                    if !applications.submissionAvailable || !applications.hasFreshWorkspace {
                        Section {
                            Label(l10n("No verified Auto Apply connection is active. Use the employer links below."), systemImage: "info.circle")
                                .fixedSize(horizontal: false, vertical: true)
                            if let issue {
                                Label(l10n.message(issue), systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.issue")
                            }
                        }
                    } else {
                        Section {
                            if !stopped && !batch.isEmpty {
                                if let setupAction, applications.plan == nil {
                                    Button { showingCVProfile = true } label: {
                                        Label(l10n(setupAction.title), systemImage: "person.crop.rectangle")
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(minHeight: 44)
                                    }
                                    .disabled(preparing || restarting || applications.busy)
                                    .accessibilityIdentifier("discovery.currentSearchApply.profileSetup")
                                } else if frozenTargets.isEmpty && setupAction == nil {
                                    Toggle(l10n("I consent to prepare this exact set for review. Nothing is sent until I approve each batch."), isOn: preparationConsent)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .tint(reviewAccent)
                                        .accessibilityIdentifier("discovery.currentSearchApply.consent")
                                }
                            }
                            if !frozenTargets.isEmpty {
                                Text(l10n.format("Left to review · {0}", [countText(pending.count)]))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.remaining")
                                Text(l10n.format("Approved for processing · {0}", [countText(submittedIdentities.count)]))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.approved")
                                Text(l10n.format("Skipped · {0}", [countText(skippedIdentities.count)]))
                                    .fixedSize(horizontal: false, vertical: true)
                                if !submittedIdentities.isEmpty, capturedContext?.scope == applications.workspaceScope {
                                    Button { showingBatchActivity = true } label: {
                                        Label(l10n("View batch activity"), systemImage: "list.bullet.rectangle")
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(minHeight: 44)
                                    }.accessibilityIdentifier("discovery.currentSearchApply.batchActivity")
                                }
                            }
                            if !preflightTargets.isEmpty && applications.currentSearchWorkspaceUsage == nil {
                                Text(l10n("Workspace capacity is unavailable. Refresh before preparing this complete search."))
                                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.capacityUnknown")
                                Button(l10n("Refresh application status")) { Task { await applications.refresh() } }
                                    .disabled(applications.busy)
                            } else if !preflightTargets.isEmpty && !capacityReady,
                                      let usage = applications.currentSearchWorkspaceUsage {
                                Text(l10n.format("This search needs {0} new saved jobs, {1} reviews and up to {2} attempts.",
                                    [countText(preflightNewJobs), countText((preflightTargets.count + 19) / 20), countText(preflightTargets.count)]))
                                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                Text(l10n.format("Remaining capacity: {0} jobs, {1} reviews, {2} workspace attempts and {3} service attempts.",
                                    [countText(usage.remainingJobs), countText(usage.remainingPlans), countText(usage.remainingAttempts),
                                     countText(usage.remainingServiceAttempts)]))
                                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.capacityRefused")
                                if newPhoneJobs > applications.remainingPhoneJobSlots {
                                    Text(l10n.format("New links needed on this iPhone: {0}. Available spaces: {1}.",
                                        [countText(newPhoneJobs), countText(applications.remainingPhoneJobSlots)]))
                                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                                        .accessibilityIdentifier("discovery.currentSearchApply.phoneCapacity")
                                }
                                Button(l10n("Refresh application status")) { Task { await applications.refresh() } }
                                    .disabled(applications.busy)
                            }
                            if !frozenTargets.isEmpty && !frozenContextCurrent && !canRereview {
                                Text(l10n("Your profile, CV, connection or search changed. Start this review again."))
                                    .font(.footnote).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.issue")
                            } else if unresolvedSubmission {
                                Text(l10n("Wait for current application receipts before preparing another batch."))
                                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                Button(l10n("Refresh application status")) { Task { await applications.refresh() } }
                                    .disabled(applications.busy)
                            } else if !canRetryInterruptedUpdate
                                && (applications.plan != nil || !applications.availableReviews.isEmpty || !applications.selected.isEmpty) {
                                Text(l10n("Complete or stop the existing review in Apply before starting another batch."))
                                    .font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            if !activeBatch.isEmpty && applications.plan != nil {
                                Button(l10n("Review this batch")) { reviewSheet = true }
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, minHeight: 52)
                                    .foregroundStyle(NativeDesign.actionText)
                                    .background(reviewAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .buttonStyle(.plain)
                                    .disabled(applications.busy)
                                    .accessibilityIdentifier("discovery.currentSearchApply.review")
                            } else if canRetryInterruptedUpdate, let interruptedUpdatePlanID {
                                interruptedReviewControls(planID: interruptedUpdatePlanID)
                            } else if canRereview {
                                Button {
                                    beginRereviewChoices()
                                } label: {
                                    HStack(spacing: 10) {
                                        if restarting || preparing { ProgressView().tint(NativeDesign.actionText) }
                                        else { Image(systemName: "doc.text.magnifyingglass") }
                                        Text(l10n("Review this batch"))
                                            .font(.headline)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.forward")
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                    .foregroundStyle(NativeDesign.actionText)
                                    .padding(.horizontal, 14)
                                    .background(reviewAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(restarting || preparing || applications.busy)
                                .accessibilityIdentifier("discovery.currentSearchApply.rereview")
                            } else if !stopped && !batch.isEmpty && setupAction == nil {
                                Button {
                                    Task { await prepareNext(batch) }
                                } label: {
                                    HStack(spacing: 10) {
                                        if preparing { ProgressView().tint(NativeDesign.actionText) }
                                        else { Image(systemName: "doc.text.magnifyingglass").accessibilityHidden(true) }
                                        Text(l10n.format("Prepare applications ({0})", [countText(batch.count)]))
                                            .font(.headline)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.forward").accessibilityHidden(true)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                    .foregroundStyle(NativeDesign.actionText)
                                    .padding(.horizontal, 14)
                                    .background(reviewAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(preparing || !applications.submissionAvailable || !applications.hasFreshWorkspace
                                    || !consent || stopped || !capacityReady || (!frozenTargets.isEmpty && !canPrepare)
                                    || (frozenTargets.isEmpty && (applications.busy || applications.plan != nil
                                        || !applications.availableReviews.isEmpty || !applications.activePlanIDs.isEmpty
                                        || !applications.selected.isEmpty || applications.approvalResultUnconfirmed
                                        || applications.reconciliationRequired || applications.recoveryIntegrityFailed
                                        || discovery.query != snapshot.query || discovery.currentScope != snapshot.scope
                                        || discovery.searchRevision != snapshot.searchRevision)))
                                .accessibilityIdentifier("discovery.currentSearchApply.prepare")
                            }
                            if let issue, !canRetryInterruptedUpdate,
                               frozenTargets.isEmpty || frozenContextCurrent || savedProfileDiffers {
                                Label(l10n.message(issue), systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("discovery.currentSearchApply.issue")
                            }
                            if !frozenTargets.isEmpty && !stopped && (!pending.isEmpty || unresolvedSubmission) {
                                Button(l10n("Stop this run"), role: .destructive) { Task { await stopRun() } }
                                    .disabled(preparing || applications.busy)
                                    .accessibilityIdentifier("discovery.currentSearchApply.stop")
                            }
                        }
                    }
                    if !manualLinkJobs.isEmpty {
                        Section {
                            ForEach(manualLinkJobs) { job in
                                if let url = MobileApplicationPolicy.jobURL(job.url) {
                                    Link(destination: url) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(job.title).font(.subheadline.weight(.semibold))
                                            Text(job.company).font(.caption).foregroundStyle(.secondary)
                                            if prior.contains(identity(job)) {
                                                Label(l10n("Previous application or attempt"), systemImage: "clock.arrow.circlepath")
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            if let reason = blockedReasons[identity(job)] {
                                                Text(OfficialReceiptCopy.display(reason, arabic: l10n.locale.language.languageCode?.identifier == "ar", translate: { l10n($0) }, format: { l10n.format($0, $1) }, fallback: { l10n.message($0) })).font(.caption).foregroundStyle(.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    }.accessibilityIdentifier("discovery.currentSearchApply.employer.\(job.id)")
                                }
                            }
                        } header: { Text(l10n("Open employer posting")) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(snapshot == nil ? l10n("Review this search") : "")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingCVProfile) {
                NativeApplicationProfileEditor(model: applications, openPickerOnAppear: applications.profile.resumeName.isEmpty)
            }
            .fileImporter(isPresented: $pickingCV, allowedContentTypes: [.pdf], onCompletion: verifyCV)
            .sheet(item: $cvPreview) { preview in
                NavigationStack {
                    VStack(spacing: 0) {
                        Text(verbatim: preview.name)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("discovery.currentSearchApply.cvPreview.name")
                        NativeVerifiedCVDocument(document: preview.document)
                    }
                    .navigationTitle(l10n("CV preview"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(l10n("Done")) { cvPreview = nil }
                                .accessibilityIdentifier("discovery.currentSearchApply.cvPreview.close")
                        }
                    }
                }
            }
            .sheet(isPresented: $showingBatchActivity) {
                if let scope = capturedContext?.scope, let latestSubmittedPlanID {
                    NativeSearchBatchActivity(model: applications, scope: scope, submittedBatches: submittedBatches,
                                              latestPlanID: latestSubmittedPlanID, postings: frozenTargets)
                }
            }
            .sheet(isPresented: $reviewSheet, onDismiss: {
                let profileDiffers = capturedProfile.map { applications.profile != $0 || applications.revision != capturedRevision } ?? false
                let keepOpen = CurrentSearchApplicationPolicy.keepsRunAfterReviewDismiss(
                    searchHeld: searchStillHeld, profileDiffers: profileDiffers, profileUnsaved: profileUnsaved,
                    batchPrepared: !activeBatch.isEmpty, planOpen: applications.plan != nil, runStopped: stopped)
                if !activeBatch.isEmpty && applications.plan == nil && !keepOpen && !canRetryInterruptedUpdate { stopped = true }
            }) {
                NativeApplicationReview(model: applications, manualAppliedURLs: [], onSubmitted: { planID, reviewedReady, reviewedBlocked in
                    // The reviewed plan can disappear after the acknowledged POST; the
                    // prepared batch remains available independently.
                    let preparedIdentities = Set(activeBatch.map(identity))
                    let acceptedReady = reviewedReady.intersection(preparedIdentities)
                    submittedBatches[planID, default: []].formUnion(acceptedReady)
                    if !acceptedReady.isEmpty { latestSubmittedPlanID = planID }
                    completedIdentities.formUnion(activeBatch.map(identity))
                    skippedIdentities.formUnion(activeBatch.filter { !acceptedReady.contains(identity($0)) }.map(identity))
                    blockedReasons.merge(reviewedBlocked) { _, new in new }
                    activeBatch = []
                    activePlanID = nil; stoppedPlanForRereview = nil
                    activeJobIDs = []; activeReadyIdentities = []
                    applications.selected = []
                }, onRequiredProfileEdit: {
                    if applications.plan?["id"]?.string == activePlanID { profileRepairPlanID = activePlanID }
                }, onInterruptedReplacement: { id in
                    if id == activePlanID { interruptedUpdatePlanID = id }
                })
            }
            .sheet(isPresented: $rereviewChoices, onDismiss: {
                if continueRereviewOnDismiss {
                    continueRereviewOnDismiss = false
                    Task { await rereviewPreparedBatch() }
                }
            }) {
                NativeCurrentSearchRereviewChoices(
                    applications: applications, batch: activeBatch, jobIDs: activeJobIDs,
                    includesEmployerChoices: !repairingRequiredProfile, preparationConsent: $rereviewPreparationConsent,
                    canContinue: { rereviewPreparationConfirmed && canRereview }
                ) {
                    guard rereviewPreparationConfirmed, canRereview else { return }
                    continueRereviewOnDismiss = true
                    rereviewChoices = false
                }
            }
            .onChange(of: applications.plan?["id"]?.string) { _ in
                guard let current = applications.plan, let id = current["id"]?.string,
                      !activeBatch.isEmpty, let items = current["items"]?.array.map(\.object),
                      ApplicationPostingIdentity.matchesPreparedBatch(items,
                          batchIdentities: Set(activeBatch.map(identity)), jobs: applications.jobs) else { return }
                let savedIDs = activeBatch.compactMap { savedJob($0)?["id"]?.string }
                guard savedIDs.count == activeBatch.count,
                      Set(savedIDs) == Set(items.compactMap { $0["jobId"]?.string }) else { return }
                activePlanID = id
                stoppedPlanForRereview = nil
                interruptedUpdatePlanID = nil
                activeJobIDs = savedIDs
                activeReadyIdentities = Set(items.filter { $0["state"]?.string == "ready" }
                    .compactMap { ApplicationPostingIdentity.agreedIdentity($0, jobs: applications.jobs) })
            }
            .onChange(of: applications.approvalResultUnconfirmed) { uncertain in
                if uncertain { stopped = true; reviewOwner.invalidate() }
            }
            .onChange(of: preparationSelection) { selection in
                guard frozenTargets.isEmpty, let consentedSelection, consentedSelection != selection else { return }
                resetPreparationConsent()
            }
            .onChange(of: currentCV) { _ in
                cvPreview = nil
                cvIssue = nil
            }
            .onAppear { beginCollection() }
            .onDisappear {
                collectionTask?.cancel()
                cvCheckTask?.cancel()
                if !reviewSheet && !showingBatchActivity {
                    reviewOwner.invalidate()
                    Task { await applications.retireLostSearchReview() }
                }
            }
    }

    @ViewBuilder private func interruptedReviewControls(planID: String) -> some View {
        let openApply = mustCheckApplyBeforeRetry
        let prompt = openApply
            ? "Open Apply to check the current application activity before preparing a review."
            : issue ?? "The review update did not finish. You can retry with your answers."
        Text(l10n.message(prompt))
            .font(.footnote).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("discovery.currentSearchApply.updateIssue")
        Button {
            if openApply { navigation.openTab(2) }
            else { Task { await prepareNext(activeBatch, retryingStoppedReviewID: planID) } }
        } label: {
            Text(l10n(openApply ? "Continue in Apply" : "Retry review"))
                .foregroundStyle(NativeDesign.actionText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.borderedProminent).tint(reviewAccent)
        .disabled(preparing || applications.busy)
        .accessibilityIdentifier(openApply
            ? "discovery.currentSearchApply.continueInApply" : "discovery.currentSearchApply.retryUpdate")
    }

    @MainActor private func verifyCV(_ result: Result<URL, Error>) {
        guard let selected = selectedCV else { return }
        selectedCV = nil
        guard selected == currentCV else { return }
        cvCheckTask = Task {
            defer { cvCheckTask = nil }
            do {
                let url = try result.get()
                cvIssue = nil
                let size = selected.size, fingerprint = selected.fingerprint
                let bytes = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let data = try MobileApplicationPolicy.readResume(at: url)
                    guard data.count == size, ApplicationReadWire.sha256(data) == fingerprint else {
                        throw MobileApplicationError(message: "This PDF differs from the CV in your profile. Choose a matching copy to preview.")
                    }
                    return data
                }.value
                guard !Task.isCancelled, selected == currentCV else { return }
                guard let document = PDFDocument(data: bytes) else {
                    throw MobileApplicationError(message: "This file is not a readable PDF. Choose your CV as a PDF.")
                }
                cvPreview = CVPreview(name: selected.name, document: document)
            } catch {
                guard !Task.isCancelled, selected == currentCV, !MobileApplicationPolicy.isFileSelectionCancelled(error) else { return }
                cvIssue = error.localizedDescription
            }
        }
    }

    @MainActor private func beginCollection() {
        guard snapshot == nil && !collecting else { return }
        collecting = true; issue = nil
        collectionTask = Task {
            do {
                let result = try await discovery.currentSearchApplicationSnapshot()
                if !Task.isCancelled { snapshot = result }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
            collecting = false; collectionTask = nil
        }
    }

    @MainActor private func beginRereviewChoices() {
        guard canRereview, activeJobIDs.count == activeBatch.count, !activeJobIDs.isEmpty else { return }
        for id in activeJobIDs { applications.answers[id] = [:] }
        rereviewPreparationConsent = false
        continueRereviewOnDismiss = false
        rereviewChoices = true
    }

    private func resetPreparationConsent() {
        consentedSelection = nil
        issue = "Your profile, CV or eligible jobs changed. Review the updated details and confirm again."
    }

    @MainActor private func prepareNext(_ offeredBatch: [DiscoveryJob], reusingPreparedBatch: Bool = false,
                                        retryingStoppedReviewID: String? = nil) async {
        let owner = reviewOwner, ownerToken = reviewOwner.token
        func stillOwned() -> Bool { owner.token == ownerToken && !Task.isCancelled }
        let retryingUpdate = retryingStoppedReviewID != nil
        let sameBatch = reusingPreparedBatch || retryingUpdate
        guard let snapshot, consent, !stopped, !preparing, !applications.busy,
              retryingUpdate || applications.hasFreshWorkspace, applications.workspaceScope == snapshot.scope,
              discovery.currentScope == snapshot.scope, discovery.query == snapshot.query,
              discovery.searchRevision == snapshot.searchRevision else { return }
        guard retryingUpdate ? canRetryInterruptedUpdate && activePlanID == retryingStoppedReviewID : applications.selected.isEmpty,
              applications.plan == nil,
              retryingUpdate || applications.availableReviews.isEmpty,
              applications.activePlanIDs.isEmpty, !applications.approvalResultUnconfirmed,
              retryingUpdate || !applications.reconciliationRequired, !applications.recoveryIntegrityFailed else { return }
        preparing = true; issue = nil
        defer { preparing = false }
        let refreshed = await applications.refresh()
        guard refreshed, stillOwned(), applications.submissionAvailable, applications.hasFreshWorkspace,
              applications.workspaceScope == snapshot.scope,
              discovery.currentScope == snapshot.scope, discovery.query == snapshot.query,
              discovery.searchRevision == snapshot.searchRevision else {
            if !retryingUpdate { issue = "No verified Auto Apply connection is active. Use the employer links below." }
            return
        }
        if frozenTargets.isEmpty {
            guard consent else { resetPreparationConsent(); return }
            frozenTargets = candidates
            capturedProfile = applications.profile
            capturedRevision = applications.revision
            capturedContext = applications.workspaceActionContext
        }
        if retryingUpdate && mustCheckApplyBeforeRetry { return }
        guard stillOwned(), frozenContextCurrent,
              applications.selected.isEmpty || (retryingUpdate && applications.selected == Set(activeJobIDs)),
              applications.plan == nil,
              applications.availableReviews.isEmpty, applications.activePlanIDs.isEmpty,
              !applications.approvalResultUnconfirmed, !applications.reconciliationRequired,
              !applications.recoveryIntegrityFailed else {
            issue = "Your profile, CV, connection or search changed. Start this review again."; return
        }
        let reviewingAgain = sameBatch ? Set(activeBatch.map(identity)) : []
        for job in pending where applications.hasPriorApplicationOrMarked(url: job.url) && !reviewingAgain.contains(identity(job)) {
            completedIdentities.insert(identity(job))
            skippedIdentities.insert(identity(job))
        }
        let batch = nextBatch
        guard sameBatch || batch.map(identity) == offeredBatch.map(identity) else {
            issue = "The next batch changed. Review the remaining jobs before continuing."; return
        }
        guard !batch.isEmpty else { return }
        guard capacityReady else {
            issue = applications.currentSearchWorkspaceUsage == nil
                ? "Workspace capacity is unavailable. Refresh before preparing this complete search."
                : "This batch could not be prepared. No application was sent."
            return
        }
        if sameBatch {
            let saved = batch.compactMap(savedJob)
            let savedIDs = saved.compactMap { $0["id"]?.string }
            guard batch.map(identity) == activeBatch.map(identity), saved.count == batch.count,
                  savedIDs == activeJobIDs, saved.allSatisfy({ $0["localOnly"]?.bool != true }),
                  !batch.contains(where: { applications.hasRecordedApplicationMark(url: $0.url) }) else {
                issue = "This batch could not be prepared. No application was sent."
                return
            }
        }
        if let retryingStoppedReviewID,
           !CurrentSearchApplicationPolicy.unsentBatchCanBeReviewedAgain(
                planID: retryingStoppedReviewID, batchIdentities: reviewingAgain, readyIdentities: activeReadyIdentities,
                attempts: applications.attempts, jobs: applications.jobs, allowNoReadyItems: true, afterConfirmedStop: true) {
            issue = "Open Apply to check the current application activity before preparing a review."
            return
        }
        for job in batch where savedJob(job) == nil {
            guard stillOwned(), frozenContextCurrent, applications.hasFreshWorkspace else {
                issue = "Your profile, CV, connection or search changed. Start this review again."; return
            }
            let saved = await applications.addJob(url: job.url, title: job.title, company: job.company,
                location: job.location, country: job.country ?? "", sourceName: job.sourceName, checkedAt: job.checkedAt)
            guard saved, stillOwned(), frozenContextCurrent, let row = savedJob(job), row["localOnly"]?.bool != true else {
                issue = applications.message ?? "This batch could not be prepared. No application was sent."; return
            }
        }
        guard stillOwned(), frozenContextCurrent, applications.hasFreshWorkspace else {
            issue = "Your profile, CV, connection or search changed. Start this review again."; return
        }
        let ids = batch.compactMap { savedJob($0)?["id"]?.string }
        guard ids.count == batch.count, Set(ids).count == ids.count else {
            issue = "This batch could not be prepared. No application was sent."; return
        }
        applications.selected = Set(ids)
        let selectionRevision = applications.selectionRevision
        let searchStore = discovery, searchRevision = snapshot.searchRevision
        let searchScope = snapshot.scope, searchQuery = snapshot.query
        let currentSearch: @MainActor () -> Bool = { [weak owner, weak searchStore] in
            guard let owner, let searchStore else { return false }
            return owner.token == ownerToken && !Task.isCancelled
                && searchStore.searchRevision == searchRevision
                && searchStore.currentScope == searchScope && searchStore.query == searchQuery
        }
        await applications.prepare(searchStillCurrent: currentSearch)
        guard stillOwned(), frozenContextCurrent, let plan = applications.plan, let planID = plan["id"]?.string,
              let items = plan["items"]?.array.map(\.object),
              ApplicationPostingIdentity.matchesPreparedBatch(items, batchIdentities: Set(batch.map(identity)), jobs: applications.jobs) else {
            await applications.retireLostSearchReview()
            if applications.plan == nil {
                applications.clearCurrentSearchSelection(Set(ids), revision: selectionRevision)
            }
            issue = applications.message ?? "This batch could not be prepared. No application was sent."
            return
        }
        activeBatch = batch
        activePlanID = planID
        stoppedPlanForRereview = nil
        interruptedUpdatePlanID = nil
        activeJobIDs = ids
        activeReadyIdentities = Set(items.filter { $0["state"]?.string == "ready" }
            .compactMap { ApplicationPostingIdentity.agreedIdentity($0, jobs: applications.jobs) })
        let hasEligibleItems = items.contains { ApplicationReviewPolicy.eligible($0) }
        let needsInput = items.contains { item in
            guard item["state"]?.string == "blocked" else { return false }
            let reason = item["reason"]?.string
            return !OfficialReceiptCopy.requiredApplicationChoices(reason).isEmpty || !OfficialReceiptCopy.requiredProfileFields(reason).isEmpty
        }
        if !hasEligibleItems && !needsInput && !ApplicationReviewPolicy.waitsForRetry(items) {
            blockedReasons.merge(ApplicationPostingIdentity.reviewSplit(items, jobs: applications.jobs).blocked) { _, new in new }
            await applications.stopReview(planID, onlyIfUnapproved: true)
            guard applications.plan == nil else { issue = applications.message; stopped = true; return }
            completedIdentities.formUnion(batch.map(identity))
            skippedIdentities.formUnion(batch.map(identity))
            activeBatch = []; applications.selected = []
            activePlanID = nil; stoppedPlanForRereview = nil
            activeJobIDs = []; activeReadyIdentities = []
        } else {
            reviewSheet = true
        }
    }

    @MainActor private func rereviewPreparedBatch() async {
        guard canRereview, rereviewPreparationConfirmed, !restarting, !preparing,
              let planID = activePlanID else { return }
        let allowNoReadyItems = repairingRequiredProfile
        restarting = true
        defer { restarting = false }
        issue = nil
        let identities = Set(activeBatch.map(identity))
        let saved = activeBatch.compactMap(savedJob)
        guard identities.count == activeBatch.count, saved.count == activeBatch.count,
              saved.compactMap({ $0["id"]?.string }) == activeJobIDs,
              saved.allSatisfy({ $0["localOnly"]?.bool != true }),
              applications.selected.isEmpty || applications.selected == Set(activeJobIDs),
              !activeBatch.contains(where: { applications.hasRecordedApplicationMark(url: $0.url) }),
              CurrentSearchApplicationPolicy.unsentBatchCanBeReviewedAgain(
                  planID: planID, batchIdentities: identities, readyIdentities: activeReadyIdentities,
                  attempts: applications.attempts, jobs: applications.jobs, allowNoReadyItems: allowNoReadyItems) else {
            issue = "This batch could not be prepared. No application was sent."
            return
        }
        let stopAccepted: Bool
        if stoppedPlanForRereview == planID {
            stopAccepted = await applications.refresh()
        } else {
            stopAccepted = await applications.stopReview(planID, onlyIfUnapproved: true)
            if stopAccepted { stoppedPlanForRereview = planID }
        }
        guard stopAccepted,
              applications.plan == nil, searchStillHeld, savedProfileDiffers, !submissionBlocked,
              CurrentSearchApplicationPolicy.unsentBatchCanBeReviewedAgain(
                  planID: planID, batchIdentities: identities, readyIdentities: activeReadyIdentities,
                  attempts: applications.attempts, jobs: applications.jobs, allowNoReadyItems: allowNoReadyItems),
              applications.attempts.filter({ $0["planId"]?.string == planID }).allSatisfy({ $0["state"]?.string == "cancelled" }) else {
            issue = applications.message ?? "This batch could not be prepared. No application was sent."
            return
        }
        applications.selected = []
        applications.message = nil
        let previousProfile = capturedProfile, previousRevision = capturedRevision, previousContext = capturedContext
        capturedProfile = applications.profile
        capturedRevision = applications.revision
        capturedContext = applications.workspaceActionContext
        await prepareNext(activeBatch, reusingPreparedBatch: true)
        if applications.plan == nil && !activeBatch.isEmpty {
            capturedProfile = previousProfile
            capturedRevision = previousRevision
            capturedContext = previousContext
        }
    }

    @MainActor private func stopRun() async {
        stopped = true
        reviewOwner.invalidate()
        collectionTask?.cancel()
        await applications.retireLostSearchReview()
        guard let capturedContext,
              applications.workspaceScope == capturedContext.scope,
              applications.workspaceActionContext.connection == capturedContext.connection else { return }
        if let id = applications.plan?["id"]?.string, !activeBatch.isEmpty { await applications.stopReview(id) }
        for id in submittedBatches.keys where applications.activePlanIDs.contains(id) {
            await applications.stopReview(id)
        }
    }
}

private struct NativeVerifiedCVDocument: UIViewRepresentable {
    let document: PDFDocument

    final class Coordinator: NSObject, PDFViewDelegate {
        // Viewing a CV never opens a link embedded in the selected document.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.delegate = context.coordinator
        view.document = document
        view.autoScales = true
        view.accessibilityIdentifier = "discovery.currentSearchApply.cvPreview.document"
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private struct NativeCurrentSearchRereviewChoices: View {
    @NativeLocalization private var l10n
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedMessage: String?
    @ObservedObject var applications: NativeApplicationsStore
    let batch: [DiscoveryJob]
    let jobIDs: [String]
    let includesEmployerChoices: Bool
    @Binding var preparationConsent: Bool
    let canContinue: () -> Bool
    let onReview: () -> Void

    var body: some View {
        NavigationStack {
            NativeList {
                Section {
                    Text(l10n("Review this exact batch. Nothing was sent to an employer."))
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Toggle(l10n("I consent to prepare this exact set for review. Nothing is sent until I approve each batch."),
                           isOn: $preparationConsent)
                        .accessibilityIdentifier("discovery.currentSearchApply.rereview.consent")
                }
                ForEach(Array(batch.enumerated()), id: \.offset) { index, job in
                    if jobIDs.indices.contains(index) {
                        let id = jobIDs[index]
                        Section {
                            Text(job.company).font(.subheadline).foregroundStyle(.secondary)
                            if includesEmployerChoices {
                                TextField(l10n("Message to this employer (optional)"), text: Binding(
                                    get: { applications.answers[id]?["comments"]?.string ?? "" },
                                    set: { applications.answers[id, default: [:]]["comments"] = .string($0) }
                                ), axis: .vertical)
                                    .focused($focusedMessage, equals: id)
                                    .accessibilityIdentifier("discovery.currentSearchApply.rereview.message." + id)
                                Picker(l10n("Store and process this application"), selection: choice(id, "consentStore")) {
                                    Text(l10n("Not answered")).tag("")
                                    Text(l10n("I agree")).tag("yes")
                                    Text(l10n("I do not agree")).tag("no")
                                }.accessibilityIdentifier("discovery.currentSearchApply.rereview.consentStore." + id)
                                Picker(l10n("Contact me about future roles"), selection: choice(id, "consentMarketing")) {
                                    Text(l10n("Not answered")).tag("")
                                    Text(l10n("Yes")).tag("yes")
                                    Text(l10n("No")).tag("no")
                                }.accessibilityIdentifier("discovery.currentSearchApply.rereview.consentMarketing." + id)
                            }
                        } header: { Text(job.title) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if focusedMessage != nil {
                    NativeKeyboardDoneBar { focusedMessage = nil }
                }
            }
            .navigationTitle(l10n("Review this batch"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n("Cancel")) { dismiss() }
                        .accessibilityIdentifier("discovery.currentSearchApply.rereview.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onReview) {
                        Label(l10n("Review this batch"), systemImage: "arrow.forward")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!canContinue())
                    .accessibilityLabel(l10n("Review this batch"))
                    .accessibilityIdentifier("discovery.currentSearchApply.rereview.continue")
                }
            }
        }
    }

    private func choice(_ id: String, _ field: String) -> Binding<String> {
        Binding(get: {
            guard let value = applications.answers[id]?[field] else { return "" }
            return value.bool ? "yes" : "no"
        }, set: { choice in
            if choice.isEmpty { applications.answers[id, default: [:]].removeValue(forKey: field) }
            else { applications.answers[id, default: [:]][field] = .bool(choice == "yes") }
        })
    }
}
#endif
