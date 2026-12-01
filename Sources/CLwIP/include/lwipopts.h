/* uAppKit 的 lwIP 配置：只当 IPsec 隧道内层的用户态 TCP/IP 栈用（UIPSecKit）。
 * 整个进程一份协议栈、只在一条线程上调（NO_SYS=1，没有锁），见 UIPSecKit 的 LwIPStack。
 * 只有 IPv4；不编 DNS、DHCP、ARP、以太网、sockets / netconn API（DNS 由 UIPSecKit 自己按隧道发）。 */
#ifndef UAPPKIT_LWIPOPTS_H
#define UAPPKIT_LWIPOPTS_H

#define NO_SYS                          1
#define SYS_LIGHTWEIGHT_PROT            0
#define LWIP_TIMERS                     1
#define LWIP_SOCKET                     0
#define LWIP_NETCONN                    0
#define LWIP_NETIF_API                  0

/* 内存：走 libc 的 malloc，不预分配池（并发的隧道与连接数不固定）。 */
#define MEM_LIBC_MALLOC                 1
#define MEMP_MEM_MALLOC                 1
#define MEM_ALIGNMENT                   8
#define MEMP_NUM_TCP_PCB                256
#define MEMP_NUM_TCP_PCB_LISTEN         16
#define MEMP_NUM_UDP_PCB                64
#define MEMP_NUM_TCP_SEG                4096
#define PBUF_POOL_SIZE                  256

#define LWIP_IPV4                       1
#define LWIP_IPV6                       0
#define LWIP_ARP                        0
#define LWIP_ETHERNET                   0
#define LWIP_DHCP                       0
#define LWIP_AUTOIP                     0
#define LWIP_ACD                        0
#define LWIP_IGMP                       0
#define LWIP_DNS                        0
#define LWIP_ICMP                       1
#define LWIP_RAW                        0
#define LWIP_UDP                        1
#define LWIP_TCP                        1
#define IP_FORWARD                      0
#define IP_REASSEMBLY                   1
#define IP_FRAG                         1
#define LWIP_NETIF_LOOPBACK             0
#define LWIP_HAVE_LOOPIF                0
#define LWIP_SINGLE_NETIF               0
/* TCP / UDP 连接绑在各自隧道的 netif 上（tcp_bind_netif），两个 VPN 网段重叠也不串。 */
#define LWIP_NETIF_STATUS_CALLBACK      0
#define LWIP_NETIF_LINK_CALLBACK        0

/* 隧道内层 MTU 按 1400 算（ESP + UDP 封装的开销留出来），MSS = 1400 - 40。 */
#define TCP_MSS                         1360
#define LWIP_WND_SCALE                  1
#define TCP_RCV_SCALE                   4
#define TCP_WND                         (512 * 1024)
#define TCP_SND_BUF                     (512 * 1024)
#define TCP_SND_QUEUELEN                ((4 * (TCP_SND_BUF) + (TCP_MSS - 1)) / (TCP_MSS))
#define TCP_SNDLOWAT                    32768
#define TCP_QUEUE_OOSEQ                 1
#define LWIP_TCP_SACK_OUT               1
#define TCP_LISTEN_BACKLOG              1
#define LWIP_TCP_KEEPALIVE              1

#define CHECKSUM_GEN_IP                 1
#define CHECKSUM_GEN_TCP                1
#define CHECKSUM_GEN_UDP                1
#define CHECKSUM_CHECK_IP               1
#define CHECKSUM_CHECK_TCP              1
#define CHECKSUM_CHECK_UDP              1

#define LWIP_STATS                      0
#define LWIP_STATS_DISPLAY              0
/* errno 用系统的 <errno.h>，不让 lwIP 自己定义一套。 */
#define LWIP_ERRNO_STDINCLUDE           1

#endif
