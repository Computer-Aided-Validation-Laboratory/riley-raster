// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------

//! Public numerical primitives and mathematical utilities.

pub const F = @import("../buildconfig.zig").F;

pub const Vec2F = @import("luca").Vec2F;
pub const Vec3F = @import("luca").Vec3F;
pub const Vec2T = @import("luca").lagomath.vectype.Vec2T;
pub const Vec3T = @import("luca").lagomath.vectype.Vec3T;
pub const Vec2Ops = struct {
    pub fn cross2(comptime T: type, vec0: Vec2T(T), vec1: Vec2T(T)) T {
        return vec0.x() * vec1.y() - vec0.y() * vec1.x();
    }

    pub fn cross3(comptime T: type, pt_a: Vec2T(T), pt_b: Vec2T(T), pt_c: Vec2T(T)) T {
        return (pt_b.x() - pt_a.x()) * (pt_c.y() - pt_a.y()) -
            (pt_b.y() - pt_a.y()) * (pt_c.x() - pt_a.x());
    }
};

pub const Vec3Ops = @import("luca").lagomath.vectype.Vec3Ops;

pub const Mat22F = @import("luca").Mat22F;
pub const Mat33F = @import("luca").Mat33F;
pub const Mat44F = @import("luca").Mat44F;
pub const MatSlice = @import("luca").lagomath.matslice.MatSlice;
pub const NDArray = @import("luca").lagomath.ndarraytype.NDArray;
pub const MappedNDArray = @import("luca").lagomath.ndarraytype.MappedNDArray;

pub const Rotation = @import("luca").rotation.Rotation;
