/// IPsec 隧道（IKEv2 / IKEv1 协商与之后）失败的原因。
public enum IPSecError: Error, Sendable, Equatable {
    /// 服务器一直没回应（地址 / 端口不对，或 UDP 500 / 4500 被挡）。
    case noResponse
    /// 服务器不接受我们提的任何算法组合。
    case noProposalChosen
    /// 服务器回的提议不是我们提过的，或格式不对。
    case invalidProposalReply
    /// 服务器拒绝了我们的身份认证（预共享密钥 / 用户名口令 / 证书不对）。
    case authenticationFailed
    /// 服务器的 AUTH 对不上：预共享密钥不一致，或者有人冒充服务器。
    case peerAuthenticationFailed
    /// 服务器回的身份（IDr）和设置里要求的不一样。
    case peerIdentityMismatch(expected: String, actual: String)
    /// 服务器没有给我们分配虚拟地址（只支持「站点到站点」的配置）。
    case noVirtualAddress
    /// 服务器拒绝了流量选择器。
    case trafficSelectorsUnacceptable
    /// 服务器回了别的错误通知。
    case notify(UInt16)
    /// 报文解析失败。
    case malformed(String)
    /// 服务器删除了这个 IKE SA（关掉了连接）。
    case deletedByPeer
    /// 对端不再回应存活检测。
    case deadPeer
    /// 服务器用了我们不支持的认证方式（AUTH 方法号）。
    case unsupportedAuthenticationMethod(UInt8)
    /// 服务器要用证书认证，却没有发证书。
    case missingServerCertificate
    /// 服务器证书不受信任或名字不对，用户（或没有询问回调时）拒绝了。
    case serverCertificateRejected(IKEv2CertificateProblem)
    /// EAP 认证没过（用户名或密码不对）。
    case eapFailed
    /// EAP-MSCHAPv2 报密码过期（E=648），要先在别处改密码。
    case eapPasswordExpired
    /// 服务器要的 EAP 方法我们不支持。
    case unsupportedEAPMethod(UInt8)
}
