// Reuse both E5 decisions. Extend them with state feedback, including on failure.
fn advance(s: u32, e: u32, select: extern "C" fn(u64) -> i32) -> u32 {
    let wake = if s & 16 == 0 { 0 } else if e & 64 != 0 { 1 } else { 2 };
    let low = (s & 7) | ((e & 7) << 3) | ((e & 8) << 3) | ((s & 8) << 4)
        | ((e & 48) << 4) | (wake << 10) | ((e >> 7) << 12);
    let tag = select(u64::from(low) | (u64::from(s >> 5) << 21)) as u32;
    let base = (s & !31) | if e & 7 >= 5 { 0 } else { s & 8 };
    let next = match tag {
        0..=3 | 14 => s,
        4 | 5 | 8 | 9 => base + 5,
        6 | 7 => base + (s & 23),
        10 => base + 4,
        11 | 12 => base - 32 + 1,
        13 => base - 32 + 3,
        _ => unreachable!(),
    };
    next * 16 + tag
}

#[no_mangle]
pub extern "C" fn branch(s: u32, e: u32) -> u32 { advance(s, e, rules::rust_branch) }

#[no_mangle]
pub extern "C" fn table(s: u32, e: u32) -> u32 { advance(s, e, rules::rust_table) }
