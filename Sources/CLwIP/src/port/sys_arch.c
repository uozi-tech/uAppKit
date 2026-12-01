/* lwIP 在 NO_SYS 下要平台给的两样：毫秒时钟、断言出口。 */
#include <time.h>
#include "lwip/opt.h"
#include "lwip/sys.h"
#include "clwip.h"

static clwip_assert_handler_t clwip_assert_handler = NULL;

void clwip_set_assert_handler(clwip_assert_handler_t handler) {
    clwip_assert_handler = handler;
}

void clwip_platform_assert(const char *message, const char *file, int line) {
    if (clwip_assert_handler != NULL) {
        clwip_assert_handler(message, file, line);
    } else {
        fprintf(stderr, "lwIP assertion \"%s\" failed at %s:%d\n", message, file, line);
    }
}

u32_t sys_now(void) {
    return (u32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000ULL);
}
