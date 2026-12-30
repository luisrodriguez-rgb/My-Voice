#ifndef TINYASR_GCD_H
#define TINYASR_GCD_H

#include <stdint.h>
#include "tinyasr.h"
#include "tinylid.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the number of Apple Silicon performance cores (falls back to logical CPU count, minimum 1).
uint32_t tinyasr_apple_perf_cores(void);

/// Configures a loaded TinyASR model to dispatch parallel steps via Apple GCD (dispatch_apply_f).
/// Pass threads == 0 to automatically use the performance core count.
void tinyasr_enable_gcd(tinyasr_models *m, uint32_t threads);

/// Configures a loaded Tinylid model to dispatch parallel steps via Apple GCD (dispatch_apply_f).
/// Pass threads == 0 to automatically use the performance core count.
void tinylid_enable_gcd(TinylidModel *m, uint32_t threads);

/// Monotonic clock callback in seconds suitable for tinyasr_session_new.
double tinyasr_monotonic_clock(void);

/// Convenience wrapper for tinyasr_session_new using tinyasr_monotonic_clock.
tinyasr_session *tinyasr_session_new_with_clock(
    const tinyasr_models *m,
    const char *lang,
    uint32_t beam,
    int low_cpu,
    char *err,
    size_t err_len
);

#ifdef __cplusplus
}
#endif

#endif
