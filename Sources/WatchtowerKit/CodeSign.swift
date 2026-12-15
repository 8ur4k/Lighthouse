import Foundation
import Security
import CryptoKit

/// Summary of an executable's code signature.
public struct SigningInfo: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case apple            // Apple platform / Apple-signed
        case appStore         // Mac App Store
        case developerID      // Developer ID (identified developer)
        case otherCertificate // signed with a non-Apple certificate (self-signed, enterprise...)
        case adhoc            // ad-hoc signature (no identity)
        case unsigned
        case invalid          // signature present but broken / tampered
    }
    public var kind: Kind
    public var identifier: String?
    public var teamID: String?
    public var authority: String?
    public var notarized: Bool?

    public var isTrustedVendor: Bool { kind == .apple || kind == .appStore || kind == .developerID }

    public var label: String {
        switch kind {
        case .apple: return "Apple"
        case .appStore: return "App Store"
        case .developerID: return notarized == true ? String(localized: "Approved developer (notarized)") : String(localized: "Approved developer")
        case .otherCertificate: return String(localized: "Custom certificate")
        case .adhoc: return String(localized: "Ad-hoc signature")
        case .unsigned: return String(localized: "Unsigned")
        case .invalid: return String(localized: "Broken / changed signature")
        }
    }
}

public enum CodeSign {
    private static func requirement(_ text: String) -> SecRequirement? {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess else { return nil }
        return req
    }

    private static func staticCode(path: String) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private static func leafHash(from info: NSDictionary) -> String? {
        guard let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return Insecure.SHA1.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-1 of the leaf certificate that signed this running process.
    public static func ownLeafCertificateHash() -> String? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { return nil }
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &st) == errSecSuccess, let st else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as NSDictionary? else { return nil }
        return leafHash(from: dict)
    }

    public static func leafCertificateHash(ofPath path: String) -> String? {
        guard let st = staticCode(path: path) else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as NSDictionary? else { return nil }
        return leafHash(from: dict)
    }

    /// Validates a connected process (by audit token) is genuine code signed with the given leaf certificate and,
    /// when given, the given signing identifier.
    public static func validate(auditToken: Data, leafHash: String, identifier: String? = nil) -> Bool {
        let attrs = [kSecGuestAttributeAudit as String: auditToken] as CFDictionary
        var code: SecCode?
        var text = "certificate leaf = H\"\(leafHash)\""
        if let identifier { text = "identifier \"\(identifier)\" and " + text }
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              let req = requirement(text) else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    /// Validates code on disk (fully, including resources) against a leaf certificate hash.
    public static func validate(path: String, leafHash: String) -> Bool {
        guard let st = staticCode(path: path), let req = requirement("certificate leaf = H\"\(leafHash)\"") else { return false }
        return SecStaticCodeCheckValidity(st, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), req) == errSecSuccess
    }

    /// Classifies an executable or bundle's signature. `deep` performs a full (slow) integrity check.
    public static func info(path: String, deep: Bool = false) -> SigningInfo {
        guard let st = staticCode(path: path) else { return SigningInfo(kind: .unsigned) }
        let flags: SecCSFlags = deep
            ? SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
            : SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable)
        let validity = SecStaticCodeCheckValidity(st, flags, nil)
        var cfInfo: CFDictionary?
        SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &cfInfo)
        let dict = (cfInfo as NSDictionary?) ?? [:]
        let identifier = dict[kSecCodeInfoIdentifier as String] as? String
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let statusFlags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        var authority: String?
        if let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first {
            authority = SecCertificateCopySubjectSummary(leaf) as String?
        }

        if validity == errSecCSUnsigned || (identifier == nil && dict.count == 0) {
            return SigningInfo(kind: .unsigned)
        }
        if validity != errSecSuccess {
            return SigningInfo(kind: .invalid, identifier: identifier, teamID: team, authority: authority)
        }
        if statusFlags & 0x0002 != 0 { // kSecCodeSignatureAdhoc
            return SigningInfo(kind: .adhoc, identifier: identifier)
        }
        func satisfies(_ r: String) -> Bool {
            guard let req = requirement(r) else { return false }
            return SecStaticCodeCheckValidity(st, SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable), req) == errSecSuccess
        }
        if satisfies("anchor apple") {
            return SigningInfo(kind: .apple, identifier: identifier, teamID: team, authority: authority ?? "Apple", notarized: true)
        }
        if satisfies("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists") {
            return SigningInfo(kind: .appStore, identifier: identifier, teamID: team, authority: authority, notarized: true)
        }
        if satisfies("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists") {
            let notarized = satisfies("notarized")
            return SigningInfo(kind: .developerID, identifier: identifier, teamID: team, authority: authority, notarized: notarized)
        }
        if satisfies("anchor apple generic") {
            return SigningInfo(kind: .developerID, identifier: identifier, teamID: team, authority: authority, notarized: nil)
        }
        return SigningInfo(kind: .otherCertificate, identifier: identifier, teamID: team, authority: authority)
    }
}
