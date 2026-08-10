# Multi-follower connection proof surface

## Intent

When the player crosses a seamless outside-to-outside map connection, a
multi-Pokémon follower train remains one continuous world-space train. A door,
warp, Fly, Teleport, boot, or outside-to-inside transition keeps the existing
fresh-entry behavior.

The proof target is the installed Wilds artifact running on the target
Gen1Recomp revision. A passing helper-level unit test is supporting evidence,
not acceptance evidence.

## Trust boundary

The follower implementation may expose diagnostics, but it does not decide
whether the behavior passed. Acceptance observations come from the engine event
bus and the overworld entity state seen by a separate test harness or observer.

Every proof record binds:

- Gen1Recomp version or game artifact hash;
- Wilds manifest version and candidate source hash;
- enabled mod profile and follower count;
- source map, destination map, connection direction, and connection offset;
- event order and first post-connection update frame; and
- player/follower object identities, cells, pixels, targets, and trail cells.

## Criteria

### Static criteria

- **SC-1 — Exact installed subject:** the installed `control_engine.lua` hash
  equals the candidate source hash under test.
- **SC-2 — Observer separation:** the runtime observer contains no calls that
  mutate player, follower, trail, map, or transition state.

### Test criteria

- **TC-1 — Subscription lifecycle:** after initial installation plus the real
  `mods.loaded` and `game.ready` reassertions, exactly one active control-engine
  listener owns each relevant engine event. Reinstallation must retire the
  previous subscriptions.
- **TC-2 — Real event path:** `map.exited` followed by `map.entered` with
  `via == "connection"`, followed by the normal overworld update, preserves the
  six pre-transition follower object identities.
- **TC-3 — Translation invariant:** at the first post-connection observation,
  every follower's cell, pixel position, and in-flight target equal its
  pre-transition value plus the same coordinate delta applied to the player.
- **TC-4 — No collapse:** given six distinct follower cells before the
  connection, the first post-connection observation has six distinct follower
  cells and no follower occupies the player's cell.
- **TC-5 — Natural drain:** while the tail is on the source neighbor, every
  follower position resolves to either the current map or a connected neighbor.
  All six cells remain distinct and adjacent follower pairs remain one cell
  apart during ordinary settlement. One two-cell gap is permitted while the
  train straddles a ledge whose middle cell cannot be occupied; each follower
  must receive the landing goal and perform the same hop. The temporary neighbor
  allowance retires only after every follower is stationary and distinct in the
  destination map and every retained trail goal is destination-valid; it must
  not end with a spacing snap.
- **TC-6 — Direction and offset matrix:** TC-2 through TC-5 pass north, south,
  east, and west, including at least one non-zero connection offset.
- **TC-7 — Surface matrix:** the same invariants pass for land and a compatible
  surf-to-surf connection.
- **TC-8 — Non-connection control:** warp, Fly, Teleport, boot, reload, and
  outside-to-inside entry do not preserve the outdoor train and do not leave a
  seam handoff active.

### Review criterion

- **RC-1 — Presentation:** a captured render sequence shows no one-frame sprite
  disappearance or sorting discontinuity despite the state criteria passing.
  This remains review-only because it concerns presentation rather than the
  follower-state contract.

## Evidence layers

1. **Lifecycle integration test (required, fast):** uses an event bus with the
   engine's subscription/unsubscription semantics, runs the actual control
   engine install/reassert lifecycle, emits the actual transition sequence, and
   checks TC-1 through TC-5. It must fail against the current candidate before
   another behavioral change is made.
2. **Runtime observer (required before acceptance):** a separate diagnostic mod
   records read-only JSONL snapshots around real connection events and emits a
   mechanical PASS/FAIL for TC-2 through TC-8. Manual walking may trigger the
   scenario, but human visual judgment does not determine the result.
3. **Visual capture (supplemental):** video or frame capture covers RC-1 only.

## Observed failures and candidate fixes

The control engine is installed initially and reinstalled during both
`mods.loaded` and `game.ready`. Its restore path restores function wrappers but
does not invoke the unsubscribe closures returned by `mod.events:on`. Three
`map.entered` listeners therefore remain active. The first listener queues the
captured connection handoff; a later stale listener observes no exit snapshot
and clears the queued handoff. Helper-level tests bypassed this lifecycle and
could not observe the failure. The candidate now owns and invokes those
unsubscribe closures; TC-1 proves one live control listener after all three
installation phases.

The first live observer run then preserved all six identities and the exact
world-space translation at the seam, but its terminal snapshot contained two
followers on the same cell. The handoff retired as soon as all positions were
inside destination bounds, even though the train had not reached its trail
goals. The candidate now continues idle settlement while the seam is active and
retires it only when every trailer is stationary, distinct, and in bounds with
valid destination trail state. TC-5 includes the duplicate-cell state captured
by that live run as a regression fixture.

A later candidate prevented overlap by serializing movement; live review showed
the resulting accordion spacing and stop-time snap. The proof surface now
checks adjacent follower spacing, and the candidate treats the trainer and
already-scheduled trailers as a convoy: their origin cells are released and
their destinations reserved on one shared cadence. A direct northbound runtime
crossing was visually accepted with all six followers continuous and no
compaction.

Route 1 then exposed a separate ledge-state defect. Gen1Recomp emits a ledge
jump as two scripted one-cell moves; the old trail-head state consumed the
second phase without retaining enough state to release its landing later. An
initial candidate published the landing immediately, but runtime review showed
that follower one then jumped concurrently and landed on top of the trainer.
TC-5 now models both phases and the first post-hop step. It proves that the
takeoff is released during the jump, the landing remains reserved while the
trainer occupies it, and follower one receives that landing only when the
trainer starts the next step away. The same shift naturally propagates one hop
per follower without duplicate trail cells.

Earlier runtime review also found that duplicate landing goals let the seam
retire while trailers were still off-goal, after which ordinary catch-up
teleported one follower per trainer step. The candidate therefore requires
every trailer to reach its corresponding goal before retiring the seam and
gives trailer `pose()` the same sinusoidal visual lift contract used by the
voxel renderer.

The remaining freeze was lower in the movement scheduler: it validated the
one-cell destination before classifying a ledge hop. The intermediate ledge
cell is deliberately non-walkable, so every follower waited forever and never
reached the existing hop branch. Movement now classifies a ledge first,
validates and reserves its two-cell landing, and applies ordinary one-cell
walkability only to non-hop steps. TC-5 fixes the middle cell as blocked and
proves that the follower still starts a two-cell movement, exposes a visible
midpoint arc, lands on the requested cell, and clears hop state only on
completion.

Finally, stock ledge records declare only their normal traversal direction.
The trainer's reverse-jump mod can cross the same geometry in the opposite
direction, but follower detection previously rejected it and eventually used
ordinary teleport catch-up. Ledge recognition now accepts either the declared
direction (standing tile, blocked middle tile) or its geometric reverse
(blocked middle tile, original standing tile as landing). TC-5 proves both
recognition directions and an actual reverse two-cell follower movement across
a non-walkable middle tile.
