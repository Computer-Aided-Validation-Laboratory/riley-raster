// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------

//! Public numerical primitives and mathematical utilities.

const luca = @import("luca");
const lm = @import("luca").lagomath;

pub const F = @import("../buildconfig.zig").F;

pub const Vec2F = luca.Vec2F;
pub const Vec3F = luca.Vec3F;
pub const Vec2T = lm.Vec2T;
pub const Vec3T = lm.Vec3T;
pub const Vec2Ops = struct {
    pub fn cross2(comptime T: type, vec0: Vec2T(T), vec1: Vec2T(T)) T {
        return vec0.x() * vec1.y() - vec0.y() * vec1.x();
    }

    pub fn cross3(comptime T: type, pt_a: Vec2T(T), pt_b: Vec2T(T), pt_c: Vec2T(T)) T {
        return (pt_b.x() - pt_a.x()) * (pt_c.y() - pt_a.y()) -
            (pt_b.y() - pt_a.y()) * (pt_c.x() - pt_a.x());
    }
};

pub const Vec3Ops = lm.Vec3Ops;

pub const Mat22F = luca.Mat22F;
pub const Mat33F = luca.Mat33F;
pub const Mat44F = luca.Mat44F;
pub const MatSlice = lm.MatSlice;
pub const NDArray = lm.NDArray;
pub const MappedNDArray = lm.MappedNDArray;

pub const Rotation = luca.Rotation;
