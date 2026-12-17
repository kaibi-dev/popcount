//! Encounter data from the boss BloonModel and its behaviors. Only the
//! referenced models enter a catalog. Runtime layer references are resolved
//! once at ingest so per-frame code has no JSON or name resolution.
const specs = @import("../catalog/types/boss.zig");

pub const Family = specs.Family;
pub const Event = specs.Event;
pub const Spawn = specs.Spawn;
pub const Shell = specs.Shell;
pub const Storm = specs.Storm;
pub const Portal = specs.Portal;
pub const Fire = specs.Fire;
pub const Lych = specs.Lych;
pub const Grave = specs.Grave;
pub const Serpent = specs.Serpent;
pub const Behavior = specs.Behavior;
pub const Spec = specs.Spec;
