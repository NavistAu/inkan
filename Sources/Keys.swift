import CryptoKit
import Foundation
import LocalAuthentication

/// A private key that can do the ECDH. For the Secure Enclave's, the Touch ID
/// approval is enforced by the SEP when agree runs, not by this process.
protocol Agreer {
    var publicX963: Data { get }
    func agree(with peer: P256.KeyAgreement.PublicKey) throws -> SharedSecret
}

protocol KeyBackend {
    func create() throws -> Data
    func load(_ handle: Data, context: LAContext?) throws -> Agreer
}

struct SEKey: Agreer {
    let key: SecureEnclave.P256.KeyAgreement.PrivateKey
    var publicX963: Data { key.publicKey.x963Representation }
    func agree(with peer: P256.KeyAgreement.PublicKey) throws -> SharedSecret { try key.sharedSecretFromKeyAgreement(with: peer) }
}

struct SEBackend: KeyBackend {
    /// Same flags as ffsop's key: Touch ID with the fingers enrolled now, for every use.
    func create() throws -> Data {
        guard SecureEnclave.isAvailable else { throw Fail.unavailable("this Mac has no Secure Enclave") }
        var e: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &e) else {
            throw Fail.internal("access control: \(e!.takeRetainedValue())")
        }
        return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: ac).dataRepresentation
    }
    func load(_ handle: Data, context: LAContext?) throws -> Agreer {
        SEKey(key: try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle, authenticationContext: context))
    }
}

#if TEST
// A software key for tests: the test build has no Secure Enclave and never asks for Touch ID.
struct SoftKey: Agreer {
    let key: P256.KeyAgreement.PrivateKey
    var publicX963: Data { key.publicKey.x963Representation }
    func agree(with peer: P256.KeyAgreement.PublicKey) throws -> SharedSecret { try key.sharedSecretFromKeyAgreement(with: peer) }
}

struct SoftBackend: KeyBackend {
    func create() throws -> Data { P256.KeyAgreement.PrivateKey().rawRepresentation }
    func load(_ handle: Data, context: LAContext?) throws -> Agreer { SoftKey(key: try P256.KeyAgreement.PrivateKey(rawRepresentation: handle)) }
}
let backend: KeyBackend = SoftBackend()
#else
let backend: KeyBackend = SEBackend()
#endif

/// The helper's data directory: key handles, the seen-callers file, the prompt lock.
/// INKAN_DIR moves it (for trying the app without touching the real one).
func dataDir() throws -> URL {
    let dir = dataRoot()
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("keys"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return dir
}

/// The data folder's path, made nowhere: `inkan open` in a sandbox may create nothing there.
func dataRoot() -> URL {
    ProcessInfo.processInfo.environment["INKAN_DIR"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/inkan")
}

func writeFile(_ url: URL, _ data: Data) throws {
    let tmp = url.appendingPathExtension("\(getpid()).tmp")
    // open(2), not FileManager: that stages its own copy in the system temp folder, which a sandboxed run may not write
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Fail.internal("cannot write \(url.path)") }
    let wrote = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    guard close(fd) == 0, wrote == data.count else { unlink(tmp.path); throw Fail.internal("cannot write \(url.path)") }
    guard rename(tmp.path, url.path) == 0 else { throw Fail.internal("cannot write \(url.path)") }
}

/// Key handles: keys/<id>.key, where id is the key id in hex. keys/default names the
/// key `seal` uses. There is no public key file: it is asked of the key itself.
struct KeyStore {
    let dir: URL
    init() throws { dir = try dataDir().appendingPathComponent("keys") }

    func file(_ id: String) throws -> URL {
        guard id.count == keyIDLength * 2, id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { throw Fail.badRequest("not a key id: \(clean(id))") }
        return dir.appendingPathComponent(id + ".key")
    }
    func list() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".key") }.map { String($0.dropLast(4)) }.sorted()
    }
    var defaultID: String? {
        guard let s = try? String(contentsOf: dir.appendingPathComponent("default"), encoding: .utf8) else { return nil }
        let id = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return list().contains(id) ? id : nil
    }
    func create() throws -> String {
        let handle = try backend.create()
        let id = hex(keyID(of: try backend.load(handle, context: nil).publicX963))
        try writeFile(try file(id), handle)
        try writeFile(dir.appendingPathComponent("default"), Data(id.utf8))
        return id
    }
    func remove(_ id: String) throws {
        let f = try file(id)
        guard FileManager.default.fileExists(atPath: f.path) else { throw Fail.badRequest("no such key") }
        try FileManager.default.removeItem(at: f)
        if defaultID == nil { try? FileManager.default.removeItem(at: dir.appendingPathComponent("default")) }
    }
    /// The key with this id, loaded with context. A missing or unloadable handle is a key that is gone.
    func load(_ id: Data, context: LAContext? = nil) throws -> Agreer {
        guard let handle = try? Data(contentsOf: try file(hex(id))) else { throw Fail.keyInvalid("no key \(hex(id)) here") }
        guard let key = try? backend.load(handle, context: context) else { throw Fail.keyInvalid("key \(hex(id)) cannot be used") }
        guard keyID(of: key.publicX963) == id else { throw Fail.keyInvalid("key file does not match its id") }
        return key
    }
}
