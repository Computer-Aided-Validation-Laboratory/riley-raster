// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------

//! Public render entry points and scene types forwarded by `@import("riley")`.

const luca = @import("luca");

pub const dataio = @import("dataio.zig");
pub const maths = @import("maths.zig");
pub const ops = @import("ops.zig");

// --------------------------------------------------------------------------------------
// Rendering
// --------------------------------------------------------------------------------------

pub const raster = @import("../riley.zig").raster;
pub const rasterInto = @import("../riley.zig").rasterInto;
pub const calcAllFramesImageDims = @import("../riley.zig").calcAllFramesImageDims;

// --------------------------------------------------------------------------------------
// Mesh Types
// --------------------------------------------------------------------------------------

pub const MeshInput = luca.MeshInput;
pub const MeshType = luca.MeshType;
pub const NormalType = luca.NormalType;
pub const Coords = luca.Coords;
pub const Connect = luca.Connect;
pub const Field = luca.Field;

// --------------------------------------------------------------------------------------
// Camera Types
// --------------------------------------------------------------------------------------

pub const CameraInput = luca.CameraInput;
pub const StereoPairInput = luca.StereoPairInput;
pub const CameraCoordSys = luca.CameraCoordSys;
pub const SubPixelCenterMap = luca.SubPixelCenterMap;
pub const FOVScaling = luca.FOVScaling;
pub const FrameFitMode = luca.FrameFitMode;
pub const OrbitCam = luca.OrbitCam;
pub const StereoPairPosRot = luca.StereoPairPosRot;
pub const CameraPlaneMetrics = luca.CameraPlaneMetrics;

// --------------------------------------------------------------------------------------
// Camera Models
// --------------------------------------------------------------------------------------

pub const BrownConParams = luca.BrownConParams;
pub const BrownConExtParams = luca.BrownConExtParams;
pub const BrownConPoly = luca.BrownConPoly;
pub const BrownConExtPolyParams = luca.BrownConExtPolyParams;
pub const PolyMap = luca.PolyMap;
pub const PolyMode = luca.PolyMode;
pub const DistortParams = luca.DistortParams;
pub const PointSpreadFunc = luca.PointSpreadFunc;
pub const SeparablePSF = luca.SeparablePSF;
pub const PixelBoxPSF = luca.PixelBoxPSF;
pub const GaussianPSF = luca.GaussianPSF;
pub const AnisotropicGaussianPSF = luca.AnisotropicGaussianPSF;

// --------------------------------------------------------------------------------------
// Shader Types
// --------------------------------------------------------------------------------------

pub const MeshShaderSetInput = luca.MeshShaderSetInput;
pub const ShaderMonoInput = luca.ShaderMonoInput;
pub const SpeckleInput = luca.SpeckleInput;
pub const SpeckleParams = luca.SpeckleParams;
pub const Disk2DParams = luca.Disk2DParams;
pub const Gaussian2DParams = luca.Gaussian2DParams;
pub const Perlin2DParams = luca.Perlin2DParams;
pub const ShaderPipeInput = luca.ShaderPipeInput;
pub const ShaderPipeStageInput = luca.ShaderPipeStageInput;
pub const PipeSourceInput = luca.PipeSourceInput;
pub const NodalInput = luca.NodalInput;
pub const ElemInput = luca.ElemInput;
pub const FuncInput = luca.FuncInput;
pub const FuncMultiInput = luca.FuncMultiInput;
pub const TexInput = luca.TexInput;
pub const RenderFormat = luca.RenderFormat;
pub const ScaleOver = luca.ScaleOver;
pub const FuncShaderBuiltin = luca.FuncShaderBuiltin;
pub const FuncShaderParams = luca.FuncShaderParams;

// --------------------------------------------------------------------------------------
// Shader Pipe
// --------------------------------------------------------------------------------------

pub const RegisterKind = luca.RegisterKind;
pub const Register = luca.Register;
pub const ResolverOp = luca.ResolverOp;
pub const SpectralBandResponse = luca.SpectralBandResponse;
pub const ResolverInput = luca.ResolverInput;

// --------------------------------------------------------------------------------------
// Texture Types
// --------------------------------------------------------------------------------------

pub const TexSamp = luca.TexSamp;
pub const TexSampMode = luca.TexSampMode;
pub const TexSampConfig = luca.TexSampConfig;
pub const TexDataFix = luca.TexDataFix;
pub const TexDataDyn = luca.TexDataDyn;

// --------------------------------------------------------------------------------------
// Configuration
// --------------------------------------------------------------------------------------

pub const RasterConfig = @import("../rasterconfig.zig").RasterConfig;
pub const ParallelConfig = @import("../rasterconfig.zig").ParallelConfig;
pub const OutputConfig = @import("../rasterconfig.zig").OutputConfig;
pub const AdvancedConfig = @import("../rasterconfig.zig").AdvancedConfig;
pub const AdvancedThreading = @import("../rasterconfig.zig").AdvancedThreading;
pub const RasterTuning = @import("../rasterconfig.zig").RasterTuning;
pub const DistortionTuning = @import("../rasterconfig.zig").DistortionTuning;
pub const SolverTuning = @import("../rasterconfig.zig").SolverTuning;
pub const SolverTuningOneRoot = @import("../rasterconfig.zig").SolverTuningOneRoot;
pub const SolverTuningMultiroot = @import("../rasterconfig.zig").SolverTuningMultiroot;
pub const SolverMode = @import("../rasterconfig.zig").SolverMode;
pub const MultirootPatchCertificate = @import("../rasterconfig.zig").MultirootPatchCertificate;
pub const BufferMode = @import("../rasterconfig.zig").BufferMode;
pub const SaveStrategy = @import("../rasterconfig.zig").SaveStrategy;
pub const RenderMode = @import("../rasterconfig.zig").RenderMode;
pub const ReportMode = @import("../rasterconfig.zig").ReportMode;
pub const ValidateInput = @import("../rasterconfig.zig").ValidateInput;

// Input types used by scene builders and language adapters.
pub const ScaleStrategy = luca.ScaleStrategy;
pub const FuncCoordMode = luca.FuncCoordMode;
pub const FuncChannel = luca.FuncChannel;
pub const LookupTable = luca.LookupTable;
pub const SingleRootHullMode = @import("../rasterconfig.zig").SingleRootHullMode;
pub const SingleRootHullConfig = @import("../rasterconfig.zig").SingleRootHullConfig;
pub const AdaptiveHullFallback = @import("../rasterconfig.zig").AdaptiveHullFallback;
pub const EdgeFunMode = @import("../rasterconfig.zig").EdgeFunMode;
pub const NewtonSeedMode = @import("../rasterconfig.zig").NewtonSeedMode;
pub const NewtonSeedReuse = @import("../rasterconfig.zig").NewtonSeedReuse;

pub const max_channels = @import("../buildconfig.zig").config.max_image_channels;
pub const max_registers = @import("../buildconfig.zig").config.shaderpipe.max_registers;
