#if os(iOS)
import SwiftUI
import AppIntents
import UIKit
import UniformTypeIdentifiers

enum NativeAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
    var symbol: String { switch self { case .system: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon" } }
    var colorScheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
    @MainActor static var storageKey: String {
        #if DEBUG
        if CareerAppEnvironment.isUIAcceptance {
            return "career.display.appearance.acceptance." + (ProcessInfo.processInfo.environment["CAREER_UI_TEST_ID"] ?? "fixture")
        }
        #endif
        return "career.display.appearance"
    }
}

enum NativeDesign {
    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xff) / 255,
                           green: CGFloat((hex >> 8) & 0xff) / 255,
                           blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }
    private static func adaptive(light: UIColor, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            guard traits.userInterfaceStyle == .dark else { return light.resolvedColor(with: traits) }
            return UIColor(red: CGFloat((dark >> 16) & 0xff) / 255,
                           green: CGFloat((dark >> 8) & 0xff) / 255,
                           blue: CGFloat(dark & 0xff) / 255, alpha: 1)
        })
    }
    static let accent = adaptive(light: 0x5947B5, dark: 0xB8A8FF)
    static let actionFill = accent
    static let actionText = adaptive(light: 0xFFFFFF, dark: 0x17112E)
    static let canvas = adaptive(light: 0xF5F4FA, dark: 0x0B1223)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x151E32)
    static let accentSurface = adaptive(light: 0xEEEAFA, dark: 0x231F3E)
    static let heroInk = adaptive(light: 0x111A35, dark: 0x11182E)
    static let heroViolet = adaptive(light: 0x282B60, dark: 0x292753)
    static let heroText = adaptive(light: 0xFCFAF4, dark: 0xFCFAF4)
    static let heroAction = adaptive(light: 0xE4DFFF, dark: 0xE4DFFF)
    static let heroActionText = adaptive(light: 0x161A38, dark: 0x161A38)
    static let heroArrowBase = adaptive(light: 0xA4ADFF, dark: 0xA4ADFF)
    static let heroPreview = adaptive(light: 0xFFFFFF, dark: 0x202A43)
    static let text = adaptive(light: .label, dark: 0xF4F3FB)
    // Opaque secondary ink keeps small instructions legible on light cards.
    static let muted = adaptive(light: 0x535367, dark: 0xB9C2D8)
    static let warning = adaptive(light: 0x9A4D00, dark: 0xFFB86E)
    static let border = adaptive(light: .separator, dark: 0x343F56)
    static let danger = adaptive(light: 0xAE2838, dark: 0xFFB5C2)
}

// A quiet version of the rising arrow in the app icon. It has no spoken or touch role.
private struct NativeCareerRiseMark: View {
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: width * 0.27, y: height * 0.93))
                    path.addCurve(to: CGPoint(x: width * 0.72, y: height * 0.47),
                                  control1: CGPoint(x: width * 0.40, y: height * 0.58),
                                  control2: CGPoint(x: width * 0.68, y: height * 0.84))
                    path.addLine(to: CGPoint(x: width * 0.74, y: height * 0.88))
                    path.addCurve(to: CGPoint(x: width * 0.43, y: height * 0.93),
                                  control1: CGPoint(x: width * 0.74, y: height * 0.91),
                                  control2: CGPoint(x: width * 0.53, y: height * 0.91))
                    path.closeSubpath()
                }
                .fill(NativeDesign.heroArrowBase)
                Path { path in
                    path.move(to: CGPoint(x: width * 0.07, y: height * 0.92))
                    path.addCurve(to: CGPoint(x: width * 0.46, y: height * 0.56),
                                  control1: CGPoint(x: width * 0.15, y: height * 0.60),
                                  control2: CGPoint(x: width * 0.31, y: height * 0.68))
                    path.addCurve(to: CGPoint(x: width * 0.68, y: height * 0.31),
                                  control1: CGPoint(x: width * 0.59, y: height * 0.54),
                                  control2: CGPoint(x: width * 0.63, y: height * 0.43))
                    path.addLine(to: CGPoint(x: width * 0.57, y: height * 0.23))
                    path.addLine(to: CGPoint(x: width * 0.94, y: height * 0.12))
                    path.addLine(to: CGPoint(x: width * 0.88, y: height * 0.50))
                    path.addLine(to: CGPoint(x: width * 0.77, y: height * 0.41))
                    path.addCurve(to: CGPoint(x: width * 0.50, y: height * 0.76),
                                  control1: CGPoint(x: width * 0.68, y: height * 0.65),
                                  control2: CGPoint(x: width * 0.60, y: height * 0.70))
                    path.addCurve(to: CGPoint(x: width * 0.36, y: height * 0.92),
                                  control1: CGPoint(x: width * 0.42, y: height * 0.77),
                                  control2: CGPoint(x: width * 0.39, y: height * 0.86))
                    path.closeSubpath()
                }
                .fill(NativeDesign.heroText)
            }
        }
        .scaleEffect(x: layoutDirection == .rightToLeft ? -1 : 1, y: 1)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

// These wrappers style only Career Finder's SwiftUI lists and forms.
// No UIKit appearance proxy or browser controller is changed.
struct NativeScrollPalette: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        // Keep the List/Form in one structural position when appearance changes.
        // Branching around content recreates its scroll state while the user is
        // still choosing an appearance. Only the style values change here.
        content
            .scrollContentBackground(colorScheme == .dark ? .hidden : .automatic)
            .background(colorScheme == .dark ? NativeDesign.canvas : Color.clear)
            .foregroundStyle(colorScheme == .dark ? NativeDesign.text : Color.primary,
                             NativeDesign.muted)
            .toolbarBackground(colorScheme == .dark ? AnyShapeStyle(NativeDesign.canvas) : AnyShapeStyle(.bar),
                               for: .navigationBar)
            .toolbarBackground(colorScheme == .dark ? .visible : .automatic,
                               for: .navigationBar)
    }
}

struct NativeList<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        List {
            content.listRowBackground(colorScheme == .dark ? NativeDesign.surface : nil)
                .listRowSeparatorTint(colorScheme == .dark ? NativeDesign.border : nil)
        }.id(layoutDirection).modifier(NativeScrollPalette())
    }
}

struct NativeForm<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        Form {
            content.listRowBackground(colorScheme == .dark ? NativeDesign.surface : nil)
                .listRowSeparatorTint(colorScheme == .dark ? NativeDesign.border : nil)
        }.id(layoutDirection).modifier(NativeScrollPalette())
    }
}

@MainActor
final class NativeCareerNavigation: ObservableObject {
    struct SearchReveal: Equatable {
        enum Destination: Equatable {
            case results(UUID), firstJob(String), applicationReview(UUID), jobAlerts(UUID), savedJobAlerts(UUID)
        }
        let id = UUID()
        let destination: Destination
    }
    struct CVSource: Hashable {
        let scope: PhoneRecordScope
        let id: UUID

        init?(scope: PhoneRecordScope, id: UUID?) {
            guard let id else { return nil }
            self.scope = scope
            self.id = id
        }
    }

    static let chatTab = 4
    @Published var selectedTab = 0
    @Published var showingSettings = false
    @Published var searchNavigationID = UUID()
    @Published var siriResultsScrollRequest: UUID?
    @Published var savedNavigationID: UUID?
    @Published var savedOpportunityPath: [PhoneSavedComparisonKey] = []
    @Published var searchRevealRequest: SearchReveal?
    @Published var applicationActivityRequest: UUID?
    @Published private(set) var cvJobSearch: CVJobSearch?
    #if os(iOS)
    private(set) var cvSearchAdSession = CVSearchAdSession()
    #endif
    @Published private var prefersManualSearch = false
    var showsCVResults: Bool { cvJobSearch != nil && !prefersManualSearch }
    private(set) var cvSource: CVSource?
    private(set) var cvReadWasPartial = false
    private var cvSearchTask: Task<Void, Never>?
    private var requestedCVAction = false

    deinit { cvSearchTask?.cancel() }

    func openSettings() { showingSettings = true }
    func openTab(_ tab: Int) {
        showingSettings = false
        selectedTab = tab
    }
    func requestCVAction() {
        requestedCVAction = true
        openTab(0)
    }
    func takeRequestedCVAction() -> Bool {
        guard requestedCVAction else { return false }
        requestedCVAction = false
        return true
    }
    func openSearchForm() {
        prefersManualSearch = true
        searchNavigationID = UUID()
        openTab(1)
    }
    func openWatchedSearchForm(employerBoardSearchUnavailable: Bool) -> Bool {
        if employerBoardSearchUnavailable {
            prefersManualSearch = false
            searchRevealRequest = nil
            searchNavigationID = UUID()
            openTab(1)
            return false
        }
        openSearchForm()
        return true
    }
    func prepareCVResults(_ search: CVJobSearch, source: CVSource?, partialRead: Bool) {
        guard cvJobSearch !== search || cvSource != source else { return }
        cvSearchTask?.cancel()
        cvSource = source
        cvReadWasPartial = partialRead
        #if os(iOS)
        cvSearchAdSession = CVSearchAdSession()
        #endif
        cvJobSearch = search
        cvSearchTask = Task {
            guard !Task.isCancelled else { return }
            await search.start()
        }
    }

    func openCVResults(_ search: CVJobSearch, selectSearch: Bool = true, partialRead: Bool = false,
                       source: CVSource? = nil) {
        let changeSearch = !showsCVResults || cvJobSearch !== search
        prepareCVResults(search, source: source, partialRead: partialRead)
        if changeSearch {
            prefersManualSearch = false
            searchRevealRequest = nil
            searchNavigationID = UUID()
        }
        if selectSearch { openTab(1) }
    }

    func clearCVResults() {
        guard cvJobSearch != nil else { return }
        cvSearchTask?.cancel()
        cvSearchTask = nil
        if showsCVResults { searchNavigationID = UUID() }
        cvSource = nil
        cvReadWasPartial = false
        cvJobSearch = nil
    }
    func openSaved(_ key: PhoneSavedComparisonKey? = nil) {
        savedOpportunityPath = key.map { [$0] } ?? []
        openTab(3)
    }
    func openFollowUps() {
        savedNavigationID = UUID()
        openSaved()
    }
    func openApplicationActivity() {
        applicationActivityRequest = UUID()
        openTab(2)
    }
    func openSearchResults(_ destination: SearchReveal.Destination) {
        prefersManualSearch = true
        let request = SearchReveal(destination: destination)
        searchNavigationID = request.id
        searchRevealRequest = request
        openTab(1)
    }
}

private extension View {
    @ViewBuilder
    func handleCareerSiriSearch(_ action: @escaping @MainActor (DiscoveryQuery) -> Void) -> some View {
        if #available(iOS 27.0, *) {
            handlesExternalEvents(preferring: [SearchInCareerFinderIntent.persistentIdentifier],
                                  allowing: [SearchInCareerFinderIntent.persistentIdentifier])
                .onAppIntentExecution(SearchInCareerFinderIntent.self) { intent in
                    if let query = try? intent.validatedQuery() { action(query) }
                }
        } else {
            self
        }
    }
}

@MainActor
private struct NativeAcceptanceProvenance: ViewModifier {
    let text: String
    #if DEBUG && targetEnvironment(simulator)
    @EnvironmentObject private var adProvider: SearchAdMobProvider
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if DEBUG
        if CareerAppEnvironment.isUIAcceptance {
            // Give test provenance its own row so UIKit navigation titles cannot draw beneath it.
            VStack(spacing: 0) {
                #if targetEnvironment(simulator)
                let adDemo = CareerAppEnvironment.isAdMobUIAcceptance
                let state = adDemo ? adProvider.demoLoadStatus : ""
                #else
                let adDemo = false
                let state = ""
                #endif
                Text(verbatim: adDemo ? "Google demo · synthetic jobs" : text)
                    .accessibilityValue(adDemo ? state : "")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1).padding(4).frame(maxWidth: .infinity)
                    .background(Color.yellow.opacity(0.2)).accessibilityIdentifier("acceptance.offline")
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct CareerToolOptions {
    var employerLabels: Binding<Bool>
    var postingAnalysis: Binding<Bool>
}

extension EnvironmentValues {
    @Entry var careerToolOptions = CareerToolOptions(employerLabels: .constant(true), postingAnalysis: .constant(true))
}

private struct WorkspaceToolPreferences: ViewModifier {
    @AppStorage private var employerLabels: Bool
    @AppStorage private var postingAnalysis: Bool

    @MainActor init(scope: PhoneRecordScope) {
        let prefix = NativeAppearance.storageKey + ".tools." + scope.toolPreferencesKey
        _employerLabels = AppStorage(wrappedValue: true, prefix + ".employerLabels")
        _postingAnalysis = AppStorage(wrappedValue: true, prefix + ".postingAnalysis")
    }

    func body(content: Content) -> some View {
        content.environment(\.careerToolOptions, CareerToolOptions(employerLabels: $employerLabels, postingAnalysis: $postingAnalysis))
    }
}

@MainActor
struct NativeCareerRoot: View {
    private struct CVReadIdentity: Equatable {
        let source: NativeCareerNavigation.CVSource
        let connection: UUID
    }
    private var l10n: NativeCopy { NativeCopy(locale: (NativeLanguage(rawValue: language) ?? .system).locale) }
    @EnvironmentObject private var store: NativeCareerStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var presentingColorScheme
    @StateObject private var applications = CareerAppEnvironment.applications
    @StateObject private var discovery = CareerAppEnvironment.makeDiscoveryStore()
    @State private var syntheticSearchAdCandidate = CareerAppEnvironment.searchAdCandidate()
    @StateObject private var searchAds = SearchAdMobProvider.shared
    @StateObject private var navigation = NativeCareerNavigation()
    @StateObject private var reminders = FollowUpReminders.shared
    @ObservedObject private var notificationRoutes = CareerNotificationRoutes.shared
    @ObservedObject private var searchAlerts = CareerSearchAlerts.shared
    #if DEBUG
    @State private var acceptanceOpenedSearchAlertID: String?
    @State private var acceptanceOpenedSiriSearch = false
    #endif
    @AppStorage(FollowUpReminders.storageKey) private var remind = false
    @State private var followUpToday = PhoneRecordDay.string(Date())
    private var followUpSchedule: FollowUpSchedule {
        let days = remind ? applications.activeFollowUpDays : []
        return FollowUpSchedule(enabled: remind, days: days, locale: l10n.locale)
    }
    @AppStorage(NativeAppearance.storageKey) private var appearance = NativeAppearance.system.rawValue
    @AppStorage(NativeLanguage.storageKey) private var language = NativeLanguage.system.rawValue
    private var savedCount: Int {
        Set(store.savedJobs.map { MobileApplicationPolicy.savedPresentationIdentity($0.url) }
            + applications.savedOpportunities.compactMap { $0["url"]?.string }.map(MobileApplicationPolicy.savedPresentationIdentity)).count
    }

    private func openStoredNotification(_ id: String) {
        guard notificationRoutes.identifier == id else { return }
        switch CareerNotificationRoute.destination(for: id, activeWatchID: searchAlerts.watch(forNotification: id)?.id,
            watchFileCanRestore: searchAlerts.canStillRestoreWatch) {
        case .savedFollowUp:
            notificationRoutes.identifier = nil
            navigation.openFollowUps()
        case .watchedSearch:
            notificationRoutes.identifier = nil
            guard navigation.openWatchedSearchForm(
                employerBoardSearchUnavailable: CareerDiscoveryStore.publicEmployerBoardSearchUnavailable
            ) else { return }
            Task { await searchAlerts.openWatchedSearch(in: discovery, notificationID: id) }
        case .waitingForWatch:
            break
        case .none:
            notificationRoutes.identifier = nil
        }
    }

    private func openSiriSearch(_ query: DiscoveryQuery) {
        guard !CareerDiscoveryStore.publicEmployerBoardSearchUnavailable else { return }
        discovery.attach(to: applications.workspaceScope)
        discovery.query = query
        navigation.openSearchForm()
        let navigationID = navigation.searchNavigationID
        Task {
            let previousRevision = discovery.searchRevision
            await discovery.search()
            guard navigation.searchNavigationID == navigationID,
                  navigation.selectedTab == 1,
                  discovery.searchRevision != previousRevision,
                  discovery.lastQuery == query,
                  discovery.page != nil,
                  discovery.error == nil,
                  !discovery.restoredResults,
                  !discovery.criteriaChanged else { return }
            navigation.siriResultsScrollRequest = UUID()
        }
    }

    private func openSiriSearchForAcceptance() {
        #if DEBUG
        guard CareerAppEnvironment.isUIAcceptance, !acceptanceOpenedSiriSearch,
              let words = ProcessInfo.processInfo.environment["CAREER_UI_OPEN_SIRI_SEARCH"],
              !words.isEmpty else { return }
        acceptanceOpenedSiriSearch = true
        var query = DiscoveryQuery()
        query.keywords = words
        openSiriSearch(query)
        #endif
    }

    private func openSavedSearchAlertForAcceptance() {
        #if DEBUG
        guard CareerAppEnvironment.isUIAcceptance,
              ProcessInfo.processInfo.environment["CAREER_UI_OPEN_SAVED_SEARCH_ALERT"] == "1",
              let id = searchAlerts.watches.compactMap({ $0.alertRecords?.last }).max(by: { $0.checkedAt < $1.checkedAt })?.id,
              acceptanceOpenedSearchAlertID != id else { return }
        acceptanceOpenedSearchAlertID = id
        notificationRoutes.identifier = id
        #endif
    }

    var body: some View {
        let searchNavigationID = navigation.searchNavigationID
        let cvSource = NativeCareerNavigation.CVSource(scope: applications.workspaceScope, id: applications.searchCVIdentifier)
        let cvReadIdentity = cvSource.map {
            CVReadIdentity(source: $0, connection: applications.workspaceActionContext.connection)
        }
        TabView(selection: $navigation.selectedTab) {
            NavigationStack { NativeShortlistScreen().settingsShortcut() }
                .tabItem { Label(l10n("Start"), systemImage: "square.stack") }.tag(0)
            NavigationStack {
                if navigation.showsCVResults, navigation.cvSource == cvSource, let search = navigation.cvJobSearch {
                    NativeCVJobResults(search: search)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if navigation.cvReadWasPartial {
                                Label(l10n("Only part of your CV could be read. Matches use the details found."), systemImage: "doc.text.magnifyingglass")
                                    .font(.footnote)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal).padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(NativeDesign.accentSurface)
                                    .accessibilityIdentifier("cvResults.partialCV")
                            }
                        }
                        .settingsShortcut()
                } else {
                    NativeDiscoveryScreen(navigationID: searchNavigationID).settingsShortcut()
                }
            }
                .id(searchNavigationID)
                .tabItem { Label(l10n("Search"), systemImage: "magnifyingglass") }.tag(1)
            NavigationStack { NativeApplicationsScreen().settingsShortcut() }
                .tabItem { Label(l10n("Apply"), systemImage: "paperplane") }.tag(2)
            NavigationStack(path: $navigation.savedOpportunityPath) {
                NativeSavedScreen(showFollowUps: navigation.savedNavigationID != nil, followUpToday: followUpToday)
                    .settingsShortcut()
                    .navigationDestination(for: PhoneSavedComparisonKey.self) { key in
                        NativeSavedApplicationDetail(id: key.rowID, startingFrom: key)
                    }
            }
                .id(navigation.savedNavigationID)
                .tabItem { Label(l10n("Saved"), systemImage: "heart") }.tag(3)
                .badge(savedCount)
        }
        .sheet(isPresented: $navigation.showingSettings) {
            // A presented sheet can keep its last override when the
            // preference switches back to System. Follow the host again.
            let scheme = NativeAppearance(rawValue: appearance)?.colorScheme ?? presentingColorScheme
            NavigationStack {
                NativeSettingsScreen().toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n("Done")) { navigation.showingSettings = false }
                            .accessibilityIdentifier("settings.close")
                    }
                }
                .toolbarColorScheme(scheme, for: .navigationBar)
            }
            .preferredColorScheme(scheme)
        }
        .modifier(NativeAcceptanceProvenance(text: l10n("Offline UI acceptance · synthetic data")))
        .environmentObject(store)
        .environmentObject(applications)
        .environmentObject(discovery)
        .environmentObject(searchAds)
        .environment(\.searchAdCandidate,
                     CareerAppEnvironment.isUIAcceptance && !CareerAppEnvironment.isAdMobUIAcceptance
                         ? syntheticSearchAdCandidate : nil)
        .environmentObject(navigation)
        .environmentObject(reminders)
        .handleCareerSiriSearch { openSiriSearch($0) }
        .modifier(WorkspaceToolPreferences(scope: applications.workspaceScope))
        .onReceive(CareerApplicationReviewRoutes.shared.$request.compactMap { $0 }) { _ in
            navigation.openTab(2)
        }
        .onReceive(notificationRoutes.$identifier.compactMap { $0 }.receive(on: RunLoop.main)) { id in
            openStoredNotification(id)
        }
        .onAppear {
            CareerNotificationCategories.install(locale: l10n.locale)
            reminders.update(followUpSchedule)
        }
        .onChange(of: language) { _ in CareerNotificationCategories.install(locale: l10n.locale) }
        .onChange(of: followUpSchedule) { reminders.update($0) }
        .onChange(of: reminders.permissionRevision) { _ in reminders.update(followUpSchedule) }
        .onChange(of: scenePhase) {
            if $0 == .active {
                CareerNotificationCategories.install(locale: l10n.locale)
                followUpToday = PhoneRecordDay.string(Date())
                reminders.update(followUpSchedule)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            followUpToday = PhoneRecordDay.string(Date()); reminders.update(followUpSchedule)
        }
        .tint(.careerAccent)
        .preferredColorScheme(NativeAppearance(rawValue: appearance)?.colorScheme)
        .environment(\.locale, (NativeLanguage(rawValue: language) ?? .system).locale)
        .environment(\.layoutDirection, (NativeLanguage(rawValue: language) ?? .system).direction)
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .onAppear {
            discovery.attach(to: applications.workspaceScope)
            openSavedSearchAlertForAcceptance()
            openSiriSearchForAcceptance()
            if let id = notificationRoutes.identifier { openStoredNotification(id) }
            searchAds.startConsentIfNeeded()
        }
        .sheet(item: $searchAds.reportDestination) { destination in
            NativeSafariBrowser(url: destination.url)
        }
        // Reload and discard publish even when no watches are restored.
        .onReceive(searchAlerts.$watches.receive(on: RunLoop.main)) { _ in
            openSavedSearchAlertForAcceptance()
            if let id = notificationRoutes.identifier { openStoredNotification(id) }
        }
        .modifier(AppleWorkspaceAccess(model: applications))
        .onChange(of: applications.searchCVIdentifier) { _ in
            let currentSource = NativeCareerNavigation.CVSource(scope: applications.workspaceScope, id: applications.searchCVIdentifier)
            if navigation.cvSource != currentSource { navigation.clearCVResults() }
        }
        .onChange(of: applications.workspaceScope) {
            if navigation.cvSource?.scope != $0 { navigation.clearCVResults() }
            discovery.attach(to: $0)
        }
        .task(id: scenePhase == .active ? cvReadIdentity : nil) {
            guard !Task.isCancelled, scenePhase == .active, let cvSource,
                  applications.workspaceScope == cvSource.scope, applications.searchCVIdentifier == cvSource.id else { return }
            if navigation.cvSource != cvSource {
                let connection = applications.workspaceActionContext.connection, locale = l10n.locale
                let saved = await applications.resolveSavedCVSearch { bytes, filename in
                    try await CVProfileReader.retainedJobSearchProjection(bytes: bytes, filename: filename, locale: locale)
                }
                guard !Task.isCancelled, scenePhase == .active,
                      applications.workspaceScope == cvSource.scope, applications.searchCVIdentifier == cvSource.id,
                      applications.workspaceActionContext.connection == connection,
                      navigation.cvSource != cvSource, let saved else { return }
                discovery.attach(to: cvSource.scope)
                let search = discovery.cvJobSearch(for: saved.profile)
                navigation.prepareCVResults(search, source: cvSource, partialRead: saved.isPartial)
            }
        }
        .background {
            if scenePhase == .active, let cvSource, navigation.cvSource == cvSource, let search = navigation.cvJobSearch {
                NativeCVForegroundRefresh(search: search).id(cvSource)
            }
        }
        .onChange(of: scenePhase) { phase in if phase != .active { discovery.saveDraft() } }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await applications.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { break }
                guard !Task.isCancelled else { break }
                if !applications.activePlanIDs.isEmpty { await applications.pollApprovedApplications() }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = store.storageError {
                Label(l10n.message(error), systemImage: "exclamationmark.triangle")
                    .font(.footnote).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14))
                    .accessibilityLabel(l10n.format("Storage problem. {0}", [l10n.message(error)]))
            }
        }
    }
}

private enum NativeStartSheet: String, Identifiable {
    case profile, opportunity, connection
    var id: String { rawValue }
}

struct NativeCVActionLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let icon: String
    var inHero = false

    var body: some View {
        HStack(spacing: 10) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: icon).accessibilityHidden(true)
            }
            Text(verbatim: title)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(dynamicTypeSize.isAccessibilitySize ? .subheadline.weight(.semibold) : .headline)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 52)
        .foregroundStyle(inHero ? NativeDesign.heroActionText : NativeDesign.actionText)
        .background(inHero ? NativeDesign.heroAction : NativeDesign.actionFill,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }
}

private struct NativeShortlistScreen: View {
    @NativeLocalization private var l10n
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var store: NativeCareerStore
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @AppStorage(NativeLanguage.storageKey) private var language = NativeLanguage.system.rawValue
    @State private var sheet: NativeStartSheet?
    @State private var choosingCV = false
    @State private var pickerWorkspace: PhoneWorkspaceActionContext?
    @State private var readingCV = false
    @State private var cvReadID: UUID?
    @State private var cvReadTask: Task<Void, Never>?
    @State private var cvSearchIssue: String?
    @State private var confirmingSearchCVRemoval = false
    @State private var removalTarget: (workspace: PhoneWorkspaceActionContext, context: ApplicationProfileEditContext, id: UUID)?
    @EnvironmentObject private var discovery: CareerDiscoveryStore

    @ViewBuilder private var signIn: some View {
        if !applications.connected && applications.offersHostedLinkedInSignIn {
            NativeStartLogin(model: applications) { sheet = .connection }
        }
    }

    var body: some View {
        let readiness = applications.profileReadiness
        let hasCV = readiness.resumeReady
        let isReady = readiness.nameReady && readiness.emailReady && hasCV
        NativeList {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: dynamicTypeSize.isAccessibilitySize ? 12 : 20) {
                        HStack(alignment: .top, spacing: 12) {
                            Text(l10n(applications.searchCVIdentifier == nil ? "Start with your CV" : "Recent Saudi jobs"))
                                .font(dynamicTypeSize.isAccessibilitySize ? .footnote.weight(.bold) : .title.weight(.bold))
                                .foregroundStyle(NativeDesign.heroText)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            if !dynamicTypeSize.isAccessibilitySize {
                                NativeCareerRiseMark()
                                    .frame(width: 84, height: 78)
                            }
                        }
                        Button {
                            findJobsFromCV()
                        } label: {
                            NativeCVActionLabel(
                                title: l10n(applications.searchCVIdentifier == nil ? "Find jobs from my CV" : "View search results"),
                                icon: applications.searchCVIdentifier == nil ? "doc.badge.plus" : "magnifyingglass",
                                inHero: true)
                        }
                        .buttonStyle(.borderless)
                        .disabled(readingCV)
                        .opacity(readingCV ? 0.65 : 1)
                        .accessibilityIdentifier("home.addCV")
                    }
                    .padding(dynamicTypeSize.isAccessibilitySize ? 12 : 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [NativeDesign.heroInk, NativeDesign.heroViolet],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    if readingCV || applications.readingSavedCV {
                        ProgressView(l10n("Reading your CV…")).accessibilityIdentifier("home.readingCV")
                    }
                    if let cvSearchIssue = cvSearchIssue ?? applications.savedCVSearchIssue {
                        Text(l10n.message(cvSearchIssue))
                            .foregroundStyle(NativeDesign.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.updatesFrequently)
                            .accessibilityIdentifier("home.cvSearchIssue")
                    }
                    if let id = applications.searchCVIdentifier,
                       navigation.cvSource == NativeCareerNavigation.CVSource(scope: applications.workspaceScope, id: id),
                       let search = navigation.cvJobSearch {
                        NativeStartCVPreview(search: search, partialRead: navigation.cvReadWasPartial)
                    }
                    if applications.searchCVIdentifier == nil {
                        HStack(alignment: .top, spacing: 12) {
                            if !dynamicTypeSize.isAccessibilitySize {
                                ZStack(alignment: .bottomTrailing) {
                                    Image(systemName: "doc.text").font(.title3)
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .offset(x: 4, y: 2)
                                }
                                .frame(width: 26, height: 27)
                                .foregroundStyle(NativeDesign.accent)
                                .accessibilityHidden(true)
                            }
                            Text(l10n("PDF, DOCX, image or text. Your iPhone fills in details it finds and searches Saudi jobs. Only job titles and related or translated terms go to Headcount Labs."))
                                .font(.subheadline)
                                .foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("home.cvFirstUse")
                        }
                        .padding(.horizontal, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if let filename = applications.searchCVFilename {
                Section(l10n("Saved search CV")) {
                    Menu {
                        Button(l10n("Choose another CV"), action: chooseCV)
                            .accessibilityIdentifier("home.changeSearchCV")
                        Button(l10n("Remove saved search CV"), role: .destructive) {
                            if let id = applications.searchCVIdentifier {
                                removalTarget = (applications.workspaceActionContext, applications.editContext, id)
                                confirmingSearchCVRemoval = true
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text")
                                .font(.title3)
                                .foregroundStyle(NativeDesign.accent)
                                .frame(width: 28)
                                .accessibilityHidden(true)
                            Text(verbatim: filename)
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(NativeDesign.accent)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .disabled(readingCV)
                    .accessibilityIdentifier("home.savedSearchCV")
                }
            }
            if !isReady { signIn }
            Section(l10n("Profile and résumé")) {
                Button { sheet = .profile } label: {
                    Label(l10n(applications.profile.hasContent ? applications.profileReadiness.nextAction : "Set up my profile"),
                          systemImage: "person.crop.rectangle")
                        .font(.subheadline.weight(.medium))
                        .tint(NativeDesign.accent)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.accessibilityIdentifier("home.applicationProfile")
                if hasCV {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "doc.richtext")
                            .font(.title3)
                            .foregroundStyle(NativeDesign.accent)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l10n("Application PDF"))
                                .font(.caption).foregroundStyle(NativeDesign.muted)
                                .accessibilityIdentifier("home.applicationPDFLabel")
                            Text(verbatim: "\u{2068}" + applications.profile.resumeName + "\u{2069}")
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(Text(verbatim: applications.profile.resumeName))
                                .accessibilityIdentifier("home.applicationPDFFilename")
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            if isReady { signIn }
            Section(l10n("Opportunities")) {
                Button { sheet = .opportunity } label: {
                    Label(l10n(applications.opportunityDraft.hasContent ? "Continue job draft" : "Add a job link"), systemImage: "link")
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.subheadline.weight(.medium))
                        .tint(NativeDesign.accent)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.accessibilityIdentifier("home.addOpportunity")
                if !applications.availableReviews.isEmpty {
                    Button { navigation.selectedTab = 2 } label: {
                        Label(l10n("Continue application review"), systemImage: "paperplane")
                    }
                }
            }
            Section {
                Picker(l10n("Language"), selection: $language) {
                    ForEach(NativeLanguage.allCases) { option in Text(l10n(option.title)).tag(option.rawValue) }
                }.pickerStyle(.menu).accessibilityIdentifier("home.language")
                NavigationLink(l10n("Application preparation checklist")) { NativePlanScreen() }
            }
        }
        .nativeList()
        .navigationTitle(l10n("Career Finder"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(colorScheme, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .fileImporter(isPresented: $choosingCV, allowedContentTypes: CVProfileReader.searchFileTypes, onCompletion: findJobs)
        .onAppear(perform: takeRequestedCVAction)
        .onChange(of: navigation.selectedTab) { tab in
            if tab == 0 { takeRequestedCVAction() }
        }
        .onChange(of: applications.workspaceActionContext.connection) { _ in
            cancelCVRead()
            cvSearchIssue = nil
            choosingCV = false
            pickerWorkspace = nil
            confirmingSearchCVRemoval = false
        }
        .confirmationDialog(l10n("Remove the saved search CV from this workspace?"), isPresented: $confirmingSearchCVRemoval,
                            titleVisibility: .visible, presenting: removalTarget) { target in
            Button(l10n("Remove saved search CV"), role: .destructive) {
                guard applications.workspaceActionContext.connection == target.workspace.connection,
                      applications.workspaceScope == target.workspace.scope, applications.searchCVIdentifier == target.id else { return }
                if applications.removeSearchCV(context: target.context) {
                    navigation.clearCVResults()
                    cvSearchIssue = nil
                } else {
                    cvSearchIssue = applications.message
                }
            }
        } message: { _ in
            if hasCV { Text(l10n("Your profile and application PDF stay unchanged.")) }
        }
        .sheet(item: $sheet) { destination in
            switch destination {
            case .profile: NativeApplicationProfileEditor(model: applications)
            case .opportunity: NativeOpportunityEditor(model: applications)
            case .connection: NativeApplicationConnection(model: applications, showCodeFirst: true)
            }
        }
    }

    private func cancelCVRead() {
        // A retired read may finish late; only its current ticket can change the UI.
        cvReadID = nil
        cvReadTask?.cancel()
        cvReadTask = nil
        readingCV = false
    }

    private func chooseCV() {
        cvSearchIssue = nil
        pickerWorkspace = applications.workspaceActionContext
        choosingCV = true
    }

    private func findJobsFromCV() {
        guard !readingCV else { return }
        cvSearchIssue = nil
        if let saved = applications.savedCVSearch {
            let source = NativeCareerNavigation.CVSource(scope: applications.workspaceScope, id: applications.searchCVIdentifier)
            let search = navigation.cvSource == source ? navigation.cvJobSearch : nil
            let current = search ?? discovery.cvJobSearch(for: saved.profile, includeSaudiBoards: !CareerAppEnvironment.isUIAcceptance)
            open(current, partialRead: saved.isPartial)
            return
        }
        if let id = applications.searchCVIdentifier {
            let workspace = applications.workspaceActionContext
            guard let source = NativeCareerNavigation.CVSource(scope: applications.workspaceScope, id: id) else { return }
            let locale = l10n.locale, readID = UUID()
            readingCV = true
            cvReadID = readID
            cvReadTask = Task {
                defer {
                    if cvReadID == readID {
                        readingCV = false
                        cvReadID = nil
                        cvReadTask = nil
                    }
                }
                let saved = await applications.resolveSavedCVSearch { bytes, filename in
                    try await CVProfileReader.retainedJobSearchProjection(bytes: bytes, filename: filename, locale: locale)
                }
                guard cvReadID == readID, !Task.isCancelled,
                      applications.workspaceScope == source.scope, applications.searchCVIdentifier == source.id,
                      applications.workspaceActionContext.connection == workspace.connection else { return }
                guard let saved else {
                    cvSearchIssue = applications.savedCVSearchIssue
                    return
                }
                let existing = navigation.cvSource == source ? navigation.cvJobSearch : nil
                open(existing ?? discovery.cvJobSearch(for: saved.profile), partialRead: saved.isPartial)
            }
            return
        }
        chooseCV()
    }

    private func takeRequestedCVAction() {
        if navigation.takeRequestedCVAction() { findJobsFromCV() }
    }

    private func findJobs(_ selection: Result<URL, Error>) {
        guard !readingCV, let workspace = pickerWorkspace else { return }
        pickerWorkspace = nil
        guard applications.workspaceActionContext.connection == workspace.connection,
              applications.workspaceScope == workspace.scope else { return }
        cvSearchIssue = nil
        readingCV = true
        let readID = UUID()
        cvReadID = readID
        let context = applications.editContext
        let original = applications.profile
        let previousSource = applications.searchCVIdentifier
        let locale = l10n.locale
        let useApple = !CareerAppEnvironment.isUIAcceptance
        cvReadTask = Task {
            defer {
                if cvReadID == readID {
                    readingCV = false
                    cvReadID = nil
                    cvReadTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                let url = try selection.get()
                let reader = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try await CVProfileReader.importForJobSearch(at: url, locale: locale, useAppleIntelligence: useApple)
                }
                let imported = try await withTaskCancellationHandler(operation: {
                    try await reader.value
                }, onCancel: {
                    reader.cancel()
                })
                guard cvReadID == readID, !Task.isCancelled,
                      applications.workspaceActionContext.connection == workspace.connection,
                      applications.workspaceScope == workspace.scope, discovery.currentScope == workspace.scope else { return }
                guard applications.searchCVIdentifier == previousSource else {
                    cvSearchIssue = "The workspace or profile changed. Reopen your CV to try again."
                    return
                }
                if imported.suggestions?.isObviousBlankTemplate == true {
                    cvSearchIssue = "This looks like a blank CV. Choose a filled copy."
                    return
                }
                let search = discovery.cvJobSearch(for: imported.searchProfile, includeSaudiBoards: !CareerAppEnvironment.isUIAcceptance)
                guard let details = imported.suggestions, search.hasCVRole || details.supportsBroadJobSearch else {
                    cvSearchIssue = imported.missingDetailsMessage
                    return
                }
                guard details.matchesSavedIdentity(in: original) else {
                    cvSearchIssue = "The name or email in this CV differs from your saved profile. Review your profile before importing it."
                    return
                }
                let applicationPDFEmpty = original.resumeName.isEmpty && original.resumeSHA256 == nil && original.resumeData == nil
                let savedSearchMatchesApplicationPDF = applications.applicationPDFMatchesSearchCV
                let replaceApplicationPDF = imported.isPDF && !original.resumeRemoved
                    && (applicationPDFEmpty || savedSearchMatchesApplicationPDF)
                let keepSeparatePDF = !replaceApplicationPDF && ApplicationProfileReadiness(profile: original).resumeReady
                var draft = details.fillingApplicationProfile(original, identityProfile: original,
                    sameSavedSearchFile: applications.matchesSearchCVBytes(imported.sourceBytes),
                    separateSearchImport: keepSeparatePDF,
                    legacySearchFingerprint: applications.legacySeparateSearchFingerprint,
                    legacyPrimaryApplicationPDF: applications.legacyPrimaryApplicationPDF)
                if replaceApplicationPDF {
                    try draft.selectResume(imported.sourceBytes, filename: url.lastPathComponent)
                    if draft.cvSections.isEmpty { draft.cvSections = details.sections }
                    if let digest = draft.resumeSHA256 { draft.completeCVAutofill(for: digest) }
                }
                guard applications.keepCVImport(draft, sourceName: url.lastPathComponent, sourceBytes: imported.sourceBytes,
                                                searchProfile: imported.searchProfile, isPartial: imported.isPartial,
                                                context: context, originalProfile: original,
                                                nameForReview: details.nameForReview) else {
                    cvSearchIssue = applications.message
                    return
                }
                open(search, partialRead: imported.isPartial)
            } catch {
                if cvReadID == readID, !Task.isCancelled,
                   applications.workspaceActionContext.connection == workspace.connection,
                   applications.workspaceScope == workspace.scope, !MobileApplicationPolicy.isFileSelectionCancelled(error) {
                    cvSearchIssue = error.localizedDescription
                }
            }
        }
    }

    private func open(_ search: CVJobSearch, partialRead: Bool) {
        let selectSearch = !navigation.showingSettings && [0, 1].contains(navigation.selectedTab)
        if selectSearch { CareerSearchAlerts.shared.clearOpenedAlert() }
        let source = NativeCareerNavigation.CVSource(scope: applications.workspaceScope, id: applications.searchCVIdentifier)
        navigation.openCVResults(search, selectSearch: selectSearch, partialRead: partialRead, source: source)
    }
}

private struct NativeCVForegroundRefresh: View {
    @ObservedObject var search: CVJobSearch

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: search.paginationRevision) {
                await search.refreshWhenDue(after: search.incomplete ? SearchAlertSchedule.failedRetry : SearchAlertSchedule.interval)
            }
    }
}

private struct NativeStartCVPreview: View {
    @NativeLocalization private var l10n
    @ObservedObject var search: CVJobSearch
    let partialRead: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if partialRead {
                Label(l10n("Only part of your CV could be read. Matches use the details found."), systemImage: "doc.text.magnifyingglass")
                    .font(.footnote)
                    .foregroundStyle(NativeDesign.warning)
                    .accessibilityIdentifier("home.cvPartialRead")
            }
            if !search.hasCVRole {
                Text(l10n("We couldn’t identify a job title in your CV."))
                    .font(.footnote)
                    .foregroundStyle(NativeDesign.muted)
            }
            if search.isLoading || search.isAwaitingInitialSearch {
                ProgressView(l10n("Checking Saudi job listings…"))
            } else {
                if let warning = search.coverageWarning {
                    Text(l10n(warning))
                        .font(.footnote)
                        .foregroundStyle(NativeDesign.warning)
                        .accessibilityIdentifier("home.cvCoverageWarning")
                }
                if !search.results.isEmpty {
                    LabeledContent(l10n("Loaded results"), value: CurrentSearchApplicationPolicy.countText(search.results.count, locale: l10n.locale))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("home.cvLoadedCount")
                    Divider()
                    ForEach(Array(search.previewResults.enumerated()), id: \.element.id) { index, result in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: result.job.title)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("home.cvTitle." + String(index))
                            Text(l10n(result.basis.shortLabelKey))
                                .font(.caption)
                                .foregroundStyle(NativeDesign.muted)
                        }
                        if index < search.previewResults.count - 1 { Divider() }
                    }
                    Text(NativeJobSourceCredit.headcount { l10n($0) })
                        .font(.caption)
                        .foregroundStyle(NativeDesign.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !search.incomplete {
                    Text(l10n(search.emptyMessage))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("home.cvEmpty")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(NativeDesign.text)
        .background(NativeDesign.heroPreview, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct NativeCriteriaSection: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    @State private var editing = false
    var body: some View {
        Section {
            Text(l10n.criteriaSummary(store.workspace.profile)).font(.subheadline)
            Button(l10n("Edit criteria")) { editing = true }
        } header: { Text(l10n("Local planning preferences")) } footer: {
            Text(l10n("These separate planning notes stay on this device. They do not replace your application profile or go to employers."))
        }
        .sheet(isPresented: $editing) { NativeProfileEditor(profile: store.workspace.profile) }
    }
}

private struct NativeSavedScreen: View {
    @NativeLocalization private var l10n
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var store: NativeCareerStore
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @EnvironmentObject private var reminders: FollowUpReminders
    @AppStorage(FollowUpReminders.storageKey) private var remind = false
    @State private var query = ""
    @State private var sort: NativeSavedSort = .title
    @State private var groupByEmployer = false
    @State private var city: String?
    @State private var adding = false
    let followUpToday: String
    @State private var filter: NativeSavedFilter
    init(showFollowUps: Bool = false, followUpToday: String) {
        self.followUpToday = followUpToday
        _filter = State(initialValue: showFollowUps ? .followUps : .active)
    }
    @State private var comparisonSelection: [PhoneSavedComparisonKey] = []
    @State private var comparisonSheet: NativeSavedComparisonSelection?
    private var jobs: [CareerJob] { legacyJobs(matching: NativeSavedSearch.terms(query)) }
    private func legacyJobs(matching requested: [String]) -> [CareerJob] {
        store.savedJobs.filter { job in
            let status = store.status(for: job)
            guard filter.includes(closed: status == "Closed / not pursuing") else { return false }
            let spoken = status == "Not started" ? "" : l10n(status)
            return nativeMatches(job, terms: requested, note: store.applicationRecords[job.id]?.receiptNote ?? "", status: spoken)
                && filter != .followUps
                && (filter != .applied || ["Applied", "Interviewing", "Offer received"].contains(status))
        }
    }
    private var applicationJobs: [NativeApplicationRow] { applicationRows(matching: NativeSavedSearch.terms(query)) }
    private func trackingStageRank(_ row: NativeApplicationRow) -> Int {
        let active = applications.recordVersions(for: row.value).filter { !$0.archived }
        if active.count > 1 { return PhoneApplicationStage.allCases.count }
        return active.first.flatMap { PhoneApplicationStage.allCases.firstIndex(of: $0.stage) } ?? 0
    }
    private func applicationRows(matching requested: [String]) -> [NativeApplicationRow] {
        applications.savedOpportunities.compactMap { NativeApplicationRow($0) }.filter { row in
            // Use the same scoped records already available from this row's detail view.
            let active = applications.recordVersions(for: row.value).filter { !$0.archived }
            // Conflicting current records stay visible until the user chooses a version.
            guard filter.includes(closed: active.count == 1 && active.first?.stage == .closed) else { return false }
            let notes = active.map(\.note)
            let stages = active.map { l10n($0.stage.title) }
            let metadata = ["title", "company", "location"].compactMap { row.value[$0]?.string }
            return NativeSavedSearch.matches(metadata + notes + stages, terms: requested)
                && (filter != .applied || applications.hasVisibleAppliedRecord(row.value))
                && (filter != .followUps || applications.followUpDay(for: row.value) != nil)
        }.sorted { left, right in
            if filter == .followUps {
                let a = applications.followUpDay(for: left.value) ?? "", b = applications.followUpDay(for: right.value) ?? ""
                if a != b { return a < b }
            }
            return (left.value["title"]?.string ?? "").localizedStandardCompare(right.value["title"]?.string ?? "") == .orderedAscending
        }
    }
    private var followUpFootnote: String {
        if !remind {
            return "Overdue first. Turn on reminders in Settings for upcoming 9 AM alerts."
        }
        if reminders.denied {
            return "Overdue first. Allow notifications in iPhone Settings for upcoming 9 AM alerts."
        }
        if reminders.schedulingFailed {
            return "Overdue first. Some reminders could not be scheduled. Reopen the app to retry."
        }
        return "Overdue first. With notifications on, reminders arrive at 9 AM local time. Past alert times are skipped."
    }
    private var savedEmptyRecovery: NativeSavedEmptyRecovery? {
        guard applicationJobs.isEmpty, jobs.isEmpty else { return nil }
        return NativeSavedEmptyRecovery.decide(filter: filter, query: query,
            currentFilterHasRowsWithoutQuery: !legacyJobs(matching: []).isEmpty || !applicationRows(matching: []).isEmpty)
    }
    private var comparisonControls: some View {
        let number = IntegerFormatStyle<Int>.number.locale(l10n.locale)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(l10n.format("{0} of {1} selected", [comparisonSelection.count.formatted(number), 2.formatted(number)]))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("saved.comparison.count")
                Spacer(minLength: 0)
                Button {
                    comparisonSelection = []
                } label: {
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: "xmark")
                        } else {
                            Text(l10n("Clear selection"))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.subheadline)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.careerAccent)
                .accessibilityLabel(l10n("Clear selection"))
                .accessibilityIdentifier("saved.comparison.clear")
            }
            if comparisonSelection.count == 2 {
                Button {
                    comparisonSheet = NativeSavedComparisonSelection(keys: comparisonSelection)
                } label: {
                    Text(l10n("Compare two")).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(NativeDesign.actionText)
                .background(NativeDesign.actionFill, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("saved.comparison.open")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("saved.comparison.controls")
    }
    private func organizationSummary(includeUngrouped: Bool) -> String {
        var parts = [l10n(sort.rawValue)]
        if groupByEmployer || (includeUngrouped && sort != .trackingStage) {
            parts.append(l10n(groupByEmployer ? "Grouped by employer" : "No grouping"))
        }
        if let city { parts.append(l10n(city)) }
        return parts.joined(separator: " · ")
    }
    private func organizationMenu(cities: [String]) -> some View {
        Menu {
            Picker(l10n("Sort by"), selection: $sort) {
                ForEach(NativeSavedSort.allCases) { Text(l10n($0.rawValue)).tag($0) }
            }
            .pickerStyle(.inline)
            Toggle(l10n("Group by employer"), isOn: $groupByEmployer)
            if !cities.isEmpty || city != nil {
                Menu(l10n("City")) {
                    Picker(l10n("City"), selection: $city) {
                        Text(l10n("Any location")).tag(nil as String?)
                        ForEach(cities, id: \.self) { Text(l10n($0)).tag(Optional($0)) }
                    }
                    .pickerStyle(.inline)
                }
                .accessibilityIdentifier("saved.city")
            }
            Button(l10n("Reset organization")) { sort = .title; groupByEmployer = false; city = nil }
                .disabled(sort == .title && !groupByEmployer && city == nil)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(l10n("Sort by"))
                        .font(.subheadline)
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Label(l10n("Organize saved jobs"), systemImage: "arrow.up.arrow.down")
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(organizationSummary(includeUngrouped: !dynamicTypeSize.isAccessibilitySize))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(l10n("Organize saved jobs"))
        .accessibilityValue(organizationSummary(includeUngrouped: true))
        .accessibilityIdentifier("saved.organization")
    }
    private func employerHeading(_ employer: String, count: Int, id: String) -> some View {
        Text(l10n.format("{0} · {1}", [employer.isEmpty ? l10n("Employer not recorded") : employer,
            count.formatted(.number.locale(l10n.locale))]))
            .textCase(nil).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(id)
    }
    var body: some View {
        if #available(iOS 26.0, *), dynamicTypeSize.isAccessibilitySize {
            savedList.searchToolbarBehavior(.minimize)
        } else {
            savedList
        }
    }
    private var savedList: some View {
        let opportunities = applications.savedOpportunities
        let planningJobs = store.savedJobs
        let applicationRows = applicationJobs
        let earlierRows = jobs
        let cityFilter = NativeCVResultCityFilter(city: filter == .followUps ? nil : city)
        var cityMatches: [String: [String: Bool]] = [:]
        func matchesCity(_ location: String, country: String? = nil) -> Bool {
            guard cityFilter.isActive else { return true }
            let countryKey = country ?? ""
            if let match = cityMatches[location]?[countryKey] { return match }
            let match = cityFilter.includes(location: location, country: country)
            cityMatches[location, default: [:]][countryKey] = match
            return match
        }
        let visibleRows = applicationRows.filter { matchesCity($0.value["location"]?.string ?? "", country: $0.value["country"]?.string) }
        let visibleEarlierRows = earlierRows.filter { matchesCity($0.location) }
        var cities = filter == .followUps ? [] : NativeCVResultCityFilter.choices(locations:
            opportunities.map { ($0["location"]?.string ?? "", $0["country"]?.string) } + planningJobs.map { ($0.location, nil) })
        if let city, !cities.contains(city) { cities.append(city) }
        let stageRanks: [String: Int] = sort == .trackingStage
            ? Dictionary(visibleRows.map { ($0.id, trackingStageRank($0)) }, uniquingKeysWith: { first, _ in first }) : [:]
        // Follow-ups keeps its existing global overdue-first ordering, regardless of organization choices.
        let organizedGroups = filter == .followUps
            ? (visibleRows.isEmpty ? [] : [NativeSavedGroup(id: "all", employer: nil, rows: visibleRows)])
            : NativeSavedOrganization.groups(visibleRows, sort: sort, grouped: groupByEmployer, locale: l10n.locale,
                title: { $0.value["title"]?.string ?? "" }, employer: { $0.value["company"]?.string ?? "" }, identity: { $0.id },
                stageRank: { stageRanks[$0.id] ?? 0 })
        let showsStageSections = filter != .followUps && sort == .trackingStage && !groupByEmployer
        let visibleGroups: [NativeSavedGroup<NativeApplicationRow>]
        if showsStageSections, let orderedRows = organizedGroups.first?.rows {
            let rowsByStage = Dictionary(grouping: orderedRows) { stageRanks[$0.id, default: 0] }
            visibleGroups = rowsByStage.keys.sorted().map { rank in
                NativeSavedGroup(id: "stage-\(rank)", employer: nil, rows: rowsByStage[rank, default: []])
            }
        } else {
            visibleGroups = organizedGroups
        }
        let earlierGroups = NativeSavedOrganization.groups(visibleEarlierRows, sort: sort, grouped: groupByEmployer, locale: l10n.locale,
            title: { $0.title }, employer: { $0.company }, identity: { $0.id },
            stageRank: { NativeCareerStore.statuses.firstIndex(of: store.status(for: $0)) ?? NativeCareerStore.statuses.count })
        let choices = applications.savedComparisonChoices
        let showsComparison = !choices.isEmpty && !comparisonSelection.isEmpty
        return NativeList {
            if !dynamicTypeSize.isAccessibilitySize && NativeSavedSearch.terms(query).isEmpty
                && (!opportunities.isEmpty || !planningJobs.isEmpty) {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "bookmark.fill")
                            .font(.title3)
                            .foregroundStyle(NativeDesign.accent)
                            .frame(width: 44, height: 44)
                            .background(NativeDesign.heroPreview, in: RoundedRectangle(cornerRadius: 13))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l10n("Saved jobs"))
                                .accessibilityIdentifier("saved.introduction")
                                .font(.title3.weight(.bold)).foregroundStyle(NativeDesign.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text(l10n("Review saved roles, follow-ups and private notes."))
                                .font(.subheadline).foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            Section {
                Picker(selection: $filter) {
                    ForEach(NativeSavedFilter.allCases) { Text(l10n($0.rawValue)).tag($0) }
                } label: {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Label(l10n("Show"), systemImage: "line.3.horizontal.decrease")
                    }
                }
                .pickerStyle(.menu)
                .accessibilityLabel(l10n("Show"))
                .accessibilityValue(l10n(filter.rawValue))
                .accessibilityIdentifier("saved.filter")
                if filter != .followUps && (!opportunities.isEmpty || !planningJobs.isEmpty) {
                    organizationMenu(cities: cities)
                }
            }
            if opportunities.isEmpty && planningJobs.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        NativeEmpty(title: "No saved jobs yet",
                                    message: "Add a job link or save a match from your CV results.",
                                    icon: "heart")
                        Button { navigation.openTab(0) } label: {
                            Label(l10n("Back to Start"), systemImage: "house")
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(NativeDesign.actionText)
                                .background(NativeDesign.actionFill, in: RoundedRectangle(cornerRadius: 13))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        Button { adding = true } label: {
                            Label(l10n(applications.opportunityDraft.hasContent ? "Continue job draft" : "Add a job link"),
                                  systemImage: "link")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(NativeDesign.accent)
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(NativeDesign.accent.opacity(0.45), lineWidth: 1))
                        .accessibilityIdentifier("saved.addJobLink")
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            } else if let recovery = savedEmptyRecovery {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        NativeEmpty(title: recovery.title, message: recovery.message,
                                    icon: recovery == .noSavedFollowUps ? "calendar" : "magnifyingglass")
                        Button {
                            query = ""
                            if recovery.resetsFilterToAll { filter = .all; city = nil }
                        } label: {
                            Text(l10n(recovery.buttonTitle))
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier(recovery.resetsFilterToAll ? "saved.empty.showAll" : "saved.empty.clearQuery")
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            } else if visibleRows.isEmpty && visibleEarlierRows.isEmpty && cityFilter.isActive {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        NativeEmpty(title: NativeSavedEmptyRecovery.noMatchesClearQuery.title,
                                    message: "Your saved roles are still here. Try another location.",
                                    icon: "mappin.and.ellipse")
                        Button { city = nil } label: {
                            Text(l10n("Any location"))
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("saved.empty.clearCity")
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            ForEach(visibleGroups) { group in
                Section {
                    ForEach(group.rows) { row in
                        VStack(alignment: .leading, spacing: 6) {
                        NavigationLink { NativeSavedApplicationDetail(id: row.id) } label: {
                            HStack(alignment: .top, spacing: 12) {
                                if !dynamicTypeSize.isAccessibilitySize {
                                    Image(systemName: "briefcase.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(NativeDesign.accent)
                                        .frame(width: 40, height: 40)
                                        .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(row.value["title"]?.string ?? l10n("Opportunity")).font(.headline).fixedSize(horizontal: false, vertical: true)
                                    Text(row.value["company"]?.string ?? "").font(.subheadline).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let location = row.value["location"]?.string, !location.isEmpty {
                                        Text(spokenListingLocation(location, l10n)).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Label(l10n(row.value["recordOnly"]?.bool == true ? "Your application record" : row.value["localOnly"]?.bool == true ? "Saved on this phone" : "Saved with application service"), systemImage: "bookmark")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if applications.recordVersions(for: row.value).filter({ !$0.archived }).count > 1 {
                                        Label(l10n("Compare your private records"), systemImage: "doc.on.doc").font(.caption)
                                            .fixedSize(horizontal: false, vertical: true)
                                    } else if let record = applications.currentRecord(for: row.value) {
                                        Text(l10n.format("You marked: {0}", [l10n(record.stage.title)])).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if let day = applications.followUpDay(for: row.value) {
                                        Text(l10n.format(PhoneRecordDay.followUpCaption(day, today: followUpToday), [l10n.civilDate(day)]))
                                            .font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }.padding(.vertical, 5)
                        }
                        .accessibilityIdentifier("saved.row." + row.id)
                        if let key = choices[row.id] {
                            let chosen = comparisonSelection.contains(key)
                            let repeatsLink = comparisonSelection.contains { $0.applicationIdentity == key.applicationIdentity }
                            let storedPlace = row.value["location"]?.string ?? ""
                            let spokenPlace = storedPlace.isEmpty ? l10n("Location not specified") : spokenListingLocation(storedPlace, l10n)
                            Button {
                                if chosen { comparisonSelection.removeAll { $0 == key } }
                                else if comparisonSelection.count < 2 && !repeatsLink {
                                    comparisonSelection.append(key)
                                }
                            } label: {
                                Label(l10n("Compare"), systemImage: chosen ? "checkmark.circle.fill" : "circle")
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .disabled(!chosen && (comparisonSelection.count >= 2 || repeatsLink))
                            .accessibilityLabel(l10n.format("Compare {0} at {1} in {2}", [row.value["title"]?.string ?? l10n("Opportunity"),
                                row.value["company"]?.string ?? l10n("Not recorded"), spokenPlace]))
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .accessibilityIdentifier("saved.comparison.select." + row.id)
                        }
                        }
                    }
                } header: {
                    if let employer = group.employer {
                        employerHeading(employer, count: group.rows.count, id: "saved.employerGroup." + group.id)
                    } else if showsStageSections, let first = group.rows.first {
                        let rank = stageRanks[first.id, default: 0]
                        let stages = PhoneApplicationStage.allCases
                        let title = rank < stages.count ? stages[rank].title : "Compare your private records"
                        Text(l10n.format("{0} · {1}", [l10n(title), group.rows.count.formatted(.number.locale(l10n.locale))]))
                            .textCase(nil).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("saved.stageGroup.\(rank)")
                    } else if filter != .followUps {
                        Text(l10n.format("Application opportunities · {0}", [visibleRows.count.formatted(.number.locale(l10n.locale))]))
                            .accessibilityIdentifier("saved.opportunityCount")
                    }
                }
            }
            ForEach(earlierGroups) { group in
                Section {
                    ForEach(group.rows) { NativeJobLink(job: $0) }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l10n.format("Earlier planning records · {0}", [group.rows.count.formatted(.number.locale(l10n.locale))]))
                        if let employer = group.employer {
                            employerHeading(employer, count: group.rows.count, id: "saved.earlierEmployerGroup." + group.id)
                        }
                    }
                } footer: {
                    if group.id == earlierGroups.last?.id {
                        Text(l10n("These original records stay on this device. Open a role to copy its public details into the application workspace; your notes and status are preserved."))
                    }
                }
            }
            if filter == .followUps {
                Section {
                    Text(l10n(followUpFootnote))
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("saved.followUpReminderNote")
                }
            }
        }.nativeList().navigationTitle(l10n(dynamicTypeSize.isAccessibilitySize ? "Saved" : "Saved opportunities"))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsComparison { comparisonControls }
            }
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: Text(l10n(dynamicTypeSize.isAccessibilitySize ? "Search" : "Search saved opportunities")))
            .toolbarColorScheme(colorScheme, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) {
                Button { adding = true } label: {
                    Label(l10n(applications.opportunityDraft.hasContent ? "Continue job draft" : "Add opportunity"), systemImage: "plus")
                }.accessibilityIdentifier("saved.addOpportunity")
            } }
            .sheet(isPresented: $adding) { NativeOpportunityEditor(model: applications) }
            .sheet(item: $comparisonSheet) { selection in
                NativeSavedComparisonSheet(model: applications, keys: selection.keys) { comparisonSheet = nil }
            }
            .onChange(of: applications.savedComparisonOwner) { _ in comparisonSelection = []; comparisonSheet = nil }
            .onChange(of: choices) { current in
                comparisonSelection.removeAll { current[$0.rowID] != $0 }
            }
            .onChange(of: applications.workspaceScope) { _ in
                query = ""; filter = .active; sort = .title; groupByEmployer = false; city = nil
            }
    }
}

private struct NativeSavedComparisonSelection: Identifiable {
    let id = UUID()
    let keys: [PhoneSavedComparisonKey]
}

/// A sheet leaves the actual Saved list, filter, search text and scroll position mounted underneath.
private struct NativeSavedComparisonSheet: View {
    @NativeLocalization private var l10n
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var model: NativeApplicationsStore
    let keys: [PhoneSavedComparisonKey]
    let close: () -> Void
    var body: some View {
        NavigationStack {
            NativeList {
                if let items = model.savedComparisonItems(keys) {
                    if dynamicTypeSize >= .xxxLarge {
                        ForEach(Array(items.enumerated()), id: \.element.key.rowID) { index, item in
                            NativeSavedComparisonCard(item: item, index: index)
                        }
                    } else {
                        NativeSavedComparisonColumns(items: items)
                    }
                    Section { Text(l10n("Stages and follow-up dates are your own records.")).font(.footnote).foregroundStyle(.secondary) }
                } else {
                    Section { Text(l10n("A selected opening is no longer in Saved. Choose the two openings again."))
                        .accessibilityIdentifier("saved.comparison.unavailable") }
                }
            }.nativeList().navigationTitle(l10n("Compare two openings")).navigationBarTitleDisplayMode(.inline)
                .accessibilityIdentifier("saved.comparison.content")
                .safeAreaInset(edge: .top, spacing: 0) {
                    Button(action: close) {
                        Text(l10n("Back to Saved"))
                            .padding(.horizontal, 20)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.careerAccent)
                    .background(.regularMaterial)
                    .accessibilityIdentifier("saved.comparison.close")
                }
        }
    }
}

private func savedComparisonEmployerLabel(_ item: PhoneSavedComparisonItem, location: String, l10n: NativeCopy) -> String {
    let title = item.job.title.isEmpty ? l10n("Opportunity") : item.job.title
    let company = item.job.company.isEmpty ? l10n("Not recorded") : item.job.company
    return l10n.format("Open job: {0} in {1}", [l10n.format("{0} at {1}", [title, company]), location])
}

private func savedComparisonLocation(_ item: PhoneSavedComparisonItem, _ l10n: NativeCopy) -> String {
    item.job.location.isEmpty ? l10n("Location not specified") : spokenListingLocation(item.job.location, l10n)
}

private func savedComparisonFactContext(_ item: PhoneSavedComparisonItem, index: Int, l10n: NativeCopy) -> String {
    let number = (index + 1).formatted(.number.locale(l10n.locale))
    let title = item.job.title.isEmpty ? l10n("Opportunity") : item.job.title
    let company = item.job.company.isEmpty ? l10n("Not recorded") : item.job.company
    return l10n("Opportunity") + " " + number + " · "
        + l10n.format("{0} at {1}", [title, company]) + " · " + savedComparisonLocation(item, l10n)
}

/// Below XXXL, shared rows keep both openings visible together.
/// XXXL and accessibility text use full-width cards and natural reading order.
private struct NativeSavedComparisonColumns: View {
    @NativeLocalization private var l10n
    let items: [PhoneSavedComparisonItem]

    private func identifier(_ item: PhoneSavedComparisonItem, _ suffix: String) -> String {
        "saved.comparison." + item.key.rowID + "." + suffix
    }
    private func factRow(_ label: String, _ suffix: String,
                         value: @escaping (PhoneSavedComparisonItem) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l10n(label)).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 14) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    Text(value(item)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(Text(l10n(label) + ", " + savedComparisonFactContext(item, index: index, l10n: l10n)))
                        .accessibilityValue(Text(value(item)))
                        .accessibilityIdentifier(identifier(item, suffix))
                }
            }
        }.padding(.vertical, 3)
    }
    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                ForEach(items, id: \.key.rowID) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(savedComparisonLocation(item, l10n)).font(.subheadline.weight(.semibold)).foregroundStyle(NativeDesign.accent)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(Text(l10n("Location")))
                            .accessibilityValue(Text(savedComparisonLocation(item, l10n)))
                            .accessibilityIdentifier(identifier(item, "location"))
                        Text(item.job.title.isEmpty ? l10n("Opportunity") : item.job.title).font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier(identifier(item, "title"))
                        Text(item.job.company.isEmpty ? l10n("Not recorded") : item.job.company)
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier(identifier(item, "company"))
                        if item.recordOnly {
                            Text(l10n("Application record · bookmark removed")).font(.caption2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(.vertical, 3)
            factRow("Source", "source") { item in
                item.job.sourceName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? item.job.sourceName! : l10n("Not recorded")
            }
            factRow("Last checked", "checkedAt") { item in
                item.job.checkedAt.flatMap(ApplicationReviewPolicy.date).map { l10n.date($0, includeTime: true) }
                    ?? l10n("Not recorded")
            }
            factRow("Stage", "stage") { item in item.stage.map { l10n($0.title) } ?? l10n("Not recorded") }
            factRow("Follow-up date", "followUp") { item in
                item.conflictingRecords ? l10n("Not recorded")
                    : item.followUpOn.map(l10n.civilDate) ?? l10n("No follow-up scheduled")
            }
            if items.contains(where: \.conflictingRecords) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items, id: \.key.rowID) { item in
                        Text(item.conflictingRecords ? l10n("Record versions need review.") : "")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                ForEach(items, id: \.key.rowID) { item in
                    if let url = MobileApplicationPolicy.jobURL(item.job.url) {
                        Link(destination: url) {
                            Label(l10n("Open employer posting"), systemImage: "arrow.up.right.square")
                                .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(savedComparisonEmployerLabel(item, location: savedComparisonLocation(item, l10n), l10n: l10n))
                        .accessibilityIdentifier(identifier(item, "employer"))
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    } else {
                        Color.clear.frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }
}

private struct NativeSavedComparisonCard: View {
    @NativeLocalization private var l10n
    let item: PhoneSavedComparisonItem
    let index: Int
    private func fact(_ label: String, _ value: String, _ suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(l10n(label)).font(.caption).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(l10n(label) + ", " + savedComparisonFactContext(item, index: index, l10n: l10n)))
        .accessibilityValue(Text(value))
        .accessibilityIdentifier("saved.comparison." + item.key.rowID + "." + suffix)
    }
    var body: some View {
        Section {
            Text(item.job.title.isEmpty ? l10n("Opportunity") : item.job.title).font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("saved.comparison." + item.key.rowID + ".title")
            Text(item.job.company.isEmpty ? l10n("Not recorded") : item.job.company).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("saved.comparison." + item.key.rowID + ".company")
            fact("Location", savedComparisonLocation(item, l10n), "location")
            if item.recordOnly { Text(l10n("Application record · bookmark removed")).font(.caption).foregroundStyle(.secondary) }
            fact("Source", item.job.sourceName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? item.job.sourceName! : l10n("Not recorded"), "source")
            fact("Last checked", item.job.checkedAt.flatMap(ApplicationReviewPolicy.date).map { l10n.date($0, includeTime: true) } ?? l10n("Not recorded"), "checkedAt")
            fact("Stage", item.stage.map { l10n($0.title) } ?? l10n("Not recorded"), "stage")
            fact("Follow-up date", item.conflictingRecords ? l10n("Not recorded") : item.followUpOn.map(l10n.civilDate) ?? l10n("No follow-up scheduled"), "followUp")
            if item.conflictingRecords { Text(l10n("Record versions need review.")).font(.footnote).foregroundStyle(.secondary) }
            if let url = MobileApplicationPolicy.jobURL(item.job.url) {
                Link(destination: url) {
                    Label(l10n("Open employer posting"), systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(savedComparisonEmployerLabel(item, location: savedComparisonLocation(item, l10n), l10n: l10n))
                .accessibilityIdentifier("saved.comparison." + item.key.rowID + ".employer")
            }
        }
    }
}

struct NativeSavedApplicationDetail: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var rememberedIdentity: String?
    @State private var rememberedOwner: PhoneSavedComparisonOwner?
    @State private var rememberedRecordScope: PhoneRecordScope?
    @State private var editingRecord = false
    @State private var reviewingVersions = false
    @State private var draftingFollowUp = false
    @State private var copiedFollowUp = false
    @State private var removing: PhoneLocalRemovalContext?
    @State private var addingLink = false
    @State private var adoption: PhoneRecordAdoptionContext?
    @State private var confirmingAdoption = false
    init(id: String, startingFrom key: PhoneSavedComparisonKey? = nil) {
        self.id = id
        _rememberedIdentity = State(initialValue: key?.identity)
        _rememberedOwner = State(initialValue: key?.owner)
        _rememberedRecordScope = State(initialValue: key?.recordScope)
    }

    private var job: [String: ApplicationValue]? {
        applications.savedDetailOpportunity(id: id, rememberedIdentity: rememberedIdentity, rememberedOwner: rememberedOwner,
                                            rememberedRecordScope: rememberedRecordScope)
    }

    private var followUpDraft: String? {
        guard let job, applications.canDraftFollowUp(for: job) else { return nil }
        let title = job["title"]?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        guard !title.isEmpty else { return nil }
        let company = job["company"]?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        if company.isEmpty {
            return l10n.format("Hello,\n\nI’m following up on my application for {0}. I’m still interested and would appreciate any update on next steps.\n\nThank you.", [title])
        }
        return l10n.format("Hello,\n\nI’m following up on my application for {0} at {1}. I’m still interested and would appreciate any update on next steps.\n\nThank you.", [title, company])
    }

    var body: some View {
        NativeList {
            if let job {
                Section {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(job["title"]?.string ?? l10n("Opportunity"))
                            .font(.title2.weight(.bold)).foregroundStyle(NativeDesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(job["company"]?.string ?? "")
                            .font(.headline).foregroundStyle(NativeDesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let location = job["location"]?.string, !location.isEmpty {
                            Label(spokenListingLocation(location, l10n), systemImage: "mappin")
                                .font(.subheadline).foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    if job["recordOnly"]?.bool != true {
                        Button { navigation.openTab(2) } label: {
                            Label(l10n("Open application workspace"), systemImage: "arrow.up.right.square")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .foregroundStyle(NativeDesign.actionText)
                                .background(NativeDesign.actionFill, in: RoundedRectangle(cornerRadius: 13))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("saved.openApply")
                    }
                    if followUpDraft != nil {
                        Button {
                            copiedFollowUp = false
                            draftingFollowUp = true
                        } label: {
                            Label(l10n("Draft a follow-up"), systemImage: "envelope.badge")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .overlay(RoundedRectangle(cornerRadius: 13).stroke(NativeDesign.accent.opacity(0.45), lineWidth: 1))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(NativeDesign.accent)
                        .accessibilityIdentifier("saved.followUp.draft")
                    }
                }
                let posting = PhoneSavedPosting(job: job)
                let sourceName = job["sourceName"]?.string
                let isHeadcount = sourceName == MobileApplicationPolicy.headcountSourceName ||
                    posting?.sourceName == MobileApplicationPolicy.headcountSourceName
                if let posting {
                    Section(l10n("Saved posting excerpt")) {
                        Text(verbatim: posting.excerpt).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("saved.posting.excerpt")
                        if !isHeadcount && !posting.sourceName.isEmpty {
                            LabeledContent(l10n("Employer board"), value: posting.sourceName)
                                .accessibilityIdentifier("saved.posting.source")
                        }
                        if !isHeadcount, let date = ApplicationReviewPolicy.date(posting.checkedAt) {
                            LabeledContent(l10n("Checked"), value: l10n.date(date, includeTime: true))
                                .accessibilityIdentifier("saved.posting.checked")
                        }
                    }
                }
                if isHeadcount {
                    Section(l10n("Source and freshness")) {
                        Text(NativeJobSourceCredit.headcount { l10n($0) })
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("saved.posting.sourceCredit")
                        if let date = ApplicationReviewPolicy.date(posting?.checkedAt ?? job["checkedAt"]?.string) {
                            LabeledContent(l10n("Checked"), value: l10n.date(date, includeTime: true))
                                .accessibilityIdentifier("saved.posting.checked")
                        }
                    }
                }
                Section {
                    if let link = posting?.url ?? job["url"]?.string, let url = MobileApplicationPolicy.jobURL(link) {
                        Link(destination: url) {
                            Label(l10n(isHeadcount ? "Open original posting" : "Open employer posting"),
                                  systemImage: "arrow.up.right.square")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.accessibilityIdentifier("saved.posting.open")
                        NativeJobShare(title: job["title"]?.string ?? "", company: job["company"]?.string ?? "",
                                       sourceName: isHeadcount ? MobileApplicationPolicy.headcountSourceName : sourceName, link: link)
                    }
                    if job["recordOnly"]?.bool == true {
                        Text(l10n("Application record · bookmark removed"))
                            .font(.footnote).foregroundStyle(.secondary)
                        if let link = job["url"]?.string, !applications.containsOpportunity(url: link) {
                            Button { addingLink = true } label: {
                                Text(l10n(applications.opportunityDraft.hasContent ? "Continue job draft" : "Add a job link"))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }.accessibilityIdentifier("record.addSavedLink")
                        }
                    }
                } footer: {
                    Text(l10n("Review the employer's current requirements. Auto Apply eligibility is checked in the application workspace; opening or sharing this link never counts as a submission."))
                }
                Section {
                    if applications.recordVersions(for: job).filter({ !$0.archived }).count > 1 {
                        Text(l10n("Two private records are kept for this opportunity. Compare them and choose the one to use. Neither version has been deleted."))
                        Button(l10n("Compare records")) { reviewingVersions = true }
                    } else {
                        let record = applications.currentRecord(for: job)
                        Button(l10n(record == nil ? "Add your application record" : "Edit your application record")) { editingRecord = true }
                            .disabled(applications.busy).accessibilityIdentifier("record.edit")
                        if let record { NativeModernRecordSummary(record: record) }
                        else { Text(l10n("Keep track of applications you complete on an employer website or LinkedIn.")).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    if applications.recordVersions(for: job).contains(where: \.archived) {
                        Button(l10n("Earlier record versions")) { reviewingVersions = true }
                    }
                    if let context = applications.recordAdoptionContext(for: job) {
                        Button(l10n("Keep with connected workspace")) { adoption = context; confirmingAdoption = true }
                            .accessibilityIdentifier("record.keepWithWorkspace")
                        Text(l10n("This record is separate from your connected workspace. You can associate it without saving its job link again."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text(l10n("Your record · on this phone")) } footer: {
                    Text(l10n("Your stage, dates and notes are private. Marking Applied helps avoid duplicate applications; it does not create a provider receipt or contact an employer."))
                }
                if let currentID = job["id"]?.string, job["localOnly"]?.bool == true {
                    Section {
                        Button(l10n("Remove saved link"), role: .destructive) {
                            if let context = applications.removalContext(currentID) { removing = context }
                            else { applications.message = "Finish or stop this opportunity's application review before removing the saved link." }
                        }.disabled(applications.busy).accessibilityIdentifier("saved.removeLink")
                    }
                }
                if let message = applications.message { Section { Text(l10n(message)).font(.footnote).foregroundStyle(.secondary) } }
            } else { NativeEmpty(title: "This opportunity is no longer available here.", message: "Return to Saved to see your current opportunities.", icon: "bookmark") }
        }.nativeList().navigationTitle(l10n("Saved opportunity")).navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if rememberedOwner == nil { rememberedOwner = applications.savedComparisonOwner }
                if rememberedIdentity == nil {
                    let url = applications.savedOpportunity(id)?["url"]?.string ?? job?["url"]?.string
                    if let url { rememberedIdentity = MobileApplicationPolicy.savedPresentationIdentity(url) }
                }
            }
            .onChange(of: applications.savedComparisonOwner) { _ in
                if job == nil { dismiss() }
            }
            .sheet(isPresented: $editingRecord) { if let job { NativeModernRecordEditor(model: applications, job: job) } }
            .sheet(isPresented: $reviewingVersions) { if let job { NativeModernRecordVersions(model: applications, job: job) } }
            .sheet(isPresented: $draftingFollowUp) { followUpDraftSheet }
            .onChange(of: followUpDraft) { _ in draftingFollowUp = false }
            .sheet(item: $removing) { NativeSavedLinkRemoval(model: applications, context: $0) }
            .sheet(isPresented: $addingLink) {
                if let job {
                    NativeOpportunityEditor(model: applications, initialDraft: PhoneOpportunityDraft(
                        url: job["url"]?.string ?? "", title: job["title"]?.string ?? "",
                        company: job["company"]?.string ?? "", location: job["location"]?.string ?? "",
                        country: job["country"]?.string ?? ""))
                }
            }
            // An alert keeps both decisions visible; popover-style confirmation
            // dialogs can omit their cancel action on a phone.
            .alert(l10n("Keep this record with your connected workspace?"), isPresented: $confirmingAdoption) {
                Button(l10n("Keep with this workspace")) {
                    if let adoption, applications.adoptUnpairedRecord(adoption), rememberedRecordScope != nil {
                        rememberedRecordScope = adoption.destination
                    }
                }
                Button(l10n("Keep separate on this phone"), role: .cancel) { adoption = nil }
            } message: {
                Text(l10n("The record will belong to the workspace currently connected on this phone. Notes and earlier versions stay private, and any other version is kept for comparison. This does not restore a removed bookmark, upload notes, or contact an employer."))
            }
    }
}

private extension NativeSavedApplicationDetail {
    var followUpDraftSheet: some View {
        NavigationStack {
            NativeList {
                if let draft = followUpDraft {
                    Section {
                        Text(verbatim: draft).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("saved.followUp.text")
                        Button {
                            guard followUpDraft == draft else { return }
                            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: draft]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                            copiedFollowUp = true
                        } label: {
                            Label(l10n(copiedFollowUp ? "Follow-up copied." : "Copy follow-up"), systemImage: copiedFollowUp ? "checkmark" : "doc.on.doc")
                                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                        }.accessibilityIdentifier("saved.followUp.copy")
                    } footer: {
                        Text(l10n("Review the draft and add the recipient before sending it yourself."))
                    }
                }
            }
            .navigationTitle(l10n("Follow-up draft")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(l10n("Done")) { draftingFollowUp = false } } }
        }.tint(.careerAccent)
    }
}

private struct NativeModernRecordSummary: View {
    @NativeLocalization private var l10n
    let record: PhoneOpportunityRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(l10n.format("You marked: {0}", [l10n(record.stage.title)])).font(.headline).accessibilityIdentifier("record.stageSummary")
            if record.appliedElsewhere { Label(l10n("You reported an application"), systemImage: "person.crop.circle.badge.checkmark").font(.subheadline) }
            if !record.appliedOn.isEmpty {
                Text(l10n.format("Application date · {0}", [l10n.civilDate(record.appliedOn)]))
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if !record.followUpOn.isEmpty {
                Text(l10n.format("Follow-up date · {0}", [l10n.civilDate(record.followUpOn)]))
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if !record.note.isEmpty { Text(record.note).font(.subheadline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            NativeApplicationDetails(resumeName: record.manualResumeName, profileRevision: nil, contextID: "record." + record.id, manual: true)
            Text(l10n("On this phone")).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .contain)
    }
}

private struct NativeModernRecordEditor: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    let job: [String: ApplicationValue]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft: PhoneRecordDraft
    @State private var original: PhoneRecordDraft
    @State private var context: PhoneRecordEditContext?
    @State private var baseWasApplied: Bool
    @State private var issue: String?
    @State private var discard = false
    @State private var clearApplied = false
    @State private var closingIntentionally = false
    @State private var needsRevertCleanup = false
    @FocusState private var noteFocused: Bool
    @FocusState private var filenameFocused: Bool
    init(model: NativeApplicationsStore, job: [String: ApplicationValue]) {
        self.model = model; self.job = job
        let record = model.currentRecord(for: job), original = PhoneRecordDraft(record), context = model.recordEditContext(for: job)
        let draft = context.flatMap { model.restoredRecordDraft(for: $0) } ?? original
        _draft = State(initialValue: draft); _original = State(initialValue: original)
        _baseWasApplied = State(initialValue: record?.appliedElsewhere == true)
        _context = State(initialValue: context)
    }
    private var changed: Bool { draft != original }
    private func useKeptDraft(_ checkpoint: PhoneRecordDraftCheckpoint) {
        guard model.useRecoveredRecordDraft(checkpoint) else { issue = model.message; return }
        let record = model.currentRecord(for: job)
        let saved = PhoneRecordDraft(record)
        let refreshed = model.recordEditContext(for: job)
        context = refreshed
        original = saved
        draft = refreshed.flatMap { model.restoredRecordDraft(for: $0) } ?? saved
        baseWasApplied = record?.appliedElsewhere == true
        issue = nil
    }
    var body: some View {
        NavigationStack { ScrollViewReader { scroll in
            NativeForm {
                Section {
                    Text(job["title"]?.string ?? l10n("Opportunity")).font(.headline)
                    Text(l10n("Your record stays on this phone. Saving it does not send an application or a message."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if context == nil {
                    Section {
                        Text(l10n("Compare the saved record versions before editing this opportunity."))
                            .foregroundStyle(NativeDesign.danger)
                            .accessibilityIdentifier("record.compareVersions")
                    }
                }
                if let kept = model.recoverableRecordDraft(for: job) {
                    Section {
                        if !kept.draft.followUpOn.isEmpty {
                            Text(l10n.format("Follow-up date · {0}", [l10n.civilDate(kept.draft.followUpOn)]))
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                        if !kept.draft.note.isEmpty {
                            Text(kept.draft.note).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button { useKeptDraft(kept) } label: {
                            Text(l10n("Use this unfinished edit"))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("record.useKeptDraft")
                    } header: { Text(l10n("Unfinished record edits")) }
                }
                if let issue { Section { Text(l10n.message(issue)).foregroundStyle(NativeDesign.danger).fixedSize(horizontal: false, vertical: true) } }
                Section {
                    Picker(l10n("Stage"), selection: $draft.stage) { ForEach(PhoneApplicationStage.allCases) { Text(l10n($0.title)).tag($0) } }
                        .pickerStyle(.menu).accessibilityIdentifier("record.stage")
                        .accessibilityLabel(l10n("Stage")).accessibilityValue(l10n(draft.stage.title))
                    if baseWasApplied && draft.stage == .saved {
                        Text(l10n("Your previous record says you applied. Clearing that mark allows a new application review; it does not withdraw an employer application."))
                            .font(.footnote).foregroundStyle(.secondary)
                        if original.stage == .saved {
                            Button(l10n("Mark as not applied")) { clearApplied = true }.accessibilityIdentifier("record.clearApplied")
                        }
                    }
                } header: { Text(l10n("Application stage")) } footer: {
                    Text(l10n("Applied, Interview and Offer mark this role as already applied. Closed keeps any earlier applied mark."))
                }
                Section {
                    Toggle(l10n("Add an application date"), isOn: Binding(get: { !draft.appliedOn.isEmpty }, set: { draft.appliedOn = $0 ? PhoneRecordDay.string(Date()) : "" }))
                        .accessibilityIdentifier("record.hasAppliedDate")
                    if !draft.appliedOn.isEmpty {
                        DatePicker(l10n("Applied on"), selection: dayBinding(\.appliedOn), displayedComponents: .date)
                            .accessibilityIdentifier("record.appliedDate")
                    }
                    Toggle(l10n("Plan a follow-up"), isOn: Binding(get: { !draft.followUpOn.isEmpty }, set: { draft.followUpOn = $0 ? PhoneRecordDay.string(Date()) : "" }))
                        .accessibilityIdentifier("record.hasFollowUp")
                    if !draft.followUpOn.isEmpty {
                        DatePicker(l10n("Follow up on"), selection: dayBinding(\.followUpOn), displayedComponents: .date)
                            .accessibilityIdentifier("record.followUpDate")
                    }
                } header: { Text(l10n("Optional dates")) } footer: {
                    Text(l10n("You can leave the application date blank. Follow-up dates keep the day you selected when you travel. Find them in Saved or turn on reminders in Settings."))
                }
                Section {
                    TextField(l10n("CV filename (optional)"), text: Binding(
                        get: { draft.manualResumeName ?? "" },
                        set: { draft.manualResumeName = $0.isEmpty ? nil : $0 }
                    ), prompt: Text(verbatim: "CV-A.pdf"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($filenameFocused)
                        .accessibilityIdentifier("record.manualResumeName")
                } header: { Text(l10n("Application details")) } footer: {
                    Text(l10n("A filename you record yourself. No PDF is attached."))
                }
                Section {
                    TextEditor(text: $draft.note).frame(minHeight: 140).focused($noteFocused)
                        .accessibilityLabel(l10n("Private application note")).accessibilityIdentifier("record.note").id("record.note")
                    Text(l10n.format("{0} / 2,000 characters", [String(describing: draft.note.unicodeScalars.count)])).font(.caption).foregroundStyle(.secondary)
                } header: { Text(l10n("Private note (optional)")) } footer: {
                    Text(l10n("For your own preparation and reminders. This note is not included in employer application details."))
                }
            }.environment(\.calendar, PhoneRecordDay.calendar())
                .onChange(of: noteFocused) { focused in
                    if focused { scroll.scrollTo("record.note", anchor: .center) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    // The Form's viewport has now shrunk to make room for the keyboard.
                    if noteFocused { scroll.scrollTo("record.note", anchor: .center) }
                }
                .navigationTitle(l10n("Your application record")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(l10n("Cancel")) { noteFocused = false; filenameFocused = false; if changed { discard = true } else { dismiss() } }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(l10n("Save")) {
                            noteFocused = false; filenameFocused = false
                            if baseWasApplied && draft.stage == .saved && original.stage != .saved { clearApplied = true }
                            else { save() }
                        }.disabled(model.busy || context == nil).accessibilityIdentifier("record.save")
                    }
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button(l10n("Done typing")) { noteFocused = false; filenameFocused = false } }
                }
                .alert(l10n("Discard your unsaved record changes?"), isPresented: $discard) {
                    Button(l10n("Discard changes"), role: .destructive) {
                        if let context, !model.discardRecordDraft(context: context) { issue = model.message }
                        else { closingIntentionally = true; dismiss() }
                    }
                    Button(l10n("Keep editing"), role: .cancel) {}
                } message: { Text(l10n("Your previously saved record will stay unchanged.")) }
                .alert(l10n("Mark as not applied?"), isPresented: $clearApplied) {
                    Button(l10n("Mark not applied"), role: .destructive) { save(confirmNotApplied: true) }
                    Button(l10n("Keep application record"), role: .cancel) {}
                } message: { Text(l10n("This changes your private record and allows a new application review. It does not withdraw or change anything with an employer. Your earlier versions stay on this phone.")) }
        } }.tint(.careerAccent).interactiveDismissDisabled(changed || model.busy)
            .onChange(of: scenePhase) { phase in if phase != .active { checkpoint() } }
            .onDisappear { if !closingIntentionally { checkpoint() } }
            .onChange(of: changed) { hasChanges in
                needsRevertCleanup = !hasChanges
                if !hasChanges { releaseRevertedDraft() }
            }
    }
    private func checkpoint() {
        guard let context else { return }
        if changed {
            if !model.keepRecordDraft(draft, context: context) { issue = model.message }
        } else if needsRevertCleanup {
            releaseRevertedDraft()
        }
    }
    private func releaseRevertedDraft() {
        guard let context else { return }
        if model.releaseUnchangedRecordDraft(context: context) { needsRevertCleanup = false }
        else { issue = model.message }
    }
    private func dayBinding(_ path: WritableKeyPath<PhoneRecordDraft, String>) -> Binding<Date> {
        Binding(get: { PhoneRecordDay.date(draft[keyPath: path]) ?? Date() }, set: { draft[keyPath: path] = PhoneRecordDay.string($0) })
    }
    private func save(confirmNotApplied: Bool = false) {
        guard let context else { return }
        if model.saveRecord(draft, context: context, confirmNotApplied: confirmNotApplied) { closingIntentionally = true; dismiss() }
        else { issue = model.message }
    }
}

private struct NativeModernRecordVersions: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    let job: [String: ApplicationValue]
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: PhoneOpportunityRecord?
    @State private var choiceContext: PhoneRecordChoiceContext?
    @State private var confirm = false
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            NativeList {
                Section {
                    Text(l10n("Choose the details you want to keep. Other versions stay on this phone."))
                    Text(l10n("Choosing a version keeps your current applied mark. If you marked this role as not applied, an older version restores its notes and dates without marking it applied again. You can change the stage in your current record."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let issue { Section { Text(l10n.message(issue)).foregroundStyle(NativeDesign.danger) } }
                ForEach(model.recordVersions(for: job)) { record in
                    Section {
                        NativeModernRecordSummary(record: record)
                        if let updated = ApplicationReviewPolicy.date(record.updatedAt) {
                            Text(l10n.format("Saved {0}", [String(describing: l10n.date(updated, includeTime: true))])).font(.caption).foregroundStyle(.secondary)
                        }
                        Button(l10n("Use this version")) {
                            chosen = record; choiceContext = model.recordChoiceContext(for: job); confirm = true
                        }.disabled(model.busy)
                    } header: { Text(l10n(record.archived ? "Earlier version" : "Current record")) }
                }
            }.navigationTitle(l10n("Your record versions")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(l10n("Done")) { dismiss() } } }
                .confirmationDialog(l10n("Use this record version?"), isPresented: $confirm, titleVisibility: .visible) {
                    Button(l10n("Use this version")) {
                        guard let chosen, let choiceContext else { return }
                        if model.useRecordVersion(chosen.id, context: choiceContext) { dismiss() } else { issue = model.message }
                    }
                    Button(l10n("Keep current records"), role: .cancel) {}
                } message: { Text(l10n("Your current applied mark stays unchanged, and other versions remain in your private history. This does not send or change an employer application.")) }
        }.tint(.careerAccent)
    }
}

/// Live listings use the catalog phrase. Research and employer wording stays as stored.
private func spokenListingFit(_ fit: String, _ copy: NativeCopy) -> String {
    fit == "Needs review" ? copy(fit) : fit
}

/// The built-in live-listing sentence only. Research and employer wording stays as stored.
private func spokenListingSummary(_ summary: String, _ copy: NativeCopy) -> String {
    summary == "New employer listing. Review full requirements before applying." ? copy(summary) : summary
}

/// Built-in place names only. Employer wording stays as stored.
private func spokenListingLocation(_ location: String, _ copy: NativeCopy) -> String {
    switch location {
    case "Riyadh", "Saudi Arabia": return copy(location)
    default: return location
    }
}

/// Built-in preparation steps use catalog phrases. Research and employer wording stays as stored.
private func spokenPreparationStep(_ text: String, _ copy: NativeCopy) -> String {
    switch text {
    case "Read the official description", "Tailor your evidence", "Apply personally", "Keep the confirmation", "Review this step",
         "Check that the position is open and compare all mandatory requirements.",
         "Use two actual achievements relevant to the responsibilities.",
         "Open the employer application, review your answers and attachments, then submit when ready.",
         "Save the acknowledgement and update your application status.":
        return copy(text)
    default:
        return text
    }
}

private struct NativeJobLink: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    let job: CareerJob
    var body: some View {
        NavigationLink { NativeJobDetail(job: job) } label: {
            HStack(alignment: .top, spacing: 13) {
                Text(job.initials).font(.caption.weight(.bold))
                    .frame(width: 40, height: 40).background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(Color.careerAccent).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    if store.isCurrentResearch(job), let rank = job.rank { Text(l10n.format("PRIORITY {0}", [String(format: "%02d", rank)])).font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                    Text(job.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(l10n.format("{0} · {1}", [String(describing: job.company), String(describing: spokenListingLocation(job.location, l10n))])).font(.subheadline).foregroundStyle(.secondary)
                    Text(job.kind == "archived" ? l10n.format("Earlier assessment: {0}", [spokenListingFit(job.fit, l10n)]) : spokenListingFit(job.fit, l10n)).font(.caption.weight(.medium)).foregroundStyle(job.isExpired ? Color.primary : Color.careerAccent)
                    ForEach(store.workspace.profile.criteriaMessages(for: job), id: \.self) { message in
                        Label(l10n(message), systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
                    }
                    if store.isUnrefreshed(job) { Label(l10n("Not refreshed — previous result"),systemImage:"clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary) }
                    if job.isExpired { Label(l10n("Past listed deadline"), systemImage: "clock").font(.caption) }
                    if store.status(for: job) != "Not started" { Text(l10n(store.status(for: job))).font(.caption).foregroundStyle(.secondary) }
                    if store.isSaved(job) { Label(l10n("Saved"), systemImage: "heart.fill").font(.caption).foregroundStyle(Color.careerAccent) }
                }
            }.padding(.vertical, 8)
        }
    }
}

private struct NativeJobDetail: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var navigation: NativeCareerNavigation
    @State private var copiedMessage: String?
    @State private var copyFocusRequest = 0
    @AccessibilityFocusState private var copiedFocused: Bool
    private let inputJob: CareerJob
    init(job: CareerJob) { inputJob = job }
    private var job: CareerJob { store.current(inputJob) }
    private var experienceGap: Bool {
        guard let required = job.minYears, let entered = Double(store.workspace.profile.years.replacingOccurrences(of: ",", with: ".")) else { return false }
        return entered < Double(required)
    }

    /// Profile work-arrangement words already have catalog phrases. Other employer text stays as stored.
    private func spokenWorkArrangement(_ mode: String) -> String {
        switch mode {
        case "On site", "Hybrid", "Remote": return l10n(mode)
        default: return mode
        }
    }

    var body: some View {
        NativeList {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(job.company).font(.caption.weight(.semibold)).foregroundStyle(Color.careerAccent)
                    Text(job.title).font(.title.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                    Text(spokenListingLocation(job.location, l10n)).foregroundStyle(.secondary)
                    if let subtitle = job.subtitle, !subtitle.isEmpty { Text(l10n(subtitle)).font(.subheadline).foregroundStyle(.secondary) }
                }.padding(.vertical, 10)
                if job.isExpired { NativeNotice(title: "Past listed deadline", message: "Check the employer's current status before spending time on this application.", warning: true) }
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            Section(l10n("The essentials")) {
                LabeledContent(l10n("Posted"), value: l10n.sourceDate(job.posted, profile: store.workspace.profile))
                LabeledContent(l10n("Closing date"), value: job.closes.map { l10n.sourceDate($0, profile: store.workspace.profile, includeTime: $0.count > 10) } ?? l10n("Not published"))
                LabeledContent(l10n("Salary"), value: l10n(job.rank == nil ? "Not checked for this lead" : "Not disclosed in research"))
                ForEach(store.workspace.profile.criteriaMessages(for: job), id: \.self) { message in
                    Label(l10n(message), systemImage: "questionmark.circle").font(.footnote)
                }
                if let mode = job.mode, mode != "Not stated" { LabeledContent(l10n("Work arrangement"), value: spokenWorkArrangement(mode)) }
            }
            Section(l10n("Evidence and freshness")) {
                if store.isCurrentResearch(job) {
                    LabeledContent(l10n("Research checked"), value: l10n.sourceDate(store.research.checkedAt, profile: store.workspace.profile))
                    Text(l10n("The fit assessment and requirement summary reflect that research date.")).font(.footnote).foregroundStyle(.secondary)
                } else if job.kind == "archived" || job.researchCheckedAt != nil {
                    LabeledContent(l10n("Archived research"), value: job.researchCheckedAt.map { l10n.sourceDate($0, profile: store.workspace.profile) } ?? l10n("Original date unavailable"))
                    Text(l10n("Preserved with the earlier assessment from your records. Historical assessments are not personalized advice for your current profile. Recheck the employer and requirements.")).font(.footnote).foregroundStyle(.secondary)
                }
                if let snapshot = store.workspace.live, snapshot.jobs.contains(where: { $0.id == job.id }) {
                    let employerObservation=store.employerObservation(job)
                    LabeledContent(l10n("Employer checked"), value: l10n.sourceDate(employerObservation.lastCheckedAt ?? snapshot.checkedAt, profile: store.workspace.profile, includeTime: true))
                    Text(l10n(store.isUnrefreshed(employerObservation) ? "Not refreshed in the latest attempt. This previous result is retained because its employer search was unavailable." : "This role appeared in that search. Recheck the official page for changes before applying.")).font(.footnote).foregroundStyle(.secondary)
                } else if job.rank == nil {
                    Text(l10n("Saved employer lead. Its current availability is not established by the latest search. Recheck the official page before applying.")).font(.footnote)
                }
            }
            Section(l10n(job.kind == "archived" ? "Preserved earlier assessment" : "Listing information to review")) {
                Text(spokenListingFit(job.fit, l10n)).font(.headline).foregroundStyle(Color.careerAccent)
                Text(spokenListingSummary(job.summary, l10n))
                Text(l10n("This is not a verified personal fit score. Compare the employer requirements with your own evidence."))
                    .font(.footnote).foregroundStyle(.secondary)
                if experienceGap {
                    NativeNotice(title: "Check the experience requirement", message: "You entered fewer relevant years than the \(job.minYears ?? 0)+ requested. Review eligibility before applying.", warning: true)
                }
                ForEach(Array(job.requirements.enumerated()), id: \.offset) { _, requirement in
                    Label { Text(requirement) } icon: { Image(systemName: "circle").font(.caption2) }
                }
            }
            Section(l10n("Your application, step by step")) {
                ForEach(Array(job.applicationSteps.enumerated()), id: \.offset) { index, step in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(l10n.format("{0}. {1}", [String(describing: index + 1), spokenPreparationStep(step.first ?? "Review this step", l10n)])).font(.headline)
                        Text(spokenPreparationStep(step.dropFirst().joined(separator: " "), l10n)).font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            Section {
                Picker(l10n("Status"), selection: Binding(get: { store.status(for: job) }, set: { store.setStatus($0, for: job) })) {
                    ForEach(NativeCareerStore.statuses, id: \.self) { Text(l10n($0)).tag($0) }
                }
                NavigationLink { NativeApplicationRecordEditor(job:job) } label: { Label(l10n("Application date and receipt note"),systemImage:"calendar.badge.clock") }
                NavigationLink { NativeLegacyNextActionEditor(job:job) } label: { Label(l10n("Your next action"),systemImage:"checklist") }
                Button { store.toggleSaved(job) } label: {
                    Label(l10n(store.isSaved(job) ? "Remove from saved" : "Save opportunity"), systemImage: store.isSaved(job) ? "heart.fill" : "heart")
                }
            } header: { Text(l10n("Your progress")) } footer: {
                Text(l10n("This is your own record. Changing status does not submit an application or contact anyone."))
            }
            Section {
                if applications.containsOpportunity(url: job.url) {
                    Label(l10n("Saved in your application workspace"), systemImage: "checkmark.circle")
                        .accessibilityLabel(copiedMessage.map { l10n.message($0) } ?? l10n("Saved in your application workspace"))
                        .accessibilityFocused($copiedFocused)
                        .accessibilityIdentifier("legacy.copiedToApplications")
                    Button(l10n("Open application workspace")) { navigation.selectedTab = 2 }
                } else if MobileApplicationPolicy.jobURL(job.url) != nil {
                    Button(l10n("Copy to application workspace")) {
                        Task { await copyToApplicationWorkspace() }
                    }.disabled(applications.busy).accessibilityIdentifier("legacy.copyToApplications")
                    Text(l10n("Copies this public job link and role details. Your original notes and status stay here. Saving does not apply."))
                        .font(.footnote).foregroundStyle(.secondary)
                    if let message = copiedMessage ?? applications.message {
                        Text(l10n.message(message)).font(.footnote)
                            .foregroundStyle(copiedMessage == nil ? .secondary : NativeDesign.danger)
                    }
                }
                if let url = job.applicationURL {
                    Link(destination: url) {
                        Label(l10n(job.isExpired ? "Check employer status" : store.status(for: job) == "Not started" ? "Open official application" : "View employer / existing application"), systemImage: "arrow.up.right.square")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                if CareerJob.safeURL(job.url) != nil {
                    NativeJobShare(title: job.title, company: job.company, sourceName: nil, link: job.url)
                }
                NavigationLink { NativeNotesPreview(text: l10n.note(for: job, in: store, includeProfile: false), includesProfile: false) } label: { Label(l10n("Review preparation note"), systemImage: "doc.text") }
                if let url = job.sourceURL { Link(l10n("Source and full requirements"), destination: url) }
            } footer: {
                Text(l10n("Review and rewrite every draft before using it. Recheck salary, deadlines and qualifications directly with the employer."))
            }
        }.nativeList().navigationTitle(l10n("Opportunity")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: copyFocusRequest) { request in
            guard request > 0 else { return }
            Task { @MainActor in
                guard request == copyFocusRequest else { return }
                copiedFocused = true
            }
        }
    }

    private func copyToApplicationWorkspace() async {
        let succeeded = await applications.addJob(url: job.url, title: job.title, company: job.company,
                                                   location: job.location, country: job.isSaudi ? "SA" : "")
        let feedback = applications.message
        guard succeeded || feedback != nil else { return }
        copiedMessage = feedback
        if succeeded {
            copyFocusRequest += 1
        }
    }
}

private struct NativeLegacyNextActionEditor: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store:NativeCareerStore
    @Environment(\.scenePhase) private var scenePhase
    let job:CareerJob
    @State private var discard=false
    @State private var notice=""
    private var draft:NextActionDraft {store.nextActionDrafts[job.id] ?? NextActionDraft()}
    private func edit(dueOn:String?=nil,note:String?=nil,completed:Bool?=nil) {
        store.editNextAction(job,dueOn:dueOn ?? draft.dueOn,actionNote:note ?? draft.actionNote,completed:completed ?? draft.completed)
        notice=""
    }
    var body:some View {
        NativeForm {
            Section {
                Text(job.title).font(.headline)
                Text(l10n("This private plan stays with the earlier local record. It is not an application receipt and is not copied into a connected account.")).font(.footnote)
                TextField(l10n("YYYY-MM-DD, or leave blank"),text:Binding(get:{draft.dueOn},set:{edit(dueOn:$0)}))
                    .environment(\.layoutDirection,.leftToRight).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel(l10n("Next action due date, YYYY-MM-DD"))
                    .accessibilityIdentifier("legacyAction.date")
                TextEditor(text:Binding(get:{draft.actionNote},set:{edit(note:$0)})).frame(minHeight:140)
                    .accessibilityLabel(l10n("Private next action"))
                    .accessibilityIdentifier("legacyAction.note")
                Toggle(l10n("Completed"),isOn:Binding(get:{draft.completed},set:{edit(completed:$0)}))
            } header:{Text(l10n("Your next action"))} footer:{
                Text(l10n("Use up to 500 characters. A date or a completed action needs a note. No reminder, message or application is sent."))
            }
            Section {
                if draft.dirty {Text(l10n("Unsaved draft. Kept for this session; export your notes before closing the app.")).foregroundStyle(.secondary)}
                if let error=store.nextActionErrors[job.id] {Text(l10n.message(error)).foregroundStyle(NativeDesign.danger).accessibilityAddTraits(.updatesFrequently)}
                if !notice.isEmpty {Text(l10n(notice)).accessibilityAddTraits(.updatesFrequently)}
                Button(l10n("Save next action")) {
                    notice=store.saveNextAction(job) ? "Next action saved on this phone." : ""
                }.accessibilityIdentifier("legacyAction.save")
                Button(l10n("Reload saved record")) {if draft.dirty {discard=true} else {store.beginNextAction(job, discardDraft:true);notice=""}}
            }
        }.navigationTitle(l10n("Your next action")).navigationBarTitleDisplayMode(.inline)
            .onAppear{store.beginNextAction(job, discardDraft:false)}
            .onChange(of:scenePhase){phase in if phase == .active {store.beginNextAction(job, discardDraft:false)}}
            .confirmationDialog(l10n("Discard this unsaved draft and load the saved record?"),isPresented:$discard,titleVisibility:.visible){
                Button(l10n("Discard draft and reload"),role:.destructive){store.beginNextAction(job, discardDraft:true);notice=""}
                Button(l10n("Keep draft"),role:.cancel){}
            }
    }
}

private struct NativeLegacyBackupDocument:FileDocument {
    static var readableContentTypes:[UTType] {[.json]}
    var data:Data
    init(data:Data){self.data=data}
    init(configuration:ReadConfiguration)throws{data=configuration.file.regularFileContents ?? Data()}
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper{FileWrapper(regularFileWithContents:data)}
}

struct NativeLegacyBackupScreen:View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store:NativeCareerStore
    @State private var preview:NativeRestorePreview?
    @State private var document=NativeLegacyBackupDocument(data:Data())
    @State private var exporting=false
    @State private var importing=false
    @State private var confirming=false
    @State private var notice=""
    var body:some View {
        NativeForm {
            Section {
                Text(l10n("These records are separate from every connected account. A backup includes saved roles, self-entered receipt notes, next actions and the saved planning profile. It contains no account credentials or application approvals."))
                Button(l10n("Export earlier planning records")) {
                    do {document=NativeLegacyBackupDocument(data:try store.privateBackupData());exporting=true;notice=""}
                    catch {notice=error.localizedDescription}
                }.accessibilityIdentifier("legacyBackup.export")
                NavigationLink { NativeNotesPreview(text:l10n.exportNotes(from:store),includesProfile:true) } label: {Label(l10n("Review my application notes"),systemImage:"doc.text")}
            } header: { Text(l10n("Earlier local planning records"))
            } footer:{Text(l10n("This unencrypted file contains private information. Choose a destination you trust. Unsaved drafts are available in reviewed notes, not the saved-data backup."))}
            Section {
                Button(l10n("Choose an earlier workspace backup")){preview=nil;importing=true}.accessibilityIdentifier("legacyBackup.choose")
                Text(l10n("Review the additions before restoring. Existing records, profile and checklist are preserved. Nothing is copied into an account, uploaded or submitted."))
                if let candidate=preview {
                    Text(l10n.format("{0} additions; {1} existing values preserved; {2} profile or checklist fields skipped.",[String(candidate.additions),String(candidate.conflicts),String(candidate.skipped)]))
                        .accessibilityIdentifier("legacyBackup.preview")
                    Button(l10n("Confirm additive restore")){confirming=true}.disabled(candidate.additions==0)
                        .accessibilityIdentifier("legacyBackup.confirm")
                    Button(l10n("Cancel preview"),role:.cancel){preview=nil;notice="Preview canceled. Nothing was restored."}
                }
            } header: { Text(l10n("Add earlier records from a backup"))
            } footer:{Text(l10n("Close older app versions before restoring. A local recovery copy is saved first. If the saved data changes, create a new preview. Older versions may not preserve newer records or preferences."))}
            if !notice.isEmpty {Section {Text(l10n.message(notice)).fixedSize(horizontal:false,vertical:true).accessibilityAddTraits(.updatesFrequently)}}
        }.navigationTitle(l10n("Earlier records and backups")).navigationBarTitleDisplayMode(.inline)
            .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:"Career-Finder-planning-backup") {result in
                if case .failure(let error)=result,!MobileApplicationPolicy.isFileSelectionCancelled(error) {notice=error.localizedDescription}
            }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) {result in
                preview=nil
                do {
                    let url=try result.get();let access=url.startAccessingSecurityScopedResource()
                    defer {if access {url.stopAccessingSecurityScopedResource()}}
                    let handle=try FileHandle(forReadingFrom:url);defer {try? handle.close()}
                    let data=try handle.read(upToCount:NativeCareerStore.backupLimit+1) ?? Data()
                    guard data.count<=NativeCareerStore.backupLimit else {throw NativeBackupError.invalid}
                    preview=try store.previewBackup(data);notice=""
                } catch {if !MobileApplicationPolicy.isFileSelectionCancelled(error) {notice=error.localizedDescription}}
            }
            .confirmationDialog(l10n("Add missing saved data? Existing values will be preserved."),isPresented:$confirming,titleVisibility:.visible) {
                Button(l10n("Restore additions")) {
                    guard let candidate=preview else {return}
                    do {try store.applyBackup(candidate);notice="Additions restored locally. Nothing was sent."}
                    catch {notice=error.localizedDescription}
                    preview=nil
                }
                Button(l10n("Cancel"),role:.cancel){preview=nil}
            }
    }
}

private struct NativeApplicationRecordEditor: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store:NativeCareerStore
    @Environment(\.scenePhase) private var scenePhase
    let job:CareerJob
    @State private var discard=false
    @State private var savedMessage=""
    private var draft:ApplicationRecordDraft {store.recordDrafts[job.id] ?? ApplicationRecordDraft()}
    var body:some View {
        NativeForm {
            Section {
                Text(job.title).font(.headline)
                Text(l10n("Optional, self-entered tracking details. Leave the date blank if unknown. The latest allowed date uses the Riyadh day; your display time zone does not shift recorded dates. Saving does not change status or contact anyone.")).font(.footnote)
                TextField(l10n("YYYY-MM-DD, or leave blank"),text:Binding(get:{draft.appliedAt},set:{store.editApplicationRecord(job,appliedAt:$0,receiptNote:draft.receiptNote);savedMessage=""}))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(l10n("Application date, if known, YYYY-MM-DD"))
            } header:{Text(l10n("Application date, if known"))}
            Section {
                TextEditor(text:Binding(get:{draft.receiptNote},set:{store.editApplicationRecord(job,appliedAt:draft.appliedAt,receiptNote:$0);savedMessage=""}))
                    .frame(minHeight:140).accessibilityLabel(l10n("Receipt or record note"))
            } header:{Text(l10n("Receipt / record note"))} footer:{Text(l10n("Up to 2,000 characters. Plain text only. Included in reviewed tracking exports, never in preparation drafts. Avoid passwords, codes and confidential employer data."))}
            Section {
                if draft.dirty {Text(l10n("Unsaved draft. Kept for this session; export your notes before closing the app.")).foregroundStyle(.secondary)}
                if let base=draft.base {Text(l10n.format("Record last edited: {0} (not the application time).", [String(describing: ApplicationReviewPolicy.date(base.updatedAt).map { l10n.date($0, includeTime: true) } ?? base.updatedAt)])).font(.footnote)}
                if let error=store.recordErrors[job.id] {Text(l10n.message(error)).foregroundStyle(NativeDesign.danger).accessibilityAddTraits(.updatesFrequently)}
                if !savedMessage.isEmpty {Text(l10n(savedMessage)).foregroundStyle(Color.careerAccent).accessibilityAddTraits(.updatesFrequently)}
                Button(l10n("Save application record")) {
                    savedMessage=store.saveApplicationRecord(job) ? "Application date and note saved on this device. Status is unchanged." : ""
                }
                Button(l10n("Reload saved record")) {if draft.dirty {discard=true} else {store.beginApplicationRecord(job, discardDraft:true);savedMessage=""}}
            }
        }.navigationTitle(l10n("Application record")).navigationBarTitleDisplayMode(.inline)
            .onAppear{store.beginApplicationRecord(job, discardDraft:false)}
            .onChange(of:scenePhase){phase in if phase == .active {store.beginApplicationRecord(job, discardDraft:false)}}
            .confirmationDialog(l10n("Discard this unsaved draft and load the saved record?"),isPresented:$discard,titleVisibility:.visible){
                Button(l10n("Discard draft and reload"),role:.destructive){store.beginApplicationRecord(job, discardDraft:true);savedMessage=""}
                Button(l10n("Keep draft"),role:.cancel){}
            }
    }
}

private let nativePlanItems: [(id: String, title: String, detail: String)] = [
    ("profile", "Confirm your professional record", "Exact degree, work dates, responsibilities, relevant years and certifications."),
    ("evidence", "Prepare three achievement stories", "Describe your own actions and outcomes. Use accurate, shareable results and avoid confidential information."),
    ("cv", "Prepare your CV materials", "For each application, tailor a version using your own experience and qualifications."),
    ("priority", "Review selected role requirements", "Before each application, check that role's experience and other requirements."),
    ("deadline", "Check selected deadlines", "Before each application, check that role's deadline and current vacancy status directly with the employer."),
    ("review", "Review each application yourself", "Verify every field, attachment and claim. Preparation alone does not send an application; Auto Apply requires your explicit approval.")
]

private struct NativePlanScreen: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NativeList {
            Section {
                NativeIntro(eyebrow: "PREPARATION", title: "Application checklist", message: "Review your preparation steps and record what you have completed.")
                ProgressView(value: Double(nativePlanItems.filter { store.workspace.completed.contains($0.id) }.count), total: Double(nativePlanItems.count)) {
                    Text(l10n.format("{0} of {1} preparation steps complete", [String(describing: nativePlanItems.filter { store.workspace.completed.contains($0.id) }.count), String(describing: nativePlanItems.count)])).font(.footnote)
                }.padding(.vertical, 5)
            }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            Section {
                let prompts=store.attention()
                if prompts.isEmpty {Text(l10n("No attention prompts from your saved records."))}
                ForEach(prompts) { prompt in
                    NavigationLink {NativeJobDetail(job:prompt.job)} label:{
                        VStack(alignment:.leading,spacing:6){
                            Text(l10n(prompt.title)).font(.headline)
                            Text(prompt.job.title+" · "+prompt.job.company).font(.subheadline)
                            if prompt.kind=="requirements" {Text(prompt.job.requirements.joined(separator:"\n")).font(.caption)}
                            if prompt.kind=="deadline" {Text(l10n.format("Listed deadline: {0}", [String(describing: l10n.sourceDate(prompt.job.closes ?? "", profile: store.workspace.profile, includeTime: (prompt.job.closes?.count ?? 0)>10))])).font(.caption)}
                            if prompt.kind=="applied-date" {Text(l10n("Optional record detail; an unknown date is allowed.")).font(.caption)}
                            Text(l10n.format("Research checked: {0} · Employer checked: {1}", [String(describing: prompt.job.researchCheckedAt.map { l10n.sourceDate($0, profile: store.workspace.profile) } ?? l10n("Not researched")), String(describing: prompt.job.lastCheckedAt.map { l10n.sourceDate($0, profile: store.workspace.profile, includeTime: true) } ?? l10n("Not recorded"))])).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header:{Text(l10n("Needs attention"))} footer:{Text(l10n("Prompts from your saved records. Past checks do not establish current availability. Recheck employer information; these are not eligibility decisions or automatic applications."))}
            Section {
                ForEach(nativePlanItems, id: \.id) { item in
                    Toggle(isOn: Binding(get: { store.workspace.completed.contains(item.id) }, set: { store.setChecklist(item.id, done: $0) })) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(l10n(item.title)).font(.subheadline.weight(.semibold))
                            Text(l10n(item.detail)).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }
            } header: { Text(l10n("Your preparation checklist")) } footer: {
                Text(l10n("Checked items record your preparation on this device. Recheck the requirements, dates and materials for each application."))
            }
            Section(l10n("Application records")) {
                if store.recordJobs.isEmpty {
                    NativeEmpty(title: "No applications marked yet.", message: "Open a role and update its status after you complete a step.", icon: "checkmark.bubble")
                } else { ForEach(store.recordJobs) { NativeJobLink(job: $0) } }
            }
            Section {
                NavigationLink { NativeNotesPreview(text: l10n.exportNotes(from: store), includesProfile: true) } label: { Label(l10n("Review my application notes"), systemImage: "doc.text") }
            } footer: { Text(l10n("Notes include your self-entered profile, application records, receipt notes and any unsaved record drafts. Review them before choosing a destination in the share sheet.")) }
        }.nativeList().navigationTitle(l10n("Application plan"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear{store.reloadApplicationRecords()}
            .onChange(of:scenePhase){phase in if phase == .active {store.reloadApplicationRecords()}}
    }
}

@MainActor
private struct NativeSettingsScreen: View {
    @EnvironmentObject private var reminders: FollowUpReminders
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(FollowUpReminders.storageKey) private var remind = false
    @State private var requestingReminderPermission = false
    @Environment(\.careerToolOptions) private var tools
    @NativeLocalization private var l10n
    @EnvironmentObject private var applications: NativeApplicationsStore
    @AppStorage(NativeAppearance.storageKey) private var appearance = NativeAppearance.system.rawValue
    @AppStorage(NativeLanguage.storageKey) private var language = NativeLanguage.system.rawValue
    @State private var connectionSheet = false
    private var selectedAppearance: NativeAppearance { NativeAppearance(rawValue: appearance) ?? .system }
    var body: some View {
        NativeList {
            if !dynamicTypeSize.isAccessibilitySize {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.title3)
                            .foregroundStyle(NativeDesign.accent)
                            .frame(width: 44, height: 44)
                            .background(NativeDesign.heroPreview, in: RoundedRectangle(cornerRadius: 13))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l10n("App preferences"))
                                .font(.title3.weight(.bold)).foregroundStyle(NativeDesign.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                            Text(l10n("Edit your profile, language, appearance and reminders."))
                                .font(.subheadline).foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            Section(l10n("Your workspace")) {
                NavigationLink { NativeProfileScreen() } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l10n("Profile")).font(.headline)
                            Text(l10n("Your details, résumé and preferences"))
                                .font(.subheadline).foregroundStyle(NativeDesign.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(.vertical, 6)
                    } icon: {
                        Image(systemName: "person.crop.circle").font(.title3)
                            .foregroundStyle(NativeDesign.accent)
                    }
                }.accessibilityIdentifier("settings.profile")
                Button { connectionSheet = true } label: {
                    Label(l10n("Application connection"), systemImage: "link")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NativeDesign.accent)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.accessibilityIdentifier("settings.connection")
            }
            Section {
                ForEach(NativeLanguage.allCases) { option in
                    Button {
                        language = option.rawValue
                    } label: {
                        HStack {
                            Text(l10n(option.title))
                            Spacer()
                            if language == option.rawValue {
                                Image(systemName: "checkmark").foregroundStyle(Color.careerAccent)
                                    .accessibilityHidden(true)
                            }
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n(option.title))
                    .accessibilityAddTraits(language == option.rawValue ? .isSelected : [])
                    .accessibilityIdentifier("settings.language." + option.rawValue)
                }
            } header: { Text(l10n("Language")) }
            Section(l10n("Appearance")) {
                ForEach(NativeAppearance.allCases) { option in
                    let selected = selectedAppearance == option
                    Button { appearance = option.rawValue } label: {
                        HStack(spacing: 12) {
                            Label(l10n(option.title), systemImage: option.symbol)
                                .labelStyle(.titleAndIcon)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark").foregroundStyle(NativeDesign.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n(option.title))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings.appearance." + option.rawValue)
                }
            }
            Section {
                Toggle(l10n("Follow-up reminders"), isOn: Binding(get: { remind }, set: { enabled in
                    remind = enabled
                    if enabled {
                        requestingReminderPermission = true
                        Task {
                            _ = await reminders.requestPermission()
                            requestingReminderPermission = false
                        }
                    }
                })).disabled(requestingReminderPermission).accessibilityIdentifier("settings.followUpReminders")
                if remind && reminders.denied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        Text(l10n("Allow notifications in iPhone Settings"))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("settings.followUpNotificationSettings")
                }
                if remind && reminders.schedulingFailed {
                    Text(l10n("Some reminders could not be scheduled. Reopen the app to retry."))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.followUpSchedulingFailed")
                }
            } header: { Text(l10n("Reminders")) } footer: {
                Text(l10n("With notifications on, you get one alert per follow-up date at 9 AM local time, for up to 50 dates. Past alert times are skipped."))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.followUpScheduleNote")
            }
            Section {
                NavigationLink {
                    NativeList {
                        Section {
                            Toggle(l10n("Show employer labels in Search"), isOn: tools.employerLabels)
                                .accessibilityIdentifier("tools.employerLabels")
                            Toggle(l10n("Show posting analysis in job details"), isOn: tools.postingAnalysis)
                                .accessibilityIdentifier("tools.postingAnalysis")
                        } footer: { Text(l10n("These choices are saved for this workspace on this iPhone.")) }
                        Section { ShortcutsLink() }
                    }
                    .navigationTitle(l10n("Optional tools"))
                } label: {
                    Label(l10n("Optional tools"), systemImage: "slider.horizontal.3")
                }.accessibilityIdentifier("settings.tools")
                NavigationLink { NativePhoneDataScreen(model: applications) } label: {
                    Label(l10n("Phone data and recovery"), systemImage: "externaldrive")
                }.accessibilityIdentifier("settings.data")
                NavigationLink { NativePrivacyScreen() } label: {
                    Label(l10n("Privacy & support"), systemImage: "hand.raised")
                }.accessibilityIdentifier("settings.privacy")
            }
            Section(l10n("Career Finder")) {
                LabeledContent(l10n("Version"), value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    + " (" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—") + ")")
                Text(l10n("Save jobs, prepare your profile and review application details. Open employer links to apply manually."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.nativeList().navigationTitle(l10n("Settings")).navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $connectionSheet) { NativeApplicationConnection(model: applications) }
    }
}

private struct NativeSettingsButton: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var navigation: NativeCareerNavigation
    var body: some View {
        Button { navigation.openSettings() } label: {
            Image(systemName: "gearshape")
                .font(.title3.weight(.medium))
                .foregroundStyle(NativeDesign.accent)
                .frame(minWidth: 44, minHeight: 44)
        }.accessibilityLabel(l10n("Settings")).accessibilityIdentifier("navigation.settings")
    }
}

private struct NativeProfileScreen: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    @EnvironmentObject private var applications: NativeApplicationsStore
    @State private var editing = false
    @State private var applicationEditing = false
    var body: some View {
        NativeList {
            Section(l10n("Application profile")) {
                Button { applicationEditing = true } label: {
                    Label(l10n(applications.profileReadiness.nextAction), systemImage: "person.crop.rectangle")
                }.accessibilityIdentifier("profile.applicationProfile")
                NativeProfileEssentials(profile: applications.profile)
                Text(l10n("These are the details you can review for employer applications. New profiles start blank. Saving a profile never submits an application."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
              DisclosureGroup(l10n("Local planning notes and preferences")) {
                LabeledContent(l10n("Relevant years"), value: store.workspace.profile.years.isEmpty ? l10n("Not provided") : store.workspace.profile.years)
                if !store.workspace.profile.degree.isEmpty { Text(store.workspace.profile.degree).font(.subheadline) }
                Button(l10n("Edit planning notes and preferences")) { editing = true }
                Text(l10n.criteriaSummary(store.workspace.profile)).font(.footnote).foregroundStyle(.secondary)
              }
            } footer: { Text(l10n("These separate planning notes stay on this device. They do not replace your application profile or go to employers.")) }
            Section {
                NavigationLink { NativeSalaryScreen() } label: { Label(l10n("Salary & negotiation"), systemImage: "chart.bar.doc.horizontal") }
            }
        }.nativeList().navigationTitle(l10n("Your profile"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $editing) { NativeProfileEditor(profile: store.workspace.profile) }
            .sheet(isPresented: $applicationEditing) { NativeApplicationProfileEditor(model: applications) }
    }
}

private struct NativeNotesPreview: View {
    @NativeLocalization private var l10n
    @State var text: String
    let includesProfile: Bool
    var body: some View {
        NativeForm {
            Section {
                Text(l10n(includesProfile ? "These notes include your self-entered profile, application records, receipt notes and any unsaved record drafts. Remove anything you do not want to share." : "This role note excludes your profile fields. Review the requirements and your local application status before sharing."))
                    .font(.footnote)
                TextEditor(text: $text).frame(minHeight: 350).accessibilityLabel(l10n("Application notes to review"))
            }
            Section {
                ShareLink(item: text) { Label(l10n("Share reviewed notes"), systemImage: "square.and.arrow.up") }
            } footer: { Text(l10n("Nothing is sent until you choose a destination and finish sharing. Edits here change only this export.")) }
        }.navigationTitle(l10n("Review notes")).navigationBarTitleDisplayMode(.inline)
    }
}

private struct NativePrivacyScreen: View {
    @NativeLocalization private var l10n
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var applications: NativeApplicationsStore
    @EnvironmentObject private var searchAds: SearchAdMobProvider
    var body: some View {
        NativeList {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "hand.raised.fill")
                            .font(.title3)
                            .foregroundStyle(NativeDesign.accent)
                            .frame(width: 44, height: 44)
                            .background(NativeDesign.heroPreview, in: RoundedRectangle(cornerRadius: 13))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(l10n("Your data and privacy"))
                            .font(.title3.weight(.bold)).foregroundStyle(NativeDesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(l10n("See what stays on your iPhone and what you can share."))
                            .font(.subheadline).foregroundStyle(NativeDesign.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 20))
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            Section(l10n("Information on this phone")) {
                Text(l10n("Planning notes, earlier tracking records and preparation steps stay on this phone. Saved shows your application opportunities and local records. A CV added for job search is read on this phone."))
                Text(l10n("Your application workspace keeps a phone draft and your selected PDF. The same application profile is reachable from Start, Apply and Profile in Settings. Connecting does not upload that draft. Saving to a connected service sends the applicant fields and selected CV; adding opportunities and preparing reviews sends the links and choices you provide. The phone connection token is stored in Keychain."))
                Text(l10n("Your System, Light or Dark appearance choice is saved on this phone. It is separate from your application profile and is never sent to employers."))
                Text(l10n("A LinkedIn profile link is optional. It is saved with your application profile and appears in the details you review before sharing with an employer. Saving a link does not connect or verify a LinkedIn account, import its content or grant account access."))
                Text(l10n("Application stages, dates, follow-ups and private notes in Saved stay on this phone. They are your own records and are separate from provider receipts. Connecting alone does not move a separate phone record into an account. Choose Keep with connected workspace, or explicitly sync its job, to associate it with that workspace. Other account workspaces do not inherit it."))
            }
            Section(l10n("Connected application workspace")) {
                if MobileApplicationPolicy.isHostedService(applications.serviceAddress) {
                    Text(l10n("Apple connects this iPhone directly. Google, LinkedIn and ChatGPT use a one-time code. Career Finder keeps your provider ID, any verified email you share, and the profile, CV, jobs and review choices you save online. It also keeps application attempts and provider receipts. Matching emails never merge accounts."))
                    NativeApplicationServiceLinks(address: applications.connectionSetupAddress, appleAccount: applications.appleUserID != nil)
                } else {
                    Text(l10n("Your configured application service stores the applicant details, CV, opportunities, review choices and submission history you send to it. Its operator controls account access, retention, recovery and deletion. Consult that operator's privacy and support information."))
                    Text(applications.serviceAddress).environment(\.layoutDirection, .leftToRight).font(.footnote).textSelection(.enabled)
                }
                Text(l10n("Approving an eligible application permits the service to send the reviewed fields and PDF to that employer's application provider. Provider acceptance is recorded only when the provider returns a valid receipt. Employer copies remain subject to the employer's own privacy policy."))
            }
            Section(l10n("Employer searches and links")) {
                Text(l10n("Your CV is read on this iPhone. To find recent Saudi jobs, only job titles and related or translated search terms based on your CV go through Career Finder to Headcount Labs. The CV file, your name, email and account token are not sent for matching. Results may be limited or outdated."))
                Text(l10n("In-app employer-board search is unavailable while source display rights are reviewed."))
                Text(l10n("Opening an employer, LinkedIn or salary-source link takes you to an external website governed by its own privacy policy. Any application or account you create there is managed by that provider."))
            }
            Section(l10n("Sharing and beta feedback")) {
                Text(l10n("Exported notes include your entered professional details and tracked roles, and exclude country/city/role, planning and display preferences. They leave the app only when you choose a destination in the system share sheet. Review the content before sharing."))
                Text(l10n("Apple may process TestFlight testing, crash and feedback information under its own privacy practices."))
                Link(l10n("Apple privacy policy"), destination: URL(string: "https://www.apple.com/legal/privacy/")!)
            }
            Section(l10n("Advertising")) {
                Text(l10n("Search may show up to five Google ads per rolling 24 hours on this installation, after six current job results and only when another result follows. An unavailable ad leaves no space."))
                Text(l10n("Google checks your consent choices before ads load. Career Finder requests limited ads with personalization, the publisher first-party ID and automatic location collection turned off. Search terms, location filters, CVs, account tokens and application details stay out of ad requests."))
                Text(l10n("Google may process your IP address, approximate location, device identifiers, consent choices, interactions, ad data and diagnostics for delivery, reporting and security. Programmatic limited ads may use cookies and local storage to prevent fraud. Your ad count stays on this iPhone."))
                Text(l10n("Report ad opens Google's report form in this app. Search and profile details are not added to its link; review what you submit to Google."))
                if searchAds.privacyOptionsRequired {
                    Button(l10n("Ad privacy choices")) { searchAds.presentPrivacyOptions() }
                        .frame(minHeight: 44)
                        .disabled(searchAds.presentingOptions)
                        .accessibilityIdentifier("settings.adPrivacyChoices")
                    if searchAds.optionsUnavailable {
                        Text(l10n("Couldn’t open ad privacy choices. Check your connection and try again."))
                            .font(.footnote)
                            .foregroundStyle(NativeDesign.danger)
                            .accessibilityIdentifier("settings.adPrivacyError")
                    }
                }
                Link(l10n("Google privacy policy"), destination: URL(string: "https://policies.google.com/privacy")!)
            }
            Section(l10n("Retention and removal")) {
                Text(l10n("You can edit or clear profile fields, remove saved roles and reset individual tracking statuses in the app. Saved or tracked job details may remain locally after a job disappears from a search."))
                Text(l10n("To manage an Apple sign-in account, open Settings, then Application connection and Manage Apple sign-in. Verify with Apple to disconnect phones, download records or manage saved CVs. Deleting the account requires a separate confirmation."))
                Text(l10n("Disconnecting or removing the app keeps your online account. For other accounts, choose Manage account and delete hosted data or contact your service operator. Deletion leaves employer copies and exports in place."))
                Text(l10n("Phone drafts remain available after disconnection or hosted account deletion. Device backups and shared exports are separate copies that you manage through their own settings and destinations."))
            }
            Section(l10n("Support and feedback")) {
                Text(l10n("During beta testing, open this app in TestFlight and choose Send Beta Feedback to contact the developer. Include the screen and steps that caused the problem. Review screenshots and diagnostics before sending."))
                Text(l10n("Policy updated 15 December 2026. The connected service's published policy describes its hosted data practices.")).font(.footnote).foregroundStyle(.secondary)
            }
        }.nativeList().navigationTitle(l10n("Privacy & support"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NativePlanningNotesEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var activeNote: String?
    let field: String
    let label: String
    let doneLabel: String
    let height: CGFloat
    @Environment(\.layoutDirection) private var layoutDirection

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        context.coordinator.textView = view
        view.isScrollEnabled = true
        view.backgroundColor = .clear
        view.textColor = .label
        view.textAlignment = .natural
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityLabel = label
        view.accessibilityIdentifier = field
        view.text = text
        let toolbar = UIToolbar()
        toolbar.semanticContentAttribute = layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        let done = UIBarButtonItem(title: doneLabel, style: .done, target: context.coordinator,
                                   action: #selector(Coordinator.finishEditing))
        done.accessibilityLabel = doneLabel
        done.accessibilityIdentifier = doneLabel
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            done
        ]
        toolbar.sizeToFit()
        view.inputAccessoryView = toolbar
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: view.traitCollection)
        if !(view.font?.isEqual(font) ?? false) { view.font = font }
        let inset = UIEdgeInsets(top: 8, left: 0, bottom: max(8, font.lineHeight / 2), right: 0)
        if view.textContainerInset != inset { view.textContainerInset = inset }
        view.semanticContentAttribute = layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        view.accessibilityLabel = label
        if let toolbar = view.inputAccessoryView as? UIToolbar {
            toolbar.semanticContentAttribute = view.semanticContentAttribute
            if let done = toolbar.items?.last, done.title != doneLabel {
                done.title = doneLabel
                done.accessibilityLabel = doneLabel
                done.accessibilityIdentifier = doneLabel
            }
        }
        // The native editor owns text and selection while typing, including marked text.
        if !view.isFirstResponder && view.text != text { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativePlanningNotesEditor
        weak var textView: UITextView?
        init(_ parent: NativePlanningNotesEditor) { self.parent = parent }
        @objc func finishEditing() { textView?.resignFirstResponder() }
        func textViewDidBeginEditing(_ textView: UITextView) { parent.activeNote = parent.field }
        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.activeNote == parent.field { parent.activeNote = nil }
        }
        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }
    }
}

private struct NativeProfileEditor: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    @Environment(\.dismiss) private var dismiss
    @State private var original: NativeProfile
    @State private var draft: NativeProfile
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool
    @State private var textEditorFocus: String?
    init(profile: NativeProfile) { _original = State(initialValue: profile); _draft = State(initialValue: profile) }
    private func countryName(_ code: String) -> String { l10n.locale.localizedString(forRegionCode: code) ?? code }
    private var displayZones: [String] { Array(Set(TimeZone.knownTimeZoneIdentifiers + ["UTC", "Asia/Riyadh", TimeZone.current.identifier, draft.effectiveTimeZone])).sorted() }
    private var dirty: Bool { draft != original }
    private var hasConflict: Bool { store.workspace.profile != original }
    private var validLengths: Bool { draft.degree.count <= 300 && draft.skills.count <= 3_000 && draft.achievements.count <= 5_000 }
    private var yearsSentence: String { "Enter a number from 0 to 60, or leave blank." }
    private var trimmedYears: String { draft.years.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validYears: Bool {
        if trimmedYears.isEmpty { return true }
        return NativeMoney.parse(trimmedYears.replacingOccurrences(of: ",", with: "."), limit: 60) != nil
    }
    private var salaryCriteriaVisible: Bool { draft.minimumMonthlySAR != nil || draft.unknownSalary != nil }
    private func planningPreference(_ error: String) -> Bool {
        error == "Choose a planning currency from the list." || error == "Choose monthly or annual planning amounts." || error == "Choose a recognized display time zone."
    }
    var body: some View {
        NavigationStack { ScrollViewReader { scroll in
            NativeForm {
                if hasConflict {
                    Section {
                        NativeNotice(title: "Your profile changed in another window", message: "Keep a copy of any draft text you need, then cancel and reopen this editor to use the latest profile. Your draft has not been saved.", warning: true)
                    }
                }
                Section {
                    Picker(l10n("Country or region"), selection: Binding(get: { draft.effectiveCountry }, set: { draft.targetCountry = $0 })) {
                        Text(l10n("Any country or region")).tag("")
                        ForEach(NativeProfile.countryCodes.sorted { countryName($0) < countryName($1) }, id: \.self) { code in Text(l10n.format("{0} ({1})", [String(describing: countryName(code)), String(describing: code)])).tag(code) }
                    }
                    if let error = draft.preferenceError, ["Choose a country or region from the list.", "These preferences use an unsupported version. Original data is preserved."].contains(error) { Label(l10n.message(error), systemImage: "exclamationmark.circle").font(.caption) }
                    TextField(l10n("City text, if relevant"), text: Binding(get: { draft.effectiveCity }, set: { draft.targetCity = $0 })).focused($focused)
                        .accessibilityLabel(l10n("Preferred city text, optional"))
                    if draft.preferenceError == "Use up to 100 characters for the city." { Label(l10n.message("Use up to 100 characters for the city."), systemImage: "exclamationmark.circle").font(.caption) }
                    Text(l10n("Matches returned location text only. Confirm the worksite and spelling with the employer.")).font(.caption).foregroundStyle(.secondary)
                    TextField(l10n("Role keywords"), text: Binding(get: { draft.roleKeywords ?? "" }, set: { draft.roleKeywords = $0 })).focused($focused)
                        .accessibilityLabel(l10n("Role keywords, optional"))
                    if draft.preferenceError == "Use up to 200 characters for role keywords." { Label(l10n.message("Use up to 200 characters for role keywords."), systemImage: "exclamationmark.circle").font(.caption) }
                    Text(l10n("Every space-separated word must occur in a returned role title or subtitle. This does not establish eligibility.")).font(.caption).foregroundStyle(.secondary)
                    if let error = draft.preferenceError, !planningPreference(error), !["Choose a country or region from the list.", "These preferences use an unsupported version. Original data is preserved.", "Use up to 100 characters for the city.", "Use up to 200 characters for role keywords."].contains(error) { Label(l10n.message(error), systemImage: "exclamationmark.circle").font(.caption) }
                    if let error = draft.criteriaError, draft.preferenceError == nil, !salaryCriteriaVisible { Label(l10n.message(error), systemImage: "exclamationmark.circle").font(.caption) }
                } header: { Text(l10n("Country, city and role preferences")) } footer: {
                    Text(l10n("These separate planning notes stay on this device. They do not replace your application profile or go to employers."))
                }
                Section {
                    Picker(l10n("Planning currency"), selection: Binding(get: { draft.effectiveCurrency }, set: { draft.planningCurrency = $0 })) {
                        Text(l10n("Choose a currency")).tag("")
                        ForEach(NativeProfile.currencyCodes, id: \.self) { Text($0).tag($0) }
                    }
                    if draft.preferenceError == "Choose a planning currency from the list." { Label(l10n.message("Choose a planning currency from the list."), systemImage: "exclamationmark.circle").font(.caption) }
                    Picker(l10n("Planning amount period"), selection: Binding(get: { draft.effectivePayPeriod }, set: { draft.planningPayPeriod = $0 })) {
                        Text(l10n("Monthly fixed amounts")).tag("monthly")
                        Text(l10n("Annual fixed amounts")).tag("annual")
                    }
                    if draft.preferenceError == "Choose monthly or annual planning amounts." { Label(l10n.message("Choose monthly or annual planning amounts."), systemImage: "exclamationmark.circle").font(.caption) }
                    Text(l10n("Only a default for your local offer calculator. Existing SAR criteria and source evidence stay SAR; no conversion is performed.")).font(.caption).foregroundStyle(.secondary)
                    Picker(l10n("Display time zone"), selection: Binding(get: { draft.displayTimeZone ?? "Asia/Riyadh" }, set: { draft.displayTimeZone = $0 })) {
                        Text(l10n.format("Device time zone ({0})", [String(describing: TimeZone.current.identifier)])).tag("")
                        ForEach(displayZones, id: \.self) { Text(l10n($0)).tag($0) }
                    }
                    if draft.preferenceError == "Choose a recognized display time zone." { Label(l10n.message("Choose a recognized display time zone."), systemImage: "exclamationmark.circle").font(.caption) }
                } header: { Text(l10n("Planning and display")) } footer: {
                    Text(l10n("Display zone applies to timestamps with an explicit offset. Source date-only deadlines keep their published date. Existing application-date validation still uses the Riyadh day; dates are never shifted."))
                }
                if salaryCriteriaVisible {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n("Minimum monthly pay, SAR")).font(.caption).foregroundStyle(.secondary)
                        TextField(l10n("Blank means no minimum"), text: Binding(get: { draft.minimumMonthlySAR ?? "" }, set: { draft.minimumMonthlySAR = $0 }))
                            .keyboardType(.numberPad).focused($focused).accessibilityLabel(l10n("Minimum monthly pay in SAR"))
                    }
                    if draft.hasPayFloor {
                        Picker(l10n("Unverified salaries"), selection: Binding(get: { draft.unknownSalary ?? "show" }, set: { draft.unknownSalary = $0 })) {
                            Text(l10n("Show for review")).tag("show")
                            Text(l10n("Hide unverified earlier leads")).tag("hide")
                        }
                    }
                    if let error = draft.criteriaError, error != draft.preferenceError { Label(l10n.message(error), systemImage: "exclamationmark.circle").font(.caption) }
                } header: { Text(l10n("Earlier salary criteria · monthly SAR")) } footer: {
                    Text(l10n("This filter stays monthly SAR regardless of planning currency. Use whole SAR; blank or zero means no minimum. Confirm basic salary versus fixed package. This retained preference does not filter the new public board search. It stays on this device and is excluded from discovery requests and application notes."))
                }
                }
                Section(l10n("Experience and qualifications")) {
                    VStack(alignment: .leading, spacing: 8) { Text(l10n("Relevant years of experience")).font(.caption).foregroundStyle(.secondary); TextField(l10n("Relevant years of experience"), text: $draft.years).keyboardType(.decimalPad).focused($focused) }
                    if !validYears { Label(l10n(yearsSentence), systemImage: "exclamationmark.circle").font(.caption) }
                    TextField(l10n("Degree and certifications"), text: $draft.degree, axis: .vertical).lineLimit(2...5).focused($focused)
                    if draft.degree.count > 300 { Label(l10n("Qualifications exceed 300 characters. Shorten this field before saving."), systemImage: "exclamationmark.circle").font(.caption) }
                }
                Section(l10n("Tools and responsibilities")) {
                    NativePlanningNotesEditor(text: $draft.skills, activeNote: $textEditorFocus,
                                              field: "planning.skills", label: l10n("Tools and responsibilities"),
                                              doneLabel: l10n("Done"), height: 120)
                        .id("planning.skills")
                    Text(l10n.format("{0} / 3,000 characters", [String(describing: draft.skills.count)])).font(.caption).foregroundStyle(.secondary)
                    if draft.skills.count > 3_000 { Label(l10n("Shorten tools and responsibilities before saving."), systemImage: "exclamationmark.circle").font(.caption) }
                }
                Section {
                    NativePlanningNotesEditor(text: $draft.achievements, activeNote: $textEditorFocus,
                                              field: "planning.achievements", label: l10n("Achievements you can substantiate"),
                                              doneLabel: l10n("Done"), height: 160)
                        .id("planning.achievements")
                    Text(l10n.format("{0} / 5,000 characters", [String(describing: draft.achievements.count)])).font(.caption).foregroundStyle(.secondary)
                    if draft.achievements.count > 5_000 { Label(l10n("Shorten achievements before saving."), systemImage: "exclamationmark.circle").font(.caption) }
                } header: { Text(l10n("Achievements you can substantiate")) } footer: {
                    Text(l10n("Include what changed, over what period, and your own contribution. Avoid confidential employer data."))
                }
                if let error = store.storageError { Section { Label(l10n.message(error), systemImage: "exclamationmark.triangle") } }
            }
            .onChange(of: textEditorFocus) { target in
                if let target { scroll.scrollTo(target, anchor: .center) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if let target = textEditorFocus { scroll.scrollTo(target, anchor: .center) }
            }
            .navigationTitle(l10n("Edit profile")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(l10n("Cancel")) { if dirty { confirmDiscard = true } else { dismiss() } } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n("Save")) {
                        draft.years = draft.years.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
                        draft.preferencesVersion = "2"
                        store.updateProfile(draft)
                        if store.storageError == nil { dismiss() }
                    }.disabled(!validYears || !validLengths || draft.criteriaError != nil || hasConflict)
                }
                if textEditorFocus == nil {
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button(l10n("Done")) { focused = false } }
                }
            }
        } }
        .interactiveDismissDisabled(dirty)
        .confirmationDialog(l10n("Discard unsaved profile changes?"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(l10n("Discard changes"), role: .destructive) { dismiss() }
            Button(l10n("Keep editing"), role: .cancel) { }
        }
    }
}

private struct NativeSalaryScreen: View {
    @NativeLocalization private var l10n
    @EnvironmentObject private var store: NativeCareerStore
    @State private var currency = ""
    @State private var period = "monthly"
    @State private var initialized = false
    @State private var basic = ""
    @State private var allowances = ""
    @State private var bonus = ""
    @FocusState private var focused: Bool
    private var basicAmount: Double? { NativeMoney.parse(basic, limit: 1_000_000) }
    private var allowanceAmount: Double? { NativeMoney.parse(allowances, limit: 1_000_000) }
    private var bonusAmount: Double? { NativeMoney.parse(bonus, limit: 10_000_000) }
    private var salaryValidation: String? {
        if basicAmount == nil || allowanceAmount == nil { return "Use 0 to 1,000,000 with at most two decimal places." }
        if bonusAmount == nil { return "Use 0 to 10,000,000 with at most two decimal places." }
        return nil
    }
    private func amount(_ value: Double) -> String { currency + " " + value.formatted(.number.precision(.fractionLength(0...2)).locale(l10n.locale)) }
    private func clearAmounts() { basic = ""; allowances = ""; bonus = "" }
    var body: some View {
        NativeForm {
            Section {
                NativeNotice(title: "Compare a job offer", message: "Choose the currency and pay period, then enter your own amounts. The calculator makes no assumptions about your profession, location, current pay or seniority.")
            }.listRowBackground(Color.clear)
            Section {
                Picker(l10n("Currency"), selection: $currency) {
                    Text(l10n("Choose a currency")).tag("")
                    ForEach(NativeProfile.currencyCodes, id: \.self) { Text($0).tag($0) }
                }
                Picker(l10n("Fixed amount period"), selection: $period) {
                    Text(l10n("Monthly")).tag("monthly")
                    Text(l10n("Annual")).tag("annual")
                }
                Text(l10n("Changing currency or period clears the calculator; amounts are never silently relabeled. No exchange rates, taxes or deductions are applied.")).font(.footnote)
                TextField(l10n("Basic pay for chosen period"), text: $basic).keyboardType(.decimalPad).focused($focused)
                    .accessibilityLabel(l10n.format("Basic pay for chosen period, {0}", [String(describing: (currency.isEmpty ? l10n("currency not selected") : currency))]))
                if basicAmount == nil { Label(l10n("Use 0 to 1,000,000 with at most two decimal places."), systemImage: "exclamationmark.circle").font(.caption) }
                TextField(l10n("Fixed allowances for chosen period"), text: $allowances).keyboardType(.decimalPad).focused($focused)
                    .accessibilityLabel(l10n.format("Fixed allowances for chosen period, {0}", [String(describing: (currency.isEmpty ? l10n("currency not selected") : currency))]))
                if allowanceAmount == nil { Label(l10n("Use 0 to 1,000,000 with at most two decimal places."), systemImage: "exclamationmark.circle").font(.caption) }
                TextField(l10n("Target annual bonus, not guaranteed"), text: $bonus).keyboardType(.decimalPad).focused($focused)
                    .accessibilityLabel(l10n.format("Target annual bonus, not guaranteed, {0}", [String(describing: (currency.isEmpty ? l10n("currency not selected") : currency))]))
                if bonusAmount == nil { Label(l10n("Use 0 to 10,000,000 with at most two decimal places."), systemImage: "exclamationmark.circle").font(.caption) }
                if !currency.isEmpty, let basicAmount, let allowanceAmount, let bonusAmount {
                    let fixedCents = Int((basicAmount * 100).rounded()) + Int((allowanceAmount * 100).rounded())
                    let annualCents = fixedCents * (period == "monthly" ? 12 : 1)
                    LabeledContent(l10n(period == "annual" ? "Monthly equivalent (annual ÷ 12)" : "Fixed monthly"), value: amount(Double(annualCents) / 1200))
                    LabeledContent(l10n("Fixed annual"), value: amount(Double(annualCents) / 100))
                    LabeledContent(l10n("Including target annual bonus"), value: amount(Double(annualCents + Int((bonusAmount * 100).rounded())) / 100))
                } else {
                    Text(l10n("Choose a currency and correct any invalid amount before calculating.")).font(.footnote)
                }
            } header: { Text(l10n("Compare your entered package")) } footer: {
                Text(l10n("Arithmetic from your entries only. These temporary amounts are not saved. Target bonus is not guaranteed. Blank fields count as zero. Use a comma for thousands and a dot for decimals; Arabic digits and separators are accepted. Input with more than two decimal places is rejected. Monthly equivalents are displayed to two decimal places."))
            }
            Section(l10n("The conversation to have")) {
                Text(l10n("Ask for the budgeted pay range, its currency and payment frequency."))
                Text(l10n("Clarify the responsibilities, working hours, decision-making scope and expectations for this role."))
                Text(l10n("Get basic pay, allowances, bonus terms, medical coverage, leave and relocation support in writing."))
                Text(l10n("Use verified achievements when negotiating. Compare commute, hours, probation and progression before committing."))
            }
            Section {
                DisclosureGroup(l10n("Historical Saudi salary examples · 2025")) {
                    Text(l10n("Optional reference for selected Saudi roles. These dated examples are not a salary estimate for your profession, country or experience. The amounts keep their original monthly SAR units regardless of the calculator settings."))
                        .font(.footnote).foregroundStyle(.secondary)
                    LabeledContent(l10n("Supply Chain Manager"), value: "SAR 30,000–45,000")
                    LabeledContent(l10n("Procurement Manager"), value: "SAR 30,000–50,000")
                    Text(l10n("Hays 2025: total fixed monthly package, including fixed allowances, using Q4 2024 data for the broad Saudi market. These are not basic-salary ranges."))
                        .font(.footnote).foregroundStyle(.secondary)
                    Link(l10n("Hays 2025 guide · page 38"), destination: URL(string: "https://www.hays.ae/documents/d/hays-salary-guide-ae/hays-saudi-arabia-salary-guide-2025")!)
                    Text(l10n("The Professionals 2025 reports Supply & Demand Manager at SAR 30,220 / 42,866 / 53,710 monthly for the 25th percentile / median / 75th percentile (p.49), including basic salary, housing and transportation (p.15). Different role definitions and samples are not interchangeable."))
                        .font(.footnote).foregroundStyle(.secondary)
                    Link(l10n("The Professionals 2025 guide"), destination: URL(string: "https://theprofessionals.sa/wp-content/uploads/2026/02/Salary-Guide-2025-The-Professionals.pdf")!)
                }
            }
        }
        .onAppear { if !initialized { currency = store.workspace.profile.effectiveCurrency; period = store.workspace.profile.effectivePayPeriod; initialized = true } }
        .onChange(of: currency) { _ in clearAmounts() }
        .onChange(of: period) { _ in clearAmounts() }
        .navigationTitle(l10n("Salary & negotiation")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button(l10n("Done")) { focused = false } } }
    }
}

private struct NativeIntro: View {
    @NativeLocalization private var l10n
    let eyebrow: String
    let title: String
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(l10n(eyebrow)).font(.caption2.weight(.semibold))
                .tracking(l10n.locale.language.languageCode?.identifier == "ar" ? 0 : 1.2)
                .foregroundStyle(NativeDesign.accent)
            Text(l10n(title)).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(l10n(message)).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
        }.padding(.vertical, 12).accessibilityElement(children: .combine)
    }
}

private struct NativeNotice: View {
    @NativeLocalization private var l10n
    let title: String
    let message: String
    var warning = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(l10n(title), systemImage: warning ? "exclamationmark.circle" : "sparkle").font(.subheadline.weight(.semibold))
            Text(l10n(message)).font(.footnote).foregroundStyle(.secondary).lineSpacing(2)
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(warning ? Color.orange.opacity(0.1) : NativeDesign.accentSurface, in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .combine)
    }
}

private struct NativeEmpty: View {
    @NativeLocalization private var l10n
    let title: String
    let message: String
    let icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: icon).font(.title).foregroundStyle(Color.careerAccent).accessibilityHidden(true)
            Text(l10n(title)).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(l10n(message)).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 20).accessibilityElement(children: .combine)
    }
}

extension View {
    func settingsShortcut() -> some View {
        self.toolbar { ToolbarItem(placement: .navigationBarTrailing) { NativeSettingsButton() } }
    }

    func nativeList() -> some View {
        self.listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .background(NativeDesign.canvas)
    }
}

private extension Color {
    static let careerAccent = NativeDesign.accent
}

private func nativeMatches(_ job: CareerJob, terms: [String], note: String, status: String) -> Bool {
    NativeSavedSearch.matches([job.title, job.company, job.location, job.summary, job.subtitle ?? "", note, status] + job.requirements, terms: terms)
}

private func nativeHTTPS(_ value: String) -> URL? {
    guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
    return url
}
#endif
