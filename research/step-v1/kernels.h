#include <stdint.h>

// Private benchmark ABI. The caller packs a validated Input, never arbitrary JSON.
// Bits 0..2 state, 3..5 kind, 6 consumed, 7 pending, 8..9 result ref (none/same/other),
// 10..11 wake (none/future/equal/past), 12..20 event ID length, 21.. remaining steps.
#define BAD 0
#define STALE 1
#define LIMIT_ID 2
#define DUP 3
#define TERMINAL 4
#define CANCELLED 5
#define EARLY 6
#define WAIT 7
#define HELD 8
#define ACCEPTED 9
#define PAUSE 10
#define OBSERVE 11
#define REFRESH 12
#define RECONCILE 13
#define STOPPED 14

int32_t c_branch(uint64_t x);
int32_t rust_branch(uint64_t x);
int32_t rust_table(uint64_t x);
