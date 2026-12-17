//! Immutable shop inventory, indexed by the native item order. Inventory
//! quantities, unlock rounds and individual purchases live in Match.
const specs = @import("../catalog/types/items.zig");

pub const Kind = specs.Kind;
pub const count = specs.count;
pub const Wind = specs.Wind;
pub const Version = specs.Version;
pub const Item = specs.Item;
pub const Worth = specs.Worth;
pub const Shop = specs.Shop;
