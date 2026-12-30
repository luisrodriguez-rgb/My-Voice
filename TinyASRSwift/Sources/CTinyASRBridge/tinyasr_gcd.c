#include "tinyasr_gcd.h"
#include <dispatch/dispatch.h>
#include <sys/sysctl.h>
#include <time.h>

static void gcd_parallel_for(void *user, size_t n, tinyasr_task task, void *ctx) {
    (void)user;
    dispatch_apply_f(n, DISPATCH_APPLY_AUTO, ctx, task);
}

uint32_t tinyasr_apple_perf_cores(void) {
    int32_t count = 0;
    size_t size = sizeof(count);
    if (sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, NULL, 0) == 0 && count > 0) {
        return (uint32_t)count;
    }
    if (sysctlbyname("hw.ncpu", &count, &size, NULL, 0) == 0 && count > 0) {
        return (uint32_t)count;
    }
    return 1;
}

void tinyasr_enable_gcd(tinyasr_models *m, uint32_t threads) {
    if (m == NULL) return;
    uint32_t effective = (threads == 0) ? tinyasr_apple_perf_cores() : threads;
    if (effective <= 1) {
        tinyasr_set_parallel_for(m, NULL, NULL, 1);
        tinyasr_set_threads(m, 1);
    } else {
        tinyasr_set_parallel_for(m, gcd_parallel_for, NULL, effective);
    }
}

void tinylid_enable_gcd(TinylidModel *m, uint32_t threads) {
    if (m == NULL) return;
    uint32_t effective = (threads == 0) ? tinyasr_apple_perf_cores() : threads;
    if (effective <= 1) {
        tinylid_set_parallel_for(m, NULL, NULL, 1);
        tinylid_set_threads(m, 1);
    } else {
        tinylid_set_parallel_for(m, gcd_parallel_for, NULL, effective);
    }
}

double tinyasr_monotonic_clock(void) {
    struct timespec ts;
    clock_gettime(CLOCK_UPTIME_RAW, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

tinyasr_session *tinyasr_session_new_with_clock(
    const tinyasr_models *m,
    const char *lang,
    uint32_t beam,
    int low_cpu,
    char *err,
    size_t err_len
) {
    return tinyasr_session_new(m, lang, tinyasr_monotonic_clock, beam, low_cpu, err, err_len);
}
