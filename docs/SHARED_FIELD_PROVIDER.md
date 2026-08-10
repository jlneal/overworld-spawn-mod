# Shared field provider API

Wilds owns generation, collision, rendering, and solo persistence. A companion
session mod may own transport and canonical ordering by registering one provider:

```lua
wilds.setSharedFieldProvider({
  claim = function(self, mapId, spawnId) return true end,
  targets = function(self, mapId) return {} end,          -- optional
  acceptContact = function(self, mapId, spawnId, playerId)
    return true
  end,                                                    -- optional
})
```

Passing `nil` unregisters the provider and resumes the resident solo lifecycle.
Wilds never looks up a companion mod by id.

The companion exchanges canonical state through these exports:

- `sharedFieldSnapshot(mapId)` returns the current or engine-resident neighbor
  population.
- `sharedNeighborMaps()` returns only neighbors already resident in the engine.
- `applySharedFieldSnapshot(snapshot)` normalizes, revision-checks, caches, and
  reconciles a canonical population.
- `removeSharedFieldSpawn(id)` hides a consumed stable entity.
- `grantSharedFieldContact(mapId, id)` and
  `denySharedFieldContact(mapId, id)` resolve one pending atomic claim.
- `resetSharedField(mapId)` drops a canonical epoch for a deliberate reroll.
- `clearSharedField()` unregisters shared state and returns to solo simulation.

Peaceful Town Pokémon use the parallel `sharedAmbientFieldSnapshot`,
`sharedAmbientNeighborMaps`, `applySharedAmbientFieldSnapshot`,
`resetSharedAmbientField`, and `clearSharedAmbientField` exports. Ambient rows
are capped at 16 and accept only `IDLE` or `WANDER`; replicas are frozen while
the authority continues native NPC movement. Resident-neighbor ambient rows
also render through the engine's ghost surface.

Snapshots contain at most 64 rows. Each row has a bounded stable `id`, `species`,
integer `level`, `x`, and `y`, a cardinal `facing`, a known Wilds `behavior`, a
supported `surface`, and `kind`. An authority may additionally publish
`aggro = ALERT | CHASE | CONTACT` with a bounded target id. Revisions are
monotonic per map; stale revisions are ignored and a different payload at the
same revision is rejected.

The provider decides transport, membership, authority, cadence, and refresh
policy. Those concepts are deliberately absent from Wilds.
