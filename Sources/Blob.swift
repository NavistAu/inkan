import CryptoKit
import Foundation

// Blob: magic | key id | header length | header JSON | ephemeral public key | AES-GCM
//
// The header is in the clear, so the window can show the label before Touch ID.
// Everything up to the ephemeral key is the AEAD's associated data and goes into
// the HKDF info, so the label shown is the one given at sealing or nothing opens.

let blobMagic = Data([0x49, 0x4e, 0x4b, 0x01]) // "INK" 1
let keyIDLength = 8
let maxHeader = 2048
let maxPlaintext = 1 << 20

struct Header: Equatable {
    var label: String
    var cls: String // "master": opens other things; "secret"
    var sealedBy: String
    var created: String
    // Where the sealed secret belongs, and the code that may have it, if sealed with them.
    var service: String? = nil
    var account: String? = nil
    var vault: String? = nil
    var requires: String? = nil // a code requirement the direct caller must meet
}

struct ParsedBlob {
    var keyID: Data
    var header: Header
    var aad: Data      // magic ... header
    var ephemeral: Data
    var box: Data
}

func keyID(of pub: Data) -> Data { Data(SHA256.hash(data: pub).prefix(keyIDLength)) }
func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

private func encodeHeader(_ h: Header) throws -> Data {
    var o = ["label": h.label, "class": h.cls, "sealed_by": h.sealedBy, "created": h.created]
    o["service"] = h.service
    o["account"] = h.account
    o["vault"] = h.vault
    o["requires"] = h.requires
    return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
}

private func decodeHeader(_ d: Data) throws -> Header {
    guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], Set(o.keys).isSubset(of: ["label", "class", "sealed_by", "created", "service", "account", "vault", "requires"]),
          let label = o["label"] as? String, let cls = o["class"] as? String, ["master", "secret"].contains(cls),
          let by = o["sealed_by"] as? String, let created = o["created"] as? String,
          let text = o as? [String: String], !label.isEmpty,
          text["vault"] == nil || (text["service"] != nil && text["account"] != nil),
          text.allSatisfy({ $0.value.utf8.count <= maxRawString }), ["service", "vault", "requires"].allSatisfy({ text[$0] != "" })
    else { throw Fail.badBlob("bad header") }
    return Header(label: label, cls: cls, sealedBy: by, created: created, service: text["service"], account: text["account"], vault: text["vault"], requires: text["requires"])
}

private func kek(_ shared: SharedSecret, eph: Data, pub: Data, aad: Data) -> SymmetricKey {
    shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: eph + pub, sharedInfo: Data("inkan-seal-v1".utf8) + aad, outputByteCount: 32)
}

/// A blob, or with head a blob's head: everything but the AES-GCM box, which is what the agent is sent.
func parseBlob(_ b: Data, head: Bool = false) throws -> ParsedBlob {
    let b = Data(b) // zero-based indices
    let fixed = blobMagic.count + keyIDLength + 2
    guard b.count > fixed, b.prefix(blobMagic.count) == blobMagic else { throw Fail.badBlob("not an inkan blob") }
    let hlen = Int(b[fixed - 2]) << 8 | Int(b[fixed - 1])
    let hEnd = fixed + hlen
    guard hlen > 0, hlen <= maxHeader, head ? b.count == hEnd + 65 : b.count >= hEnd + 65 + 28 else { throw Fail.badBlob("truncated blob") }
    return ParsedBlob(keyID: b[blobMagic.count..<blobMagic.count + keyIDLength], header: try decodeHeader(b[fixed..<hEnd]),
                      aad: b[..<hEnd], ephemeral: b[hEnd..<hEnd + 65], box: b[(hEnd + 65)...])
}

/// Seals plain to the recipient's public key (x9.63). It never prompts.
func sealBlob(_ plain: Data, header: Header, recipient pub: Data) throws -> Data {
    guard plain.count <= maxPlaintext else { throw Fail.badRequest("input is too large") }
    let h = try encodeHeader(header)
    guard h.count <= maxHeader else { throw Fail.badRequest("header is too large") }
    let aad = blobMagic + keyID(of: pub) + Data([UInt8(h.count >> 8), UInt8(h.count & 0xff)]) + h
    let eph = P256.KeyAgreement.PrivateKey()
    let ephPub = eph.publicKey.x963Representation
    let shared = try eph.sharedSecretFromKeyAgreement(with: try P256.KeyAgreement.PublicKey(x963Representation: pub))
    let box = try AES.GCM.seal(plain, using: kek(shared, eph: ephPub, pub: pub, aad: aad), authenticating: aad)
    return aad + ephPub + box.combined!
}

extension ParsedBlob {
    var head: Data { aad + ephemeral }
}

/// The key that opens this blob's box and no other: what the agent answers with. It needs only the head.
func blobKey(_ b: ParsedBlob, with key: Agreer) throws -> SymmetricKey {
    guard keyID(of: key.publicX963) == b.keyID else { throw Fail.badBlob("blob is for another key") }
    guard let peer = try? P256.KeyAgreement.PublicKey(x963Representation: b.ephemeral) else { throw Fail.badBlob("bad ephemeral key") }
    // The Secure Enclave's errors (Touch ID refused, key gone) come out of here as they are.
    return kek(try key.agree(with: peer), eph: b.ephemeral, pub: key.publicX963, aad: b.aad)
}

/// Opens the box with its key. Failure means the blob was altered, or the key is not its own: nothing is released.
func openBox(_ b: ParsedBlob, with k: SymmetricKey) throws -> Data {
    do {
        return try AES.GCM.open(try AES.GCM.SealedBox(combined: b.box), using: k, authenticating: b.aad)
    } catch {
        throw Fail.badBlob("blob does not open")
    }
}

/// Opens a parsed blob with a key that has had its approval.
func openBlob(_ b: ParsedBlob, with key: Agreer) throws -> Data { try openBox(b, with: try blobKey(b, with: key)) }
