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
    @Published private(set) var state: IOSConnectionState = .notConfigured
    @Published var isShowingSaveError = false
    private let preferences: IOSConnectionPreferences
    private var loginTask: Task<Void, Never>?
    private var loginAttemptID = UUID()
    private var validatedConnection: (server: String, username: String, password: String)?

    init(preferences: IOSConnectionPreferences = IOSConnectionPreferences()) {
        IOSImportDiagnostics.log("[Startup] IOSConnectionModel init begin")
        self.preferences = preferences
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

    deinit { loginTask?.cancel() }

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
        self.validatedConnection = nil
        loginFlowState = .idle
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
        loginTask?.cancel()
        let attemptID = UUID()
        loginAttemptID = attemptID
        loginTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let serverHost = URL(string: server)?.host ?? "invalid"
            loginLog("login.start host=\(serverHost)")
            loginFlowState = .starting
            do {
                let service = NextcloudLoginFlowService()
                let start = try await service.initiate(server: server)
                guard loginAttemptID == attemptID else { return }
                let loginHost = start.login.host ?? "unknown"
                loginLog("browser.open host=\(loginHost)")
                guard await UIApplication.shared.open(start.login) else { throw LoginFlowError.network }
                guard loginAttemptID == attemptID else { return }
                loginFlowState = .waiting
                let credentials = try await service.poll(start)
                guard loginAttemptID == attemptID else { return }
                let credentialHost = credentials.server.host ?? "unknown"
                loginLog("credentials.decode.success host=\(credentialHost)")
                loginLog("canonicalUser.resolve.start")
                let userID = try await Self.fetchUserID(server: credentials.server, loginName: credentials.loginName, appPassword: credentials.appPassword)
                guard loginAttemptID == attemptID else { return }
                loginLog("canonicalUser.resolve.end userIDPresent=true")
                let connection = try ConnectorConnection(server: credentials.server.absoluteString, authUser: credentials.loginName, davUser: userID, password: credentials.appPassword)
                loginLog("nextcloud.validation.start")
                let validation = await NextcloudConnectionClient(connection: connection).validate()
                guard loginAttemptID == attemptID else { return }
                let validationStatus = validation.statusCode.map(String.init) ?? "none"
                let appValidationStatus = validation.appStatusCode.map(String.init) ?? "none"
                loginLog("nextcloud.validation.end result=\(validation.result) status=\(validationStatus) appStatus=\(appValidationStatus)")
                guard validation.result == .success else {
                    if validation.result == .appMissing {
                        let message = "Die installierte Nextcloud-App „Photos Connector“ stellt ihre API-Route nicht bereit. Aktiviere oder aktualisiere apple_photos_connector und regeneriere anschließend die Nextcloud-App-Routen."
                        loginLog("login.failure reason=connector-app-route-missing action=enable-or-update-server-app")
                        loginFlowState = .failed(message: message)
                        return
                    }
                    throw LoginFlowError.http(validation.appStatusCode ?? validation.statusCode ?? 0)
                }
                guard let sourceID = parsedSourceId else { throw UploadError.invalidConfiguration }
                loginLog("credentials.store.start")
                try preferences.save(server: credentials.server.absoluteString, username: credentials.loginName, password: credentials.appPassword, sourceId: sourceID, userId: userID, targetDirectory: targetDirectory)
                guard loginAttemptID == attemptID else { return }
                loginLog("credentials.store.end")
                server = credentials.server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                username = credentials.loginName
                password = credentials.appPassword
                userId = userID
                markConnectionValidated(userID: userID)
                loginFlowState = .connected(userID: userID)
                loginLog("login.success userIDPresent=true")
            } catch is CancellationError {
                guard loginAttemptID == attemptID else { return }
                loginFlowState = .idle
            } catch LoginFlowError.cancelled {
                guard loginAttemptID == attemptID else { return }
                loginFlowState = .idle
            }
            catch {
                guard loginAttemptID == attemptID else { return }
                loginLog("login.failure phase=app error=\(String(describing: error))")
                loginFlowState = .failed(message: "Die Anmeldung konnte nicht abgeschlossen werden. Prüfe Serveradresse, Zugangsdaten und die aktivierte Photos-Connector-App.")
            }
        }
    }

    func cancelBrowserLogin() {
        loginAttemptID = UUID()
        loginTask?.cancel()
        loginTask = nil
        loginFlowState = .idle
    }

    func disconnect() {
        loginAttemptID = UUID()
        loginTask?.cancel()
        loginTask = nil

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
        print("APC LOGIN app canonicalUser.request.start host=\(server.host ?? "unknown") path=\(url.path)")
        IOSImportDiagnostics.log("canonicalUser.request.start host=\(server.host ?? "unknown") path=\(url.path)")
        let response = try await NetworkTransport().send(requestWithHeaders, file: nil)
        print("APC LOGIN app canonicalUser.request.response status=\(response.status)")
        IOSImportDiagnostics.log("canonicalUser.request.response status=\(response.status)")
        guard (200..<300).contains(response.status) else { throw LoginFlowError.http(response.status) }
        guard let object = try JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let ocs = object["ocs"] as? [String: Any], let data = ocs["data"] as? [String: Any],
              let id = data["id"] as? String, !id.isEmpty else { throw LoginFlowError.invalidResponse }
        return id
    }

    private func loginLog(_ message: String) {
        print("APC LOGIN app \(message)")
        IOSImportDiagnostics.log(message)
    }

    func makeConnection() throws -> ConnectorConnection {
        try ConnectorConnection(server: server, authUser: username, davUser: userId ?? username, password: password)
    }
}

enum IOSLoginFlowState: Equatable {
    case idle, starting, waiting
    case failed(message: String)
    case connected(userID: String)
}
