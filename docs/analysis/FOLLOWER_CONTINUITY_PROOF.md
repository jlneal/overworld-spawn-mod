# Follower continuity proof surface

The convoy is persistent state, not a formation to regenerate whenever the
overworld changes.  These invariants cover the discontinuities reported in
door transitions, battles, PC changes, and narrow corridors.

## Invariants

1. **Door entry and exit**
   - A fresh non-connection map entry places the convoy in a hidden queue at
     the trainer's arrival cell.
   - A follower becomes visible only when its trail slot leaves that cell.
   - Followers therefore emerge one at a time; no visible stack or formation
     may be seeded through the wall behind the trainer.

2. **Battle continuity**
   - Hiding and restoring the overworld cast must not change follower object
     identity, cell, target, or trail goal.
   - If battle results change eligibility (for example, a fainted lead), only
     the removed member changes. Surviving followers keep their objects and
     positions.

3. **Party/PC reconciliation**
   - Desired followers are matched by Pokemon object identity, not species.
   - Depositing a member removes only that follower.
   - Withdrawing a member preserves every survivor and queues only the new
     follower at the trainer until a trail slot opens.

4. **Bounded corridor progress**
   - If a legal route to a trail goal exists, a stationary follower either
     starts a legal step or is waiting for a reserved convoy cell.
   - A blocked reducing axis must not prevent trying the other axis or a
     bounded local path.
   - Followers never overlap a visible convoy member or teleport merely
     because a two-wide corridor bends.

5. **Existing connection and ledge behavior**
   - Outdoor connection handoffs preserve the translated train.
   - Forward and reverse ledge hops retain their one-follower-per-step cadence.

## Executable surface

- `tests/follower_continuity_unit_test.lua`
- `tests/follower_connection_handoff_unit_test.lua`
- `tests/follower_control_update_unit_test.lua`
- `tests/follower_core_unit_test.lua`

