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

pub const Status = struct {
    const Registration = @import("../../catalog/types/status.zig").Registration;
    const std = @import("std");

    pub const Pending = struct {
        index: usize,
        registration: Registration,

        pub fn compare(_: void, left: Pending, right: Pending) std.math.Order {
            return std.math.order(left.registration.order, right.registration.order);
        }
    };

    pub const Due = std.PriorityQueue(Pending, void, Pending.compare);
};
