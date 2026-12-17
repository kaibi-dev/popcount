pub const Spec = struct {
    primary_rate: f32 = 1,
    primary_discount: f32 = 0,
    paragon_rate: f32 = 1,
    unique_bonus: f32 = 0,
    unique_cap: u32 = 0,
    bird: ?Bird = null,
    mortar_rate: f32 = 0,
    mortar_pierce: f32 = 0,
    ninja_tier: u32 = 0,
    ninja_count: u32 = 0,
    coral: [6]f32 = @splat(0),
    splash: f32 = 0,
    splash_limit: u32 = 0,
    splash_tier: u32 = 0,
    ocean_discount: f32 = 0,
    ocean_freeze: f32 = 0,
    ocean_limit: u32 = 0,
    raptor_rate: f32 = 0,
    raptor_max: u32 = 0,

    pub const Bird = struct {
        tower: []const u8,
        path: u32,
        tier: u32,
        discount: f32,
        charges: u32,
    };
};
