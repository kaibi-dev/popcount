pub const Leak = struct {
    const Heal = @import("../../catalog/types/leak.zig").Heal;

    pub const State = struct {
        due: u32 = 0,
        left: f32 = 0,
    };

    pub const Recovery = struct {
        owner: i64,
        spec: Heal,
        state: State,
    };
};
