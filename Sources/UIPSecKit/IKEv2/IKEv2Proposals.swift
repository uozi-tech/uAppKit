/// 我们提给服务器的算法组合，以及从它选回来的那一个里还原出算法（RFC 7296 §2.7、§3.3）。

/// IKE SA 选定的算法。
struct IKESuite: Hashable, Sendable {
    var encryption: EncryptionAlgorithm
    var prf: PRFAlgorithm
    var integrity: IntegrityAlgorithm?
    var dh: DHGroup
}

/// ESP（CHILD SA）选定的算法。
struct ESPSuite: Hashable, Sendable {
    var encryption: EncryptionAlgorithm
    var integrity: IntegrityAlgorithm?
    /// 重协商时带 PFS 的话用的组；IKE_AUTH 里建的第一个 CHILD SA 没有。
    var dh: DHGroup?
}

enum IKEv2Proposals {
    /// 提议里 DH 组的先后（第一个就是 IKE_SA_INIT 里先猜的 KE）。服务器要别的组时回 INVALID_KE_PAYLOAD，再按它要的重来。
    static let dhPreference: [DHGroup] = [.ecp256, .curve25519, .ecp384, .modp2048]

    /// IKE SA 的提议：AEAD 一组（不带完整性），CBC + HMAC 一组。
    static func ike(dhGroups: [DHGroup] = dhPreference) -> [IKEv2Proposal] {
        let dh = dhGroups.map { IKEv2Transform(.dh, $0.rawValue) }
        let prfs: [IKEv2Transform] = [PRFAlgorithm.hmacSHA256, .hmacSHA384, .hmacSHA512, .hmacSHA1]
            .map { IKEv2Transform(.prf, $0.rawValue) }
        let gcm = [256, 128].map { IKEv2Transform(.encryption, 20, keyLength: UInt16($0)) }
        let cbc = [256, 128].map { IKEv2Transform(.encryption, 12, keyLength: UInt16($0)) }
        let integrity: [IKEv2Transform] = [IntegrityAlgorithm.hmacSHA256_128, .hmacSHA384_192, .hmacSHA512_256,
                                           .hmacSHA1_96].map { IKEv2Transform(.integrity, $0.rawValue) }
        return [
            IKEv2Proposal(number: 1, protocolID: IKEv2Proposal.protocolIKE, spi: [], transforms: gcm + prfs + dh),
            IKEv2Proposal(number: 2, protocolID: IKEv2Proposal.protocolIKE, spi: [], transforms: cbc + integrity + prfs + dh),
        ]
    }

    /// ESP 的提议（`spi` 是我们这一端收包用的 SPI）。`dh` 给了就要求 PFS。
    static func esp(spi: UInt32, dh: DHGroup? = nil) -> [IKEv2Proposal] {
        var spiBytes: [UInt8] = []
        spiBytes.appendU32(spi)
        let esn = [IKEv2Transform(.esn, 0)]
        let pfs = dh.map { [IKEv2Transform(.dh, $0.rawValue)] } ?? []
        let gcm = [256, 128].map { IKEv2Transform(.encryption, 20, keyLength: UInt16($0)) }
        let cbc = [256, 128].map { IKEv2Transform(.encryption, 12, keyLength: UInt16($0)) }
        let integrity: [IKEv2Transform] = [IntegrityAlgorithm.hmacSHA256_128, .hmacSHA384_192, .hmacSHA512_256,
                                           .hmacSHA1_96].map { IKEv2Transform(.integrity, $0.rawValue) }
        return [
            IKEv2Proposal(number: 1, protocolID: IKEv2Proposal.protocolESP, spi: spiBytes, transforms: gcm + pfs + esn),
            IKEv2Proposal(number: 2, protocolID: IKEv2Proposal.protocolESP, spi: spiBytes,
                          transforms: cbc + integrity + pfs + esn),
        ]
    }

    /// 服务器选回来的 IKE 提议：每类恰好一个变换，而且是我们提过的。
    static func selectedIKE(_ proposals: [IKEv2Proposal]?) throws -> IKESuite {
        guard let proposal = proposals?.first, proposals?.count == 1,
              proposal.protocolID == IKEv2Proposal.protocolIKE else { throw IKEv2Error.invalidProposalReply }
        let byKind = Dictionary(grouping: proposal.transforms, by: \.kind)
        guard let e = byKind[.encryption]?.only,
              let encryption = EncryptionAlgorithm(transformID: e.id, keyBits: e.keyLength.map(Int.init)),
              encryption != .tripleDES,
              let p = byKind[.prf]?.only, let prf = PRFAlgorithm(rawValue: p.id),
              let d = byKind[.dh]?.only, let dh = DHGroup(rawValue: d.id) else {
            throw IKEv2Error.invalidProposalReply
        }
        var integrity: IntegrityAlgorithm?
        if encryption.isAEAD {
            guard byKind[.integrity] == nil || byKind[.integrity]?.only?.id == 0 else { throw IKEv2Error.invalidProposalReply }
        } else {
            guard let i = byKind[.integrity]?.only, let value = IntegrityAlgorithm(rawValue: i.id) else {
                throw IKEv2Error.invalidProposalReply
            }
            integrity = value
        }
        return IKESuite(encryption: encryption, prf: prf, integrity: integrity, dh: dh)
    }

    /// 服务器选回来的 ESP 提议，返回算法与它那一端的 SPI（我们发包用）。
    static func selectedESP(_ proposals: [IKEv2Proposal]?) throws -> (suite: ESPSuite, peerSPI: UInt32) {
        guard let proposal = proposals?.first, proposals?.count == 1,
              proposal.protocolID == IKEv2Proposal.protocolESP, proposal.spi.count == 4 else {
            throw IKEv2Error.invalidProposalReply
        }
        let byKind = Dictionary(grouping: proposal.transforms, by: \.kind)
        guard let e = byKind[.encryption]?.only,
              let encryption = EncryptionAlgorithm(transformID: e.id, keyBits: e.keyLength.map(Int.init)),
              encryption != .tripleDES else { throw IKEv2Error.invalidProposalReply }
        // 没开 ESN：服务器只能选「不用」（0）或不带。
        if let esn = byKind[.esn]?.only, esn.id != 0 { throw IKEv2Error.invalidProposalReply }
        var integrity: IntegrityAlgorithm?
        if !encryption.isAEAD {
            guard let i = byKind[.integrity]?.only, let value = IntegrityAlgorithm(rawValue: i.id) else {
                throw IKEv2Error.invalidProposalReply
            }
            integrity = value
        }
        let dh = byKind[.dh]?.only.flatMap { DHGroup(rawValue: $0.id) }
        var reader = ByteReader(proposal.spi)
        return (ESPSuite(encryption: encryption, integrity: integrity, dh: dh), try reader.u32())
    }
}

private extension Array {
    var only: Element? { count == 1 ? self[0] : nil }
}
