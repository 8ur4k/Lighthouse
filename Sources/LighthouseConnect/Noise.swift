import CryptoKit
import Foundation

/// Noise_XX_25519_ChaChaPoly_SHA256 as in the specification: both sides prove their long-term key and learn the
/// other's; every connection has keys of its own.
struct Noise {
    struct Broken: Error {}
    static let prologue = Data("pharos-connect-1".utf8)

    private let secret: Curve25519.KeyAgreement.PrivateKey
    private let caller: Bool
    private var step = 0
    private var ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var theirEphemeral = Data()
    private(set) var theirID = Data()
    /// The hash of the whole handshake: the same on both sides only when nobody stands in between.
    private(set) var hash: Data
    private var chain: Data
    private var key: SymmetricKey?
    private var count: UInt64 = 0
    private var sendKey = SymmetricKey(size: .bits256), receiveKey = SymmetricKey(size: .bits256)
    private var sent: UInt64 = 0, received: UInt64 = 0

    init(secret: Curve25519.KeyAgreement.PrivateKey, caller: Bool) {
        self.secret = secret
        self.caller = caller
        hash = Data("Noise_XX_25519_ChaChaPoly_SHA256".utf8)
        chain = hash
        mix(Self.prologue)
    }

    var isDone: Bool { step == 3 }
    /// Whose turn is it? Steps 0 and 2 are the caller's.
    var isMyTurn: Bool { step < 3 && (step % 2 == 0) == caller }

    mutating func write() throws -> Data {
        var out = Data()
        if step < 2 {
            let e = ephemeral.publicKey.rawRepresentation
            out += e
            mix(e)
        }
        if step == 1 {
            try mixKey(ephemeral, theirEphemeral)
            out += try hide(secret.publicKey.rawRepresentation)
            try mixKey(secret, theirEphemeral)
        } else if step == 2 {
            out += try hide(secret.publicKey.rawRepresentation)
            try mixKey(secret, theirEphemeral)
        }
        out += try hide(Data())
        next()
        return out
    }

    mutating func read(_ message: Data) throws {
        var rest = Data(message)
        func take(_ n: Int) throws -> Data {
            guard rest.count >= n else { throw Broken() }
            defer { rest = Data(rest.dropFirst(n)) }
            return Data(rest.prefix(n))
        }
        if step < 2 {
            theirEphemeral = try take(32)
            mix(theirEphemeral)
        }
        if step == 1 {
            try mixKey(ephemeral, theirEphemeral)
            theirID = try show(take(48))
            try mixKey(ephemeral, theirID)
        } else if step == 2 {
            theirID = try show(take(48))
            try mixKey(ephemeral, theirID)
        }
        guard try show(take(key == nil ? 0 : 16)).isEmpty, rest.isEmpty else { throw Broken() }
        next()
    }

    mutating func seal(_ plain: Data) throws -> Data {
        defer { sent += 1 }
        let box = try ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        return box.ciphertext + box.tag
    }

    mutating func open(_ sealed: Data) throws -> Data {
        guard sealed.count >= 17 else { throw Broken() }
        defer { received += 1 }
        return try ChaChaPoly.open(.init(nonce: Self.nonce(received), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)), using: receiveKey)
    }

    /// The keys of the sound that goes past this line: for what we send, made with our salt, and for what the other sends.
    func shareKeys(mine: Data, theirs: Data) -> (send: SymmetricKey, receive: SymmetricKey) {
        func made(_ key: SymmetricKey, _ salt: Data) -> SymmetricKey { SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data("pharos-connect-share ".utf8) + salt, using: key))) }
        return (made(sendKey, mine), made(receiveKey, theirs))
    }

    // MARK: Inside

    static func nonce(_ n: UInt64) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.littleEndian) { Data($0) })
    }

    private mutating func mix(_ data: Data) { hash = Data(SHA256.hash(data: hash + data)) }

    private static func derive(_ chain: Data, _ input: Data) -> (Data, Data) {
        let k = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: chain))))
        let a = Data(HMAC<SHA256>.authenticationCode(for: Data([1]), using: k))
        return (a, Data(HMAC<SHA256>.authenticationCode(for: a + Data([2]), using: k)))
    }

    private mutating func mixKey(_ mine: Curve25519.KeyAgreement.PrivateKey, _ theirs: Data) throws {
        let shared = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs)).withUnsafeBytes { Data($0) }
        let (c, k) = Self.derive(chain, shared)
        chain = c
        key = SymmetricKey(data: k)
        count = 0
    }

    private mutating func hide(_ plain: Data) throws -> Data {
        guard let key else { mix(plain); return plain }
        let box = try ChaChaPoly.seal(plain, using: key, nonce: Self.nonce(count), authenticating: hash)
        count += 1
        let out = box.ciphertext + box.tag
        mix(out)
        return out
    }

    private mutating func show(_ sealed: Data) throws -> Data {
        guard let key else { mix(sealed); return sealed }
        let plain = try ChaChaPoly.open(.init(nonce: Self.nonce(count), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)), using: key, authenticating: hash)
        count += 1
        mix(sealed)
        return plain
    }

    private mutating func next() {
        step += 1
        guard step == 3 else { return }
        let (a, b) = Self.derive(chain, Data())
        sendKey = SymmetricKey(data: caller ? a : b)
        receiveKey = SymmetricKey(data: caller ? b : a)
    }
}
