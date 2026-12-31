import Base

# Same state and event encoding as step.mbt. All selectors are pure.
def pick(c: Bool, a: U32, b: U32) -> U32:
  Bool.pick(U32, c, a, b)

def emit(+s: U32, +e: U32, +base: U32, +pending: Bool) -> U32:
  full = U32.is_gt(U32.shrn(e, 7n), pick(pending, 246, 248))
  tag = pick(pending, 13, pick(U32.is_eq(U32.and(e, 7), 2), 12, 11))
  next = (base - 32 + pick(pending, 3, 1) : U32)
  pick(U32.is_lt(s, 32), ((base + 4) * 16 + 10 : U32),
    pick(full, (s * 16 + 2 : U32), (next * 16 + tag : U32)))

def advance(+s: U32, +e: U32, +p: U32, +k: U32, +pending: Bool) -> U32:
  +base = (U32.and(s, 4294967264) + pick(pending, 8, 0) : U32)
  +paused = U32.is_eq(p, 4)
  +wait = U32.is_zero(p)
  idle = Bool.or(paused, Bool.and(wait, U32.is_zero(U32.and(s, 16))))
  early = Bool.and(wait, U32.is_ne(U32.and(e, 64), 0))
  +ask = emit(s, e, base, pending)
  +rest = ((base + U32.and(s, 23)) * 16 : U32)
  normal = pick(U32.is_eq(k, 2), ask, pick(idle, (rest + 7 : U32), pick(early, (rest + 6 : U32), ask)))
  live = pick(pending, pick(paused, (s * 16 + 14 : U32), ask), normal)
  +cancel = U32.is_eq(k, 3)
  +accepted = U32.is_eq(k, 5)
  done = Bool.or(U32.is_eq(p, 5), Bool.or(cancel, accepted))
  endtag = pick(pending, 8, pick(accepted, 9, pick(cancel, 5, 4)))
  pick(done, ((base + 5) * 16 + endtag : U32), live)

def step(+s: U32, +e: U32) -> U32:
  +p = U32.and(s, 7)
  +k = U32.and(e, 7)
  +op = U32.is_ne(U32.and(s, 8), 0)
  +r = U32.and(U32.shrn(e, 4n), 3)
  +result = U32.is_ge(k, 4)
  need = Bool.or(U32.is_eq(p, 2), U32.is_eq(p, 3))
  bad = Bool.or(Bool.and(need, Bool.not(op)), Bool.xor(result, U32.is_ne(r, 0)))
  duplicate = U32.is_ne(U32.and(e, 8), 0)
  stale = Bool.and(result, Bool.or(Bool.not(op), U32.is_ne(r, 1)))
  good = advance(s, e, p, k, Bool.and(op, U32.is_lt(k, 5)))
  +keep = (s * 16 : U32)
  pick(bad, keep, pick(duplicate, (keep + 3 : U32), pick(stale, (keep + 1 : U32), good)))
