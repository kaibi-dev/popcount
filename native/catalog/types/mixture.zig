const model = @import("../model.zig");
const track = @import("../../core/track.zig");

pub const State = struct {
    acid: u32 = 0,
    acid_source: i64 = 0,
    pool: u32 = 0,
    next_refill: u32 = 0,
    brew: u32 = 0,
    level: u8 = 0,
    brew_source: i64 = 0,
    duration: u32 = 0,
    block: u32 = 0,

    pub fn mask(self: State) u8 {
        const strength: u8 = switch (self.level) {
            0 => 0,
            1 => 2,
            else => 4,
        };
        if (self.pool > 0 and self.acid == 0) return 6 + (strength >> 1);
        return strength + @as(u8, @intFromBool(self.acid > 0));
    }

    pub fn expire(self: *State) void {
        self.brew = 0;
        self.level = 0;
        self.brew_source = 0;
        self.duration = 0;
    }

    pub fn removeSource(self: *State, id: i64) void {
        if (self.acid_source == id) {
            self.acid = 0;
            self.acid_source = 0;
        }
        if (self.brew_source == id) self.expire();
    }

    pub fn advance(self: *State) void {
        self.block -|= 1;
        self.next_refill -|= 1;
        if (self.duration > 0) {
            self.duration -= 1;
            if (self.duration == 0) self.expire();
        }
    }

    pub fn use(self: *State) void {
        self.pool -|= 1;
        self.acid -|= 1;
        if (self.acid == 0) self.acid_source = 0;
        if (self.brew > 0) {
            self.brew -= 1;
            if (self.brew == 0) self.expire();
        }
    }

    pub fn receive(self: *State, item: Recipe, owner: i64) void {
        if (item.acid) {
            if (self.acid_source != 0 or (self.acid > 0 and item.permanent)) return;
            self.acid = @min(self.acid +| item.charges, item.cap);
            if (item.permanent) self.acid_source = owner;
        } else if (self.level < item.level and (self.level > 0 or self.block == 0)) {
            self.brew = item.charges;
            self.level = item.level;
            self.brew_source = if (item.permanent) owner else 0;
            self.duration = item.duration;
            self.block = item.block;
        }
    }
};

pub const Ally = struct {
    owner: i64,
    pos: track.Vec,
    height: f32,
    shop: u32,
    armed: bool,
    accepts_acid: bool,
    state: State = .{},
    pool: @import("placement.zig").Coating = .{},

    // MakeshiftAreaAcidicMixtureSupport.MutateTowersInArea (1068cc0).
    // Independent from an Alchemist's ammo and tag-specific damage.
    pub fn refill(self: *Ally) void {
        if (self.pool.ammo == 0) return;
        self.state.pool = if (self.state.pool == 0) self.pool.ammo else @min(self.pool.cap, self.state.pool +| self.pool.ammo);
        self.state.next_refill = self.pool.refresh;
    }

    pub fn advance(self: *Ally) void {
        self.state.advance();
        if (self.pool.refresh != 0 and self.state.next_refill == 0) self.refill();
    }
};

pub const Recipe = struct {
    acid: bool,
    permanent: bool,
    charges: u32,
    cap: u32,
    level: u8 = 0,
    duration: u32 = 0,
    block: u32 = 0,
    exclude: u64,
    damage: f32 = 0,
    pierce: f32 = 0,
    range: f32 = 0,
    rate: f32 = 0,
    modifiers: []const model.Modifier = &.{},

    pub fn eligible(self: Recipe, ally: Ally) bool {
        return ally.armed and (!self.acid or ally.accepts_acid) and self.exclude & (@as(u64, 1) << @intCast(ally.shop)) == 0;
    }
};
