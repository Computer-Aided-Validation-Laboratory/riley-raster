// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------
const std = @import("std");
const buildconfig = @import("buildconfig.zig");
const F = buildconfig.F;
const tol = buildconfig.config.tol;
const newton = @import("newton.zig");
const rasterfrontend = @import("rasterfrontend.zig");
const shapefun = @import("shapefun.zig");

pub fn polish(
    comptime GeomKern: type,
    nodes: rasterfrontend.Vec3Slices(F),
    x: F,
    y: F,
    xi: F,
    eta: F,
) ?[2]F {
    @setFloatMode(.strict);
    if (comptime F != f64) return null;
    const N = GeomKern.nodes_num;
    var weights: [N]F = undefined;
    var du: [N]F = undefined;
    var dv: [N]F = undefined;
    shapefun.shapeFunc(N, xi, eta, &weights, &du, &dv);

    var residual: [2]F = @splat(0);
    var ji: [2]F = @splat(0);
    var jj: [2]F = @splat(0);
    var z: F = 0;
    var zu: F = 0;
    var zv: F = 0;
    inline for (0..N) |nn| {
        const depth = nodes.z[nn];
        const terms = [2]F{ @mulAdd(F, x, depth, -nodes.x[nn]), @mulAdd(F, y, depth, -nodes.y[nn]) };
        inline for (0..2) |axis| {
            residual[axis] = @mulAdd(F, weights[nn], terms[axis], residual[axis]);
            ji[axis] = @mulAdd(F, du[nn], terms[axis], ji[axis]);
            jj[axis] = @mulAdd(F, dv[nn], terms[axis], jj[axis]);
        }
        z = @mulAdd(F, weights[nn], depth, z);
        zu = @mulAdd(F, du[nn], depth, zu);
        zv = @mulAdd(F, dv[nn], depth, zv);
    }

    const det = @mulAdd(F, ji[0], jj[1], -(ji[1] * jj[0]));
    const col_i_sq = ji[0] * ji[0] + ji[1] * ji[1];
    const col_j_sq = jj[0] * jj[0] + jj[1] * jj[1];
    const rel_det = tol.newton.rel_det;
    if (!(det * det > rel_det * rel_det * col_i_sq * col_j_sq)) return null;

    const step_u = @mulAdd(F, residual[0], jj[1], -(residual[1] * jj[0])) / det;
    const step_v = @mulAdd(F, ji[0], residual[1], -(ji[1] * residual[0])) / det;
    if (!(@abs(@mulAdd(F, zu, step_u, zv * step_v)) > 0.5e-9)) return null;
    // Keep this a local correction on the already selected root.
    if (!(@max(@abs(step_u), @abs(step_v)) <= 1e-6)) return null;
    const trial = [2]F{ xi - step_u, eta - step_v };
    if (GeomKern.domViolation(trial[0], trial[1]) > 0) return null;

    const state = newton.evaluateSolveState(N, x, y, nodes.x, nodes.y, nodes.z, trial[0], trial[1]);
    const old_residual = @sqrt(residual[0] * residual[0] + residual[1] * residual[1]) / z;
    if (!(state.interp_w > 0 and state.norm_resid_mag <= @min(old_residual, tol.newton.norm_resid)))
        return null;
    const facing = rasterfrontend.projectedJacDetPhysical(N, nodes, trial[0], trial[1]);
    if (!(facing < -tol.culling.projected_jacobian_abs)) return null;
    return trial;
}

test "guarded Newton polish uses the depth correction" {
    if (F != f64) return error.SkipZigTest;
    const geom = @import("geometrykernels.zig").Quad4Kernel();
    var z = [4]F{ 2, 3, 3, 2 };
    var x = [4]F{ -1, 1, 1, -1 };
    var y = [4]F{ 1, 1, -1, -1 };
    const nodes: rasterfrontend.Vec3Slices(F) = .{ .x = &x, .y = &y, .z = &z };
    const result = polish(geom, nodes, 0, 0, 4e-9, 0) orelse return error.ExpectedPolish;
    try std.testing.expectApproxEqAbs(0, result[0], 1e-15);
    try std.testing.expect(polish(geom, nodes, 0, 0, 1e-12, 0) == null);
}
