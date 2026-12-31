#![no_std]

#[derive(Clone, Copy, PartialEq)]
#[repr(i32)]
enum Action {
    Bad, Stale, Limit, Dup, Terminal, Cancelled, Early, Wait, Held, Accepted,
    Pause, Observe, Refresh, Reconcile, Stopped, Timer,
}
use Action::*;

// Columns: resume, wake, facts, cancel, timeout, accepted, confirmed_absent.
// Rows: waiting, ready, awaiting_result, reconciling, paused, done, without/with op.
// Impossible rows/columns are rejected before dispatch.
const TABLE: [[Action; 7]; 12] = [
    [Timer, Timer, Refresh, Cancelled, Bad, Bad, Bad],
    [Observe, Observe, Refresh, Cancelled, Bad, Bad, Bad],
    [Bad; 7],
    [Bad; 7],
    [Wait, Wait, Refresh, Cancelled, Bad, Bad, Bad],
    [Terminal, Terminal, Terminal, Cancelled, Bad, Bad, Bad],
    [Reconcile, Reconcile, Reconcile, Held, Reconcile, Accepted, Timer],
    [Reconcile, Reconcile, Reconcile, Held, Reconcile, Accepted, Observe],
    [Reconcile, Reconcile, Reconcile, Held, Reconcile, Accepted, Observe],
    [Reconcile, Reconcile, Reconcile, Held, Reconcile, Accepted, Observe],
    [Stopped, Stopped, Stopped, Held, Stopped, Accepted, Wait],
    [Held, Held, Held, Held, Held, Accepted, Terminal],
];

#[inline(always)]
fn step<const USE_TABLE: bool>(x: u64) -> Action {
    let (s, e, r, wake) = (x & 7, (x >> 3) & 7, (x >> 8) & 3, (x >> 10) & 3);
    let pending = x & 128 != 0;
    if (matches!(s, 2 | 3) && !pending) || ((e >= 4) != (r != 0)) { return Bad; }
    if x & 64 != 0 { return Dup; }
    if e >= 4 && (!pending || r != 1) { return Stale; }
    let a = if USE_TABLE {
        let row = s as usize + if pending { 6 } else { 0 };
        match TABLE.get(row).and_then(|line| line.get(e as usize)) {
            Some(&action) => action,
            None => return Bad,
        }
    } else {
        if e == 5 { return Accepted; }
        let open = pending && e != 6;
        if s == 5 || e == 3 {
            return if open { Held } else if e == 3 { Cancelled } else { Terminal };
        }
        if open {
            if s == 4 { return Stopped; }
            Reconcile
        } else if e == 2 { Refresh }
        else if s == 4 { return Wait; }
        else if s == 0 { Timer }
        else { Observe }
    };
    let request = match a {
        Timer => match wake { 0 => return Wait, 1 => return Early, _ => Observe },
        Observe | Refresh | Reconcile => a,
        other => return other,
    };
    if x >> 21 == 0 { return Pause; }
    let max = if request == Reconcile { 246 } else { 248 };
    if (x >> 12) & 511 > max { return Limit; }
    request
}

#[no_mangle]
pub extern "C" fn rust_branch(x: u64) -> i32 { step::<false>(x) as i32 }

#[no_mangle]
pub extern "C" fn rust_table(x: u64) -> i32 { step::<true>(x) as i32 }
