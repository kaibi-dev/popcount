//! Match-local System.Random sequence and BufferedRandom lookahead.
const std = @import("std");
const limit = std.math.maxInt(i32);

pub const Stream = struct {
    table: [56]i32 = @splat(0),
    i: u8 = 0,
    j: u8 = 21,
    pending: i32 = 0,
    draws: u64 = 0,

    pub fn init(seed: i32) Stream {
        var random = Stream{};
        var prior: i32 = 161803398 - @as(i32, @intCast(@min(limit, @abs(seed))));
        random.table[55] = prior;
        var difference: i32 = 1;
        for (1..55) |step| {
            const index = (21 * step) % 55;
            random.table[index] = difference;
            difference = prior -% difference;
            if (difference < 0) difference += limit;
            prior = random.table[index];
        }
        for (0..4) |_| {
            for (1..56) |i| {
                const v = random.table[i] -% random.table[1 + (i + 30) % 55];
                random.table[i] = if (v < 0) v + limit else v;
            }
        }
        random.pending = random.sample();
        return random;
    }

    fn sample(self: *Stream) i32 {
        self.i = if (self.i == 55) 1 else self.i + 1;
        self.j = if (self.j == 55) 1 else self.j + 1;
        var v = self.table[self.i] -% self.table[self.j];
        if (v == limit) v -= 1 else if (v < 0) v += limit;
        self.table[self.i] = v;
        return v;
    }

    pub fn next(self: *Stream) u32 {
        const result = self.pending;
        self.pending = self.sample();
        self.draws += 1;
        return @intCast(result);
    }

    pub fn double(self: *Stream) f64 {
        return @as(f64, @floatFromInt(self.next())) * (1.0 / @as(f64, limit));
    }

    pub fn single(self: *Stream) f32 {
        return @floatCast(self.double());
    }

    pub fn between(self: *Stream, low: u32, high: u32) u32 {
        return low + @as(u32, @intFromFloat(self.double() * @as(f64, @floatFromInt(high - low))));
    }
};

// NinjaKiwi.Common.SeededRandom.SetSeed and NextFloat (3369d70, 3369700).
// This generator is independent of the buffered, shared simulation stream.
pub const Seeded = struct {
    value: u64,

    pub fn init(seed: i32) Seeded {
        return .{ .value = @abs(seed) };
    }
    fn draw(self: *Seeded) u32 {
        self.value = (self.value * 16807) % 2147483647;
        return @intCast(self.value);
    }
    pub fn single(self: *Seeded) f32 {
        return @as(f32, @floatFromInt(self.draw())) * (1.0 / 2147483647.0);
    }
    pub fn range(self: *Seeded, low: u32, high: u32) u32 {
        if (low == high) return low;
        return low + self.draw() % (high - low);
    }
};
