#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import UIKit

// A verified account grant is held in this sheet only. It cannot become a sign-in,
// extend itself, or authorize account deletion.
protocol AppleAccountServing: Sendable {
    func overview() async throws -> AppleAccountService.Overview
    func disconnect(_ session: AppleAccountService.Session) async throws
    func remove(_ document: AppleAccountService.Document) async throws
    func recover() async throws -> AppleAccountService.Recovery
    func export() async throws -> Data
    func download(_ document: AppleAccountService.Document) async throws -> Data
}

extension AppleAccountService: AppleAccountServing {}

struct AppleAccountAccess: Identifiable {
    let id = UUID()
    let context: PhoneWorkspaceActionContext
    let user: String
    let label: String
    let service: any AppleAccountServing
    let expires = ContinuousClock.now.advanced(by: .seconds(300))

    @MainActor
    func matches(_ model: NativeApplicationsStore) -> Bool {
        ContinuousClock.now < expires && model.workspaceActionContext == context &&
            (!model.connected || model.appleUserID == user)
    }
}

struct AppleAccountSettings: View {
    @NativeLocalization private var l10n
    @ObservedObject var model: NativeApplicationsStore

    var body: some View {
        Form {
            Section(l10n("Phones and saved CVs")) {
                Text(l10n("Verify with Apple to manage phones, saved CVs and exports."))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("connection.apple.explanation")
                AppleWorkspaceAction(model: model, purpose: .account, identifier: "connection.apple.manage")
            }
            Section {
                NavigationLink {
                    Form {
                        Section {
                            Text(l10n("To delete your Career Finder account, verify your Apple Account first. You’ll be asked to confirm."))
                                .fixedSize(horizontal: false, vertical: true)
                            Text(l10n("Your hosted profile, CV and application history will be deleted permanently. This keeps your Apple Account, phone drafts and copies sent to employers."))
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            AppleWorkspaceAction(model: model, purpose: .manage, identifier: "connection.apple.delete")
                        }
                    }
                    .navigationTitle(l10n("Delete account"))
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(model.deletingAppleAccount)
                } label: {
                    Label(l10n("Delete Career Finder account"), systemImage: "trash")
                        .foregroundStyle(NativeDesign.danger)
                }
                .accessibilityIdentifier("connection.apple.deleteOptions")
            }
        }
        .navigationTitle(l10n("Manage Apple sign-in"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AccountFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .pdf]
    let data: Data
    let type: UTType
    let name: String
    init(_ data: Data, as type: UTType, digest: String = "") {
        self.data = data
        self.type = type
        name = type == .pdf ? "Career-Finder-CV-" + String(digest.prefix(10)) : "Career-Finder-Records"
    }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard configuration.contentType == type, !data.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        return FileWrapper(regularFileWithContents: data)
    }
}

private extension AppleAccountService.Failure {
    var message: String {
        switch self {
        case .invalid: return "Couldn’t verify the account data. Refresh and try again."
        case .expired: return "This request expired. Sign in with Apple again."
        case .changed: return "This account doesn’t match the current workspace. Nothing changed."
        case .missing: return "This item is no longer available. Refresh to see the latest list."
        case .busy: return "This item is in use. Refresh when processing finishes."
        case .deleting: return "Deletion is incomplete. Verify your Apple Account again to finish."
        case .limited: return "Too many requests. Wait a moment and try again."
        case .unavailable: return "Couldn’t load your account. Check your connection and try again."
        case .uncertain: return "Couldn’t confirm the change. Refresh before trying again."
        case .integrity: return "The file didn’t pass verification. No copy was saved."
        case .documentChanged: return "This CV changed. Refresh and review it before removing it."
        case .tooLarge: return "The records file is too large. You can still save each CV separately."
        }
    }
}

struct AppleAccountDashboard: View {
    private typealias API = AppleAccountService

    private enum Action {
        case refresh, disconnect(API.Session), remove(API.Document), recover, records, download(API.Document)
    }

    private struct Confirmation: Identifiable {
        let id = UUID()
        let revision: UUID
        let action: Action
        let title: String
        let message: String
        let confirm: String
    }

    @NativeLocalization private var l10n
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject var model: NativeApplicationsStore
    let access: AppleAccountAccess
    @State private var overview: API.Overview?
    @State private var revision = UUID()
    @State private var confirmation: Confirmation?
    @State private var task: Task<Void, Never>?
    @State private var changing = false
    @State private var closed = false
    @State private var file: AccountFile?
    @State private var message: String?
    @State private var failed = false
    @State private var expired = false

    private var current: Bool { !closed && !expired && access.matches(model) }
    private var busy: Bool { task != nil || file != nil }
    private var canAct: Bool {
        current && !busy && phase == .active && model.canStartAppleAction(access.context)
    }
    private func isolated(_ text: String) -> String { "\u{2068}" + text + "\u{2069}" }
    private func stamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .standard) }

    var body: some View {
        NavigationStack {
            Form {
                if current {
                    Section {
                        Text(verbatim: isolated(access.label))
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("apple.account.label")
                        if task != nil {
                            ProgressView(l10n("Updating your account…"))
                        }
                        if let message { status(message) }
                    }
                    if let data = overview {
                        phones(data)
                        documents(data)
                        Section(l10n("Export")) {
                            Button { perform(.records) } label: {
                                Label(l10n("Save account records"), systemImage: "square.and.arrow.up")
                            }
                            .accessibilityIdentifier("apple.account.export")
                            Text(l10n("Saves a JSON file. Download each PDF separately. Choose a private location."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if !busy {
                        Button(l10n("Refresh")) { perform(.refresh) }
                            .accessibilityIdentifier("apple.account.retry")
                    }
                } else if !closed {
                    Text(l10n(message ?? "This request expired. Sign in with Apple again."))
                }
            }
            .privacySensitive()
            .opacity(phase == .active ? 1 : 0)
            .accessibilityHidden(phase != .active)
            .disabled(!canAct)
            .navigationTitle(l10n("Account"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n("Done")) { close() }
                        .disabled(changing)
                        .accessibilityIdentifier("apple.account.done")
                }
                ToolbarItem(placement: .primaryAction) {
                    if current {
                        Button { perform(.refresh) } label: {
                            Label(l10n("Refresh"), systemImage: "arrow.clockwise")
                        }
                        .disabled(!canAct)
                        .accessibilityIdentifier("apple.account.refresh")
                    }
                }
            }
        }
        .interactiveDismissDisabled(changing)
        .onAppear { if overview == nil && message == nil { perform(.refresh) } }
        .task(id: access.id) {
            do { try await ContinuousClock().sleep(until: access.expires) } catch { return }
            if !Task.isCancelled && !closed { expire(.expired) }
        }
        .onChange(of: model.workspaceActionContext) { context in
            if context != access.context { close() }
        }
        .onChange(of: model.appleUserID) { _ in if !access.matches(model) { close() } }
        .onChange(of: phase) { value in if value == .background { close() } }
        .onDisappear { clear() }
        .alert(item: $confirmation) { item in
            Alert(title: Text(l10n(item.title)), message: Text(verbatim: item.message),
                  primaryButton: .destructive(Text(l10n(item.confirm))) {
                      guard item.revision == revision else { return }
                      perform(item.action)
                  },
                  secondaryButton: .cancel(Text(l10n("Cancel"))))
        }
        .fileExporter(isPresented: Binding(get: { current && file != nil },
                                           set: { if !$0 { file = nil } }),
                      document: file, contentType: file?.type ?? .json,
                      defaultFilename: file?.name) { result in
            file = nil
            guard current else { return }
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                notify("Couldn’t save this file. Choose another location.", error: true)
            }
        }
    }

    private func status(_ value: String) -> some View {
        Label(l10n(value), systemImage: failed ? "exclamationmark.circle" : "checkmark.circle")
            .foregroundStyle(failed ? NativeDesign.danger : Color.primary)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("apple.account.status")
    }

    private func phones(_ data: API.Overview) -> some View {
        Section {
            if data.sessions.isEmpty { Text(l10n("No phones connected.")).foregroundStyle(.secondary) }
            ForEach(data.sessions) { phone in
                let this = phone.reference == model.currentApplePhoneReference
                let suffix = String(phone.id.prefix(8))
                VStack(alignment: .leading, spacing: 6) {
                    Label(l10n(this ? "This iPhone" : "Phone") + " · " + isolated(suffix),
                          systemImage: "iphone")
                        .font(.headline)
                    Text(verbatim: l10n("Connected on") + " " + stamp(phone.createdAt))
                    Text(verbatim: l10n("Expires on") + " " + stamp(phone.expiresAt))
                        .foregroundStyle(.secondary)
                    if !this {
                        Button(role: .destructive) {
                            let identity = l10n("Phone") + " · " + isolated(suffix) + "\n" + stamp(phone.createdAt)
                            confirmation = Confirmation(revision: revision, action: .disconnect(phone),
                                title: "Disconnect this phone?",
                                message: identity + "\n\n" + l10n("This ends its access to your account. Files on that phone stay there."),
                                confirm: "Disconnect")
                        } label: {
                            Text(l10n("Disconnect")).frame(minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("apple.account.disconnect." + suffix)
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
            }
        } header: {
            Text(verbatim: l10n("Connected phones") + " · " + isolated("\(data.sessions.count)/10"))
        }
    }

    private func documents(_ data: API.Overview) -> some View {
        Section {
            if data.documents.isEmpty { Text(l10n("No CVs saved online.")).foregroundStyle(.secondary) }
            ForEach(data.documents) { item in
                let suffix = String(item.sha256.prefix(10))
                let details = item.bytes.formatted() + " " + l10n("bytes") + " · " + isolated(suffix)
                VStack(alignment: .leading, spacing: 6) {
                    Label(isolated(item.name), systemImage: "doc.richtext")
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: details)
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.available {
                        Text(l10n("Upload incomplete")).font(.footnote)
                    }
                    if !item.removable {
                        Text(l10n("In use. Removal is unavailable.")).font(.footnote)
                    }
                    if item.available || item.removable {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 24) { actions(item, suffix: suffix, details: details) }
                            VStack(alignment: .leading) { actions(item, suffix: suffix, details: details) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 4)
            }
            if data.canRecover {
                Button { perform(.recover) } label: {
                    Label(l10n("Recover interrupted uploads"), systemImage: "arrow.clockwise.icloud")
                }
                .accessibilityIdentifier("apple.account.recover")
            }
        } header: {
            Text(verbatim: l10n("Saved CVs") + " · " + isolated("\(data.documents.count)/5"))
        } footer: {
            Text(l10n("These are online copies. Removing one keeps the CV on your phone."))
        }
    }

    @ViewBuilder
    private func actions(_ item: API.Document, suffix: String, details: String) -> some View {
        if item.available {
            Button { perform(.download(item)) } label: {
                Text(l10n("Save PDF")).frame(minHeight: 44)
            }
            .accessibilityIdentifier("apple.account.pdf." + suffix)
        }
        if item.removable {
            Button(role: .destructive) {
                let identity = isolated(item.name) + "\n" + details
                confirmation = Confirmation(revision: revision, action: .remove(item),
                    title: "Remove this saved CV?",
                    message: identity + "\n\n" + l10n("This permanently removes the online copy. Your phone and employers keep their copies."),
                    confirm: "Remove")
            } label: {
                Text(l10n("Remove")).frame(minHeight: 44)
            }
            .accessibilityIdentifier("apple.account.remove." + suffix)
        }
    }

    private func clear() {
        task?.cancel()
        changing = false
        task = nil
        revision = UUID()
        overview = nil
        file = nil
        confirmation = nil
        message = nil
    }

    private func close() {
        guard !closed else { return }
        closed = true
        clear()
        dismiss()
    }

    private func expire(_ failure: API.Failure) {
        clear()
        expired = true
        notify(failure.message, error: true)
    }

    private func notify(_ text: String, error: Bool = false) {
        message = text
        failed = error
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: l10n(text))
        }
    }

    private func perform(_ action: Action) {
        guard canAct else { return }
        let operation = UUID()
        revision = operation
        confirmation = nil
        message = nil
        switch action {
        case .disconnect, .remove, .recover: changing = true
        default: changing = false
        }
        task = Task { @MainActor in
            defer { if operation == revision { task = nil; changing = false } }
            @MainActor func active() -> Bool {
                !Task.isCancelled && revision == operation && current && phase == .active &&
                    model.canStartAppleAction(access.context)
            }
            guard active() else { return }
            var success: String?
            do {
                switch action {
                case .refresh:
                    break
                case .records:
                    let data = try await access.service.export()
                    if active() { file = AccountFile(data, as: .json) }
                    return
                case .download(let item):
                    guard overview?.documents.contains(item) == true, item.available else { return }
                    let data = try await access.service.download(item)
                    if active() { file = AccountFile(data, as: .pdf, digest: item.sha256) }
                    return
                case .disconnect(let phone):
                    guard overview?.sessions.contains(phone) == true,
                          model.currentApplePhoneReference != phone.reference else { return }
                    try await access.service.disconnect(phone)
                    success = "Phone disconnected."
                case .remove(let item):
                    guard overview?.documents.contains(item) == true, item.removable else { return }
                    try await access.service.remove(item)
                    success = "Online CV removed."
                case .recover:
                    guard overview?.canRecover == true else { return }
                    let result = try await access.service.recover()
                    if result.retryRequired > 0 { success = "Some files need to be uploaded again." }
                    else { success = result.recovered > 0 ? "Uploads recovered." : "No uploads to recover." }
                }
                // No previously displayed row can be acted on after a mutation,
                // including when loading the replacement overview fails.
                guard revision == operation else { return }
                overview = nil
                guard active() else { return }
                let refreshed = try await access.service.overview()
                guard active() else { return }
                overview = refreshed
                if let success { notify(success) }
            } catch {
                guard !Task.isCancelled && revision == operation && current else { return }
                let failure = (error as? API.Failure) ?? .unavailable
                switch failure {
                case .expired, .changed, .deleting: expire(failure)
                case .integrity, .tooLarge: notify(failure.message, error: true)
                default:
                    overview = nil
                    if success != nil {
                        notify("Change saved. Refresh to see the latest list.", error: true)
                    } else {
                        notify(failure.message, error: true)
                    }
                }
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Synthetic, disconnected account. Never used in a device or release build.
actor AppleAccountSample: AppleAccountServing {
    private typealias API = AppleAccountService
    private var connected = true
    private var saved = true
    private var interrupted = true
    private let created = Date(timeIntervalSince1970: 1_797_336_000)
    private let sample = String(repeating: "a", count: 64)

    func overview() -> AppleAccountService.Overview {
        let phone = API.Session(id: "56E056AA-2489-4C80-8947-45C9C9E55C29", createdAt: created,
                                expiresAt: created.addingTimeInterval(86400 * 30), reference: sample)
        let doc = API.Document(name: "Career Finder Sample.pdf", sha256: sample, bytes: 19_472,
                               available: !interrupted, removable: !interrupted)
        return API.Overview(sessions: connected ? [phone] : [], documents: saved ? [doc] : [],
                            canRecover: saved && interrupted)
    }
    func disconnect(_ session: AppleAccountService.Session) { connected = false }
    func remove(_ document: AppleAccountService.Document) { saved = false }
    func recover() -> AppleAccountService.Recovery {
        interrupted = false
        return .init(recovered: 1, retryRequired: 0)
    }
    func export() -> Data { Data(#"{"sample":true}"#.utf8) }
    func download(_ document: AppleAccountService.Document) async throws -> Data {
        throw API.Failure.integrity
    }
}
#endif
#endif
