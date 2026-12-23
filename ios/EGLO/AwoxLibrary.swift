import Combine
import CoreFoundation
import Foundation
import Security

struct ImportedCredential: Codable, Identifiable {
    let service: AwoxService
    let name: String
    let password: String

    var id: String { "\(service.rawValue)|\(name)" }
}

struct ImportedLight: Codable, Identifiable {
    let name: String
    let mac: String
    let meshID: Int
    let type: String

    var id: String { mac.uppercased() }
    var title: String { name.isEmpty ? mac : name }
    var service: AwoxService? {
        let value = type.lowercased()
        if value.contains(".tlmesh.") { return .mesh }
        if value.contains(".zigbee.") { return .zigbee }
        return nil
    }
}

struct LightGroup: Codable, Identifiable {
    let id: UUID
    var name: String
    var lightIDs: [String]
}

struct LightScene: Codable, Identifiable, Equatable {
    enum ColorSettings: Codable, Equatable {
        case white(temperature: Int)
        case color(red: UInt8, green: UInt8, blue: UInt8)
    }

    let id: UUID
    var name: String
    let brightness: Int
    let colorSettings: ColorSettings

    var mode: LightColorMode {
        switch colorSettings {
        case .white: return .white
        case .color: return .color
        }
    }

    var settings: [AwoxLightSetting] {
        switch colorSettings {
        case .white(let temperature):
            return [.whiteBrightness(brightness), .whiteTemperature(temperature)]
        case .color(let red, let green, let blue):
            return [.rgb(red, green, blue), .colorBrightness(brightness)]
        }
    }

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibraryError.invalidResponse("Scéna musí mít název.")
        }
        guard (mode == .white ? 1...100 : 10...100).contains(brightness) else {
            throw LibraryError.invalidResponse("Scéna obsahuje neplatný jas.")
        }
        if case .white(let temperature) = colorSettings, !(0...100).contains(temperature) {
            throw LibraryError.invalidResponse("Scéna obsahuje neplatnou teplotu bílé.")
        }
    }
}

struct LightLibrary: Codable {
    var credentials: [ImportedCredential] = []
    var lights: [ImportedLight] = []
    var groups: [LightGroup] = []
    var peripheralIDs: [String: UUID] = [:]
    var credentialIDs: [String: String] = [:]
    var scenes: [LightScene] = []
    var automations: [AutomationPlan] = []

    func replacingImport(credentials: [ImportedCredential], lights: [ImportedLight]) -> LightLibrary {
        var updated = self
        updated.credentials = credentials
        updated.lights = lights
        let ids = Set(lights.map(\.id))
        updated.peripheralIDs = updated.peripheralIDs.filter { ids.contains($0.key) }
        let credentialIDs = Set(credentials.map(\.id))
        updated.credentialIDs = updated.credentialIDs.filter { ids.contains($0.key) && credentialIDs.contains($0.value) }
        updated.groups = updated.groups.map { group in
            var group = group
            group.lightIDs = group.lightIDs.filter { ids.contains($0) }
            return group
        }
        return updated
    }
}

extension LightLibrary {
    private enum CodingKeys: String, CodingKey {
        case credentials, lights, groups, peripheralIDs,         credentialIDs, scenes, automations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        credentials = try container.decode([ImportedCredential].self, forKey: .credentials)
        lights = try container.decode([ImportedLight].self, forKey: .lights)
        groups = try container.decode([LightGroup].self, forKey: .groups)
        peripheralIDs = try container.decode([String: UUID].self, forKey: .peripheralIDs)
        credentialIDs = try container.decode([String: String].self, forKey: .credentialIDs)
        scenes = try container.decodeIfPresent([LightScene].self, forKey: .scenes) ?? []
                automations = try container.decodeIfPresent([AutomationPlan].self, forKey: .automations) ?? []
    }
}

enum LibraryError: LocalizedError {
    case invalidResponse(String)
    case http(Int)
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidResponse(let message): message
        case .http(let status): "AwoX cloud vrátil HTTP \(status); obsah odpovědi se nezobrazuje."
        case .keychain(let status): "Uložení nebo načtení Keychain selhalo (kód \(status))."
        }
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var library = LightLibrary()
    @Published private(set) var error: String?

    private let account = "awox-light-library-v1"

    init() {
        reload()
    }

    /// Retries a failed load, for example when the process started before the first unlock after a restart.
    func reloadIfFailed() {
        if error != nil { reload() }
    }

    private func reload() {
        do {
            try load()
            error = nil
            WidgetSnapshot(library: library).save()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func replaceImport(credentials: [ImportedCredential], lights: [ImportedLight]) throws {
        try save(library.replacingImport(credentials: credentials, lights: lights))
    }

    func saveGroup(_ group: LightGroup) throws {
        guard !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !group.lightIDs.isEmpty else {
            throw LibraryError.invalidResponse("Skupina musí mít název a alespoň jedno světlo.")
        }
        var updated = library
        if let index = updated.groups.firstIndex(where: { $0.id == group.id }) {
            updated.groups[index] = group
        } else {
            updated.groups.append(group)
        }
        try save(updated)
    }

    func deleteGroup(_ id: UUID) throws {
        var updated = library
        updated.groups.removeAll { $0.id == id }
        try save(updated)
    }

    func saveScene(_ scene: LightScene) throws {
        try scene.validate()
        var updated = library
        if let index = updated.scenes.firstIndex(where: { $0.id == scene.id }) {
            updated.scenes[index] = scene
        } else {
            updated.scenes.append(scene)
        }
        try save(updated)
    }

    func deleteScene(_ id: UUID) throws {
        var updated = library
        updated.scenes.removeAll { $0.id == id }
        try save(updated)
    }

    func associate(_ lightID: String, peripheralID: UUID, credentialID: String) throws {
        guard !library.peripheralIDs.contains(where: { $0.key != lightID && $0.value == peripheralID }) else {
            throw LibraryError.invalidResponse("Toto BLE zařízení je již přiřazené jinému světlu.")
        }
        var updated = library
        updated.peripheralIDs[lightID] = peripheralID
        updated.credentialIDs[lightID] = credentialID
        try save(updated)
    }

    func saveAutomation(_ plan: AutomationPlan) throws {
        try plan.validate()
        var updated = library
        if let index = updated.automations.firstIndex(where: { $0.id == plan.id }) {
            updated.automations[index] = plan
        } else {
            updated.automations.append(plan)
        }
        try save(updated)
    }

    func deleteAutomation(_ id: UUID) throws {
        var updated = library
        updated.automations.removeAll { $0.id == id }
        try save(updated)
    }

    func forgetAssociation(_ lightID: String) throws {
        var updated = library
        updated.peripheralIDs.removeValue(forKey: lightID)
        updated.credentialIDs.removeValue(forKey: lightID)
        try save(updated)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "cz.eglo.lights",
         kSecAttrAccount as String: account]
    }

    private func load() throws {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw LibraryError.keychain(status) }
        guard let data = result as? Data else {
            throw LibraryError.invalidResponse("Uložená knihovna má neplatný formát.")
        }
        library = try JSONDecoder().decode(LightLibrary.self, from: data)
        // Items stored by older builds are readable only while unlocked; background runs need them after first unlock.
        SecItemUpdate(query as CFDictionary, [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ] as CFDictionary)
    }

    private func save(_ value: LightLibrary) throws {
        if let error {
            throw LibraryError.invalidResponse("Knihovnu nelze přepsat, protože se nepodařilo načtení: \(error)")
        }
        let data = try JSONEncoder().encode(value)
        // Automations run while the phone is locked, so the library must stay readable after the first unlock.
        let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemUpdate(query as CFDictionary, [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessible
        ] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = accessible
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw LibraryError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw LibraryError.keychain(status)
        }
        library = value
        error = nil
        WidgetSnapshot(library: value).save()
    }
}

enum CloudEndpoint: String, CaseIterable, Identifiable {
    case control, home
    var id: String { rawValue }
    var title: String { self == .control ? "AwoX Smart Control" : "AwoX HomeControl" }
    var baseURL: URL {
        switch self {
        case .control: URL(string: "https://l4hparse-prod.awox.cloud/parse/")!
        case .home: URL(string: "https://l4hparse-hc-prod.awox.cloud/parse/")!
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum AwoxCloud {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    static func importLights(email: String, password: String, endpoint: CloudEndpoint,
                             transport suppliedTransport: Transport? = nil) async throws
        -> (credentials: [ImportedCredential], lights: [ImportedLight]) {
        let username = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty else {
            throw LibraryError.invalidResponse("Vyplň e-mail a heslo AwoX účtu.")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let transport: Transport = suppliedTransport ?? { request in
            try await session.data(for: request)
        }
        let login = try await request(transport: transport, endpoint: endpoint, path: "login",
                                      body: ["username": username, "password": password, "_method": "GET"], token: nil)
        guard let objectID = login["objectId"] as? String, !objectID.isEmpty,
              let token = login["sessionToken"] as? String, !token.isEmpty else {
            throw LibraryError.invalidResponse("Přihlášení nevrátilo ID účtu nebo session token.")
        }
        let owner: [String: Any] = ["__type": "Pointer", "className": "_User", "objectId": objectID]
        let credentials = try await fetchAll(transport: transport, endpoint: endpoint, path: "classes/Credential", owner: owner, token: token)
        let devices = try await fetchAll(transport: transport, endpoint: endpoint, path: "classes/Device", owner: owner, token: token)
        return try map(credentials: credentials, devices: devices)
    }

    private static func fetchAll(transport: Transport, endpoint: CloudEndpoint, path: String,
                                 owner: [String: Any], token: String) async throws -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let pageSize = 100
        while true {
            let response = try await request(transport: transport, endpoint: endpoint, path: path,
                                             body: ["where": ["owner": owner], "_method": "GET",
                                                    "limit": pageSize, "skip": rows.count, "order": "objectId"], token: token)
            guard let page = response["results"] as? [[String: Any]] else {
                throw LibraryError.invalidResponse("AwoX cloud nevrátil platný seznam výsledků.")
            }
            rows.append(contentsOf: page)
            if page.count < pageSize { return rows }
            guard rows.count < 100_000 else {
                throw LibraryError.invalidResponse("AwoX cloud vrátil příliš mnoho záznamů.")
            }
        }
    }

    private static func request(transport: Transport, endpoint: CloudEndpoint, path: String,
                                body: [String: Any], token: String?) async throws -> [String: Any] {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("55O69FLtoxPt67LLwaHGpHmVWndhZGn9Wty8PLrJ", forHTTPHeaderField: "X-Parse-Application-Id")
        request.setValue("PyR3yV65rytEicteNlQHSVNpAGvCByOrsLiEqJtI", forHTTPHeaderField: "X-Parse-Client-Key")
        request.setValue("67c229d7-2a9e-4ab0-b278-36ac4c866302", forHTTPHeaderField: "X-Parse-Installation-Id")
        if let token { request.setValue(token, forHTTPHeaderField: "X-Parse-Session-Token") }
        let (data, response) = try await transport(request)
        guard let response = response as? HTTPURLResponse else {
            throw LibraryError.invalidResponse("AwoX cloud nevrátil HTTP odpověď.")
        }
        guard (200...299).contains(response.statusCode) else { throw LibraryError.http(response.statusCode) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LibraryError.invalidResponse("Odpověď AwoX cloudu není platný JSON objekt.")
        }
        if object["error"] != nil {
            let code = (object["code"] as? Int).map { " (kód \($0))" } ?? ""
            throw LibraryError.invalidResponse("AwoX cloud vrátil chybu\(code); obsah odpovědi se nezobrazuje.")
        }
        return object
    }

    static func map(credentials: [[String: Any]], devices: [[String: Any]]) throws
        -> (credentials: [ImportedCredential], lights: [ImportedLight]) {
        var networks: [ImportedCredential] = []
        for row in credentials {
            guard let rawService = row["service"] as? String, let service = AwoxService(rawValue: rawService),
                  let name = row["client_id"] as? String, !name.isEmpty,
                  let password = row["access_token"] as? String, !password.isEmpty else { continue }
            _ = try AwoxMeshProtocol.credentialBytes(name, label: "Mesh název")
            _ = try AwoxMeshProtocol.credentialBytes(password, label: "Mesh heslo")
            networks.append(ImportedCredential(service: service, name: name, password: password))
        }
        guard !networks.isEmpty else {
            throw LibraryError.invalidResponse("AwoX cloud nevrátil použitelné mesh přihlášení.")
        }
        guard Set(networks.map(\.id)).count == networks.count else {
            throw LibraryError.invalidResponse("AwoX cloud vrátil duplicitní mesh přihlášení.")
        }
        var lights: [ImportedLight] = []
        for row in devices {
            guard let mac = row["macAddress"] as? String, !mac.isEmpty,
                  let address = row["address"], !(address is NSNull) else { continue }
            let rawAddress: Int?
            if let value = address as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
               value.doubleValue.isFinite, value.doubleValue.rounded() == value.doubleValue,
               value.doubleValue >= -32768, value.doubleValue <= 65535 {
                rawAddress = value.intValue
            } else if let value = address as? String {
                rawAddress = Int(value)
            } else {
                rawAddress = nil
            }
            guard let rawAddress, (-32768...65535).contains(rawAddress) else {
                throw LibraryError.invalidResponse("Zařízení má neplatnou mesh adresu; import nebyl dokončen.")
            }
            let meshID = rawAddress < 0 ? rawAddress + 65536 : rawAddress
            lights.append(ImportedLight(name: row["displayName"] as? String ?? "", mac: mac,
                                        meshID: meshID, type: row["type"] as? String ?? ""))
        }
        guard !lights.isEmpty else { throw LibraryError.invalidResponse("AwoX cloud nevrátil světla s MAC a mesh adresou.") }
        guard Set(lights.map(\.id)).count == lights.count else {
            throw LibraryError.invalidResponse("AwoX cloud vrátil duplicitní MAC adresy.")
        }
        return (networks, lights)
    }
}
