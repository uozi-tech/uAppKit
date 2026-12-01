import NIOCore

/// 隧道里跑的密钥交换（IKEv2 或 IKEv1）。全部在 lwIP 线程上调用。
protocol IPSecKeyExchange: AnyObject {
    func start()
    /// 收到一个 IKE 报文（已去掉 non-ESP marker）。
    func receive(_ bytes: [UInt8])
    /// 隧道收到了合法的 ESP 包：对端还活着。
    func noteInboundTraffic()
    /// 本端关闭（尽量通知对端，不等回应）。
    func close()
}

/// 密钥交换告诉隧道的事。
enum IPSecKeyExchangeEvent {
    case established(IPSecTunnelParameters)
    /// 装上一个新的 ESP SA（第一个、或重协商出来的）。出方向从此用它。
    case childSAInstalled(ESPSecurityAssociation)
    /// 删掉入方向 SPI 为它的那个 ESP SA。
    case childSARemoved(inboundSPI: UInt32)
    /// IKE SA 结束（`nil` 是本端正常关闭）。
    case terminated(IPSecError?)
}

/// 一条隧道用哪种协议、怎么协商。
public enum IPSecConfiguration: Sendable {
    case ikev2(IKEv2SessionConfiguration)
    case ikev1(IKEv1SessionConfiguration)

    var server: SocketAddress {
        switch self {
        case .ikev2(let configuration): configuration.server
        case .ikev1(let configuration): configuration.server
        }
    }

    var natTraversalPort: Int {
        switch self {
        case .ikev2(let configuration): configuration.natTraversalPort
        case .ikev1(let configuration): configuration.natTraversalPort
        }
    }
}
