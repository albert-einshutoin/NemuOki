-- Unbounded operation identifiers and budgets. Phase and kind use E5 indices.
structure Snapshot where
  phase : Nat
  op : Option Nat
  timer : Bool
  budget : Nat
  deriving DecidableEq

structure Event where
  kind : Nat
  consumed : Bool
  ref : Option Nat
  early : Bool
  length : Nat

-- Tag 15 deliberately represents an unsafe retry outside v1.
inductive Request where
  | idle | observe | reconcile | retry
  deriving DecidableEq

def request (tag : Nat) : Request :=
  match tag with
  | 11 | 12 => .observe
  | 13 => .reconcile
  | 15 => .retry
  | _ => .idle

def confirms (id : Nat) (e : Event) : Bool :=
  !e.consumed && e.ref == some id && (e.kind == 5 || e.kind == 6)

def hold (s : Snapshot) (e : Event) : Snapshot × Nat :=
  if s.phase == 5 || e.kind == 3 then ({ s with phase := 5, timer := false }, 8)
  else if s.phase == 4 then (s, 14)
  else if s.budget == 0 then ({ s with phase := 4, timer := false }, 10)
  else if e.length > 246 then (s, 2)
  else ({ s with phase := 3, timer := false, budget := s.budget - 1 }, 13)

-- A length failure discards any intermediate release of the reference.
def settled (before : Snapshot) (e : Event) : Snapshot × Nat :=
  let s := { before with op := none }
  if s.phase == 5 || e.kind == 3 || e.kind == 5 then
    ({ s with phase := 5, timer := false }, if e.kind == 5 then 9 else if e.kind == 3 then 5 else 4)
  else if e.kind != 2 && (s.phase == 4 || (s.phase == 0 && !s.timer)) then (s, 7)
  else if e.kind != 2 && s.phase == 0 && e.early then (s, 6)
  else if s.budget == 0 then ({ s with phase := 4, timer := false }, 10)
  else if e.length > 248 then (before, 2)
  else ({ s with phase := 1, timer := false, budget := s.budget - 1 }, if e.kind == 2 then 12 else 11)

def step (s : Snapshot) (e : Event) : Snapshot × Nat :=
  let result := e.kind >= 4
  if ((s.phase == 2 || s.phase == 3) && s.op.isNone) || (decide result != e.ref.isSome) then (s, 0)
  else if e.consumed then (s, 3)
  else if decide result && e.ref != s.op then (s, 1)
  else match s.op with
    | none => settled s e
    | some id => if confirms id e then settled s e else hold s e

def SafeAt (id : Nat) (out : Snapshot × Nat) : Prop :=
  out.1.op = some id ∧ request out.2 ≠ .retry ∧
  (request out.2 = .idle ∨ request out.2 = .reconcile)

theorem unresolved_step (s : Snapshot) (e : Event) (id : Nat)
    (h : s.op = some id) (hn : confirms id e = false) : SafeAt id (step s e) := by
  have idle : Request.idle ≠ .retry := by decide
  have recon : Request.reconcile ≠ .retry := by decide
  unfold step
  dsimp only
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  rw [h]
  change SafeAt id (if confirms id e then settled s e else hold s e)
  rw [hn]
  change SafeAt id (hold s e)
  unfold hold
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  split
  · exact ⟨h, idle, Or.inl rfl⟩
  · exact ⟨h, recon, Or.inr rfl⟩

-- Check every intermediate response, including failures. Stop at the first evidence.
def safeUntil (run : Snapshot → Event → Snapshot × Nat) (id : Nat) (s : Snapshot) :
    List Event → Prop
  | [] => s.op = some id
  | e :: rest => if confirms id e then True else
      SafeAt id (run s e) ∧ safeUntil run id (run s e).1 rest

theorem unresolved_history (id : Nat) (events : List Event) (s : Snapshot)
    (h : s.op = some id) : safeUntil step id s events := by
  induction events generalizing s with
  | nil => exact h
  | cons e rest ih =>
    change if confirms id e then True else
      SafeAt id (step s e) ∧ safeUntil step id (step s e).1 rest
    cases he : confirms id e with
    | true => exact True.intro
    | false =>
      have hs := unresolved_step s e id h he
      exact And.intro hs (ih (step s e).1 hs.1)

theorem duplicate_keeps_state (s : Snapshot) (e : Event) (h : e.consumed = true) :
    (step s e).1 = s ∧ request (step s e).2 = .idle := by
  unfold step
  dsimp only
  split
  · exact ⟨rfl, rfl⟩
  exact ⟨rfl, rfl⟩

def cost (out : Snapshot × Nat) : Nat :=
  match request out.2 with
  | .observe | .reconcile => 1
  | _ => 0

def Balanced (s : Snapshot) (out : Snapshot × Nat) : Prop :=
  out.1.budget + cost out = s.budget

private theorem hold_cost (s : Snapshot) (e : Event) : Balanced s (hold s e) := by
  unfold hold
  split
  · rfl
  split
  · rfl
  split
  · rfl
  next hn =>
    split
    · rfl
    have nz : s.budget ≠ 0 := fun h => hn (by rw [h]; rfl)
    exact Nat.sub_add_cancel (Nat.pos_of_ne_zero nz)

private theorem settled_cost (s : Snapshot) (e : Event) : Balanced s (settled s e) := by
  unfold settled
  dsimp only
  split
  · split
    · rfl
    split <;> rfl
  split
  · rfl
  split
  · rfl
  split
  · rfl
  next hn =>
    split
    · rfl
    have nz : s.budget ≠ 0 := fun h => hn (by rw [h]; rfl)
    split <;> exact Nat.sub_add_cancel (Nat.pos_of_ne_zero nz)

theorem one_charge_per_request (s : Snapshot) (e : Event) : Balanced s (step s e) := by
  unfold step
  dsimp only
  split
  · rfl
  split
  · rfl
  split
  · rfl
  split
  · exact settled_cost s e
  split
  · exact settled_cost s e
  · exact hold_cost s e

-- Negative control: retrying on a timeout is observably different, even with the same state.
def broken (s : Snapshot) (e : Event) : Snapshot × Nat :=
  if e.kind == 4 then (s, 15) else step s e

theorem reject_retry : ¬ safeUntil broken 7 ⟨2, some 7, false, 1⟩
    [⟨4, false, some 7, false, 1⟩] := by
  intro hs
  have bad : SafeAt 7 (⟨2, some 7, false, 1⟩, 15) ∧ some 7 = some 7 := hs
  exact bad.1.2.1 rfl

def dropOnCancel (s : Snapshot) (e : Event) : Snapshot × Nat :=
  if e.kind == 3 then ({ s with phase := 5, op := none }, 5) else step s e

theorem reject_loss : ¬ safeUntil dropOnCancel 7 ⟨2, some 7, false, 1⟩
    [⟨4, false, some 7, false, 1⟩, ⟨3, false, none, false, 1⟩] := by
  intro hs
  have bad : SafeAt 7 (⟨3, some 7, false, 0⟩, 13) ∧
      SafeAt 7 (⟨5, none, false, 0⟩, 5) ∧ (none : Option Nat) = some 7 := hs
  cases bad.2.1.1

#print axioms unresolved_step
#print axioms unresolved_history
#print axioms duplicate_keeps_state
#print axioms one_charge_per_request
#print axioms reject_retry
#print axioms reject_loss

-- Replay preserves every decision tag, including idle and rejected events.
def play (s : Snapshot) : List Event → Snapshot × List Nat
  | [] => (s, [])
  | e :: es =>
      let out := step s e
      let rest := play out.1 es
      (rest.1, out.2 :: rest.2)

theorem replay_from_checkpoint (s : Snapshot) (xs ys : List Event) :
    play s (xs ++ ys) =
      ((play (play s xs).1 ys).1, (play s xs).2 ++ (play (play s xs).1 ys).2) := by
  induction xs generalizing s with
  | nil => rfl
  | cons e xs ih => simp only [List.cons_append, play, ih (step s e).1]

def charges (tags : List Nat) : Nat :=
  (tags.filter fun t => request t == .observe || request t == .reconcile).length

theorem history_budget (s : Snapshot) (es : List Event) :
    (play s es).1.budget + charges (play s es).2 = s.budget := by
  induction es generalizing s with
  | nil => exact Nat.add_zero _
  | cons e es ih =>
    have h := one_charge_per_request s e
    unfold Balanced cost at h
    specialize ih (step s e).1
    unfold charges at ih ⊢
    simp only [play, List.filter_cons]
    cases hr : request (step s e).2 <;> simp [hr] at h ⊢ <;> omega

-- A late result can clear an operation reference without reopening a closed task.
theorem terminal_absorbs (s : Snapshot) (e : Event) (closed : s.phase = 5) :
    (step s e).1.phase = 5 ∧ request (step s e).2 = .idle := by
  unfold step
  dsimp only
  split
  · exact ⟨closed, rfl⟩
  split
  · exact ⟨closed, rfl⟩
  split
  · exact ⟨closed, rfl⟩
  have done : (settled s e).1.phase = 5 ∧ request (settled s e).2 = .idle := by
    simp [settled, closed]
    split
    · rfl
    split <;> rfl
  split
  · exact done
  split
  · exact done
  simp [hold, closed, request]

#print axioms replay_from_checkpoint
#print axioms history_budget
#print axioms terminal_absorbs

-- The executable comparison uses only the locally generated, normalized traces.
def code (s : Snapshot) : Nat :=
  s.phase + 8 * s.op.isSome.toNat + 16 * s.timer.toNat + 32 * s.budget

def unpack (prior : Option Nat) (x : Nat) : Snapshot :=
  ⟨x % 8, if x / 8 % 2 == 1 then prior else none, x / 16 % 2 == 1, x / 32⟩

def restore (prior : Option Nat) (word : Nat) : Snapshot × Nat :=
  (unpack prior (word / 16), word % 16)

-- A presence bit can only retain or clear the reference supplied by the caller.
theorem restore_result (prior : Option Nat) (s : Snapshot) (tag : Nat)
    (phase : s.phase < 6) (valid : tag < 15) (ref : s.op = none ∨ s.op = prior) :
    restore prior (code s * 16 + tag) = (s, tag) := by
  have opBit : s.op.isSome.toNat ≤ 1 := by cases s.op <;> simp [Bool.toNat]
  have timerBit : s.timer.toNat ≤ 1 := by cases s.timer <;> decide
  have lo : (code s * 16 + tag) % 16 = tag := by omega
  have hi : (code s * 16 + tag) / 16 = code s := by omega
  have p : code s % 8 = s.phase := by unfold code; omega
  have o : code s / 8 % 2 = s.op.isSome.toNat := by unfold code; omega
  have t : code s / 16 % 2 = s.timer.toNat := by unfold code; omega
  have b : code s / 32 = s.budget := by unfold code; omega
  unfold restore unpack
  rw [lo, hi, p, o, t, b]
  rcases s with ⟨_, op, timer, _⟩
  cases op <;> cases timer <;> simp_all [Bool.toNat]

#print axioms restore_result

def checkTrace (words : List Nat) : IO Nat := do
  let x :: rest := words | throw (IO.userError "empty trace")
  let mut s := unpack (some 1) x
  if x % 8 >= 6 || s.budget > 100000 || rest.isEmpty || rest.length % 2 != 0 then
    throw (IO.userError "invalid trace")
  let a := rest.toArray
  for j in [:a.size / 2] do
    let y := a[2*j]!
    let r := y / 16 % 4
    if y % 8 == 7 || r == 3 || y / 128 == 0 || y / 128 > 256 then
      throw (IO.userError "invalid event")
    let e : Event := ⟨y % 8, y / 8 % 2 == 1, if r == 0 then none else some r,
      y / 64 % 2 == 1, y / 128⟩
    let (next, tag) := step s e
    let expected := a[2*j+1]!
    if code next * 16 + tag != expected || restore s.op expected != (next, tag) then
      throw (IO.userError s!"mismatch {x} {j} {y}")
    s := next
  return a.size / 2

def main : IO Unit := do
  let stdin ← IO.getStdin
  let mut count := 0
  let mut traces := 0
  repeat
    let line ← stdin.getLine
    if line.isEmpty then break
    let words ← ((line.trimAscii.toString.splitOn " ").drop 1).mapM fun w =>
      match w.toNat? with
      | some n => pure n
      | none => throw (IO.userError "bad word")
    count := count + (← checkTrace words)
    traces := traces + 1
  if traces != 8255 || count != 10175 then throw (IO.userError "wrong corpus")
  IO.println s!"matched {traces} traces, {count} steps"
