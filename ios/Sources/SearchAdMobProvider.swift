#if os(iOS)
import Foundation
import OSLog
import SwiftUI
import UIKit
import SafariServices
import GoogleMobileAds
import UserMessagingPlatform

/// Demo banners require an explicit opt-in in a Debug build.
@MainActor private struct SearchAdMobConfiguration {
    let bannerUnitID: String

    init?(bundle: Bundle = .main) {
        #if DEBUG
        guard bundle.object(forInfoDictionaryKey: "CareerDemoAdsEnabled") as? String == "YES",
              bundle.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String == "ca-app-pub-3940256099942544~1458002511",
              let unitID = bundle.object(forInfoDictionaryKey: "CareerAdMobBannerUnitIdentifier") as? String,
              unitID == "ca-app-pub-3940256099942544/2435281174" else { return nil }
        bannerUnitID = unitID
        #else
        return nil
        #endif
    }
}

struct SearchAdReportDestination: Identifiable {
    let id = UUID()
    let url: URL
}

/// Owns at most one loaded banner for one submitted Search. A no-fill response
/// never publishes a candidate, so the List has no empty ad row or spacer.
@MainActor
final class SearchAdMobProvider: ObservableObject {
    static let shared = SearchAdMobProvider()

    @Published private(set) var canRequest = false
    @Published private(set) var privacyOptionsRequired = false
    @Published private(set) var presentingOptions = false
    @Published private(set) var optionsUnavailable = false
    @Published private(set) var candidate: SearchAdCandidate?
    @Published var reportDestination: SearchAdReportDestination?

    private let log = Logger(subsystem: "org.example.careerfinder", category: "AdConsent")
    private let configuration = SearchAdMobConfiguration()
    private var consentStarted = false
    private var sdkStarted = false
    private var attemptedCurrentSession = false
    private var activeSession: UUID?
    private var activeUnit: SearchAdMobUnit?

    private init() {}

    func candidateReady(for session: UUID) -> Bool {
        activeSession == session && candidate != nil
    }

    func startConsentIfNeeded() {
        guard !consentStarted, configuration != nil,
              !CareerAppEnvironment.isUIAcceptance || CareerAppEnvironment.isAdMobUIAcceptance else { return }
        consentStarted = true
        // The app's limited-ad choice applies even if the user consents to more.
        // ConsentInformation still determines whether a request is allowed at all.
        UserDefaults.standard.set(0, forKey: "gad_has_consent_for_cookies")
        Task {
            do {
                let parameters = RequestParameters()
                try await ConsentInformation.shared.requestConsentInfoUpdate(with: parameters)
            } catch {
                log.info("Consent update failed: \(error.localizedDescription, privacy: .private)")
                // Google may retain a prior session's permission after an update error.
                // canRequestAds, never our own cache, makes the request decision.
            }
            // Publish the options entry only after the startup form has finished.
            // An overlapping options request must never revive an older consent state.
            do {
                try await ConsentForm.loadAndPresentIfRequired(from: nil)
            } catch {
                log.info("Consent form failed: \(error.localizedDescription, privacy: .private)")
                // A failed form leaves canRequestAds false unless UMP itself has
                // an eligible consent state from the previous session.
            }
            activateIfPermitted()
        }
    }

    func presentPrivacyOptions() {
        guard privacyOptionsRequired, !presentingOptions else { return }
        presentingOptions = true
        optionsUnavailable = false
        // A change can allow ads while withdrawing consent for the previously loaded creative.
        // Retire it now. A later search can request a new one using the latest choices.
        canRequest = false
        candidate = nil
        activeUnit = nil
        Task {
            defer { presentingOptions = false }
            do {
                try await ConsentForm.presentPrivacyOptionsForm(from: nil)
                activateIfPermitted()
            } catch {
                // Leave ads paused. The user can reopen the form to try again.
                optionsUnavailable = true
            }
        }
    }

    private func activateIfPermitted() {
        privacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        guard ConsentInformation.shared.canRequestAds else {
            canRequest = false
            candidate = nil
            activeUnit = nil
            return
        }
        guard applyLimitedAds() else { return }
        if !sdkStarted {
            MobileAds.shared.start()
            sdkStarted = true
        }
        canRequest = true
    }

    // Reapply the publisher restrictions after consent changes and immediately
    // before each load, including when the SDK is already running.
    private var limitedSettingsActive: Bool {
        let request = MobileAds.shared.requestConfiguration
        return UserDefaults.standard.object(forKey: "gad_has_consent_for_cookies") as? Int == 0
            && request.publisherPrivacyPersonalizationState == .disabled && !request.coarseLocationCollectionEnabled
    }

    #if DEBUG && targetEnvironment(simulator)
    var demoLoadStatus: String {
        guard canRequest else { return "waiting" }
        guard limitedSettingsActive else { return "configuration changed" }
        if candidate != nil { return "loaded" }
        if attemptedCurrentSession { return activeUnit == nil ? "unfilled" : "loading" }
        return "eligible"
    }
    #endif

    private func applyLimitedAds() -> Bool {
        UserDefaults.standard.set(0, forKey: "gad_has_consent_for_cookies")
        let request = MobileAds.shared.requestConfiguration
        request.publisherPrivacyPersonalizationState = .disabled
        request.coarseLocationCollectionEnabled = false
        request.setPublisherFirstPartyIDEnabled(false)
        guard limitedSettingsActive else {
            // If any readable restriction failed to apply, leave the job list ad-free.
            canRequest = false
            candidate = nil
            activeUnit = nil
            return false
        }
        return true
    }

    func prepare(for session: UUID, width availableWidth: CGFloat) {
        guard canRequest, !presentingOptions, ConsentInformation.shared.canRequestAds, let configuration,
              availableWidth.isFinite, availableWidth >= 240,
              !CareerAppEnvironment.isUIAcceptance || CareerAppEnvironment.isAdMobUIAcceptance else { return }
        if activeSession != session {
            activeSession = session
            activeUnit = nil
            candidate = nil
            attemptedCurrentSession = false
        }
        guard !attemptedCurrentSession else { return }
        attemptedCurrentSession = true

        // A short inline adaptive creative fits within the compact Search row.
        // The ad request contains no keywords, location, job, CV, profile, or
        // application identity. The SDK controls its own device signals.
        let unit = SearchAdMobUnit(adUnitID: configuration.bannerUnitID, width: floor(availableWidth))
        activeUnit = unit
        unit.onLoaded = { [weak self, weak unit] in
            guard let self, let unit, self.activeSession == session, self.activeUnit === unit else { return }
            self.candidate = SearchAdCandidate(width: unit.width, render: { [unit] impression in
                unit.onImpression = impression
                return AnyView(SearchAdMobBanner(unit: unit).frame(width: unit.width, height: unit.height))
            }, report: { [weak self] in
                self?.openReportForm()
            })
        }
        unit.onNoFill = { [weak self, weak unit] in
            guard let self, let unit, self.activeSession == session, self.activeUnit === unit else { return }
            self.activeUnit = nil
            self.candidate = nil
        }
        unit.onUnexpectedRefresh = { [weak self, weak unit] in
            guard let self, let unit, self.activeSession == session, self.activeUnit === unit else { return }
            self.activeUnit = nil
            self.candidate = nil
        }
        guard applyLimitedAds() else { return }
        unit.loadOnce()
    }

    private func openReportForm() {
        let selected = UserDefaults.standard.string(forKey: NativeLanguage.storageKey)
        let language = NativeLanguage(rawValue: selected ?? NativeLanguage.system.rawValue) ?? .system
        let arabic = language.locale.language.languageCode?.identifier == "ar"
        let code = arabic ? "ar" : "en"
        guard let url = URL(string: "https://support.google.com/ads/troubleshooter/4578507?hl=\(code)") else { return }
        reportDestination = SearchAdReportDestination(url: url)
    }
}

/// Retains the exact loaded creative across SwiftUI List virtualization. The
/// publisher unit must have automatic refresh disabled in AdMob; a second
/// receive callback is treated as configuration failure and retires the row.
@MainActor
private final class SearchAdMobUnit: NSObject, BannerViewDelegate, AdSizeDelegate {
    let banner: BannerView
    let width: CGFloat
    let height: CGFloat
    var onLoaded: (() -> Void)?
    var onNoFill: (() -> Void)?
    var onUnexpectedRefresh: (() -> Void)?
    var onImpression: (() -> Void)? { didSet { deliverImpressionIfReady() } }
    private var didLoad = false
    private var didImpress = false
    private var didDeliverImpression = false

    init(adUnitID: String, width: CGFloat) {
        let size = inlineAdaptiveBanner(width: width, maxHeight: 70)
        // The inline-adaptive request size can carry a placeholder height.
        // Reserve its bounded maximum only after a creative actually loads.
        self.width = width
        self.height = 70
        banner = BannerView(adSize: size)
        super.init()
        banner.isAutoloadEnabled = false
        banner.adUnitID = adUnitID
        banner.delegate = self
        banner.adSizeDelegate = self
    }

    func loadOnce() {
        #if DEBUG && targetEnvironment(simulator)
        if CareerAppEnvironment.isAdMobUIAcceptance {
            Logger(subsystem: "org.example.careerfinder", category: "AdConsent").notice("Demo requested")
        }
        #endif
        banner.load(Request())
    }

    func attach(to container: UIView) {
        guard banner.superview !== container else { return }
        banner.removeFromSuperview()
        banner.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            banner.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
    }

    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        guard fitsPlacement(bannerView.adSize) else {
            banner.removeFromSuperview()
            if didLoad { onUnexpectedRefresh?() } else { onNoFill?() }
            return
        }
        guard !didLoad else {
            banner.removeFromSuperview()
            onUnexpectedRefresh?()
            return
        }
        didLoad = true
        onLoaded?()
    }

    func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
        #if DEBUG && targetEnvironment(simulator)
        if CareerAppEnvironment.isAdMobUIAcceptance {
            let code = (error as NSError).code
            Logger(subsystem: "org.example.careerfinder", category: "AdConsent").notice("Demo delivery error \(code, privacy: .public)")
        }
        #endif
        if !didLoad { onNoFill?() }
    }

    func adView(_ bannerView: BannerView, willChangeAdSizeTo size: AdSize) {
        guard !fitsPlacement(size), didLoad else { return }
        banner.removeFromSuperview()
        onUnexpectedRefresh?()
    }

    func bannerViewDidRecordImpression(_ bannerView: BannerView) {
        guard !didImpress else { return }
        didImpress = true
        deliverImpressionIfReady()
    }

    private func deliverImpressionIfReady() {
        guard didImpress, !didDeliverImpression, let onImpression else { return }
        didDeliverImpression = true
        onImpression()
    }

    private func fitsPlacement(_ size: AdSize) -> Bool {
        let actual = size.size
        return actual.width.isFinite && actual.height.isFinite &&
            actual.width > 0 && actual.height > 0 &&
            actual.width <= width + 0.5 && actual.height <= height + 0.5
    }
}

private struct SearchAdMobBanner: UIViewRepresentable {
    let unit: SearchAdMobUnit

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        unit.attach(to: container)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        unit.attach(to: uiView)
    }

}

struct NativeSafariBrowser: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
