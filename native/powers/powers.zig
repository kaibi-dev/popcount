//! Catalog definitions for AbilityModel and its behavior list. Effects are
//! tagged so unsupported behaviors can remain explicit in a compiled catalog.
const specs = @import("../catalog/types/powers.zig");

pub const Spec = specs.Spec;
pub const Captured = specs.Captured;
pub const Weapon = specs.Weapon;
pub const Attack = specs.Attack;
pub const Club = specs.Club;
pub const Turbo = specs.Turbo;
pub const Bounty = specs.Bounty;
pub const Morph = specs.Morph;
pub const Overclock = specs.Overclock;
pub const Effect = specs.Effect;
