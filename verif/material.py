# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Manufactured C geometries and closed-form pinhole inverse."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
from functools import lru_cache

import numpy as np
from scipy.stats import qmc

import verif_params as p
from common import camera, csv_rows, mesh as make_mesh, stats
from reference import (MIDSIDE_BULGE_LIMITS, NODES, anchor, distort, evaluate,
                       exceeds_midside_bulge_limits, lens_condition, midside_offset_fraction,
                       pixels, polynomial, rotation, sensor, tensor)


FAMILIES = dict(tri3=("T3-A","T3-B"),tri6=("T6-A","T6-B","T6-C"),quad4=("Q4-A","Q4-B"),
                quad8=("Q8-A","Q8-B","Q8-C"),quad9=("Q9-A","Q9-B","Q9-C"))


def forward(family, level, parent):
    """Evaluate the manufactured surface in OpenGL camera coordinates."""
    xi,eta = np.moveaxis(parent,-1,0)
    x,y,depth = xi,eta,np.ones_like(xi)
    match family:
        case "T3-A": x = (1+level/2)*xi+level*eta/2
        case "T3-B": depth = 1+level*xi/2+level*eta/4
        case "Q4-A": y = eta*(1+level*xi/2)
        case "Q4-B": depth = 1+level*xi*eta/4
        case "T6-A": x = xi+level*xi*xi/2
        case "T6-B": x = xi+level*xi*(1-xi-eta)
        case "T6-C": depth = 1+level*xi*xi
        case "Q8-A": y = eta*(1+level*xi*xi/4)
        case "Q8-B": x = xi+(level/6)*(1-xi*xi)*(1+.5*eta)
        case "Q8-C": y,depth = eta*(1+level*xi*xi/4),1+level*xi*xi/8
        case "Q9-A": y = eta+level*xi*xi*eta*eta/4
        case "Q9-B": x = xi+level*(1-xi*xi)*(1-eta*eta)/4
        case "Q9-C": y,depth = eta+level*xi*xi*eta*eta/4,1+level*xi*xi/4
        case _: raise ValueError(family)
    return np.stack((x,y,-depth),axis=-1)


def divide(numerator, denominator):
    shape = np.broadcast_shapes(np.shape(numerator),np.shape(denominator))
    return np.divide(numerator,denominator,out=np.full(shape,np.nan),
                     where=np.isfinite(denominator)&(denominator!=0))


def sqrt(value):
    return np.sqrt(value,out=np.full_like(value,np.nan),where=value>=0)


def invquadratic(t,b,c):
    return divide(2*t,b+sqrt(b*b+4*c*t))


def invparabolic(x,h):
    return divide(2*x,1+sqrt(1-4*h*x*x))


def inverse(family,l,q):
    x,y = np.moveaxis(q,-1,0)
    xi,eta = x,y
    match family:
        case "T3-A": xi = (x-l*y/2)/(1+l/2)
        case "T3-B":
            d = 1-l*x/2-l*y/4
            xi,eta = divide(x,d),divide(y,d)
        case "Q4-A": eta = divide(y,1+l*x/2)
        case "Q4-B":
            depth = divide(2,1+sqrt(1-l*x*y))
            xi,eta = x*depth,y*depth
        case "T6-A": xi = invquadratic(x,1,l/2)
        case "T6-B": xi = invquadratic(x,1+l*(1-y),-l)
        case "T6-C":
            xi = invparabolic(x,l)
            eta = y*(1+l*xi*xi)
        case "Q8-A": eta = divide(y,1+l*x*x/4)
        case "Q8-B":
            d = l*(1+.5*y)/6
            xi = invquadratic(x-d,1,-d)
        case "Q8-C":
            xi = invparabolic(x,l/8)
            eta = divide(y*(1+l*xi*xi/8),1+l*xi*xi/4)
        case "Q9-A": eta = invquadratic(y,1,l*x*x/4)
        case "Q9-B":
            d = l*(1-y*y)/4
            xi = invquadratic(x-d,1,-d)
        case "Q9-C":
            xi = invparabolic(x,l/4)
            eta = invquadratic(y*(1+l*xi*xi/4),1,l*xi*xi/4)
        case _: raise ValueError(family)
    return np.stack((xi,eta),axis=-1)


# OpenGL camera y points up. Only the raster projection points down.
RASTER_AXES = np.array((1, -1))


def parent_nodes(element):
    nodes = NODES[element]
    return nodes if element.startswith("tri") else 2*nodes-1


def parent_samples(element, count, margin=0):
    grid = tensor(element, count, margin)
    return grid if element.startswith("tri") else 2*grid-1


def parent_anchor(element):
    return anchor(element) if element.startswith("tri") else np.zeros(2)


def transform(family, level, element, uv, matrix, centre, cam):
    xyz = forward(family, level, uv)
    depth = -xyz[..., 2, None]
    offset = (centre-cam["principal"])*RASTER_AXES - matrix@parent_anchor(element)
    xy = xyz[..., :2]@matrix.T + depth*offset
    return np.concatenate((xy/(cam["focal"]/cam["pitch"]), -depth), axis=-1)


def project(xyz, cam):
    ray = xyz[..., :2]*RASTER_AXES / -xyz[..., 2, None]
    return distort(ray, cam["lens"])*(cam["focal"]/cam["pitch"]) + cam["principal"]


def norm_error(error,matrix):
    return np.linalg.norm(error@matrix.T,axis=-1)


def ref_checks(family,element):
    uv=parent_samples(element,17)
    levels = c1_deformation_levels(family)
    for level in (min(levels),0,max(levels)):
        xyz=forward(family,level,uv)
        q=xyz[:,:2]/-xyz[:,2,None]
        result=inverse(family,level,q)
        if not np.all(np.linalg.norm((uv-result)*max(p.C_WIDTHS),axis=-1) <= p.REFERENCE_ACCURACY):
            raise ValueError(f"independent inverse closure failed for {family}")
        # The independent polynomial interpolator takes a unit-domain grid.
        interpolation_grid = tensor(element,17)
        interp=evaluate(polynomial(element,forward(family,level,parent_nodes(element))),interpolation_grid)
        if np.max(np.abs(interp-xyz))>p.REFERENCE_ACCURACY/max(p.C_WIDTHS):
            raise ValueError(f"independent interpolation failed for {family}")


def c1_deformation_levels(family):
    return p.C_TRI6_IN_PLANE_LEVELS if family == "T6-B" else p.C_LEVELS


def c1_settings(family,smoke):
    base = p.C1_BASE_SETTINGS
    paired = family in p.C_RESCALED_MIDSIDE_FAMILIES
    if smoke:
        yield "deterministic",base
        if paired:
            yield "deterministic",(base[0],-base[1],*base[2:])
        return
    levels = c1_deformation_levels(family)
    axes = (p.C_WIDTHS,levels,p.C_ROTATIONS,p.C_RATIOS,p.C_POSITIONS)
    yield "deterministic",base
    for i,values in enumerate(axes):
        for value in values:
            if value!=base[i]:
                settings = (*base[:i],value,*base[i+1:])
                yield "deterministic",settings
                if paired and i != 1:
                    yield "deterministic",(settings[0],-settings[1],*settings[2:])
    seed = p.SEED+int.from_bytes(hashlib.sha256(family.encode()).digest()[:4],"little")
    count = (p.C_LHS + 1) // 2 if paired else p.C_LHS
    cube=qmc.LatinHypercube(d=6,seed=seed).random(count)
    low=(np.log(min(p.C_WIDTHS)),0 if paired else min(levels),min(p.C_ROTATIONS),min(p.C_RATIOS),*p.CENTRE)
    high=(np.log(max(p.C_WIDTHS)),max(levels),max(p.C_ROTATIONS),max(p.C_RATIOS),*p.CORNER)
    for index,(width,level,angle,ratio,x,y) in enumerate(qmc.scale(cube,low,high)):
        if paired and 2 * index + 1 == p.C_LHS:
            level = 0
        yield "lhs",(np.exp(width),level,angle,ratio,(x,y))
        if paired and level:
            yield "lhs",(np.exp(width),-level,angle,ratio,(x,y))


@lru_cache
def raster_grid(size):
    return pixels(size)


def c1(case,i,element,family,level,matrix,centre,cam,mesh):
    q=parent_anchor(element)+((raster_grid(cam["size"])-centre)*RASTER_AXES)@np.linalg.inv(matrix).T
    uv=inverse(family,level,q)
    xyz=forward(family,level,uv)
    forward_q=divide(xyz[...,:2],-xyz[...,2,None])
    closure=norm_error(forward_q-q,matrix)
    valid=np.isfinite(uv).all(axis=-1)&(xyz[...,2]<0)&(closure<=p.REFERENCE_ACCURACY)
    signed_distance = (
        np.minimum(uv.min(axis=-1), 1-uv.sum(axis=-1))
        if element.startswith("tri") else 1-np.abs(uv).max(axis=-1)
    )
    # Scale parent distance conservatively relative to the pixel-space map.
    boundary_tol=p.C1_BOUNDARY_TOL/max(np.linalg.norm(matrix,ord=2),1)
    ties=valid&(abs(signed_distance)<=boundary_tol)
    expected=valid&(signed_distance>=0)
    image=case.image([mesh],cam,fields=True)
    recovered=np.moveaxis(image[:2],0,-1)
    actual=image[2]==1
    both=actual&expected&~ties
    mat=norm_error(recovered[both]-uv[both],matrix)
    rec=forward(family,level,recovered[both])
    rp=norm_error(divide(rec[:,:2],-rec[:,2,None])-q[both],matrix)
    over=~np.isfinite(mat)|~np.isfinite(rp)|(mat>p.ACCURACY)|(rp>p.ACCURACY)
    fp=actual&~expected&~ties
    fn=expected&~actual&~ties
    invalid=(image[2]!=0)&(image[2]!=1)
    fail_pixels=fp|fn|invalid
    fail_pixels[both]=over
    status = ("FAIL" if fail_pixels.any() else "PASS" if both.any() else "UNRESOLVED")
    record = dict(expected_coverage=expected.sum(),actual_coverage=actual.sum(),
                  joint_coverage=both.sum(),tied_pixels=ties.sum(),tied_mismatches=((actual!=expected)&ties).sum(),
                  false_coverage=fp.sum(),missed_coverage=fn.sum(),material_failures=over.sum(),
                  invalid_coverage=invalid.sum(),failure_pixels=np.argwhere(fail_pixels),
                  **stats(mat,"material_px"),**stats(rp,"reprojection_px"),
                  **stats(closure[expected],"reference_px"))
    arrays = dict(image=image,reference_mask=expected,reference_parent=uv,ties=ties) if status!="PASS" else None
    return i,status,record,arrays


def c2_settings(element,smoke):
    names = FAMILIES[element]
    for lens in p.DISTORTION_CASES:
        for family in names:
            yield lens,family,(500,p.C_BASE_LEVEL,30,1,p.CENTRE)
        if not smoke:
            for family in (names[0],names[-1]):
                for width,centre in ((50,p.CENTRE),(500,p.CORNER),(1000,p.CORNER)):
                    yield lens,family,(width,p.C_BASE_LEVEL,30,1,centre)
            yield lens,names[0],(500,0,30,1,p.CENTRE)


def c2(case,i,element,family,level,matrix,centre,cam,mesh):
    points=parent_samples(element,3 if case.smoke else p.C2_POINTS,p.C2_MARGIN)
    xyz=transform(family,level,element,points,matrix,centre,cam)
    projected=project(xyz,cam)
    cameras,probes=[],[]
    for uv,node,observed in zip(points,xyz,projected,strict=True):
        if not sensor(observed,cam["size"]):
            # An off-sensor projection has no recorded pixel for material recovery.
            case.row(i,"SKIP_NOT_APPLICABLE",reason="off sensor",parent=uv,projected=observed)
            continue
        index = np.floor(observed).astype(int)
        pixel = index + .5
        aligned = dict(cam, principal=cam["principal"]+pixel-observed, pixel=index)
        err = np.linalg.norm(project(node,aligned)-pixel)
        probe=dict(parent=uv,pixel=pixel,camera=aligned,reference_error_px=err)
        if err>p.ALIGNMENT:
            case.row(i,"UNRESOLVED",reason="reference alignment",**probe)
            continue
        cameras.append(aligned)
        probes.append(probe)
    if not probes:
        case.row(i,"UNRESOLVED",reason="no eligible material samples")
        return
    errors=[]
    for image,probe in zip(case.render([mesh],cameras,fields=True),probes,strict=True):
        hit=image[2]==1
        uv=image[:2]
        mat=norm_error(uv-probe["parent"],matrix) if hit else np.nan
        xyz=transform(family,level,element,uv,matrix,centre,cam)
        rp=np.linalg.norm(project(xyz,probe["camera"])-probe["pixel"]) if hit else np.nan
        passed=hit and mat<=p.ACCURACY and rp<=p.ACCURACY
        errors.append((mat,rp))
        case.row(i,"PASS" if passed else "FAIL",actual_parent=uv if hit else None,
                 material_px=mat,reprojection_px=rp,covered=hit,
                 reason=None if passed else "material mismatch" if hit else "missed coverage",**probe)
        if not passed:
            arrays=dict(pixel=probe["pixel"], parent=probe["parent"])
            if case.can_save_artifact():
                full=dict(probe["camera"],pixel=None)
                arrays["image"]=case.image([mesh],full,fields=True)
            case.artifact(f"{i}_{len(case.rows)}",**arrays)
    errors=np.asarray(errors)
    case.configs[i].update(stats(errors[:,0],"material_px"),**stats(errors[:,1],"reprojection_px"))


def material_matrix(element, width, angle, ratio):
    # The native quadrilateral domain spans two units along each axis.
    scale = width if element.startswith("tri") else width / 2
    return rotation(angle) @ np.diag((scale, scale / ratio))


def c1_baseline_midside_offsets(peak_level):
    offsets = {}
    width, _, angle, ratio, centre = p.C1_BASE_SETTINGS
    cam = camera()
    for element, families in FAMILIES.items():
        matrix = material_matrix(element, width, angle, ratio)
        for family in families:
            if family in p.C_RESCALED_MIDSIDE_FAMILIES:
                parent = parent_nodes(element)
                undeformed = transform(family, 0, element, parent, matrix, centre, cam)
                at_peak = transform(family, peak_level, element, parent, matrix, centre, cam)
                offsets[family] = midside_offset_fraction(element, at_peak, undeformed)
    return offsets


def jobs(case):
    excluded = []
    candidate_id = 0
    peak_level = max(map(abs,p.C_LEVELS)) if case.case=="C1" else abs(p.C_BASE_LEVEL)
    baseline_offsets = c1_baseline_midside_offsets(peak_level) if case.case == "C1" else {}
    for element,names in FAMILIES.items():
        for family in names:
            ref_checks(family,element)
        if case.case=="C1":
            items=(("none",family,study,settings) for family in names
                   for study,settings in c1_settings(family,case.smoke))
        else:
            items=((lens,family,"deterministic",settings) for lens,family,settings in c2_settings(element,case.smoke))
        for lens,family,study,settings in items:
            candidate = candidate_id
            candidate_id += 1
            width,level,angle,ratio,centre=settings
            cam=camera(lens=lens)
            matrix = material_matrix(element, width, angle, ratio)
            requested_level = level
            maximum_offset = None
            maximum_inward = None
            if element in p.HIGH_ORDER:
                undeformed = transform(family,0,element,parent_nodes(element),matrix,centre,cam)
                limits = MIDSIDE_BULGE_LIMITS[element]
                if family in p.C_RESCALED_MIDSIDE_FAMILIES:
                    # These manufactured nodal maps are affine in deformation,
                    # so one scale applies to both signs and the entire local sweep.
                    at_peak = transform(family,peak_level,element,parent_nodes(element),matrix,centre,cam)
                    peak_offset = max(midside_offset_fraction(element,at_peak,undeformed),
                                      baseline_offsets.get(family, 0))
                    target = limits["outward"] - p.C_MIDSIDE_ROUNDOFF_MARGIN
                    if peak_offset > target:
                        level *= target/peak_offset
                        settings = (width,level,angle,ratio,centre)
                nodes = transform(family,level,element,parent_nodes(element),matrix,centre,cam)
                exceeds, maximum_offset, maximum_inward = exceeds_midside_bulge_limits(element, nodes, undeformed)
                if exceeds:
                    excluded.append(dict(candidate_id=candidate,element=element,family=family,
                                         study=study,settings=settings,lens=lens,
                                         max_midside_offset_fraction=maximum_offset,
                                         max_inward_bulge_fraction=maximum_inward,
                                         outward_limit=limits["outward"],
                                         inward_limit=limits["inward"]))
                    continue
            else:
                nodes = transform(family,level,element,parent_nodes(element),matrix,centre,cam)
            mesh=make_mesh(element,nodes)
            condition=lens_condition(cam)
            i=case.config(candidate_id=candidate,element=element,family=family,study=study,settings=settings,
                          camera=cam,lens=lens,mesh=mesh,tolerance_px=p.ACCURACY,
                          requested_deformation=requested_level,effective_deformation=level,
                          max_midside_offset_fraction=maximum_offset,
                          max_inward_bulge_fraction=maximum_inward,sampled_lens_condition=condition)
            if condition<=0:
                case.row(i,"UNRESOLVED",reason="lens failed sampled injectivity check")
                continue
            yield case,i,element,family,level,matrix,centre,cam,mesh
    csv_rows(case.path/"excluded_midside_offsets.csv",excluded)


def run(case):
    if case.case=="C2":
        for job in jobs(case):
            c2(*job)
        return
    # One dense render uses up to four Zig workers. Keep a fixed number of
    # dense arrays in flight and report results in the original case order.
    with ThreadPoolExecutor(max_workers=max(1,p.RENDER_THREADS//4)) as pool:
        pending=[]
        for job in jobs(case):
            pending.append(pool.submit(c1,*job))
            if len(pending)>=max(1,p.RENDER_THREADS//4):
                emit_dense(case,pending.pop(0).result())
        for future in pending:
            emit_dense(case,future.result())


def emit_dense(case,result):
    i,status,record,arrays=result
    case.row(i,status,**record)
    if arrays is not None:
        case.artifact(str(i),**arrays)
