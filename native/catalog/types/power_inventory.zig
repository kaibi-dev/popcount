const std = @import("std");

pub const Kind = enum(u32) {
    SuperMonkeyStorm,
    MonkeyBoost,
    Thrive,
    DartTime,
    CashDrop,
    BananaFarmer,
    Pontoon,
    RoadSpikes,
    GlueTrap,
    MoabMine,
    CamoTrap,
    PortableLake,
    TechBot,
    EnergisingTotem,
    BananaFarmerPro,
    SuperMonkeyBeacon,
    MonkeyBoostPro,
    TechBotPrime,
    PortableLakePro,

    pub fn allowed(k: Kind, mode: []const u8) bool {
        if (std.mem.eql(u8, mode, "Clicks") or std.mem.eql(u8, mode, "CHIMPS")) return false;
        // DeflationModel.Mutate (1480860) disables these standard powers.
        if (std.mem.eql(u8, mode, "Deflation")) return k != .CashDrop and k != .BananaFarmer and k != .BananaFarmerPro and k != .Thrive;
        return true;
    }
    pub fn track(k: Kind) bool {
        return switch (k) {
            .RoadSpikes, .GlueTrap, .MoabMine, .CamoTrap => true,
            else => false,
        };
    }
    pub fn tower(k: Kind) bool {
        return switch (k) {
            .BananaFarmer, .Pontoon, .PortableLake, .TechBot, .EnergisingTotem, .BananaFarmerPro, .SuperMonkeyBeacon, .MonkeyBoostPro, .TechBotPrime, .PortableLakePro => true,
            else => false,
        };
    }
    pub fn targeted(k: Kind) bool {
        return k.track() or k.tower() or k == .CashDrop;
    }
};

pub const limit = @typeInfo(Kind).@"enum".field_names.len;

pub const Spec = struct {
    kind: Kind,
    count: u32,
    price: u32,
    between: bool,
    shop: ?u32 = null,
    attack: ?u32 = null,
    duration: u32 = 0,
    delay: u32 = 0,
    amount: f32 = 0,
    rate: f32 = 1,
    speed: f32 = 1,
    radius: f32 = 0,
    salvage: f32 = 0,
    ambush: bool = false,

    pub fn validate(s: Spec, d: *const @import("../catalog.zig").Definition) !void {
        if (s.count == 0 or (s.kind.track() or s.kind == .SuperMonkeyStorm) != (s.attack != null) or s.kind.tower() != (s.shop != null)) return error.InvalidPower;
        if (s.shop) |id| {
            if (id >= d.shop.len or d.shop[id].available or !std.mem.eql(u8, d.shop[id].name, @tagName(s.kind))) return error.InvalidPower;
        }
        if (s.attack) |id| if (id >= d.setup.attacks.len) return error.InvalidPower;
        if (!(s.rate > 0 and s.speed > 0 and s.amount >= 0)) return error.InvalidPower;
        switch (s.kind) {
            .MonkeyBoost, .DartTime, .EnergisingTotem => if (s.duration == 0) return error.InvalidPower,
            .Thrive, .SuperMonkeyStorm => if (s.amount == 0) return error.InvalidPower,
            .CashDrop => if (s.amount == 0 or s.duration <= s.delay or !(s.radius > 0 and s.salvage >= 0)) return error.InvalidPower,
            else => {},
        }
    }
};

pub fn validate(d: *const @import("../catalog.zig").Definition) !void {
    if (d.powers.len > limit) return error.InvalidPower;
    var seen = std.EnumSet(Kind).init(.{});
    for (d.powers) |s| {
        if (!s.kind.allowed(d.mode)) return error.PowersDisabled;
        if (seen.contains(s.kind)) return error.DuplicatePower;
        seen.insert(s.kind);
        try s.validate(d);
    }
}

pub const Grant = struct { kind: Kind, count: u32 };
