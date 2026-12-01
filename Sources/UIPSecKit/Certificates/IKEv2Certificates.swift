import Crypto
import Foundation
import Security
import SwiftASN1

/// 客户端证书与私钥（来自 .p12）。
public struct IKEv2ClientIdentity: @unchecked Sendable {
    /// 叶子证书在前，后面是中间 CA（不含自签名的根）。
    public let certificates: [SecCertificate]
    let privateKey: SecKey

    public init(certificates: [SecCertificate], privateKey: SecKey) {
        self.certificates = certificates
        self.privateKey = privateKey
    }

    public enum ImportError: Error, Sendable, Equatable {
        case wrongPassword
        case noIdentity
        case unsupported(OSStatus)
    }

    /// 解开 PKCS#12（只放内存，不写钥匙串）。
    public static func pkcs12(_ data: Data, password: String) throws -> IKEv2ClientIdentity {
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        if #available(macOS 15, iOS 18, *) { options[kSecImportToMemoryOnly as String] = true }
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        switch status {
        case errSecSuccess: break
        case errSecAuthFailed, errSecPkcs12VerifyFailure: throw ImportError.wrongPassword
        default: throw ImportError.unsupported(status)
        }
        guard let first = (items as? [[String: Any]])?.first,
              let identityValue = first[kSecImportItemIdentity as String] else { throw ImportError.noIdentity }
        let identity = identityValue as! SecIdentity
        var certificate: SecCertificate?
        var key: SecKey?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
              SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key else { throw ImportError.noIdentity }
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate]) ?? []
        let leaf = SecCertificateCopyData(certificate) as Data
        let intermediates = chain.filter {
            let der = SecCertificateCopyData($0) as Data
            guard der != leaf, let summary = try? X509Summary(der: Array(der)) else { return false }
            return !IKEv2Certificates.isSelfSigned($0, summary: summary)
        }
        return IKEv2ClientIdentity(certificates: [certificate] + intermediates, privateKey: key)
    }

    /// 证书主体名当 IDi（ID_DER_ASN1_DN），服务器按它找配置、核对证书。
    public var distinguishedName: IKEv2Identification? {
        guard let leaf = certificates.first,
              let summary = try? X509Summary(der: Array(SecCertificateCopyData(leaf) as Data)) else { return nil }
        return IKEv2Identification(type: IKEv2Identification.derASN1DN, data: summary.subjectDER)
    }
}

/// 怎么信任服务器的证书。
public struct IKEv2ServerTrust: Sendable {
    /// 另外信任的根 CA（DER）。系统信任的根证书总是算数。
    public var anchors: [[UInt8]]
    /// 用户确认过的服务器叶子证书（SHA-256 指纹）。命中就不再评估、不再问。
    public var pinnedFingerprints: Set<[UInt8]>
    /// 证书不受信任或名字对不上时问用户；返回 true 继续连。为 nil 时直接失败。
    public var approve: (@Sendable (IKEv2CertificateProblem) async -> Bool)?

    public init(anchors: [[UInt8]] = [], pinnedFingerprints: Set<[UInt8]> = [],
                approve: (@Sendable (IKEv2CertificateProblem) async -> Bool)? = nil) {
        self.anchors = anchors
        self.pinnedFingerprints = pinnedFingerprints
        self.approve = approve
    }
}

/// 服务器证书哪里不对，交给用户决定。
public struct IKEv2CertificateProblem: Sendable, Equatable {
    /// 叶子证书 DER 的 SHA-256。
    public var fingerprint: [UInt8]
    public var subject: String
    /// 证书里写的名字（SAN，没有就是 CN）。
    public var names: [String]
    /// 系统不信任它的原因（nil = 信任链没问题）。
    public var untrustedReason: String?
    /// 证书上的名字和要求的服务器身份对不上时，要求的那个。
    public var expectedName: String?
}

enum IKEv2Certificates {
    /// IKE 的 AUTH 签名（RFC 7296 §2.15、RFC 7427）。
    static func sign(_ octets: [UInt8], with key: SecKey) throws -> (method: UInt8, data: [UInt8]) {
        let attributes = SecKeyCopyAttributes(key) as? [String: Any] ?? [:]
        let type = attributes[kSecAttrKeyType as String] as? String
        let bits = attributes[kSecAttrKeySizeInBits as String] as? Int ?? 0
        let algorithm: SecKeyAlgorithm
        let identifier: [UInt8]
        if type == (kSecAttrKeyTypeRSA as String) {
            algorithm = .rsaSignatureMessagePKCS1v15SHA256
            identifier = AlgorithmIdentifier.sha256WithRSA
        } else if bits > 384 {
            algorithm = .ecdsaSignatureMessageX962SHA512
            identifier = AlgorithmIdentifier.ecdsaWithSHA512
        } else if bits > 256 {
            algorithm = .ecdsaSignatureMessageX962SHA384
            identifier = AlgorithmIdentifier.ecdsaWithSHA384
        } else {
            algorithm = .ecdsaSignatureMessageX962SHA256
            identifier = AlgorithmIdentifier.ecdsaWithSHA256
        }
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, algorithm, Data(octets) as CFData, &error) as Data? else {
            throw IKEv2Error.malformed("证书私钥签名失败：\(error?.takeRetainedValue().localizedDescription ?? "?")")
        }
        return (14, [UInt8(identifier.count)] + identifier + Array(signature))
    }

    /// 核服务器的签名 AUTH。
    static func verify(method: UInt8, data: [UInt8], octets: [UInt8], certificate: SecCertificate) throws {
        guard let key = SecCertificateCopyKey(certificate) else { throw IKEv2Error.peerAuthenticationFailed }
        let algorithm: SecKeyAlgorithm
        var signature = data
        switch method {
        case 1:
            algorithm = .rsaSignatureMessagePKCS1v15SHA1
        case 9, 10, 11:
            // RFC 4754：r ‖ s 定长拼接，SecKey 要的是 DER。
            algorithm = [9: .ecdsaSignatureMessageX962SHA256, 10: .ecdsaSignatureMessageX962SHA384,
                         11: .ecdsaSignatureMessageX962SHA512][method]!
            signature = try derECDSASignature(raw: data)
        case 14:
            guard let length = data.first, data.count > 1 + Int(length) else { throw IKEv2Error.peerAuthenticationFailed }
            let identifier = Array(data[1...Int(length)])
            signature = Array(data[(1 + Int(length))...])
            guard let mapped = AlgorithmIdentifier.algorithm(for: identifier) else {
                throw IKEv2Error.unsupportedAuthenticationMethod(method)
            }
            algorithm = mapped
        default:
            throw IKEv2Error.unsupportedAuthenticationMethod(method)
        }
        var error: Unmanaged<CFError>?
        guard SecKeyVerifySignature(key, algorithm, Data(octets) as CFData, Data(signature) as CFData, &error) else {
            throw IKEv2Error.peerAuthenticationFailed
        }
    }

    /// 评估服务器证书；没问题返回 nil。会做网络请求（吊销检查），别在 lwIP 线程上调。
    static func evaluate(chain: [SecCertificate], anchors: [[UInt8]], expected: IKEv2Identification?) -> IKEv2CertificateProblem? {
        guard let leaf = chain.first else { return nil }
        let der = Array(SecCertificateCopyData(leaf) as Data)
        let summary = try? X509Summary(der: der)
        var untrusted: String?
        var trust: SecTrust?
        if SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust {
            let anchorCertificates = anchors.compactMap { SecCertificateCreateWithData(nil, Data($0) as CFData) }
            if !anchorCertificates.isEmpty {
                SecTrustSetAnchorCertificates(trust, anchorCertificates as CFArray)
                SecTrustSetAnchorCertificatesOnly(trust, false)
            }
            var error: CFError?
            if !SecTrustEvaluateWithError(trust, &error) {
                untrusted = (error as Error?)?.localizedDescription ?? "?"
            }
        } else {
            untrusted = "?"
        }
        var expectedName: String?
        if let expected, summary?.matches(expected) != true {
            expectedName = expected.displayText
        }
        guard untrusted != nil || expectedName != nil else { return nil }
        return IKEv2CertificateProblem(
            fingerprint: Array(SHA256.hash(data: der)),
            subject: (SecCertificateCopySubjectSummary(leaf) as String?) ?? summary?.commonName ?? "",
            names: summary?.displayNames ?? [], untrustedReason: untrusted, expectedName: expectedName)
    }

    static func isSelfSigned(_ certificate: SecCertificate, summary: X509Summary) -> Bool {
        guard let issuer = SecCertificateCopyNormalizedIssuerSequence(certificate) as Data?,
              let subject = SecCertificateCopyNormalizedSubjectSequence(certificate) as Data? else { return false }
        return issuer == subject
    }

    /// CERTREQ 的内容：信任的 CA 的 SubjectPublicKeyInfo 的 SHA-1 拼在一起（RFC 7296 §3.7）。
    static func certificateRequestHashes(anchors: [[UInt8]]) -> [UInt8] {
        anchors.compactMap { try? X509Summary(der: $0) }.flatMap {
            Array(Insecure.SHA1.hash(data: $0.subjectPublicKeyInfoDER))
        }
    }

    private static func derECDSASignature(raw: [UInt8]) throws -> [UInt8] {
        guard raw.count >= 2, raw.count % 2 == 0 else { throw IKEv2Error.peerAuthenticationFailed }
        func integer(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
            var value = Array(bytes.drop { $0 == 0 })
            if value.isEmpty { value = [0] }
            if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
            return [0x02] + derLength(value.count) + value
        }
        let half = raw.count / 2
        let body = integer(raw[..<half]) + integer(raw[half...])
        return [0x30] + derLength(body.count) + body
    }

    private static func derLength(_ length: Int) -> [UInt8] {
        if length < 0x80 { return [UInt8(length)] }
        if length < 0x100 { return [0x81, UInt8(length)] }
        return [0x82, UInt8(length >> 8), UInt8(length & 0xFF)]
    }
}

/// RFC 7427 签名里的 AlgorithmIdentifier（DER）。
enum AlgorithmIdentifier {
    static let sha256WithRSA: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B, 0x05, 0x00]
    static let ecdsaWithSHA256: [UInt8] = [0x30, 0x0A, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
    static let ecdsaWithSHA384: [UInt8] = [0x30, 0x0A, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x03]
    static let ecdsaWithSHA512: [UInt8] = [0x30, 0x0A, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x04]

    private static let rsaPrefix: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01]
    private static let ecdsaPrefix: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03]
    // 2.16.840.1.101.3.4.2.{1,2,3}：PSS 参数里的散列。
    private static let sha2Prefix: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02]

    static func algorithm(for identifier: [UInt8]) -> SecKeyAlgorithm? {
        guard let node = try? DER.parse(identifier), let oidNode = X509Summary.children(node).first,
              let oid = X509Summary.primitive(oidNode).map(Array.init) else { return nil }
        if oid.count == rsaPrefix.count + 1, oid.starts(with: rsaPrefix) {
            switch oid.last! {
            case 5: return .rsaSignatureMessagePKCS1v15SHA1
            case 11: return .rsaSignatureMessagePKCS1v15SHA256
            case 12: return .rsaSignatureMessagePKCS1v15SHA384
            case 13: return .rsaSignatureMessagePKCS1v15SHA512
            case 10:
                // RSASSA-PSS：Security 框架只做盐长 = 散列长的那种，strongSwan 默认就是。
                guard let range = identifier.firstRange(of: sha2Prefix), range.upperBound < identifier.count else {
                    return nil
                }
                return [1: .rsaSignatureMessagePSSSHA256, 2: .rsaSignatureMessagePSSSHA384,
                        3: .rsaSignatureMessagePSSSHA512][identifier[range.upperBound]]
            default: return nil
            }
        }
        if oid.count == ecdsaPrefix.count + 1, oid.starts(with: ecdsaPrefix) {
            return [2: .ecdsaSignatureMessageX962SHA256, 3: .ecdsaSignatureMessageX962SHA384,
                    4: .ecdsaSignatureMessageX962SHA512][oid.last!]
        }
        return nil
    }
}

extension IKEv2Identification {
    /// 给用户看的样子。
    public var displayText: String {
        switch type {
        case Self.ipv4 where data.count == 4: IPv4Address(bytes: data).description
        case Self.fqdn, Self.rfc822, Self.keyID: String(decoding: data, as: UTF8.self)
        case Self.derASN1DN: (try? X509Summary.distinguishedNameText(data)) ?? "DN"
        default: data.map { String(format: "%02x", $0) }.joined()
        }
    }
}

extension X509Summary {
    /// 把 DN 的 DER 粗略写成「CN=…, O=…」给人看。
    static func distinguishedNameText(_ der: [UInt8]) throws -> String {
        let names: [[UInt8]: String] = [[0x55, 4, 3]: "CN", [0x55, 4, 10]: "O", [0x55, 4, 11]: "OU",
                                        [0x55, 4, 6]: "C", [0x55, 4, 7]: "L", [0x55, 4, 8]: "ST"]
        var parts: [String] = []
        for set in children(try DER.parse(der)) {
            for attribute in children(set) {
                let fields = children(attribute)
                guard fields.count == 2, let oid = primitive(fields[0]), let value = primitive(fields[1]) else { continue }
                parts.append("\(names[Array(oid)] ?? "?")=\(String(decoding: value, as: UTF8.self))")
            }
        }
        return parts.joined(separator: ", ")
    }
}
