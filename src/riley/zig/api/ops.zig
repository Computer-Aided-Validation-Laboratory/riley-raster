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

const luca = @import("luca");

pub const AxisAnchor = luca.sceneops.AxisAnchor;
pub const Bounds3D = luca.sceneops.Bounds3D;
pub const MeshGroupSpan = luca.sceneops.MeshGroupSpan;
pub const MeshGroup = luca.sceneops.MeshGroup;
pub const GridSpec = luca.sceneops.GridSpec;
pub const OverlapDirection = luca.sceneops.OverlapDirection;
pub const BoundsOverlapSpec = luca.sceneops.BoundsOverlapSpec;
pub const RadialAxis = luca.sceneops.RadialAxis;
pub const RadialSpec = luca.sceneops.RadialSpec;
pub const selectFirstLastFrameIndices = luca.sceneops.selectFirstLastFrameIndices;
pub const selectEvenlySpacedFrameIndices = luca.sceneops.selectEvenlySpacedFrameIndices;
pub const selectFieldFrames = luca.sceneops.selectFieldFrames;
pub const meshGroupSpan = luca.sceneops.meshGroupSpan;
pub const meshGroupSingle = luca.sceneops.meshGroupSingle;
pub const meshGroupLen = luca.sceneops.meshGroupLen;
pub const duplicateCoords = luca.sceneops.duplicateCoords;
pub const duplicateMeshInstance = luca.sceneops.duplicateMeshInstance;
pub const duplicateMeshInstances = luca.sceneops.duplicateMeshInstances;
pub const duplicateMeshGroup = luca.sceneops.duplicateMeshGroup;
pub const appendMeshGroupDuplicate = luca.sceneops.appendMeshGroupDuplicate;
pub const boundsForCoords = luca.sceneops.boundsForCoords;
pub const boundsForMeshes = luca.sceneops.boundsForMeshes;
pub const boundsForMeshGroup = luca.sceneops.boundsForMeshGroup;
pub const meanCenter = luca.sceneops.meanCenter;
pub const boundsCenter = luca.sceneops.boundsCenter;
pub const boundsCenterOverMeshes = luca.sceneops.boundsCenterOverMeshes;
pub const extentInRotatedFrame = luca.sceneops.extentInRotatedFrame;
pub const extentInRotatedFrameOverMeshes = luca.sceneops.extentInRotatedFrameOverMeshes;
pub const transformCoords = luca.sceneops.transformCoords;
pub const moveMesh = luca.sceneops.moveMesh;
pub const moveMeshGroup = luca.sceneops.moveMeshGroup;
pub const translateCoords = luca.sceneops.translateCoords;
pub const translateMesh = luca.sceneops.translateMesh;
pub const translateMeshes = luca.sceneops.translateMeshes;
pub const translateMeshGroup = luca.sceneops.translateMeshGroup;
pub const centerCoordsAt = luca.sceneops.centerCoordsAt;
pub const centerMeshAt = luca.sceneops.centerMeshAt;
pub const centerMeshGroupAt = luca.sceneops.centerMeshGroupAt;
pub const positionCoordsRelative = luca.sceneops.positionCoordsRelative;
pub const positionMeshRelative = luca.sceneops.positionMeshRelative;
pub const alignMeshGroupToMeshGroup = luca.sceneops.alignMeshGroupToMeshGroup;
pub const overlapMeshGroupBounds = luca.sceneops.overlapMeshGroupBounds;
pub const arrangeMeshesGrid = luca.sceneops.arrangeMeshesGrid;
pub const arrangeMeshGroupsGrid = luca.sceneops.arrangeMeshGroupsGrid;
pub const arrangeMeshesLine = luca.sceneops.arrangeMeshesLine;
pub const arrangeMeshGroupsLine = luca.sceneops.arrangeMeshGroupsLine;
pub const arrangeMeshesRadial = luca.sceneops.arrangeMeshesRadial;
pub const arrangeMeshGroupsRadial = luca.sceneops.arrangeMeshGroupsRadial;

// --------------------------------------------------------------------------------------
// Camera Framing Operations
// --------------------------------------------------------------------------------------

pub const toOpenGLInput = luca.cameraframeops.toOpenGLInput;
pub const calcPlaneMetrics = luca.cameraframeops.calcPlaneMetrics;
pub const coverageToFovScale = luca.cameraframeops.coverageToFovScale;
pub const fovScaleToCoverage = luca.cameraframeops.fovScaleToCoverage;
pub const fovFromCamRot = luca.cameraframeops.fovFromCamRot;
pub const fovFromCamRotOverMeshes = luca.cameraframeops.fovFromCamRotOverMeshes;
pub const calcSensorSize = luca.cameraframeops.calcSensorSize;
pub const imageDistFromFov = luca.cameraframeops.imageDistFromFov;
pub const calcFOVScaling = luca.cameraframeops.calcFOVScaling;
pub const calcCamPos = luca.cameraframeops.calcCamPos;
pub const lookAtPoint = luca.cameraframeops.lookAtPoint;
pub const imageDistFrameCoords = luca.cameraframeops.imageDistFrameCoords;
pub const imageDistFrameCoordsTarg = luca.cameraframeops.imageDistFrameCoordsTarg;
pub const imageDistFrameMeshes = luca.cameraframeops.imageDistFrameMeshes;
pub const imageDistFrameMeshesTarg = luca.cameraframeops.imageDistFrameMeshesTarg;
pub const posFrameCoords = luca.cameraframeops.posFrameCoords;
pub const posFrameCoordsTarg = luca.cameraframeops.posFrameCoordsTarg;
pub const posFrameMesh = luca.cameraframeops.posFrameMesh;
pub const posFrameMeshes = luca.cameraframeops.posFrameMeshes;
pub const posFrameMeshesTarg = luca.cameraframeops.posFrameMeshesTarg;
pub const posOrbitCam = luca.cameraframeops.posOrbitCam;
pub const posStereoPair = luca.cameraframeops.posStereoPair;
pub const calcPixelResolution = luca.cameraframeops.calcPixelResolution;
pub const imageDistFillFrameFromRot = luca.cameraframeops.imageDistFillFrameFromRot;
pub const posFillFrameFromRot = luca.cameraframeops.posFillFrameFromRot;
pub const posFillFrameFromRotAndTarg = luca.cameraframeops.posFillFrameFromRotAndTarg;
pub const posFillFrameFromRotOverMeshes = luca.cameraframeops.posFillFrameFromRotOverMeshes;
pub const posFillFrameFromRotOverMeshesAndTarg = luca.cameraframeops.posFillFrameFromRotOverMeshesAndTarg;

// --------------------------------------------------------------------------------------
// Shader Input Construction
// --------------------------------------------------------------------------------------

pub const stageSource = luca.shaderops.stageSource;
pub const identityRGB = luca.shaderops.identityRGB;
pub const identityMulti = luca.shaderops.identityMulti;
pub const monoToPipeSource = luca.shaderops.monoToPipeSource;
pub const resolverIdentity = luca.shaderpipe.resolverIdentity;
pub const getScaleMax = luca.imageops.getScaleMax;
