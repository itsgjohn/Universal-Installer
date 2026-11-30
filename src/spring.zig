// spring.zig: a damped spring for animations. Port of charmbracelet/harmonica
// v0.2.0 (MIT), itself a port of Ryan Juckett's damped springs (zlib).
//
// A spring is built for a fixed time step; update() moves a value one step
// towards its target. The installer uses it for the intro, page transitions
// and the progress bar.
const std = @import("std");

/// The time step of one frame at n frames per second. Go computes this in
/// integer nanoseconds (time.Second / n), so FPS(30) is 0.033333333, not 1/30.
pub fn fps(n: u32) f64 {
    const ns: u64 = std.time.ns_per_s / n;
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

const epsilon = std.math.floatEps(f64);

pub const Spring = struct {
    pos_pos: f64,
    pos_vel: f64,
    vel_pos: f64,
    vel_vel: f64,

    pub fn init(delta_time: f64, angular_frequency_in: f64, damping_ratio_in: f64) Spring {
        const af = @max(0.0, angular_frequency_in);
        const dr = @max(0.0, damping_ratio_in);
        if (af < epsilon) return .{ .pos_pos = 1, .pos_vel = 0, .vel_pos = 0, .vel_vel = 1 };

        if (dr > 1.0 + epsilon) {
            // Over-damped.
            const za = -af * dr;
            const zb = af * @sqrt(dr * dr - 1.0);
            const z1 = za - zb;
            const z2 = za + zb;
            const e1 = @exp(z1 * delta_time);
            const e2 = @exp(z2 * delta_time);
            const inv_two_zb = 1.0 / (2.0 * zb);
            const e1_over = e1 * inv_two_zb;
            const e2_over = e2 * inv_two_zb;
            const z1e1_over = z1 * e1_over;
            const z2e2_over = z2 * e2_over;
            return .{
                .pos_pos = e1_over * z2 - z2e2_over + e2,
                .pos_vel = -e1_over + e2_over,
                .vel_pos = (z1e1_over - z2e2_over + e2) * z2,
                .vel_vel = -z1e1_over + z2e2_over,
            };
        } else if (dr < 1.0 - epsilon) {
            // Under-damped.
            const omega_zeta = af * dr;
            const alpha = af * @sqrt(1.0 - dr * dr);
            const exp_term = @exp(-omega_zeta * delta_time);
            const cos_term = @cos(alpha * delta_time);
            const sin_term = @sin(alpha * delta_time);
            const inv_alpha = 1.0 / alpha;
            const exp_sin = exp_term * sin_term;
            const exp_cos = exp_term * cos_term;
            const exp_omega_zeta_sin_over_alpha = exp_term * omega_zeta * sin_term * inv_alpha;
            return .{
                .pos_pos = exp_cos + exp_omega_zeta_sin_over_alpha,
                .pos_vel = exp_sin * inv_alpha,
                .vel_pos = -exp_sin * alpha - omega_zeta * exp_omega_zeta_sin_over_alpha,
                .vel_vel = exp_cos - exp_omega_zeta_sin_over_alpha,
            };
        } else {
            // Critically damped.
            const exp_term = @exp(-af * delta_time);
            const time_exp = delta_time * exp_term;
            const time_exp_freq = time_exp * af;
            return .{
                .pos_pos = time_exp_freq + exp_term,
                .pos_vel = time_exp,
                .vel_pos = -af * time_exp_freq,
                .vel_vel = -time_exp_freq + exp_term,
            };
        }
    }

    pub const State = struct { pos: f64, vel: f64 };

    /// One step from (pos, vel) towards `target`.
    pub fn update(s: Spring, pos: f64, vel: f64, target: f64) State {
        const old_pos = pos - target;
        return .{
            .pos = old_pos * s.pos_pos + vel * s.pos_vel + target,
            .vel = old_pos * s.vel_pos + vel * s.vel_vel,
        };
    }
};

// Go and Zig may differ in the last bits of exp/sin/cos, so values are
// compared with a tight relative tolerance rather than bit for bit. Frames
// round these to whole cells, so 1e-12 is far below anything visible.
test "spring matches harmonica" {
    const t = std.testing;
    const data = try std.Io.Dir.cwd().readFileAlloc(t.io, "testdata/golden/spring.txt", t.allocator, .unlimited);
    defer t.allocator.free(data);
    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    var springs: usize = 0;
    while (lines.next()) |line| {
        var f = std.mem.tokenizeScalar(u8, line, ' ');
        const kind = f.next().?;
        if (std.mem.eql(u8, kind, "fps30")) {
            try t.expectEqual(try std.fmt.parseFloat(f64, f.next().?), fps(30));
            continue;
        }
        const af = try std.fmt.parseFloat(f64, f.next().?);
        const dr = try std.fmt.parseFloat(f64, f.next().?);
        const s = Spring.init(fps(30), af, dr);
        var st: Spring.State = .{ .pos = 0, .vel = 0 };
        while (f.next()) |pair| {
            const comma = std.mem.indexOfScalar(u8, pair, ',').?;
            st = s.update(st.pos, st.vel, 1.0);
            try t.expectApproxEqRel(try std.fmt.parseFloat(f64, pair[0..comma]), st.pos, 1e-12);
            const want_vel = try std.fmt.parseFloat(f64, pair[comma + 1 ..]);
            try t.expectApproxEqAbs(want_vel, st.vel, 1e-12);
        }
        springs += 1;
    }
    try t.expectEqual(@as(usize, 7), springs);
}
