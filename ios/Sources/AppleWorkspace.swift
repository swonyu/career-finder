import Foundation
import CryptoKit

/// These operations are exclusively for the native Apple flow. In particular,
/// no user-specified service, browser identity or paired session is accepted.
enum AppleWorkspaceService {
    enum Purpose: String { case login, manage, account }
    enum Endpoint: String { case challenge, session, delete }

    struct Proof {
        let user: String
        let identityToken: String
        let authorizationCode: String

        init(user: String, token: Data?, code: Data?, state: String?, expectedState: String) throws {
            guard !expectedState.isEmpty, state == expectedState, AppleWorkspaceBinding.validUser(user),
                  let token, (1...16_384).contains(token.count),
                  let code, (1...4_096).contains(code.count), code.allSatisfy({ (33...126).contains($0) }),
                  let jwt = String(data: token, encoding: .ascii),
                  jwt.range(of: #"\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z"#,
                            options: .regularExpression) != nil else { throw Failure.invalid }
            self.user = user
            identityToken = jwt
            authorizationCode = String(decoding: code, as: UTF8.self)
        }
    }

    struct Deletion: Equatable {
        let workspace: String
        let label: String
        let ticket: String
    }

    struct Account: Equatable {
        let workspace: String
        let label: String
        let ticket: String
    }

    enum Session: Equatable {
        case login(workspace: String, code: String)
        case manage(Deletion)
        case account(Account)
    }

    enum Failure: Error {
        case invalid, unavailable, expired, missing, busy, deleting, limited, changed, pairing, uncertain, sessionLimit, capacity

        var message: String {
            switch self {
            case .invalid: return "Couldn’t verify Apple sign-in. Try again."
            case .unavailable: return "Apple sign-in is unavailable right now. Check your connection and try again."
            case .expired: return "This request expired. Sign in with Apple again."
            case .missing: return "No Career Finder account was found for this Apple Account."
            case .busy: return "An application is still processing. Try deleting your account once it finishes."
            case .deleting: return "Deletion is incomplete. Verify your Apple Account again to finish."
            case .limited: return "Too many sign-in attempts. Wait a few minutes and try again."
            case .changed: return "This account doesn’t match the current workspace. Nothing changed."
            case .pairing: return "Couldn’t connect to your workspace. Sign in with Apple again."
            case .sessionLimit: return "This workspace has reached its phone limit. Disconnect an older phone and try again."
            case .capacity: return "New workspaces are temporarily full. You can still search without signing in."
            case .uncertain: return "Couldn’t confirm deletion. Check your connection and verify your Apple Account again."
            }
        }

        init(code: String?, status: Int) {
            if status == 429 { self = .limited; return }
            switch code {
            case "invalid_challenge", "invalid_ticket": self = .expired
            case "account_not_found": self = .missing
            case "account_changed": self = .changed
            case "work_in_flight": self = .busy
            case "account_deleting", "deletion_pending": self = .deleting
            case "rate_limited": self = .limited
            case "session_limit": self = .sessionLimit
            case "capacity_reached": self = .capacity
            case "provider_unavailable", "auth_unavailable": self = .unavailable
            default: self = status >= 500 ? .unavailable : .invalid
            }
        }
    }

    typealias Reply = [String: ApplicationValue]
    private static let maxResponse = 16_384

    static func nonce(for challenge: String) -> String {
        SHA256.hash(data: Data(challenge.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isSecret(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func request(_ endpoint: Endpoint, _ fields: [String: String]) throws -> URLRequest {
        let address = MobileApplicationPolicy.hostedServiceOrigin + "/api/auth/apple/" + endpoint.rawValue
        guard let url = URL(string: address), url.scheme == "https" else { throw Failure.invalid }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: endpoint == .delete ? 90 : 35)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONEncoder().encode(fields)
        guard (request.httpBody?.count ?? 0) <= (endpoint == .session ? 24_576 : 1_024) else { throw Failure.invalid }
        return request
    }

    static func decode(_ data: Data, status: Int) throws -> Reply {
        guard data.count <= maxResponse else { throw Failure.invalid }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard status == 200, let reply, reply["ok"] == .bool(true), reply["error"] == nil else {
            throw Failure(code: reply?["error"]?.object["code"]?.string, status: status)
        }
        return reply
    }

    static func configuration(for request: URLRequest) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = request.timeoutInterval
        return config
    }

    private static func post(_ endpoint: Endpoint, fields: [String: String]) async throws -> Reply {
        try Task.checkCancellation()
        let request = try request(endpoint, fields)
        let config = configuration(for: request)
        let session = URLSession(configuration: config, delegate: ApplicationNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard !MobileApplicationPolicy.isPlaceholder(request.url) else { throw URLError(.notConnectedToInternet) }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, response.url == request.url else { throw Failure.invalid }
        guard http.mimeType?.lowercased() == "application/json", response.expectedContentLength <= maxResponse else {
            throw Failure(code: nil, status: http.statusCode)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxResponse else { throw Failure.invalid }
            data.append(byte)
        }
        return try decode(data, status: http.statusCode)
    }

    static func challenge(_ purpose: Purpose) async throws -> String {
        let reply = try await post(.challenge, fields: ["purpose": purpose.rawValue])
        return try parseChallenge(reply)
    }

    static func parseChallenge(_ reply: Reply) throws -> String {
        guard Set(reply.keys) == ["ok", "challenge"], reply["ok"] == .bool(true),
              let value = reply["challenge"]?.string,
              isSecret(value) else { throw Failure.invalid }
        return value
    }

    static func parseSession(_ reply: Reply, purpose: Purpose) throws -> Session {
        guard reply["ok"] == .bool(true), let workspace = reply["workspaceId"]?.string,
              UUID(uuidString: workspace) != nil else { throw Failure.invalid }
        switch purpose {
        case .login:
            guard Set(reply.keys) == ["ok", "workspaceId", "pairingCode"], let code = reply["pairingCode"]?.string,
                  code.range(of: #"\A[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}(?:-[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}){3}\z"#,
                             options: .regularExpression) != nil else { throw Failure.invalid }
            return .login(workspace: workspace, code: code)
        case .manage, .account:
            let key = purpose == .manage ? "deletionTicket" : "accountTicket"
            guard Set(reply.keys) == ["ok", "workspaceId", "accountLabel", key],
                  let ticket = reply[key]?.string, isSecret(ticket),
                  let label = reply["accountLabel"]?.string, (1...320).contains(label.utf8.count),
                  !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
            if purpose == .account {
                return .account(Account(workspace: workspace, label: label, ticket: ticket))
            }
            return .manage(Deletion(workspace: workspace, label: label, ticket: ticket))
        }
    }

    static func session(purpose: Purpose, challenge: String, proof: Proof) async throws -> Session {
        guard isSecret(challenge) else { throw Failure.invalid }
        let reply = try await post(.session, fields: [
            "purpose": purpose.rawValue, "challenge": challenge,
            "identityToken": proof.identityToken, "authorizationCode": proof.authorizationCode
        ])
        return try parseSession(reply, purpose: purpose)
    }

    static func deletionResult(_ reply: Reply) throws -> Bool {
        guard Set(reply.keys) == ["ok", "deleted", "revoked"],
              reply["ok"] == .bool(true), reply["deleted"] == .bool(true),
              case .bool(let revoked)? = reply["revoked"] else { throw Failure.uncertain }
        return revoked
    }

    static func delete(_ confirmation: Deletion) async throws -> Bool {
        do {
            let reply = try await post(.delete, fields: [
                "deletionTicket": confirmation.ticket, "expectedWorkspaceId": confirmation.workspace,
                "confirmation": "DELETE"
            ])
            return try deletionResult(reply)
        } catch let failure as Failure {
            switch failure {
            case .invalid, .unavailable: throw Failure.uncertain
            default: throw failure
            }
        } catch { throw Failure.uncertain }
    }
}

#if os(iOS)
import AuthenticationServices
import SwiftUI
import UIKit

@MainActor
private final class AppleWorkspaceFlow: NSObject, ObservableObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    typealias Service = AppleWorkspaceService

    private struct Attempt {
        let purpose: Service.Purpose
        let model: NativeApplicationsStore
        let context: PhoneWorkspaceActionContext
        let state = UUID().uuidString
        let challenge: String
        let window: UIWindow
    }

    struct PendingDelete: Identifiable {
        let id = UUID()
        let context: PhoneWorkspaceActionContext
        let user: String
        let account: Service.Deletion
    }

    @Published private(set) var working = false
    @Published private(set) var deleting = false
    @Published private(set) var notice: String?
    @Published private(set) var failed = false
    @Published var confirmation: PendingDelete?
    @Published var dashboard: AppleAccountAccess?
    private var controller: ASAuthorizationController?
    private var pending: Attempt?
    private var work: Task<Void, Never>?

    private func finish(_ error: Error? = nil) {
        working = false
        work = nil
        pending = nil
        controller = nil
        if let error, !(error is CancellationError) {
            failed = true
            notice = ((error as? Service.Failure) ?? .unavailable).message
        }
    }

    func cancel() {
        guard !deleting else { return }
        let previous = controller
        work?.cancel()
        dashboard = nil
        confirmation = nil
        finish()
        previous?.cancel()
    }

    func start(model: NativeApplicationsStore, purpose: Service.Purpose, window: UIWindow) {
        guard !working else { return }
        let context = model.workspaceActionContext
        guard model.canStartAppleAction(context),
              !model.connected || (purpose != .login && model.appleUserID != nil) else {
            failed = true
            notice = "Finish your current action and try again."
            return
        }
        #if DEBUG && targetEnvironment(simulator)
        if CareerAppEnvironment.isUIAcceptance {
            // The isolated acceptance workspace must never contact a live provider.
            if purpose == .account, ProcessInfo.processInfo.environment["CAREER_UI_APPLE_ACCOUNT"] == "sample" {
                dashboard = AppleAccountAccess(context: context, user: "sample", label: "s••••@example.invalid",
                                               service: AppleAccountSample())
                return
            }
            finish(Service.Failure.unavailable)
            return
        }
        #endif
        working = true
        notice = nil
        failed = false
        confirmation = nil
        work = Task {
            do {
                let challenge = try await Service.challenge(purpose)
                try Task.checkCancellation()
                guard model.canStartAppleAction(context), window.windowScene?.activationState == .foregroundActive else {
                    throw Service.Failure.changed
                }
                let attempt = Attempt(purpose: purpose, model: model, context: context,
                                      challenge: challenge, window: window)
                pending = attempt
                let request = ASAuthorizationAppleIDProvider().createRequest()
                if purpose == .login { request.requestedScopes = [.email] }
                request.state = attempt.state
                request.nonce = Service.nonce(for: challenge)
                let auth = ASAuthorizationController(authorizationRequests: [request])
                auth.delegate = self
                auth.presentationContextProvider = self
                controller = auth
                auth.performRequests()
            } catch {
                if !Task.isCancelled { finish(error) }
            }
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        // The native control's actual window is retained for the entire challenge.
        pending?.window ?? ASPresentationAnchor()
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        guard self.controller === controller else { return }
        if (error as? ASAuthorizationError)?.code == .canceled { finish() }
        else { finish(Service.Failure.invalid) }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization result: ASAuthorization) {
        guard self.controller === controller, let attempt = pending else { return }
        self.controller = nil
        pending = nil
        guard let credential = result.credential as? ASAuthorizationAppleIDCredential else {
            finish(Service.Failure.invalid)
            return
        }
        work = Task {
            do {
                let model = attempt.model
                let proof = try Service.Proof(user: credential.user, token: credential.identityToken,
                                              code: credential.authorizationCode,
                                              state: credential.state, expectedState: attempt.state)
                guard model.canStartAppleAction(attempt.context),
                      !model.connected || model.appleUserID == proof.user else { throw Service.Failure.changed }
                let response = try await Service.session(purpose: attempt.purpose, challenge: attempt.challenge, proof: proof)
                try Task.checkCancellation()
                guard model.canStartAppleAction(attempt.context) else { throw Service.Failure.changed }
                switch response {
                case .login(let workspace, let code):
                    let binding = AppleWorkspaceBinding(user: proof.user, workspaceID: workspace, context: attempt.context)
                    guard await model.connect(address: MobileApplicationPolicy.hostedServiceOrigin, code: code, apple: binding),
                          model.connected, model.appleUserID == proof.user else { throw Service.Failure.pairing }
                case .account(let account):
                    guard !model.connected || (model.appleUserID == proof.user &&
                        account.workspace == attempt.context.scope.workspaceID) else { throw Service.Failure.changed }
                    let service = try AppleAccountService(workspace: account.workspace, ticket: account.ticket)
                    dashboard = AppleAccountAccess(context: attempt.context, user: proof.user,
                                                   label: account.label, service: service)
                case .manage(let account):
                    guard !model.connected || account.workspace == attempt.context.scope.workspaceID else {
                        throw Service.Failure.changed
                    }
                    confirmation = PendingDelete(context: attempt.context, user: proof.user, account: account)
                }
                if !Task.isCancelled { finish() }
            } catch {
                if !Task.isCancelled { finish(error) }
            }
        }
    }

    func delete(_ pending: PendingDelete, model: NativeApplicationsStore) {
        guard !working else { return }
        working = true
        deleting = true
        confirmation = nil
        work = Task {
            defer { deleting = false }
            do {
                _ = try await model.deleteAppleWorkspace(
                    context: pending.context, user: pending.user, workspace: pending.account.workspace
                ) { try await Service.delete(pending.account) }
                finish()
            } catch {
                finish((error as? Service.Failure) ?? .changed)
            }
        }
    }
}

/// Use Apple's genuine button with the containing scene and system styling.
private struct AppleWorkspaceButton: UIViewRepresentable {
    let purpose: AppleWorkspaceService.Purpose
    let dark: Bool
    let start: (UIWindow) -> Void

    final class Coordinator: NSObject {
        var parent: AppleWorkspaceButton
        init(_ parent: AppleWorkspaceButton) { self.parent = parent }
        @MainActor @objc func tapped(_ sender: ASAuthorizationAppleIDButton) {
            if let window = sender.window { parent.start(window) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: purpose == .login ? .signIn : .continue,
                                                  style: dark ? .white : .black)
        button.cornerRadius = 14
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped(_:)), for: .touchUpInside)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }
    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = context.environment.isEnabled
    }
}

struct AppleWorkspaceAction: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore
    let purpose: AppleWorkspaceService.Purpose
    let identifier: String
    @StateObject private var flow = AppleWorkspaceFlow()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.scenePhase) private var phase

    private var hint: String {
        switch purpose {
        case .login: return "Connects your workspace without a code."
        case .manage: return "Verify your Apple Account before confirming deletion."
        case .account: return "Verify with Apple to manage phones, saved CVs and exports."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppleWorkspaceButton(purpose: purpose, dark: colorScheme == .dark) { window in
                flow.start(model: model, purpose: purpose, window: window)
            }
            .id(colorScheme)
            .accessibilityIdentifier(identifier)
            .accessibilityHint(l10n(hint))
            .frame(maxWidth: .infinity)
            .frame(height: size.isAccessibilitySize ? 58 : 50)
            .disabled(flow.working || model.busy || model.needsDisconnectCleanup)
            if flow.working {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text(l10n(flow.deleting ? "Deleting your account…" : "Verifying your Apple Account…"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .accessibilityIdentifier(identifier + ".progress")
            } else if let notice = flow.notice {
                Text(l10n(notice))
                    .font(.footnote)
                    .foregroundStyle(flow.failed ? NativeDesign.danger : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifier + ".notice")
            }
        }
        .onChange(of: flow.notice) { value in
            if let value, UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: l10n(value))
            }
        }
        .onChange(of: phase) { newPhase in
            if newPhase == .background { flow.cancel() }
        }
        .onDisappear { if flow.dashboard == nil { flow.cancel() } }
        .sheet(item: $flow.dashboard) { access in
            AppleAccountDashboard(model: model, access: access)
                .id(access.id)
        }
        .alert(item: $flow.confirmation) { pending in
            Alert(title: Text(l10n("Delete your Career Finder account?")),
                  message: Text(verbatim: "\u{2068}" + pending.account.label + "\u{2069}\n\n" +
                    l10n("Your hosted profile, CV and application history will be deleted permanently. This keeps your Apple Account, phone drafts and copies sent to employers.")),
                  primaryButton: .destructive(Text(l10n("Delete account"))) { flow.delete(pending, model: model) },
                  secondaryButton: .cancel(Text(l10n("Cancel"))))
        }
    }
}

struct AppleWorkspaceAccess: ViewModifier {
    @ObservedObject var model: NativeApplicationsStore
    @Environment(\.scenePhase) private var phase

    private func checkAccess() async {
        guard let user = model.appleUserID, model.connected else { return }
        let generation = model.workspaceActionContext.connection
        // Apple may return both .notFound and an error. The throwing async
        // overload would discard the state needed to retire this credential.
        let state = await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: user) { state, _ in
                continuation.resume(returning: state)
            }
        }
        guard !Task.isCancelled else { return }
        switch state {
        case .revoked, .notFound, .transferred: model.endAppleSession(user: user, connection: generation)
        default: break
        }
    }

    func body(content: Content) -> some View {
        content
            .task(id: phase == .active ? model.appleUserID : nil) {
                if phase == .active { await checkAccess() }
            }
            .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)) { _ in
                Task { await checkAccess() }
            }
    }
}
#endif
