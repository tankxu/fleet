public import CryptoKit
public import Foundation

/// Which shared key a local-network channel is keyed with.
public enum CmxLocalChannelKeySource: Equatable, Sendable {
    /// A paired device, keyed by its pairing secret.
    case pairing(pairingID: String)
    /// A device enrolling from a QR, keyed by the offer's one-time key.
    case offer(codeID: String)
}

/// Why a local-network channel could not be set up or used.
public enum CmxLocalChannelError: Error, Equatable, Sendable {
    /// A handshake message was not in the expected shape.
    case malformedHandshake
    /// The Mac does not hold the key the client asked for: the pairing was
    /// revoked, or the QR's offer was already used or expired.
    case unknownKey
    /// The peer answered without proving it holds the shared key, so it is
    /// not the paired Mac.
    case macProofMismatch
    /// A record exceeded the size limit.
    case recordTooLarge(Int)
    /// A record failed authentication (tampered, replayed, or reordered).
    case recordAuthenticationFailed
    /// The peer closed or stalled before the handshake finished.
    case handshakeFailed
    /// A record was sent or received before the handshake finished.
    case notEstablished
}

/// The cryptographic core of Fleet's encrypted local-network channel, shared
/// by the Mac host and every client.
///
/// A LAN has no WireGuard underneath it, so the byte stream itself is sealed.
/// The channel rides directly on TCP, below the length-prefixed RPC frames:
///
/// 1. The client sends ``magic`` and then a handshake record (see ``Record``)
///    holding `{"v":1,"m":"p"|"o","id":<pairing id | code id>,"e":<X25519 public key>}`.
///    `m` names the key: `p` for a pairing secret, `o` for a QR offer key.
/// 2. The Mac answers with `{"e":<its X25519 public key>,"p":<proof>}`, where
///    the proof is HMAC-SHA256(channel key, label ‖ SHA-256(transcript)). It
///    answers `{"error":"unknown_key"}` and closes when it has no such key.
/// 3. Each direction derives its own ChaCha20-Poly1305 key with HKDF-SHA256
///    over the ephemeral X25519 agreement, salted with the channel key. The
///    ephemeral agreement gives forward secrecy; the salt binds the channel to
///    the pairing, so a peer without the shared key can neither read nor
///    forge records.
/// 4. Every later record is sealed with a per-direction counter nonce, so a
///    dropped, replayed, or reordered record fails authentication.
///
/// The channel key is derived from, never equal to, the pairing secret, so
/// the request-signing key is never also used as a cipher key.
public struct CmxLocalChannel: Sendable {
    /// The first bytes of a sealed connection. Read as a plaintext frame
    /// length this is about 1.18 GB, far above the 8 MB frame limit, so a host
    /// can tell the two protocols apart from the first four bytes.
    public static let magic = Data("FLN1".utf8)
    /// Largest plaintext carried by one sealed record.
    public static let maximumPlaintextRecordByteCount = 64 * 1024
    /// Largest handshake record either side accepts.
    public static let maximumHandshakeRecordByteCount = 4096
    static let tagByteCount = 16

    private static let pairingKeyLabel = "fleet-lan-v1/pairing"
    private static let offerKeyLabel = "fleet-lan-v1/offer"
    private static let transcriptLabel = "fleet-lan-v1/transcript"
    private static let macProofLabel = "fleet-lan-v1/mac-proof"
    private static let clientToMacLabel = "fleet-lan-v1/c2s"
    private static let macToClientLabel = "fleet-lan-v1/s2c"
    static let unknownKeyError = "unknown_key"

    /// The channel key for a paired device.
    public static func channelKey(pairingSecret: SymmetricKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: pairingSecret,
            info: Data(pairingKeyLabel.utf8),
            outputByteCount: 32
        )
    }

    /// The channel key for a device enrolling from `offer`.
    public static func channelKey(offer: CmxPairingEnrollmentOffer) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: offer.key),
            info: Data(offerKeyLabel.utf8),
            outputByteCount: 32
        )
    }

    // MARK: - Records

    /// Length-prefixed records: a 4-byte big-endian length, then the body.
    public enum Record {
        /// `body` with its length prefix.
        public static func encode(_ body: Data) -> Data {
            var length = UInt32(body.count).bigEndian
            var record = Data(bytes: &length, count: 4)
            record.append(body)
            return record
        }

        /// Removes and returns the next complete record body in `buffer`, or
        /// `nil` when more bytes are needed.
        /// - Throws: ``CmxLocalChannelError/recordTooLarge(_:)``.
        public static func next(from buffer: inout Data, maximumByteCount: Int) throws -> Data? {
            guard buffer.count >= 4 else { return nil }
            let length = Int(buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard length <= maximumByteCount else {
                throw CmxLocalChannelError.recordTooLarge(length)
            }
            guard buffer.count >= 4 + length else { return nil }
            let body = Data(buffer.dropFirst(4).prefix(length))
            buffer = Data(buffer.dropFirst(4 + length))
            return body
        }
    }

    // MARK: - Handshake

    /// The client's side of the handshake.
    public struct ClientHandshake: Sendable {
        /// The hello record body to send after ``CmxLocalChannel/magic``.
        public let helloBody: Data
        private let key: SymmetricKey
        private let ephemeral: Curve25519.KeyAgreement.PrivateKey

        /// - Parameters:
        ///   - source: Which key the client holds.
        ///   - key: That channel key.
        ///   - ephemeral: The ephemeral key; tests inject a fixed one.
        public init(
            source: CmxLocalChannelKeySource,
            key: SymmetricKey,
            ephemeral: Curve25519.KeyAgreement.PrivateKey = .init()
        ) {
            self.key = key
            self.ephemeral = ephemeral
            let (mode, id): (String, String) = switch source {
            case let .pairing(pairingID): ("p", pairingID)
            case let .offer(codeID): ("o", codeID)
            }
            let hello: [String: Any] = [
                "v": 1,
                "m": mode,
                "id": id,
                "e": CmxBase64URL().encode(ephemeral.publicKey.rawRepresentation),
            ]
            // Force-try is safe: the object holds only strings and an int.
            helloBody = try! JSONSerialization.data(withJSONObject: hello, options: [.sortedKeys])
        }

        /// Verifies the Mac's reply and derives the session ciphers.
        /// - Throws: ``CmxLocalChannelError``.
        public func finish(replyBody: Data) throws -> Ciphers {
            guard let reply = try? JSONSerialization.jsonObject(with: replyBody) as? [String: Any] else {
                throw CmxLocalChannelError.malformedHandshake
            }
            if reply["error"] as? String == CmxLocalChannel.unknownKeyError {
                throw CmxLocalChannelError.unknownKey
            }
            guard let macKeyText = reply["e"] as? String,
                  let macKey = CmxBase64URL().decode(macKeyText),
                  let proofText = reply["p"] as? String,
                  let proof = CmxBase64URL().decode(proofText),
                  let macPublicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: macKey) else {
                throw CmxLocalChannelError.malformedHandshake
            }
            let transcript = CmxLocalChannel.transcriptDigest(helloBody: helloBody, macEphemeral: macKey)
            guard HMAC<SHA256>.isValidAuthenticationCode(
                proof,
                authenticating: CmxLocalChannel.macProofMessage(transcript),
                using: key
            ) else {
                throw CmxLocalChannelError.macProofMismatch
            }
            let shared = try ephemeral.sharedSecretFromKeyAgreement(with: macPublicKey)
            return Ciphers(
                send: Cipher(key: CmxLocalChannel.directionKey(shared, key, transcript, CmxLocalChannel.clientToMacLabel)),
                receive: Cipher(key: CmxLocalChannel.directionKey(shared, key, transcript, CmxLocalChannel.macToClientLabel))
            )
        }
    }

    /// A parsed client hello, as the Mac sees it.
    public struct ClientHello: Sendable {
        /// Which key the client asked for.
        public let source: CmxLocalChannelKeySource
        let body: Data
        let clientEphemeral: Curve25519.KeyAgreement.PublicKey

        /// Parses a hello record body.
        /// - Throws: ``CmxLocalChannelError/malformedHandshake``.
        public init(body: Data) throws {
            guard let hello = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  hello["v"] as? Int == 1,
                  let mode = hello["m"] as? String,
                  let id = hello["id"] as? String, !id.isEmpty, id.count <= 128,
                  let keyText = hello["e"] as? String,
                  let keyData = CmxBase64URL().decode(keyText),
                  let clientEphemeral = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: keyData) else {
                throw CmxLocalChannelError.malformedHandshake
            }
            switch mode {
            case "p": source = .pairing(pairingID: id)
            case "o": source = .offer(codeID: id)
            default: throw CmxLocalChannelError.malformedHandshake
            }
            self.body = body
            self.clientEphemeral = clientEphemeral
        }

        /// The Mac's reply for a client whose key it holds, and the session
        /// ciphers.
        /// - Parameters:
        ///   - key: The channel key named by ``source``.
        ///   - ephemeral: The Mac's ephemeral key; tests inject a fixed one.
        public func accept(
            key: SymmetricKey,
            ephemeral: Curve25519.KeyAgreement.PrivateKey = .init()
        ) throws -> (replyBody: Data, ciphers: Ciphers) {
            let macKey = ephemeral.publicKey.rawRepresentation
            let transcript = CmxLocalChannel.transcriptDigest(helloBody: body, macEphemeral: macKey)
            let proof = Data(HMAC<SHA256>.authenticationCode(
                for: CmxLocalChannel.macProofMessage(transcript),
                using: key
            ))
            let reply: [String: Any] = [
                "e": CmxBase64URL().encode(macKey),
                "p": CmxBase64URL().encode(proof),
            ]
            let shared = try ephemeral.sharedSecretFromKeyAgreement(with: clientEphemeral)
            return (
                try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys]),
                Ciphers(
                    send: Cipher(key: CmxLocalChannel.directionKey(shared, key, transcript, CmxLocalChannel.macToClientLabel)),
                    receive: Cipher(key: CmxLocalChannel.directionKey(shared, key, transcript, CmxLocalChannel.clientToMacLabel))
                )
            )
        }

        /// The reply for a client whose key the Mac does not hold.
        public static var rejectionBody: Data {
            Data("{\"error\":\"\(CmxLocalChannel.unknownKeyError)\"}".utf8)
        }
    }

    /// The pair of per-direction ciphers one side holds.
    public struct Ciphers: Sendable {
        public var send: Cipher
        public var receive: Cipher
    }

    /// One direction's record cipher: ChaCha20-Poly1305 with a counter nonce.
    public struct Cipher: Sendable {
        private let key: SymmetricKey
        private var counter: UInt64 = 0

        init(key: SymmetricKey) {
            self.key = key
        }

        /// Seals the next record body (ciphertext ‖ tag).
        public mutating func seal(_ plaintext: Data) throws -> Data {
            let box = try ChaChaPoly.seal(plaintext, using: key, nonce: try nextNonce())
            return box.ciphertext + box.tag
        }

        /// Opens the next record body.
        /// - Throws: ``CmxLocalChannelError/recordAuthenticationFailed``.
        public mutating func open(_ body: Data) throws -> Data {
            guard body.count >= CmxLocalChannel.tagByteCount else {
                throw CmxLocalChannelError.recordAuthenticationFailed
            }
            do {
                let box = try ChaChaPoly.SealedBox(
                    nonce: try nextNonce(),
                    ciphertext: body.dropLast(CmxLocalChannel.tagByteCount),
                    tag: body.suffix(CmxLocalChannel.tagByteCount)
                )
                return try ChaChaPoly.open(box, using: key)
            } catch {
                throw CmxLocalChannelError.recordAuthenticationFailed
            }
        }

        private mutating func nextNonce() throws -> ChaChaPoly.Nonce {
            guard counter < UInt64.max else { throw CmxLocalChannelError.recordAuthenticationFailed }
            var bytes = Data(count: 4)
            withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
            counter += 1
            return try ChaChaPoly.Nonce(data: bytes)
        }
    }

    // MARK: - Derivation

    private static func transcriptDigest(helloBody: Data, macEphemeral: Data) -> Data {
        var transcript = Data("\(transcriptLabel)\n".utf8)
        transcript.append(helloBody)
        transcript.append(0x0A)
        transcript.append(macEphemeral)
        return Data(SHA256.hash(data: transcript))
    }

    private static func macProofMessage(_ transcript: Data) -> Data {
        Data("\(macProofLabel)\n".utf8) + transcript
    }

    private static func directionKey(
        _ shared: SharedSecret,
        _ channelKey: SymmetricKey,
        _ transcript: Data,
        _ label: String
    ) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: channelKey.withUnsafeBytes { Data($0) },
            sharedInfo: Data("\(label)\n".utf8) + transcript,
            outputByteCount: 32
        )
    }
}
