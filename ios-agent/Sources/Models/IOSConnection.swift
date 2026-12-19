import Foundation
import Security
import Combine
import InventoryCore
import UIKit

struct IOSConnectionDetails: Codable, Equatable {
    var server: String
    var username: String
    var sourceId: UUID
    var userId: String?
    var targetDirectory: String

    init(server: String, username: String, sourceId: UUID, userId: String?, targetDirectory: String = IOSTargetDirectoryPreferences.defaultPath) {
        self.server = server; self.username = username; self.sourceId = sourceId; self.userId = userId
        self.targetDirectory = IOSTargetDirectoryPreferences.normalize(targetDirectory)
    }

    private enum CodingKeys: String, CodingKey { case server, username, sourceId, userId, targetDirectory }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(server: try container.decode(String.self, forKey: .server), username: try container.decode(String.self, forKey: .username), sourceId: try container.decode(UUID.self, forKey: .sourceId), userId: try container.decodeIfPresent(String.self, forKey: .userId), targetDirectory: try container.decodeIfPresent(String.self, forKey: .targetDirectory) ?? IOSTargetDirectoryPreferences.defaultPath)
    }
}

enum IOSTargetDirectoryPreferences {
    static let defaultPath = "Photos/Photos Connector"

    static func normalize(_ value: String) -> String {
        value.split(separator: "/").filter { $0 != "" && $0 != "." && $0 != ".." }.map(String.init).joined(separator: "/")
    }

    static func display(_ value: String) -> String { value.isEmpty ? "" : "/\(value)" }
}

enum IOSTransferNetworkPreferences {
    static let useCellularKey = "ios.transfers.useCellular"
    static let didChangeNotification = Notification.Name("apc.transferNetworkPreferenceDidChange")

    static func useCellularAccess(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: useCellularKey) as? Bool ?? false
    }

    static func setUseCellularAccess(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: useCellularKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

protocol IOSPasswordStore: Sendable {
    func save(_ password: String, account: String) throws
    func load(account: String) throws -> String?
    func delete(account: String) throws
}

final class IOSKeychainPasswordStore: IOSPasswordStore, @unchecked Sendable {
    private let service = "de.applephotosconnector.iosagent.nextcloud"

    func save(_ password: String, account: String) throws {
        let query = base(account)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(password.utf8)] as CFDictionary)
        if update == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(password.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw IOSKeychainError(status: status) }
        } else if update != errSecSuccess {
            throw IOSKeychainError(status: update)
        }
    }

    func load(account: String) throws -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw IOSKeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func delete(account: String) throws {
        let status = SecItemDelete(base(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw IOSKeychainError(status: status) }
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}

struct IOSKeychainError: Error, Sendable { let status: OSStatus }

@MainActor
final class IOSConnectionPreferences {
    private let defaults: UserDefaults
    private let passwordStore: any IOSPasswordStore
    private let key = "ios.connection.details.v1"

    init(defaults: UserDefaults = .standard, passwordStore: any IOSPasswordStore = IOSKeychainPasswordStore()) {
        self.defaults = defaults
        self.passwordStore = passwordStore
    }

    func load() -> (details: IOSConnectionDetails, password: String) {
        let details = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(IOSConnectionDetails.self, from: $0) }
            ?? IOSConnectionDetails(server: "", username: "", sourceId: UUID(), userId: nil)
        let password: String
        do { password = try passwordStore.load(account: account(server: details.server, username: details.username)) ?? "" }
        catch { password = "" }
        return (details, password)
    }

    func save(server: String, username: String, password: String, sourceId: UUID, userId: String? = nil, targetDirectory: String = IOSTargetDirectoryPreferences.defaultPath) throws {
        let normalizedServer = server.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        _ = try ConnectorConnection(server: normalizedServer, user: username, password: password)
        try passwordStore.save(password, account: account(server: normalizedServer, username: username))
        let details = IOSConnectionDetails(server: normalizedServer, username: username, sourceId: sourceId, userId: userId, targetDirectory: targetDirectory)
        defaults.set(try JSONEncoder().encode(details), forKey: key)
    }

    func deletePassword(server: String, username: String) throws {
        try passwordStore.delete(account: account(server: server, username: username))
    }

    func updateUserID(_ userID: String, server: String, username: String, sourceId: UUID, targetDirectory: String) throws {
        let normalizedServer = server.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let details = IOSConnectionDetails(server: normalizedServer, username: username, sourceId: sourceId, userId: userID, targetDirectory: targetDirectory)
        defaults.set(try JSONEncoder().encode(details), forKey: key)
    }

    private func account(server: String, username: String) -> String {
        "\(server.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased())|\(username)"
    }
}

enum IOSConnectionState: Equatable {
    case notConfigured, notTested, checking, connected, authenticationFailed, appMissing, networkError, serverUnavailable, invalidResponse

    var title: String {
        switch self {
        case .notConfigured: "Nicht konfiguriert"
        case .notTested: "Konfiguriert – noch nicht geprüft"
        case .checking: "Verbindung wird geprüft …"
        case .connected: "Verbunden mit Nextcloud Photos Connector App"
        case .authenticationFailed: "Anmeldung fehlgeschlagen"
        case .appMissing: "Nextcloud Photos Connector-App oder Endpoint nicht verfügbar"
        case .networkError: "Server nicht erreichbar"
        case .serverUnavailable: "Nextcloud ist vorübergehend nicht verfügbar"
        case .invalidResponse: "Unerwartete Serverantwort"
        }
    }

    init(validation: ConnectionValidation.Result) {
        switch validation {
        case .success: self = .connected
        case .authenticationFailed: self = .authenticationFailed
        case .appMissing: self = .appMissing
        case .unavailable: self = .serverUnavailable
        case .unreachable, .tlsOrNetworkError: self = .networkError
        case .unexpectedResponse: self = .invalidResponse
        }
    }
}

enum IOSLoginFailure: Equatable {
    case network, timeout, invalidResponse, invalidConfiguration, credentialStorage, connectionVerification, server(Int), unexpected

    var message: String {
        switch self {
        case .network: "Netzwerkfehler während der Anmeldung. Prüfe die Verbindung und starte den Login erneut."
        case .timeout: "Die Freigabe wurde nicht rechtzeitig empfangen. Starte den Login erneut."
        case .invalidResponse: "Nextcloud hat eine ungültige Login-Antwort geliefert. Starte den Login erneut."
        case .invalidConfiguration: "Prüfe Serveradresse und Quellen-ID, bevor du den Login erneut startest."
        case .credentialStorage: "Die Zugangsdaten konnten nicht sicher gespeichert werden. Starte den Login erneut."
        case .connectionVerification: "Die Zugangsdaten wurden sicher gespeichert, aber die Verbindung konnte nicht bestätigt werden. Prüfe die Verbindung oder starte den Login erneut."
        case .server(let status): "Nextcloud hat die Anmeldung mit HTTP \(status) abgelehnt. Prüfe die Serververbindung und starte den Login erneut."
        case .unexpected: "Die Anmeldung ist unerwartet fehlgeschlagen. Starte den Login erneut."
        }
    }

    var diagnosticLabel: String {
        switch self {
        case .network: "network"
        case .timeout: "timeout"
        case .invalidResponse: "invalidResponse"
        case .invalidConfiguration: "invalidConfiguration"
        case .credentialStorage: "credentialStorage"
        case .connectionVerification: "connectionVerification"
        case .server(let status): "serverHTTP_\(status)"
        case .unexpected: "unexpected"
        }
    }
}

private enum IOSLoginCompletionError: Error {
    case validationFailed, credentialStorage
}

@MainActor
final class IOSConnectionModel: ObservableObject {
    @Published var server: String
    @Published var username: String
    @Published var password: String
    @Published var sourceId: String
    @Published var targetDirectory: String
    @Published private(set) var userId: String?
    @Published var useCellularForTransfers: Bool
    @Published private(set) var loginFlowState: IOSLoginFlowState = .idle
    @Published private(set) var loginFailure: IOSLoginFailure?
    @Published private(set) var state: IOSConnectionState = .notConfigured
    @Published var isShowingSaveError = false
    private let preferences: IOSConnectionPreferences
    private var loginTask: Task<Void, Never>?
    private var loginPollTask: Task<LoginFlowCredentials, Error>?
    private var loginAttempts = IOSLoginAttemptGate()
    private var validatedConnection: (server: String, username: String, password: String)?
    private let loginServiceFactory: () -> NextcloudLoginFlowService
    private let browserOpener: (URL) async -> Bool
    private let userIDResolver: (URL, String, String) async throws -> String
    private let connectionValidator: (ConnectorConnection) async -> ConnectionValidation

    init(
        preferences: IOSConnectionPreferences = IOSConnectionPreferences(),
        loginServiceFactory: @escaping () -> NextcloudLoginFlowService = { NextcloudLoginFlowService() },
        browserOpener: @escaping (URL) async -> Bool = { await UIApplication.shared.open($0) },
        userIDResolver: @escaping (URL, String, String) async throws -> String = { try await IOSConnectionModel.fetchUserID(server: $0, loginName: $1, appPassword: $2) },
        connectionValidator: @escaping (ConnectorConnection) async -> ConnectionValidation = { await NextcloudConnectionClient(connection: $0).validate() }
    ) {
        IOSImportDiagnostics.log("[Startup] IOSConnectionModel init begin")
        self.preferences = preferences
        self.loginServiceFactory = loginServiceFactory
        self.browserOpener = browserOpener
        self.userIDResolver = userIDResolver
        self.connectionValidator = connectionValidator
        let saved = preferences.load()
        server = saved.details.server
        username = saved.details.username
        password = saved.password
        userId = saved.details.userId
        targetDirectory = saved.details.targetDirectory
        sourceId = saved.details.sourceId.uuidString.lowercased()
        useCellularForTransfers = IOSTransferNetworkPreferences.useCellularAccess()
        state = server.isEmpty || username.isEmpty || password.isEmpty ? .notConfigured : .notTested
        IOSImportDiagnostics.log("[Startup] IOSConnectionModel init end")
    }

    deinit { loginTask?.cancel(); loginPollTask?.cancel() }

    var parsedSourceId: UUID? { UUID(uuidString: sourceId.trimmingCharacters(in: .whitespacesAndNewlines)) }
    var hasConfiguredConnection: Bool { !server.isEmpty && !username.isEmpty && !password.isEmpty }

    func save() throws {
        guard let parsedSourceId else { throw UploadError.invalidConfiguration }
        try preferences.save(server: server, username: username, password: password, sourceId: parsedSourceId, userId: nil, targetDirectory: targetDirectory)
        userId = nil
        validatedConnection = nil
    }

    func saved() { state = server.isEmpty || username.isEmpty || password.isEmpty ? .notConfigured : .notTested }
    func markEdited() {
        if let validatedConnection,
           validatedConnection.server == server,
           validatedConnection.username == username,
           validatedConnection.password == password {
            return
        }
        if loginAttempts.activeID != nil {
            // Editing connection details invalidates the in-flight flow; its
            // late poll response must never be stored against edited settings.
            cancelBrowserLogin()
        }
        self.validatedConnection = nil
        loginFlowState = .idle
        loginFailure = nil
        state = server.isEmpty || username.isEmpty || password.isEmpty ? .notConfigured : .notTested
    }
    func markConnectionValidated(userID: String? = nil) {
        validatedConnection = (server, username, password)
        self.userId = userID
        state = .connected
    }
    func setUseCellularForTransfers(_ value: Bool) {
        useCellularForTransfers = value
        IOSTransferNetworkPreferences.setUseCellularAccess(value)
    }
    func showSaveError() { isShowingSaveError = true }

    func testConnection() async {
        guard !server.isEmpty, !username.isEmpty, !password.isEmpty, let parsedSourceId else { state = .notConfigured; return }
        state = .checking
        do {
            try preferences.save(server: server, username: username, password: password, sourceId: parsedSourceId, userId: nil, targetDirectory: targetDirectory)
            let connection = try ConnectorConnection(server: server, user: username, password: password)
            let validation = await NextcloudConnectionClient(connection: connection).validate()
            state = IOSConnectionState(validation: validation.result)
            if validation.result == .success { markConnectionValidated() }
        } catch {
            state = .notConfigured
        }
    }

    func startBrowserLogin() {
        guard loginFlowState == .idle || loginFlowState == .failed || isConnectedLoginFlow,
              parsedSourceId != nil,
              let attemptID = loginAttempts.begin() else { return }
        // Publish this synchronously so a second tap cannot cancel or replace
        // the in-flight browser approval/polling operation.
        loginFlowState = .starting
        loginFailure = nil
        loginTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard loginAttempts.isCurrent(attemptID) else { return }
            var failurePhase = "start"
            var pollTask: Task<LoginFlowCredentials, Error>?
            do {
                let service = loginServiceFactory()
                IOSImportDiagnostics.log("flow_started")
                let start = try await service.initiate(server: server)
                try ensureCurrentLoginAttempt(attemptID)
                // Start polling before handing control to the browser so approval
                // cannot race ahead of the first poll. The task belongs to this
                // long-lived model, not to the SwiftUI view being backgrounded.
                let startedPollTask = Task { try await service.poll(start) }
                pollTask = startedPollTask
                loginPollTask = startedPollTask
                failurePhase = "browser"
                guard await browserOpener(start.login) else { throw LoginFlowError.network }
                IOSImportDiagnostics.log("browser_opened")
                try ensureCurrentLoginAttempt(attemptID)
                loginFlowState = .waiting
                failurePhase = "poll"
                let credentials = try await startedPollTask.value
                loginPollTask = nil
                try ensureCurrentLoginAttempt(attemptID)
                guard let sourceID = parsedSourceId else { throw UploadError.invalidConfiguration }
                // Login Flow v2 returns these credentials once. Persist them to
                // the Keychain before any follow-up request can fail.
                failurePhase = "credentialStorage"
                try preferences.save(server: credentials.server.absoluteString, username: credentials.loginName, password: credentials.appPassword, sourceId: sourceID, userId: nil, targetDirectory: targetDirectory)
                server = credentials.server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                username = credentials.loginName
                password = credentials.appPassword
                userId = nil
                state = .notTested
                IOSImportDiagnostics.log("credentials_saved")

                failurePhase = "userResolution"
                let userID = try await userIDResolver(credentials.server, credentials.loginName, credentials.appPassword)
                try ensureCurrentLoginAttempt(attemptID)
                let connection = try ConnectorConnection(server: credentials.server.absoluteString, authUser: credentials.loginName, davUser: userID, password: credentials.appPassword)
                failurePhase = "connectionVerification"
                let validation = await connectionValidator(connection)
                try ensureCurrentLoginAttempt(attemptID)
                let validationStatus = validation.statusCode.map(String.init) ?? "none"
                IOSImportDiagnostics.log("connection_verification result=\(validation.result) status=\(validationStatus)")
                guard validation.result == .success else { throw IOSLoginCompletionError.validationFailed }
                failurePhase = "credentialMetadata"
                do { try preferences.updateUserID(userID, server: credentials.server.absoluteString, username: credentials.loginName, sourceId: sourceID, targetDirectory: targetDirectory) }
                catch { throw IOSLoginCompletionError.credentialStorage }
                userId = userID
                markConnectionValidated(userID: userID)
                loginFlowState = .connected(userID: userID)
                loginFailure = nil
                IOSImportDiagnostics.log("connection_verified")
                _ = loginAttempts.finish(attemptID)
                loginTask = nil
            } catch is CancellationError {
                pollTask?.cancel()
                finishLoginAttempt(attemptID, state: .idle)
            }
            catch LoginFlowError.cancelled {
                pollTask?.cancel()
                finishLoginAttempt(attemptID, state: .idle)
            }
            catch {
                guard loginAttempts.isCurrent(attemptID) else { return }
                pollTask?.cancel()
                loginFailure = Self.safeLoginFailure(error)
                IOSImportDiagnostics.log("login.failure phase=\(failurePhase) category=\(loginFailure?.diagnosticLabel ?? "unexpected")")
                finishLoginAttempt(attemptID, state: .failed)
            }
        }
    }

    private var isConnectedLoginFlow: Bool {
        if case .connected = loginFlowState { return true }
        return false
    }

    private func ensureCurrentLoginAttempt(_ attemptID: UUID) throws {
        try Task.checkCancellation()
        guard loginAttempts.isCurrent(attemptID) else { throw LoginFlowError.cancelled }
    }

    private func finishLoginAttempt(_ attemptID: UUID, state: IOSLoginFlowState) {
        guard loginAttempts.finish(attemptID) else { return }
        loginPollTask?.cancel()
        loginPollTask = nil
        loginTask = nil
        loginFlowState = state
    }

    private static func safeLoginFailure(_ error: Error) -> IOSLoginFailure {
        if error is IOSKeychainError { return .credentialStorage }
        if let error = error as? IOSLoginCompletionError {
            switch error {
            case .validationFailed: return .connectionVerification
            case .credentialStorage: return .credentialStorage
            }
        }
        if let error = error as? LoginFlowError {
            switch error {
            case .invalidServer: return .invalidConfiguration
            case .invalidResponse, .invalidReturnedURL: return .invalidResponse
            case .timeout: return .timeout
            case .cancelled: return .unexpected
            case .network: return .network
            case .http(let status): return .server(status)
            }
        }
        if error is URLError { return .network }
        if let error = error as? UploadError, case let .http(status) = error { return .server(status) }
        if error is UploadError { return .invalidConfiguration }
        return .unexpected
    }

    func cancelBrowserLogin() {
        let task = loginTask
        loginAttempts.invalidate()
        loginTask = nil
        loginPollTask?.cancel()
        loginPollTask = nil
        loginFlowState = .idle
        loginFailure = nil
        task?.cancel()
    }

    func disconnect() {
        cancelBrowserLogin()

        do {
            try preferences.deletePassword(server: server, username: username)
            password = ""
            userId = nil
            validatedConnection = nil
            loginFlowState = .idle
            state = .notConfigured
        } catch {
            isShowingSaveError = true
        }
    }

    private static func fetchUserID(server: URL, loginName: String, appPassword: String) async throws -> String {
        let connection = try ConnectorConnection(server: server.absoluteString, user: loginName, password: appPassword)
        var components = URLComponents(url: connection.base.appendingPathComponent("ocs/v1.php/cloud/user"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "format", value: "json")]
        guard let url = components?.url else { throw LoginFlowError.invalidResponse }
        var requestWithHeaders = URLRequest(url: url)
        requestWithHeaders.httpMethod = "GET"
        requestWithHeaders.setValue("Basic " + Data("\(loginName):\(appPassword)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        requestWithHeaders.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        requestWithHeaders.setValue("application/json", forHTTPHeaderField: "Accept")
        let response = try await NetworkTransport().send(requestWithHeaders, file: nil)
        guard let object = try JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let ocs = object["ocs"] as? [String: Any], let data = ocs["data"] as? [String: Any],
              let id = data["id"] as? String, !id.isEmpty else { throw LoginFlowError.invalidResponse }
        return id
    }

    func makeConnection() throws -> ConnectorConnection {
        try ConnectorConnection(server: server, authUser: username, davUser: userId ?? username, password: password)
    }
}

enum IOSLoginFlowState: Equatable {
    case idle, starting, waiting, failed
    case connected(userID: String)
}

/// Prevents duplicate browser flows and stale tasks from completing a newer attempt.
struct IOSLoginAttemptGate {
    private(set) var activeID: UUID?

    mutating func begin() -> UUID? {
        guard activeID == nil else { return nil }
        let id = UUID()
        activeID = id
        return id
    }

    func isCurrent(_ id: UUID) -> Bool { activeID == id }

    @discardableResult
    mutating func finish(_ id: UUID) -> Bool {
        guard activeID == id else { return false }
        activeID = nil
        return true
    }

    mutating func invalidate() { activeID = nil }
}
