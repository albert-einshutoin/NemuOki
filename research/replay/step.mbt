// State: phase + 8*pending + 16*timer + 32*budget.
// Event: kind + 8*consumed + 16*ref + 64*early + 128*idLength.
// Low four output bits are the E5 tag. On failure retain the input state.
pub fn step(s : Int, e : Int) -> Int {
  let p = s & 7
  let k = e & 7
  let op = s & 8
  let r = (e >> 4) & 3
  let budget = s >> 5
  let keep = s * 16
  if ((p == 2 || p == 3) && op == 0) || ((k >= 4) != (r != 0)) {
    return keep
  }
  if (e & 8) != 0 { return keep + 3 }
  if k >= 4 && (op == 0 || r != 1) { return keep + 1 }
  let open = if k >= 5 { 0 } else { op }
  let base = budget * 32 + open
  if p == 5 || k == 3 || k == 5 {
    let tag = if open != 0 { 8 } else if k == 5 { 9 } else if k == 3 { 5 } else { 4 }
    return (base + 5) * 16 + tag
  }
  if open != 0 && p == 4 { return keep + 14 }
  if open == 0 && k != 2 {
    if p == 4 || (p == 0 && (s & 16) == 0) {
      return (base + (s & 23)) * 16 + 7
    }
    if p == 0 && (e & 64) != 0 { return (base + 16) * 16 + 6 }
  }
  if budget == 0 { return (base + 4) * 16 + 10 }
  let max_len = if open != 0 { 246 } else { 248 }
  if (e >> 7) > max_len { return keep + 2 }
  if open != 0 { return (base - 32 + 3) * 16 + 13 }
  (base - 32 + 1) * 16 + (if k == 2 { 12 } else { 11 })
}
