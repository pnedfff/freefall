import Foundation
import Security

/// What is kept about the owner's voice: one centroid, the name of the
/// model it belongs to, and whether the filter is on. No recording, no
/// transcript, no name, nothing that says who the person is.
struct OwnerRecord: Equatable, Sendable {
    static let version = 1
    static let tag = "campplus-zh-en-advanced-v1"
    static let width = 192
    static let bytes = width * MemoryLayout<Float32>.size

    /// 192 little-endian Float32, a unit vector.
    let centroid: Data
    var enabled: Bool

    init?(centroid: Data, enabled: Bool) {
        guard Self.unit(centroid) else { return nil }
        self.centroid = centroid
        self.enabled = enabled
    }

    /// Exactly 768 bytes, every value finite, length one to within 1e-5:
    /// the same tolerance the verifier applies.
    static func unit(_ data: Data) -> Bool {
        guard data.count == bytes else { return false }
        var sum = 0.0
        let finite = data.withUnsafeBytes { raw -> Bool in
            for i in 0..<width {
                let value = Float32(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                guard value.isFinite else { return false }
                sum += Double(value) * Double(value)
            }
            return true
        }
        return finite && abs(sum.squareRoot() - 1) <= 1e-5
    }

    /// The stored form: a small JSON object with exactly these four keys.
    var encoded: Data {
        let object: [String: Any] = ["v": Self.version, "tag": Self.tag, "enabled": enabled,
                                     "centroid": centroid.base64EncodedString()]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// Anything that is not exactly that form is refused, never repaired.
    init?(encoded: Data) {
        guard encoded.count <= 2048,
              let object = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any],
              Set(object.keys) == ["v", "tag", "enabled", "centroid"],
              let version = object["v"] as? NSNumber, !Self.boolean(version), version.doubleValue == Double(Self.version),
              let tag = object["tag"] as? String, tag == Self.tag,
              let flag = object["enabled"] as? NSNumber, Self.boolean(flag),
              let text = object["centroid"] as? String, let centroid = Data(base64Encoded: text) else { return nil }
        self.init(centroid: centroid, enabled: flag.boolValue)
    }

    private static func boolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

enum VaultFailure: Error, Equatable {
    /// The store could not be read or written. The status is the system's.
    case unavailable(Int32)
    /// Something is stored under the name, and it is not a valid record.
    case corrupt
    /// The store reported success, but reading back did not confirm it.
    case unverified
}

/// Where the record lives. Calls are synchronous and may take a moment, so
/// the filter makes them off the main thread.
protocol OwnerVault: Sendable {
    func load() throws -> OwnerRecord?
    /// Replaces in place. On failure the earlier record is still there.
    func save(_ record: OwnerRecord) throws
    /// Removes this one record and confirms that it is gone.
    func remove() throws
}

/// One generic password in the local, file-based keychain. No iCloud
/// sync, no access group, no custom access list, no file of our own.
///
/// `scope` is added to every query that looks an item up, `home` to the
/// one that creates it. Both are empty in the app. A test passes a keychain
/// of its own there (`kSecMatchSearchList` and `kSecUseKeychain`), so that
/// it never reads or writes the user's default keychain.
struct KeychainVault: OwnerVault, @unchecked Sendable {
    static let service = "io.github.freefall.dialogue.owner.v1"
    static let account = "owner"

    private let service: String
    private let account: String
    private let scope: [String: Any]
    private let home: [String: Any]

    init(service: String = KeychainVault.service, account: String = KeychainVault.account,
         scope: [String: Any] = [:], home: [String: Any] = [:]) {
        self.service = service
        self.account = account
        self.scope = scope
        self.home = home
    }

    private var name: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    private var match: [String: Any] { name.merging(scope) { own, _ in own } }

    func load() throws -> OwnerRecord? {
        var query = match
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw VaultFailure.unavailable(status) }
        guard let record = OwnerRecord(encoded: data) else { throw VaultFailure.corrupt }
        return record
    }

    func save(_ record: OwnerRecord) throws {
        let data = record.encoded
        guard !data.isEmpty else { throw VaultFailure.corrupt }
        // Update first: an existing record is replaced in one step, and a
        // failure leaves it as it was. Nothing is erased beforehand.
        var status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var fresh = name.merging(home) { own, _ in own }
            fresh[kSecValueData as String] = data
            fresh[kSecAttrLabel as String] = "随声·对话 · 只听我说"
            status = SecItemAdd(fresh as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw VaultFailure.unavailable(status) }
        guard try load() == record else { throw VaultFailure.unverified }
    }

    func remove() throws {
        let status = SecItemDelete(match as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultFailure.unavailable(status) }
        var query = match
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound else { throw VaultFailure.unverified }
    }
}

/// Memory only: the synthetic run, and any test that wants to make the
/// store fail on purpose. Never touches a keychain or a disk.
final class MemoryVault: OwnerVault, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    private var refuseLoad = false, refuseSave = false, refuseRemove = false

    /// What is stored, as the bytes a real store would hold.
    var raw: Data? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func fail(load: Bool = false, save: Bool = false, remove: Bool = false) {
        lock.withLock { refuseLoad = load; refuseSave = save; refuseRemove = remove }
    }

    func load() throws -> OwnerRecord? {
        try lock.withLock {
            guard !refuseLoad else { throw VaultFailure.unavailable(-1) }
            guard let stored else { return nil }
            guard let record = OwnerRecord(encoded: stored) else { throw VaultFailure.corrupt }
            return record
        }
    }
    func save(_ record: OwnerRecord) throws {
        try lock.withLock {
            guard !refuseSave else { throw VaultFailure.unavailable(-1) }
            stored = record.encoded
        }
    }
    func remove() throws {
        try lock.withLock {
            guard !refuseRemove else { throw VaultFailure.unavailable(-1) }
            stored = nil
        }
    }
}

/// One local bit, with nothing of the voice in it: "the filter was turned
/// on". If the record cannot be read while this says so, the app does not
/// fall back to listening to everybody; it keeps the microphone closed
/// until the user sets the filter up again or turns it off.
protocol OwnerMarker: AnyObject, Sendable {
    var required: Bool { get set }
}

final class DefaultsMarker: OwnerMarker, @unchecked Sendable {
    private let key = "voice.owner.required"
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
    var required: Bool {
        get { defaults.bool(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }
}

final class MemoryMarker: OwnerMarker, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool = false) { self.value = value }
    var required: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
