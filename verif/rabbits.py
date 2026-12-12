# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Rabbit pixel integration and visibility cases using the repository rabbit meshes."""
from functools import lru_cache
import time

import numpy as np
from scipy.ndimage import binary_erosion, binary_dilation

import verif_params as p
from common import RABBIT_DATA, camera, mesh


@lru_cache
def load(name,element):
    directory=RABBIT_DATA / f"{name}_{element}"
    xyz=np.loadtxt(directory/"coords.csv",delimiter=",",ndmin=2)
    connect=np.loadtxt(directory/"connectivity.csv",delimiter=",",ndmin=2,dtype=int)
    if np.max(np.abs(xyz[:,2]))>p.E_PLANAR_ROUNDOFF:
        raise ValueError("rabbit is not face-on and planar")
    xyz[:,2]=0  # Remove sub-ULP out-of-plane noise from the original assets.
    return xyz,connect


def place(meshes,size,fov_scale):
    xyz=np.concatenate([item["xyz"] for item in meshes])
    lo,hi=xyz.min(axis=0),xyz.max(axis=0)
    centre=(lo+hi)/2
    depth=float(np.max((hi-lo)[:2]/np.asarray(size))*fov_scale*p.FOCAL/p.PITCH)
    return [dict(item,xyz=item["xyz"]-centre-(0,0,depth)) for item in meshes],depth


def integration(case):
    sizes=((64,40),) if case.smoke else p.D_SIZES
    ss_levels=(1,2,4) if case.smoke else p.D_SS
    highest=max(ss_levels)
    for element in p.ELEMENTS:
        xyz,connect=load("riley",element)
        for size in sizes:
            meshes,depth=place([mesh(element,xyz,connect)],size,p.D_FOV_SCALE)
            ref_cam=camera(size=size,ss=highest)
            start=time.perf_counter()
            ref=case.image(meshes,ref_cam)[0]
            ref_time=time.perf_counter()-start
            positive=ref>0
            if not positive.any():
                i=case.config(element=element,meshes=meshes,camera=ref_cam)
                case.row(i,"FAIL",reason="empty SS reference")
                case.artifact(str(i),image=ref)
                continue
            foreground=binary_erosion(ref==1)
            background=~binary_dilation(positive)
            interior=foreground|background
            for ss in ss_levels:
                cam=camera(size=size,ss=ss)
                i=case.config(element=element,camera=cam,meshes=meshes,depth_m=depth,
                              reference_ss=highest,reference_kind="numerical")
                start=time.perf_counter()
                image=ref if ss==highest else case.image(meshes,cam)[0]
                elapsed=ref_time if ss==highest else time.perf_counter()-start
                err=image-ref
                invalid=~np.isfinite(image)|(image<0)|(image>1+1e-12)
                interior_bad=interior&(np.abs(err)>1e-12)
                samples=image*ss**2
                invalid_box_weights=np.abs(samples-np.rint(samples))>1e-10
                bad=invalid|interior_bad|invalid_box_weights
                square=err**2
                rms=float(np.mean(square)**.5)
                total=square.sum()
                case.row(i,"FAIL" if bad.any() else "PASS",ss=ss,reference_ss=highest,
                         rmse=rms,rmse_8bit=255*rms,boundary_error_fraction=square[~interior].sum()/total if total else None,
                         elapsed_seconds=elapsed,reference_seconds=ref_time,
                         coverage=np.count_nonzero(image>0),interior_failures=interior_bad.sum(),
                         invalid_intensities=invalid.sum(),non_box_intensities=invalid_box_weights.sum(),
                         failure_pixels=np.argwhere(bad))
                if bad.any():
                    case.artifact(str(i),actual=image,reference=ref,interior=interior)


def interior_seams(item,cam):
    xyz=item["xyz"]
    uv=(xyz[:,:2]*(1,-1)/-xyz[:,2,None])*(cam["focal"]/cam["pitch"])+cam["principal"]
    faces=item["connect"].reshape(-1,3)
    edge_neighbors={}
    for i,face in enumerate(faces):
        for j in range(3):
            key=tuple(sorted((face[j],face[(j+1)%3])))
            edge_neighbors.setdefault(key,[]).append(i)
    checked=set()
    for edge,adjacent in edge_neighbors.items():
        if len(adjacent)!=2:
            continue
        a,b=uv[list(edge)]
        for t in (.25,.5,.75):
            pixel=np.floor((1-t)*a+t*b).astype(int)
            if (pixel<0).any() or (pixel>=cam["size"]).any():
                continue
            for index in adjacent:
                triangle=uv[faces[index]]
                jacobian=(triangle[1:]-triangle[0]).T
                if abs(np.linalg.det(jacobian))<1e-10:
                    continue
                xi,eta=np.linalg.solve(jacobian,pixel+.5-triangle[0])
                if min(xi,eta,1-xi-eta)>1e-10:
                    checked.add(tuple(pixel))
                    break
    return np.asarray(sorted(checked),int).reshape(-1,2)


def compose_visibility(image_a,image_b,gap):
    overlap=(image_a==1)&(image_b==.5)
    combined=np.where(image_a==0,image_b,np.where(overlap&(gap<0),image_b,image_a))
    return combined,overlap


def visibility(case):
    size=(240,120) if case.smoke else p.E_SIZE
    rel_gaps=(p.E_REL_GAPS[0],p.E_REL_GAPS[-1]) if case.smoke else p.E_REL_GAPS
    full_cam=camera(size=p.E_SIZE)
    cam=camera(size=size)
    if case.smoke:
        cam["focal"] *= size[0]/p.E_SIZE[0]
    for left,right in p.E_PAIRS:
        ax,ac=load("riley",left)
        bx,bc=load("feebs",right)
        shift=.5*np.ptp(ax[:,:2],axis=0)*(1-np.asarray(p.E_OVERLAP))*(1,-1)
        move=np.r_[shift,0]
        (a,b),depth=place([mesh(left,ax+move,ac),mesh(right,bx-move,bc,.5)],
                          full_cam["size"],p.E_FOV_SCALE)
        image_a=case.image([a],cam)[0]
        for rel_gap in rel_gaps:
            magnitude=rel_gap*depth
            for sign in (-1,1):
                gap=sign*magnitude
                other=dict(b,xyz=b["xyz"]-(0,0,gap))
                image_b=case.image([other],cam)[0]
                reference,overlap=compose_visibility(image_a,image_b,gap)
                invalid_masks=((image_a!=0)&(image_a!=1))|((image_b!=0)&(image_b!=.5))
                for reverse in (False,True):
                    meshes=[other,a] if reverse else [a,other]
                    i=case.config(elements=(left,right),camera=cam,meshes=meshes,depth_a_m=depth,
                                  depth_b_m=depth+gap,gap_m=gap,relative_gap=abs(gap)/depth,
                                  reverse_submission=reverse,reference_kind="individual Riley masks")
                    actual=case.image(meshes,cam)[0]
                    bad=(actual!=reference)|invalid_masks
                    status="FAIL" if bad.any() or not overlap.any() else "PASS"
                    case.row(i,status,overlap_pixels=overlap.sum(),mismatches=bad.sum(),
                             overlap_mismatches=(bad&overlap).sum(),failure_pixels=np.argwhere(bad),
                             invalid_mask_pixels=invalid_masks.sum(),
                             reason="empty overlap" if not overlap.any() else None)
                    if status=="FAIL":
                        case.artifact(str(i),actual=actual,reference=reference,overlap=overlap)
        if (left,right)==p.E_PAIRS[0]:
            seam_pixels=interior_seams(a,cam)
            i=case.config(elements=(left,),camera=cam,meshes=[a],control="shared-edge interior pixels")
            bad=image_a[seam_pixels[:,1],seam_pixels[:,0]]!=1
            case.row(i,"FAIL" if bad.any() or not len(seam_pixels) else "PASS",
                     checked_pixels=len(seam_pixels),mismatches=bad.sum(),failure_pixels=seam_pixels[bad])
            if bad.any():
                case.artifact(str(i),image=image_a,pixels=seam_pixels[bad])
            # TRI3, so reversing the corners reverses the entire element.
            reversed_a=dict(a,connect=a["connect"].reshape(-1,3)[:,(0,2,1)].ravel())
            image=case.image([reversed_a],cam)[0]
            i=case.config(elements=(left,),camera=cam,meshes=[reversed_a],control="reversed winding")
            bad=image!=0
            expected_original=image_a.any()
            case.row(i,"FAIL" if bad.any() or not expected_original else "PASS",
                     original_coverage=np.count_nonzero(image_a),backface_coverage=bad.sum(),
                     failure_pixels=np.argwhere(bad))
            if bad.any() or not expected_original:
                case.artifact(str(i),actual=image,original=image_a)
