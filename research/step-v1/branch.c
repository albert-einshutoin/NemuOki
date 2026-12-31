#include "kernels.h"

int32_t c_branch(uint64_t x) {
    unsigned s = x & 7, e = (x >> 3) & 7, ref = (x >> 8) & 3;
    unsigned pending = (x >> 7) & 1, wake = (x >> 10) & 3;
    if (((s == 2 || s == 3) && !pending) || ((e >= 4) != (ref != 0))) return BAD;
    if (x & 64) return DUP;
    if (e >= 4 && (!pending || ref != 1)) return STALE;
    if (e == 5) return ACCEPTED;
    if (e == 6) pending = 0;
    if (s == 5 || e == 3) return pending ? HELD : (e == 3 ? CANCELLED : TERMINAL);
    if (pending && s == 4) return STOPPED;
    if (!pending && e != 2) {
        if (s == 4 || (s == 0 && !wake)) return WAIT;
        if (s == 0 && wake == 1) return EARLY;
    }
    if (!(x >> 21)) return PAUSE;
    if (((x >> 12) & 511) > (pending ? 246u : 248u)) return LIMIT_ID;
    return pending ? RECONCILE : (e == 2 ? REFRESH : OBSERVE);
}
