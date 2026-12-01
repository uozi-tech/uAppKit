import SwiftASN1

/// 从一张 X.509 证书（DER）里读出 IKE 要用的几样东西：原样的主体名、主体公钥信息、主题备用名。
/// 只读、不校验（校验交给 Security 框架的 SecTrust）。
struct X509Summary: Sendable, Equatable {
    /// 主体名（Name）的原始 DER，ID_DER_ASN1_DN 就是它。
    var subjectDER: [UInt8]
    /// SubjectPublicKeyInfo 的原始 DER（CERTREQ 里的 CA 指纹是它的 SHA-1）。
    var subjectPublicKeyInfoDER: [UInt8]
    var dnsNames: [String] = []
    var ipAddresses: [[UInt8]] = []
    var emails: [String] = []
    /// 主体的 CN（没有 SAN 的老证书拿它当主机名）。
    var commonName: String?

    struct Malformed: Error {}

    init(der: [UInt8]) throws {
        let certificate = try DER.parse(der)
        guard let tbs = Self.children(certificate).first else { throw Malformed() }
        var fields = Self.children(tbs)
        // [0] EXPLICIT version 可省略。
        if let first = fields.first, first.identifier.tagClass == .contextSpecific, first.identifier.tagNumber == 0 {
            fields.removeFirst()
        }
        // serial, signature, issuer, validity, subject, spki, [1], [2], [3] extensions
        guard fields.count >= 6 else { throw Malformed() }
        subjectDER = Array(fields[4].encodedBytes)
        subjectPublicKeyInfoDER = Array(fields[5].encodedBytes)
        commonName = Self.commonName(in: fields[4])
        for field in fields.dropFirst(6) where field.identifier.tagClass == .contextSpecific && field.identifier.tagNumber == 3 {
            guard let extensions = Self.children(field).first else { continue }
            for item in Self.children(extensions) {
                let parts = Self.children(item)
                guard let oid = parts.first, Self.primitive(oid) == Self.subjectAltNameOID,
                      let value = parts.last, let bytes = Self.primitive(value) else { continue }
                try readSubjectAltNames(Array(bytes))
            }
        }
    }

    private mutating func readSubjectAltNames(_ der: [UInt8]) throws {
        let names = try DER.parse(der)
        for name in Self.children(names) where name.identifier.tagClass == .contextSpecific {
            guard let bytes = Self.primitive(name) else { continue }
            switch name.identifier.tagNumber {
            case 1: emails.append(String(decoding: bytes, as: UTF8.self))
            case 2: dnsNames.append(String(decoding: bytes, as: UTF8.self))
            case 7: ipAddresses.append(Array(bytes))
            default: break
            }
        }
    }

    /// 给用户看的名字列表（SAN 优先，没有就用 CN）。
    var displayNames: [String] {
        var names = dnsNames + ipAddresses.compactMap { $0.count == 4 ? IPv4Address(bytes: $0).description : nil } + emails
        if names.isEmpty, let commonName { names.append(commonName) }
        return names
    }

    /// 证书是不是证明了这个身份。
    func matches(_ id: IKEv2Identification) -> Bool {
        switch id.type {
        case IKEv2Identification.fqdn:
            let wanted = String(decoding: id.data, as: UTF8.self).lowercased()
            let candidates = dnsNames.isEmpty ? [commonName].compactMap { $0 } : dnsNames
            return candidates.contains { Self.hostMatches(pattern: $0.lowercased(), host: wanted) }
        case IKEv2Identification.ipv4:
            return ipAddresses.contains(id.data)
        case IKEv2Identification.rfc822:
            let wanted = String(decoding: id.data, as: UTF8.self).lowercased()
            return emails.contains { $0.lowercased() == wanted }
        case IKEv2Identification.derASN1DN:
            return id.data == subjectDER
        default:
            return false
        }
    }

    private static func hostMatches(pattern: String, host: String) -> Bool {
        if pattern == host { return true }
        // 只认最左边一段的 *（RFC 6125）。
        guard pattern.hasPrefix("*."), let dot = host.firstIndex(of: ".") else { return false }
        return host[dot...] == pattern.dropFirst()
    }

    // 2.5.29.17
    private static let subjectAltNameOID: ArraySlice<UInt8> = [0x55, 0x1D, 0x11]
    // 2.5.4.3
    private static let commonNameOID: ArraySlice<UInt8> = [0x55, 0x04, 0x03]

    private static func commonName(in name: ASN1Node) -> String? {
        for set in children(name) {
            for attribute in children(set) {
                let parts = children(attribute)
                guard parts.count == 2, primitive(parts[0]) == commonNameOID, let value = primitive(parts[1]) else { continue }
                return String(decoding: value, as: UTF8.self)
            }
        }
        return nil
    }

    static func children(_ node: ASN1Node) -> [ASN1Node] {
        if case .constructed(let collection) = node.content { return Array(collection) }
        return []
    }

    static func primitive(_ node: ASN1Node) -> ArraySlice<UInt8>? {
        if case .primitive(let bytes) = node.content { return bytes }
        return nil
    }
}
