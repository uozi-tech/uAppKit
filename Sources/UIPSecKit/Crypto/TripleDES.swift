import CommonCrypto

/// 3DES-CBC（不填充），只给 IKEv1 的老设备用。swift-crypto 没有 3DES，用系统的 CommonCrypto。
enum TripleDES {
    static func crypt(encrypt: Bool, key: [UInt8], iv: [UInt8], data: [UInt8]) throws -> [UInt8] {
        guard key.count == kCCKeySize3DES, iv.count == kCCBlockSize3DES, data.count % kCCBlockSize3DES == 0 else {
            throw IPSecCryptoError.truncated
        }
        var output = [UInt8](repeating: 0, count: data.count)
        var moved = 0
        let status = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithm3DES),
                             CCOptions(0), key, key.count, iv, data, data.count, &output, output.count, &moved)
        guard status == kCCSuccess else { throw IPSecCryptoError.commonCrypto(status) }
        return Array(output.prefix(moved))
    }
}
