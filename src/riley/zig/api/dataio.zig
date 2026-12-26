// --------------------------------------------------------------------------------------
// Riley: A High Performance Rasteriser for DIC UQ
//
// Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher)
// Licensed under the MIT License (see LICENSE file for details)
//
// Authors: scepticalrabbit (Lloyd Fletcher)
// --------------------------------------------------------------------------------------

//! Public load/save operations for meshes, UVs, images, cameras and calibration data.

// --------------------------------------------------------------------------------------
// Mesh Data
// --------------------------------------------------------------------------------------

const luca = @import("luca");

pub const SimDataFiles = luca.SimDataFiles;
pub const SimData = luca.SimData;
pub const loadSimData = luca.meshio.loadSimData;
pub const loadMultiSimData = luca.meshio.loadMultiSimData;

// --------------------------------------------------------------------------------------
// UV Data
// --------------------------------------------------------------------------------------

pub const UVMap = luca.UVMap;
pub const loadUVMap = luca.uvio.loadUVMap;

// --------------------------------------------------------------------------------------
// Images
// --------------------------------------------------------------------------------------

pub const ImageFormat = luca.ImageFormat;
pub const ImageSaveOpts = luca.ImageSaveOpts;
pub const CodePacking = luca.CodePacking;
pub const loadImage = luca.imageio.loadImage;
pub const saveImage = luca.imageio.saveImage;
pub const loadFIMG = luca.imageio.loadFIMG;

// --------------------------------------------------------------------------------------
// Cameras
// --------------------------------------------------------------------------------------

pub const saveCamera = luca.cameraio.saveCamera;
pub const LoadedCamera = luca.LoadedCamera;
pub const saveStereoPair = luca.cameraio.saveStereoPair;
pub const LoadedStereoPair = luca.LoadedStereoPair;
