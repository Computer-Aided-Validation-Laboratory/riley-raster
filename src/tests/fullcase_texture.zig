// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
// --------------------------------------------------------------------------------------
const meshtypes = @import("../riley/zig/meshtypes.zig");
const std = @import("std");
const luca = @import("luca");
const buildconfig = @import("../riley/zig/buildconfig.zig");
const common_full = @import("../dev_support/fullfixtures.zig");
const gk = @import("../riley/zig/geometrykernels.zig");
const mo = @import("../riley/zig/meshpipeline.zig");

const F = buildconfig.F;
const CameraInput = luca.CameraInput;
const MeshInput = luca.MeshInput;

pub const FullTexSamplingCase = struct {
    is_rgb: bool,
    dtype: enum { u8, u16, f64 },
    samp_cfg: luca.TexSampConfig,

    pub fn formatDirName(
        self: FullTexSamplingCase,
        allocator: std.mem.Allocator,
        elem: luca.MeshType,
    ) ![]const u8 {
        const elem_str = switch (elem) {
            .tri3opt => "tri3",
            else => @tagName(elem),
        };
        const colour_str = if (self.is_rgb) "rgb" else "mono";
        const dtype_str = @tagName(self.dtype);
        const sampler_str = @tagName(self.samp_cfg.sample);
        const mode_str = @tagName(self.samp_cfg.mode);

        return std.fmt.allocPrint(
            allocator,
            "scene0_{s}_tex_{s}_{s}_{s}_{s}",
            .{ elem_str, colour_str, dtype_str, sampler_str, mode_str },
        );
    }
};

pub const all_tex_samp_configs = [_]luca.TexSampConfig{
    .{ .sample = .nearest, .mode = .direct },
    .{ .sample = .linear, .mode = .direct },
    .{ .sample = .cubic_catmull_rom, .mode = .direct },
    .{ .sample = .cubic_catmull_rom, .mode = .lut },
    .{ .sample = .cubic_catmull_rom, .mode = .lut_lerp },
    .{ .sample = .cubic_mitchell_netravali, .mode = .direct },
    .{ .sample = .cubic_mitchell_netravali, .mode = .lut },
    .{ .sample = .cubic_mitchell_netravali, .mode = .lut_lerp },
    .{ .sample = .lanczos3, .mode = .direct },
    .{ .sample = .lanczos3, .mode = .lut },
    .{ .sample = .lanczos3, .mode = .lut_lerp },
    .{ .sample = .cubic_bspline, .mode = .direct },
    .{ .sample = .cubic_bspline, .mode = .lut },
    .{ .sample = .cubic_bspline, .mode = .lut_lerp },
    .{ .sample = .quintic_bspline, .mode = .direct },
    .{ .sample = .quintic_bspline, .mode = .lut },
    .{ .sample = .quintic_bspline, .mode = .lut_lerp },
    .{ .sample = .lanczos2, .mode = .direct },
    .{ .sample = .lanczos2, .mode = .lut },
    .{ .sample = .lanczos2, .mode = .lut_lerp },
};

pub fn buildTexSamplingCaseMeshes(
    allocator: std.mem.Allocator,
    mesh_type: luca.MeshType,
    prep: *const common_full.Scene0Prepared,
    textures: *const common_full.FullTextures,
    case: FullTexSamplingCase,
) ![2]MeshInput {
    if (case.is_rgb) {
        const sphere_source: luca.PipeSourceInput = switch (case.dtype) {
            .u8 => .{
                .tex_rgb_u8 = .{
                    .uvs = .{ .nodal = prep.sphere_uvs.array },
                    .tex = textures.tex_u8_rgb,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .u16 => .{
                .tex_rgb_u16 = .{
                    .uvs = .{ .nodal = prep.sphere_uvs.array },
                    .tex = textures.tex_u16_rgb,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .f64 => .{
                .tex_rgb_f = .{
                    .uvs = .{ .nodal = prep.sphere_uvs.array },
                    .tex = textures.tex_f64_rgb,
                    .samp_cfg = case.samp_cfg,
                },
            },
        };

        const cyl_source: luca.PipeSourceInput = switch (case.dtype) {
            .u8 => .{
                .tex_rgb_u8 = .{
                    .uvs = .{ .nodal = prep.cylinder_uvs.array },
                    .tex = textures.tex_u8_rgb,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .u16 => .{
                .tex_rgb_u16 = .{
                    .uvs = .{ .nodal = prep.cylinder_uvs.array },
                    .tex = textures.tex_u16_rgb,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .f64 => .{
                .tex_rgb_f = .{
                    .uvs = .{ .nodal = prep.cylinder_uvs.array },
                    .tex = textures.tex_f64_rgb,
                    .samp_cfg = case.samp_cfg,
                },
            },
        };

        const s1_stages = try allocator.alloc(luca.ShaderPipeStageInput, 1);
        s1_stages[0] = luca.shaderops.stageSource(sphere_source);
        const s2_stages = try allocator.alloc(luca.ShaderPipeStageInput, 1);
        s2_stages[0] = luca.shaderops.stageSource(cyl_source);

        return [_]MeshInput{
            .{
                .mesh_type = mesh_type,
                .coords = prep.sphere_coords,
                .connect = prep.sphere_connect,
                .disp = prep.sphere_disp,
                .shaders = .{
                    .rgb_pipe = .{
                        .stages = s1_stages,
                        .resolver = .{ .identity = luca.shaderpipe.identity_channels_3 },
                    },
                },
            },
            .{
                .mesh_type = mesh_type,
                .coords = prep.cylinder_coords,
                .connect = prep.cylinder_connect,
                .disp = prep.cylinder_disp,
                .shaders = .{
                    .rgb_pipe = .{
                        .stages = s2_stages,
                        .resolver = .{ .identity = luca.shaderpipe.identity_channels_3 },
                    },
                },
            },
        };
    } else {
        const sphere_mono: luca.ShaderMonoInput = switch (case.dtype) {
            .u8 => .{
                .tex_u8 = .{
                    .uvs = .{ .nodal = prep.sphere_uvs.array },
                    .tex = textures.tex_u8_mono,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .u16 => .{
                .tex_u16 = .{
                    .uvs = .{ .nodal = prep.sphere_uvs.array },
                    .tex = textures.tex_u16_mono,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .f64 => .{
                .tex_f = .{
                    .uvs = .{ .nodal = prep.sphere_uvs.array },
                    .tex = textures.tex_f64_mono,
                    .samp_cfg = case.samp_cfg,
                },
            },
        };

        const cyl_mono: luca.ShaderMonoInput = switch (case.dtype) {
            .u8 => .{
                .tex_u8 = .{
                    .uvs = .{ .nodal = prep.cylinder_uvs.array },
                    .tex = textures.tex_u8_mono,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .u16 => .{
                .tex_u16 = .{
                    .uvs = .{ .nodal = prep.cylinder_uvs.array },
                    .tex = textures.tex_u16_mono,
                    .samp_cfg = case.samp_cfg,
                },
            },
            .f64 => .{
                .tex_f = .{
                    .uvs = .{ .nodal = prep.cylinder_uvs.array },
                    .tex = textures.tex_f64_mono,
                    .samp_cfg = case.samp_cfg,
                },
            },
        };

        return [_]MeshInput{
            .{
                .mesh_type = mesh_type,
                .coords = prep.sphere_coords,
                .connect = prep.sphere_connect,
                .disp = prep.sphere_disp,
                .shaders = .{ .mono_direct = sphere_mono },
            },
            .{
                .mesh_type = mesh_type,
                .coords = prep.cylinder_coords,
                .connect = prep.cylinder_connect,
                .disp = prep.cylinder_disp,
                .shaders = .{ .mono_direct = cyl_mono },
            },
        };
    }
}
