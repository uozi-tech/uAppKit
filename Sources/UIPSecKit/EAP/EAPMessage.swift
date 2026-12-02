/// EAP 报文（RFC 3748）：Code(1) Identifier(1) Length(2) [Type(1) Type-Data]。
struct EAPMessage {
    static let request: UInt8 = 1, response: UInt8 = 2, success: UInt8 = 3, failure: UInt8 = 4
    static let identity: UInt8 = 1, notification: UInt8 = 2, nak: UInt8 = 3, mschapv2: UInt8 = 26

    var code: UInt8
    var id: UInt8
    /// Success / Failure 没有类型。
    var type: UInt8
    var data: [UInt8]

    init(_ bytes: [UInt8]) throws {
        var r = ByteReader(bytes)
        code = try r.u8()
        id = try r.u8()
        let length = Int(try r.u16())
        guard length >= 4, length <= bytes.count else { throw IPSecError.malformed("EAP 长度") }
        if length > 4 {
            type = try r.u8()
            data = Array(bytes[5..<length])
        } else {
            type = 0
            data = []
        }
    }

    static func response(id: UInt8, type: UInt8, data: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [response, id]
        bytes.appendU16(UInt16(5 + data.count))
        bytes.append(type)
        return bytes + data
    }
}

/// EAP-MSCHAPv2（draft-kamath-pppext-eap-mschapv2）的客户端一侧：回挑战、核服务器的 Success、确认。
enum MSCHAPv2Exchange {
    private static let challenge: UInt8 = 1, response: UInt8 = 2, success: UInt8 = 3, failure: UInt8 = 4

    static func respond(to message: EAPMessage, username: String, password: String,
                        state: IKEv2Session.EAPState) throws -> ([UInt8], IKEv2Session.EAPState) {
        var state = state
        var r = ByteReader(message.data)
        let opCode = try r.u8()
        switch opCode {
        case challenge:
            let msID = try r.u8()
            _ = try r.u16()
            let valueSize = Int(try r.u8())
            guard valueSize == 16 else { throw IPSecError.malformed("MSCHAPv2 挑战长度 \(valueSize)") }
            let authenticatorChallenge = try r.take(16)
            let peerChallenge = randomBytes(16)
            let challengeHash = MSCHAPv2.challengeHash(peerChallenge: peerChallenge,
                                                       authenticatorChallenge: authenticatorChallenge, username: username)
            let passwordHash = MSCHAPv2.passwordHash(password)
            let ntResponse = try MSCHAPv2.ntResponse(challengeHash: challengeHash, passwordHash: passwordHash)
            state.expectedAuthenticatorResponse = MSCHAPv2.authenticatorResponse(
                passwordHash: passwordHash, ntResponse: ntResponse, challengeHash: challengeHash)
            state.mskCandidate = MSCHAPv2.msk(passwordHash: passwordHash, ntResponse: ntResponse)
            let name = Array(username.utf8)
            var body: [UInt8] = [response, msID]
            body.appendU16(UInt16(4 + 1 + 49 + name.count))
            body.append(49)
            body += peerChallenge + [UInt8](repeating: 0, count: 8) + ntResponse + [0] + name
            return (EAPMessage.response(id: message.id, type: EAPMessage.mschapv2, data: body), state)
        case success:
            // "S=<40 个十六进制> M=…"：先核服务器知道密码，再确认。
            let text = String(decoding: message.data.dropFirst(4), as: UTF8.self)
            guard let expected = state.expectedAuthenticatorResponse,
                  text.uppercased().hasPrefix(expected.uppercased()) else { throw IPSecError.peerAuthenticationFailed }
            state.authenticatorVerified = true
            return (EAPMessage.response(id: message.id, type: EAPMessage.mschapv2, data: [success]), state)
        case failure:
            // "E=691 R=0 C=… V=3 M=…"（RFC 2759 §6）：648 是密码过期，其余（691 等）按用户名或密码不对。
            let text = String(decoding: message.data.dropFirst(4), as: UTF8.self)
            throw failureCode(text) == 648 ? IPSecError.eapPasswordExpired : IPSecError.eapFailed
        default:
            throw IPSecError.malformed("MSCHAPv2 操作码 \(opCode)")
        }
    }

    /// MSCHAPv2 Failure 文本里 `E=` 后面的错误码。
    static func failureCode(_ text: String) -> Int? {
        for field in text.split(separator: " ") where field.hasPrefix("E=") {
            return Int(field.dropFirst(2))
        }
        return nil
    }
}
