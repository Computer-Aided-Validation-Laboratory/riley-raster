// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------

//! Public render entry points and scene types forwarded by `@import("riley")`.

const shaderfunc = @import("luca").shaderfunc;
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

pub const MeshInput = @import("../meshtypes.zig").MeshInput;
pub const MeshType = @import("../geometrykernels.zig").MeshType;
pub const NormalType = @import("luca").normals.NormalType;
pub const Coords = @import("../meshtypes.zig").Coords;
pub const Connect = @import("../meshtypes.zig").Connect;
pub const Field = @import("luca").fieldtypes.Field;

// --------------------------------------------------------------------------------------
// Camera Types
// --------------------------------------------------------------------------------------

pub const CameraInput = @import("luca").cameratypes.CameraInput;
pub const StereoPairInput = @import("luca").cameratypes.StereoPairInput;
pub const CameraCoordSys = @import("luca").cameratypes.CameraCoordSys;
pub const SubPixelCenterMap = @import("luca").cameratypes.SubPixelCenterMap;
pub const FOVScaling = @import("luca").cameratypes.FOVScaling;
pub const FrameFitMode = @import("luca").cameratypes.FrameFitMode;
pub const OrbitCam = @import("luca").cameratypes.OrbitCam;
pub const StereoPairPosRot = @import("luca").cameratypes.StereoPairPosRot;
pub const CameraPlaneMetrics = @import("luca").cameratypes.CameraPlaneMetrics;

// --------------------------------------------------------------------------------------
// Camera Models
// --------------------------------------------------------------------------------------

pub const BrownConParams = @import("luca").cameramodels.BrownConParams;
pub const BrownConExtParams = @import("luca").cameramodels.BrownConExtParams;
pub const BrownConPoly = @import("luca").cameramodels.BrownConPoly;
pub const BrownConExtPolyParams = @import("luca").cameramodels.BrownConExtPolyParams;
pub const PolyMap = @import("luca").cameramodels.PolyMap;
pub const PolyMode = @import("luca").cameramodels.PolyMode;
pub const DistortParams = @import("luca").cameramodels.DistortParams;
pub const PointSpreadFunc = @import("luca").cameramodels.PointSpreadFunc;
pub const SeparablePSF = @import("luca").cameramodels.SeparablePSF;
pub const PixelBoxPSF = @import("luca").cameramodels.PixelBoxPSF;
pub const GaussianPSF = @import("luca").cameramodels.GaussianPSF;
pub const AnisotropicGaussianPSF = @import("luca").cameramodels.AnisotropicGaussianPSF;

// --------------------------------------------------------------------------------------
// Shader Types
// --------------------------------------------------------------------------------------

pub const MeshShaderSetInput = @import("luca").shadertypes.MeshShaderSetInput;
pub const ShaderMonoInput = @import("luca").shadertypes.ShaderMonoInput;
pub const SpeckleInput = @import("luca").shadertypes.SpeckleInput;
pub const SpeckleParams = @import("luca").speckleparams.SpeckleParams;
pub const Disk2DParams = @import("luca").speckleparams.Disk2DParams;
pub const Gaussian2DParams = @import("luca").speckleparams.Gaussian2DParams;
pub const Perlin2DParams = @import("luca").speckleparams.Perlin2DParams;
pub const ShaderPipeInput = @import("luca").shadertypes.ShaderPipeInput;
pub const ShaderPipeStageInput = @import("luca").shadertypes.ShaderPipeStageInput;
pub const PipeSourceInput = @import("luca").shadertypes.PipeSourceInput;
pub const NodalInput = @import("luca").shadertypes.NodalInput;
pub const FuncInput = @import("luca").shadertypes.FuncInput;
pub const FuncMultiInput = @import("luca").shadertypes.FuncMultiInput;
pub const TexInput = @import("luca").shadertypes.TexInput;
pub const RenderFormat = @import("luca").shadertypes.RenderFormat;
pub const ScaleOver = @import("luca").shadertypes.ScaleOver;
pub const FuncShaderBuiltin = shaderfunc.FuncShaderBuiltin;
pub const FuncShaderParams = shaderfunc.FuncShaderParams;

// --------------------------------------------------------------------------------------
// Shader Pipe
// --------------------------------------------------------------------------------------

pub const RegisterKind = @import("luca").shaderpipe.RegisterKind;
pub const Register = @import("luca").shaderpipe.Register;
pub const ResolverOp = @import("luca").shaderpipe.ResolverOp;
pub const SpectralBandResponse = @import("luca").shaderpipe.SpectralBandResponse;
pub const ResolverInput = @import("luca").shaderpipe.ResolverInput;

// --------------------------------------------------------------------------------------
// Texture Types
// --------------------------------------------------------------------------------------

pub const TexSamp = @import("luca").texturetypes.TexSamp;
pub const TexSampMode = @import("luca").texturetypes.TexSampMode;
pub const TexSampConfig = @import("luca").texturetypes.TexSampConfig;
pub const TexDataFix = @import("luca").texturetypes.TexDataFix;
pub const TexDataDyn = @import("luca").texturetypes.TexDataDyn;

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
pub const ScaleStrategy = @import("luca").imageops.ScaleStrategy;
pub const FuncCoordMode = shaderfunc.FuncCoordMode;
pub const FuncChannel = @import("luca").shadertypes.FuncChannel;
pub const LookupTable = @import("luca").shaderpipe.LookupTable;
pub const SingleRootHullMode = @import("../rasterconfig.zig").SingleRootHullMode;
pub const SingleRootHullConfig = @import("../rasterconfig.zig").SingleRootHullConfig;
pub const AdaptiveHullFallback = @import("../rasterconfig.zig").AdaptiveHullFallback;
pub const EdgeFunMode = @import("../rasterconfig.zig").EdgeFunMode;
pub const NewtonSeedMode = @import("../rasterconfig.zig").NewtonSeedMode;
pub const NewtonSeedReuse = @import("../rasterconfig.zig").NewtonSeedReuse;

pub const max_channels = @import("../buildconfig.zig").config.max_image_channels;
pub const max_registers = @import("../buildconfig.zig").config.shaderpipe.max_registers;
