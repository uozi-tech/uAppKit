/* Swift 侧看到的 lwIP：只露出 UIPSecKit 用得到的头文件，外加几个把宏包成函数的小工具
 * （lwIP 的地址、pbuf 操作多是宏，Swift 调不到）。 */
#ifndef UAPPKIT_CLWIP_H
#define UAPPKIT_CLWIP_H

#include "lwip/opt.h"
#include "lwip/init.h"
#include "lwip/err.h"
#include "lwip/ip4_addr.h"
#include "lwip/ip_addr.h"
#include "lwip/ip.h"
#include "lwip/ip4.h"
#include "lwip/netif.h"
#include "lwip/pbuf.h"
#include "lwip/tcp.h"
#include "lwip/udp.h"
#include "lwip/timeouts.h"

typedef void (*clwip_assert_handler_t)(const char *message, const char *file, int line);
/* 断言失败时调（默认写到 stderr）。不终止进程。 */
void clwip_set_assert_handler(clwip_assert_handler_t handler);

static inline ip4_addr_t clwip_ip4(uint32_t host_order) {
    ip4_addr_t a;
    ip4_addr_set_u32(&a, lwip_htonl(host_order));
    return a;
}

static inline uint32_t clwip_ip4_value(const ip4_addr_t *a) {
    return lwip_ntohl(ip4_addr_get_u32(a));
}

static inline ip_addr_t clwip_ip_addr(uint32_t host_order) {
    ip_addr_t a;
    ip_addr_set_ip4_u32_val(a, lwip_htonl(host_order));
    return a;
}

static inline uint32_t clwip_ip_addr_value(const ip_addr_t *a) {
    return lwip_ntohl(ip4_addr_get_u32(ip_2_ip4(a)));
}

static inline tcpwnd_size_t clwip_tcp_sndbuf(const struct tcp_pcb *pcb) { return tcp_sndbuf(pcb); }
static inline void clwip_tcp_nagle_disable(struct tcp_pcb *pcb) { tcp_nagle_disable(pcb); }

#endif
