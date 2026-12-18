# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
import itertools
import json
import numpy as np

import verif_params as p
from common import A1_A2_INPUTS, EDGE_DATA, camera, mesh as mesh_data, stats
from reference import (NODES, derivatives, distort, distance_to_parent_boundary, domain,
                       evaluate, from_native, lens_condition, polynomial, project, scene_mesh, tensor)


def a1(case):
    cam = camera()
    grid_size = 9 if case.smoke else p.A1_GRID
    for element in ("tri6", "quad4", "quad8", "quad9"):
        grid = tensor(element, grid_size)
        for shear, bulge in itertools.product(p.A1_SHEARS, (0,) if element == "quad4" else p.A1_BULGES):
            def geometry(uv):
                u, v = uv.T
                if element == "tri6":
                    shift = 4*bulge*u*v
                    x, y = u+shear*v+shift, v+shift
                else:
                    x, y = u+shear*v, v+4*bulge*u*(1-u)*v
                return np.column_stack(((x-.5)*.05,(y-.5)*.05,np.ones_like(u)))

            mesh = scene_mesh(element, geometry(NODES[element]))
            target = project(geometry(grid), cam)
            i = case.config(element=element, shear=shear, bulge=bulge, mesh=mesh,
                            camera=cam, points_per_axis=grid_size, tolerance=p.ACCURACY)
            a1_evaluate(case,i,element,cam,mesh,geometry,grid,target,
                        lambda coords: from_native(element,coords))
    legacy_a1(case, grid_size)


def a1_evaluate(case,i,element,cam,mesh,geometry,grid,target,canonical):
    rec = case.native("solve", [cam], meshes=[mesh], targets=target).reshape(-1,3)
    uv = canonical(rec[:, :2])
    error = np.linalg.norm(project(geometry(uv), cam)-target, axis=1)
    parent = np.linalg.norm(uv-grid, axis=1)
    valid = domain(element, uv, -1e-10)
    bad = ~valid | ~np.isfinite(error) | (error > p.ACCURACY)
    boundary=distance_to_parent_boundary(element,grid)<=1e-12
    independently_interpolated=polynomial(element,geometry(NODES[element]))
    xyz=geometry(grid)
    jac=derivatives(independently_interpolated,grid)
    q=xyz[:,:2]/xyz[:,2,None]
    projected_jac=(jac[:,:2]-q[...,None]*jac[:,2,None,:])/xyz[:,2,None,None]
    determinant=np.linalg.det(projected_jac)
    accepted_iterations = rec[~bad, 2]
    case.row(i, "FAIL" if bad.any() else "PASS", failures=bad.sum(),
             iterations_mean=accepted_iterations.mean() if accepted_iterations.size else None,
             boundary_failures=(bad&boundary).sum(),interior_failures=(bad&~boundary).sum(),
             sampled_projected_jacobian_sign_change=bool(determinant.min()<0<determinant.max()),
             sampled_min_abs_projected_jacobian=float(np.abs(determinant).min()),
             outside=(np.isfinite(uv).all(axis=1)&~valid).sum(),
             nonconverged=(~np.isfinite(uv).all(axis=1)).sum(),
             failing_parent=grid[bad], failing_pixel=target[bad],
             **stats(error,"reprojection_px"), **stats(parent,"parent"), **stats(rec[:, 2],"iterations"))
    if bad.any():
        case.artifact(str(i),parent=grid[bad],raster=target[bad],recovered=rec[bad],error_px=error[bad])
    return error, bad


def legacy_a1(case, grid_size, *, size=None, error_maps=None):
    fixture=json.loads(A1_A2_INPUTS.read_text())
    cam=camera(size=fixture["size"] if size is None else size)
    for entry in fixture["cameras"]:
        element=entry["element"]
        xyz,connect,displacements=legacy_elements(entry)
        source_grid=tensor(element,grid_size)
        excluded = {
            "bulge": p.A1_LEGACY_BULGE_EXCLUDED_FRAMES.get(element, ()),
            "tan": p.A1_LEGACY_TANGENTIAL_EXCLUDED_FRAMES,
        }.get(entry["kind"], ())
        if any(frame < 0 or frame >= displacements.shape[1] for frame in excluded):
            raise ValueError(f"invalid excluded A1 frame for {element} {entry['kind']}")
        frames = range(displacements.shape[1])
        if case.smoke:
            frames = {0, next(frame for frame in frames if frame not in excluded)}
        for frame in sorted(frames):
            nodes=xyz+displacements[:,frame]-np.asarray(entry["camera_position"])
            rendered=mesh_data(element,nodes,connect)
            independent=polynomial(element,nodes[connect]*np.asarray((1,-1,-1)))
            def geometry(uv):
                return evaluate(independent,uv)
            i=case.config(element=element,legacy_family=entry["kind"],frame=frame,
                          original_camera_position=entry["camera_position"],camera=cam,
                          mesh=rendered,points_per_axis=grid_size,tolerance=p.ACCURACY,
                          excluded_from_acceptance=frame in excluded)
            if frame in excluded:
                # The legacy bulge limits are element-specific. Tangential
                # frames are restricted to the ±20% displacement sweep.
                case.row(i,"SKIP_NOT_APPLICABLE", reason="outside legacy stable deformation range")
                continue
            error, bad = a1_evaluate(
                case, i, element, cam, rendered, geometry, source_grid, project(geometry(source_grid), cam),
                (lambda q: q) if element.startswith("tri") else (lambda q: (q + 1) / 2),
            )
            key = (element, entry["kind"], frame)
            if error_maps is not None and key in error_maps:
                rows, cols = np.rint(source_grid.T[::-1] * (grid_size - 1)).astype(int)
                image = np.full((grid_size, grid_size), np.nan)
                image[rows[~bad], cols[~bad]] = error[~bad]
                error_maps[key] = image


def legacy_elements(entry):
    directory=EDGE_DATA/entry["directory"]
    xyz=np.loadtxt(directory/"coords.csv",delimiter=",",ndmin=2)
    connect=np.loadtxt(directory/"connect.csv",delimiter=",",dtype=int)
    displacements=np.stack([np.loadtxt(directory/f"field_disp_{axis}.csv",delimiter=",",ndmin=2)
                            for axis in "xyz"],axis=-1)
    return xyz,connect,displacements


def a2(case, error_maps=None, *, sizes=None):
    grid_size = 9 if case.smoke else p.A2_GRID
    if sizes is None:
        legacy = json.loads(A1_A2_INPUTS.read_text())
        sizes = (p.SIZE, tuple(legacy["size"]))
    for size, lens in itertools.product(sizes, p.DISTORTION_CASES):
        cam = camera(lens=lens,size=size)
        f = cam["focal"]/cam["pitch"]
        source = np.stack(np.meshgrid(*(np.linspace(.5,n-.5,grid_size) for n in cam["size"])),axis=-1)
        q = ((source-cam["principal"])/f).reshape(-1,2)
        observed = distort(q, cam["lens"])
        i = case.config(camera=cam, lens=lens, points_per_axis=grid_size,
                        tolerance=p.ACCURACY, sampled_lens_condition=lens_condition(cam))
        if lens_condition(cam) <= 0:
            case.row(i,"UNRESOLVED",reason="lens failed sampled injectivity check")
            continue
        raw = case.native("distort", [cam], targets=observed)
        if raw.size != len(q) * 3:
            raise RuntimeError("Unexpected A2 result shape. Rebuild the driver with verif/compile_verif.py.")
        solved = raw.reshape(len(q), 3)
        rec, iterations = solved[:, :2], solved[:, 2]
        reproj = f*np.linalg.norm(distort(rec,cam["lens"])-observed,axis=-1)
        recovery = f*np.linalg.norm(rec-q,axis=-1)
        bad = ~np.isfinite(reproj) | ~np.isfinite(recovery) | (reproj>p.ACCURACY) | (recovery>p.ACCURACY)
        measured = iterations[~bad & np.isfinite(iterations)]
        if error_maps is not None and tuple(size) == p.SIZE:
            error_maps[lens] = reproj.reshape(grid_size, grid_size)
        case.row(i,"FAIL" if bad.any() else "PASS", failures=bad.sum(),
                 iterations_mean=measured.mean() if measured.size else None,
                 iterations_max=measured.max() if measured.size else None,
                 **stats(reproj,"reprojection_px"), **stats(recovery,"recovery_px"))
        if bad.any():
            case.artifact(f"{i}", known=q[bad], observed=observed[bad], recovered=rec[bad])
