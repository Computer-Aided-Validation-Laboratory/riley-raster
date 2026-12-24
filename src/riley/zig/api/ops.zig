// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------

//! Public scene/camera operations and shader-input construction helpers.

// --------------------------------------------------------------------------------------
// Scene Operations
// --------------------------------------------------------------------------------------

pub const AxisAnchor = @import("luca").sceneops.AxisAnchor;
pub const Bounds3D = @import("luca").sceneops.Bounds3D;
pub const MeshGroupSpan = @import("luca").sceneops.MeshGroupSpan;
pub const MeshGroup = @import("luca").sceneops.MeshGroup;
pub const GridSpec = @import("luca").sceneops.GridSpec;
pub const OverlapDirection = @import("luca").sceneops.OverlapDirection;
pub const BoundsOverlapSpec = @import("luca").sceneops.BoundsOverlapSpec;
pub const RadialAxis = @import("luca").sceneops.RadialAxis;
pub const RadialSpec = @import("luca").sceneops.RadialSpec;
pub const selectFirstLastFrameIndices = @import("luca").sceneops.selectFirstLastFrameIndices;
pub const selectEvenlySpacedFrameIndices = @import("luca").sceneops.selectEvenlySpacedFrameIndices;
pub const selectFieldFrames = @import("luca").sceneops.selectFieldFrames;
pub const meshGroupSpan = @import("luca").sceneops.meshGroupSpan;
pub const meshGroupSingle = @import("luca").sceneops.meshGroupSingle;
pub const meshGroupLen = @import("luca").sceneops.meshGroupLen;
pub const duplicateCoords = @import("luca").sceneops.duplicateCoords;
pub const duplicateMeshInstance = @import("luca").sceneops.duplicateMeshInstance;
pub const duplicateMeshInstances = @import("luca").sceneops.duplicateMeshInstances;
pub const duplicateMeshGroup = @import("luca").sceneops.duplicateMeshGroup;
pub const appendMeshGroupDuplicate = @import("luca").sceneops.appendMeshGroupDuplicate;
pub const boundsForCoords = @import("luca").sceneops.boundsForCoords;
pub const boundsForMeshes = @import("luca").sceneops.boundsForMeshes;
pub const boundsForMeshGroup = @import("luca").sceneops.boundsForMeshGroup;
pub const meanCenter = @import("luca").sceneops.meanCenter;
pub const boundsCenter = @import("luca").sceneops.boundsCenter;
pub const boundsCenterOverMeshes = @import("luca").sceneops.boundsCenterOverMeshes;
pub const extentInRotatedFrame = @import("luca").sceneops.extentInRotatedFrame;
pub const extentInRotatedFrameOverMeshes = @import("luca").sceneops.extentInRotatedFrameOverMeshes;
pub const transformCoords = @import("luca").sceneops.transformCoords;
pub const moveMesh = @import("luca").sceneops.moveMesh;
pub const moveMeshGroup = @import("luca").sceneops.moveMeshGroup;
pub const translateCoords = @import("luca").sceneops.translateCoords;
pub const translateMesh = @import("luca").sceneops.translateMesh;
pub const translateMeshes = @import("luca").sceneops.translateMeshes;
pub const translateMeshGroup = @import("luca").sceneops.translateMeshGroup;
pub const centerCoordsAt = @import("luca").sceneops.centerCoordsAt;
pub const centerMeshAt = @import("luca").sceneops.centerMeshAt;
pub const centerMeshGroupAt = @import("luca").sceneops.centerMeshGroupAt;
pub const positionCoordsRelative = @import("luca").sceneops.positionCoordsRelative;
pub const positionMeshRelative = @import("luca").sceneops.positionMeshRelative;
pub const alignMeshGroupToMeshGroup = @import("luca").sceneops.alignMeshGroupToMeshGroup;
pub const overlapMeshGroupBounds = @import("luca").sceneops.overlapMeshGroupBounds;
pub const arrangeMeshesGrid = @import("luca").sceneops.arrangeMeshesGrid;
pub const arrangeMeshGroupsGrid = @import("luca").sceneops.arrangeMeshGroupsGrid;
pub const arrangeMeshesLine = @import("luca").sceneops.arrangeMeshesLine;
pub const arrangeMeshGroupsLine = @import("luca").sceneops.arrangeMeshGroupsLine;
pub const arrangeMeshesRadial = @import("luca").sceneops.arrangeMeshesRadial;
pub const arrangeMeshGroupsRadial = @import("luca").sceneops.arrangeMeshGroupsRadial;

// --------------------------------------------------------------------------------------
// Camera Framing Operations
// --------------------------------------------------------------------------------------

pub const toOpenGLInput = @import("luca").cameraframeops.toOpenGLInput;
pub const calcPlaneMetrics = @import("luca").cameraframeops.calcPlaneMetrics;
pub const coverageToFovScale = @import("luca").cameraframeops.coverageToFovScale;
pub const fovScaleToCoverage = @import("luca").cameraframeops.fovScaleToCoverage;
pub const fovFromCamRot = @import("luca").cameraframeops.fovFromCamRot;
pub const fovFromCamRotOverMeshes = @import("luca").cameraframeops.fovFromCamRotOverMeshes;
pub const calcSensorSize = @import("luca").cameraframeops.calcSensorSize;
pub const imageDistFromFov = @import("luca").cameraframeops.imageDistFromFov;
pub const calcFOVScaling = @import("luca").cameraframeops.calcFOVScaling;
pub const calcCamPos = @import("luca").cameraframeops.calcCamPos;
pub const lookAtPoint = @import("luca").cameraframeops.lookAtPoint;
pub const imageDistFrameCoords = @import("luca").cameraframeops.imageDistFrameCoords;
pub const imageDistFrameCoordsTarg = @import("luca").cameraframeops.imageDistFrameCoordsTarg;
pub const imageDistFrameMeshes = @import("luca").cameraframeops.imageDistFrameMeshes;
pub const imageDistFrameMeshesTarg = @import("luca").cameraframeops.imageDistFrameMeshesTarg;
pub const posFrameCoords = @import("luca").cameraframeops.posFrameCoords;
pub const posFrameCoordsTarg = @import("luca").cameraframeops.posFrameCoordsTarg;
pub const posFrameMesh = @import("luca").cameraframeops.posFrameMesh;
pub const posFrameMeshes = @import("luca").cameraframeops.posFrameMeshes;
pub const posFrameMeshesTarg = @import("luca").cameraframeops.posFrameMeshesTarg;
pub const posOrbitCam = @import("luca").cameraframeops.posOrbitCam;
pub const posStereoPair = @import("luca").cameraframeops.posStereoPair;
pub const calcPixelResolution = @import("luca").cameraframeops.calcPixelResolution;
pub const imageDistFillFrameFromRot = @import("luca").cameraframeops.imageDistFillFrameFromRot;
pub const posFillFrameFromRot = @import("luca").cameraframeops.posFillFrameFromRot;
pub const posFillFrameFromRotAndTarg = @import("luca").cameraframeops.posFillFrameFromRotAndTarg;
pub const posFillFrameFromRotOverMeshes = @import("luca").cameraframeops.posFillFrameFromRotOverMeshes;
pub const posFillFrameFromRotOverMeshesAndTarg = @import("luca").cameraframeops.posFillFrameFromRotOverMeshesAndTarg;

// --------------------------------------------------------------------------------------
// Shader Input Construction
// --------------------------------------------------------------------------------------

pub const stageSource = @import("luca").shaderops.stageSource;
pub const identityRGB = @import("luca").shaderops.identityRGB;
pub const identityMulti = @import("luca").shaderops.identityMulti;
pub const monoToPipeSource = @import("luca").shaderops.monoToPipeSource;
pub const resolverIdentity = @import("luca").shaderpipe.resolverIdentity;
pub const getScaleMax = @import("luca").imageops.getScaleMax;
