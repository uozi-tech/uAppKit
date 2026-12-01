/// IKE SA 与 CHILD SA 的密钥推导（RFC 7296 §2.14、§2.17、§2.18）。

struct IKESAKeys: Sendable {
    var suite: IKESuite
    var skD: [UInt8]
    var skAi: [UInt8], skAr: [UInt8]
    var skEi: [UInt8], skEr: [UInt8]
    var skPi: [UInt8], skPr: [UInt8]

    /// 发起方发出的报文用 i 方向，收到的（响应方发的）用 r 方向。
    var outbound: IKEv2SKKeys {
        IKEv2SKKeys(encryption: suite.encryption, encryptionKey: skEi, integrity: suite.integrity, integrityKey: skAi)
    }
    var inbound: IKEv2SKKeys {
        IKEv2SKKeys(encryption: suite.encryption, encryptionKey: skEr, integrity: suite.integrity, integrityKey: skAr)
    }

    /// SKEYSEED = prf(Ni | Nr, g^ir)；{SK_d | SK_ai | SK_ar | SK_ei | SK_er | SK_pi | SK_pr} = prf+(SKEYSEED, Ni | Nr | SPIi | SPIr)。
    static func derive(suite: IKESuite, sharedSecret: [UInt8], nonceI: [UInt8], nonceR: [UInt8],
                       spiI: UInt64, spiR: UInt64) -> IKESAKeys {
        let skeyseed = suite.prf(key: nonceI + nonceR, data: sharedSecret)
        return expand(suite: suite, skeyseed: skeyseed, nonceI: nonceI, nonceR: nonceR, spiI: spiI, spiR: spiR)
    }

    /// 重协商 IKE SA（§2.18）：SKEYSEED = prf(SK_d(旧), g^ir(新) | Ni | Nr)。
    static func rekey(oldSKd: [UInt8], oldPRF: PRFAlgorithm, suite: IKESuite, sharedSecret: [UInt8],
                      nonceI: [UInt8], nonceR: [UInt8], spiI: UInt64, spiR: UInt64) -> IKESAKeys {
        let skeyseed = oldPRF(key: oldSKd, data: sharedSecret + nonceI + nonceR)
        return expand(suite: suite, skeyseed: skeyseed, nonceI: nonceI, nonceR: nonceR, spiI: spiI, spiR: spiR)
    }

    private static func expand(suite: IKESuite, skeyseed: [UInt8], nonceI: [UInt8], nonceR: [UInt8],
                               spiI: UInt64, spiR: UInt64) -> IKESAKeys {
        let prfLength = suite.prf.outputLength
        let integLength = suite.integrity?.keyLength ?? 0
        let encLength = suite.encryption.keyMaterialLength
        var seed = nonceI + nonceR
        seed.appendU64(spiI)
        seed.appendU64(spiR)
        let material = suite.prf.plus(key: skeyseed, seed: seed, length: 3 * prfLength + 2 * integLength + 2 * encLength)
        var offset = 0
        func next(_ count: Int) -> [UInt8] {
            defer { offset += count }
            return Array(material[offset..<offset + count])
        }
        return IKESAKeys(suite: suite, skD: next(prfLength), skAi: next(integLength), skAr: next(integLength),
                         skEi: next(encLength), skEr: next(encLength), skPi: next(prfLength), skPr: next(prfLength))
    }
}

enum ChildSAKeys {
    /// KEYMAT = prf+(SK_d, [g^ir(new) |] Ni | Nr)：先 i→r 的加密、完整性，再 r→i 的加密、完整性。
    static func derive(prf: PRFAlgorithm, skD: [UInt8], suite: ESPSuite, sharedSecret: [UInt8]?,
                       nonceI: [UInt8], nonceR: [UInt8])
        -> (initiatorToResponder: (enc: [UInt8], integ: [UInt8]), responderToInitiator: (enc: [UInt8], integ: [UInt8])) {
        let encLength = suite.encryption.keyMaterialLength
        let integLength = suite.integrity?.keyLength ?? 0
        let material = prf.plus(key: skD, seed: (sharedSecret ?? []) + nonceI + nonceR,
                                length: 2 * (encLength + integLength))
        let ei = Array(material[0..<encLength])
        let ai = Array(material[encLength..<encLength + integLength])
        let er = Array(material[(encLength + integLength)..<(2 * encLength + integLength)])
        let ar = Array(material[(2 * encLength + integLength)...])
        return ((ei, ai), (er, ar))
    }
}
