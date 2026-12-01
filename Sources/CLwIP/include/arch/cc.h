/* lwIP 的平台定义（Apple 平台，clang）。 */
#ifndef UAPPKIT_LWIP_ARCH_CC_H
#define UAPPKIT_LWIP_ARCH_CC_H

#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
/* 字节序与 htons 这一族用系统的定义（<machine/endian.h>），lwIP 不再自己定义一遍。
 * 系统模块与 lwIP 的头文件对 LITTLE_ENDIAN / BIG_ENDIAN 各见到一份（值相同），clang 报 ambiguous-macro，这里关掉。 */
#include <machine/endian.h>
#define LWIP_DONT_PROVIDE_BYTEORDER_FUNCTIONS 1
#pragma clang diagnostic ignored "-Wambiguous-macro"
/* tcp.c 里 LWIP_MIN(TCP_WND / 2, mss) 拿 u16 的 mss 比一个超过 u16 的常量（窗口放大后），上游代码，结果正确。 */
#pragma clang diagnostic ignored "-Wtautological-constant-out-of-range-compare"

#define LWIP_NO_UNISTD_H        0
#define LWIP_RAND()             ((u32_t)arc4random())

/* 断言失败交给 UIPSecKit 设的回调（写日志），不 abort：隧道里一个坏包不该带走整个 App。 */
void clwip_platform_assert(const char *message, const char *file, int line);
#define LWIP_PLATFORM_ASSERT(x) clwip_platform_assert((x), __FILE__, __LINE__)
#define LWIP_PLATFORM_DIAG(x)   do { } while (0)

#endif
