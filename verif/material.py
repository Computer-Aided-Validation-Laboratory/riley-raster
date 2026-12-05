"""Manufactured C geometries and closed-form pinhole inverse."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
from functools import lru_cache

import numpy as np
from scipy.stats import qmc

import verif_params as p
from common import camera, csv_rows, stats
from reference import (NODES, align, anchor, distance_to_parent_boundary, domain, evaluate,
                       from_native, lens_condition, pixels, polynomial, project, rotation,
                       scene_mesh, sensor, tensor)

FAMILIES = dict(tri3=("T3-A","T3-B"),tri6=("T6-A","T6-B","T6-C"),quad4=("Q4-A","Q4-B"),
                quad8=("Q8-A","Q8-B","Q8-C"),quad9=("Q9-A","Q9-B","Q9-C"))


def forward(family, level, uv):
    u,v = np.moveaxis(uv,-1,0)
    x,y,z = u,v,np.ones_like(u)
    match family:
        case "T3-A": x = (1+level/2)*u+level*v/2
        case "T3-B": z = 1+level*u/2+level*v/4
        case "Q4-A": y = v*(1+level*u)
        case "Q4-B": z = 1+level*u*v
        case "T6-A": x = u+level*u*u/2
        case "T6-B": x = u+level*u*(1-u-v)
        case "T6-C": z = 1+level*u*u
        case "Q8-A": y = v*(1+level*u*u)
        case "Q8-B": x = u+(level/1.5)*u*(1-u)*(1+.5*v)
        case "Q8-C": y,z = v*(1+level*u*u),1+level*u*u/2
        case "Q9-A": y = v+level*u*u*v*v/2
        case "Q9-B": x = u+4*level*u*(1-u)*v*(1-v)
        case "Q9-C": y,z = v+level*u*u*v*v/2,1+level*u*u
        case _: raise ValueError(family)
    return np.stack((x,y,z),axis=-1)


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
    u,v = x,y
    match family:
        case "T3-A": u = (x-l*y/2)/(1+l/2)
        case "T3-B":
            d = 1-l*x/2-l*y/4
            u,v = divide(x,d),divide(y,d)
        case "Q4-A": v = divide(y,1+l*x)
        case "Q4-B":
            z = divide(2,1+sqrt(1-4*l*x*y))
            u,v = x*z,y*z
        case "T6-A": u = invquadratic(x,1,l/2)
        case "T6-B": u = invquadratic(x,1+l*(1-y),-l)
        case "T6-C":
            u = invparabolic(x,l)
            v = y*(1+l*u*u)
        case "Q8-A": v = divide(y,1+l*x*x)
        case "Q8-B":
            d = l*(1+.5*y)/1.5
            u = invquadratic(x,1+d,-d)
        case "Q8-C":
            u = invparabolic(x,l/2)
            v = divide(y*(1+l*u*u/2),1+l*u*u)
        case "Q9-A": v = invquadratic(y,1,l*x*x/2)
        case "Q9-B":
            d = 4*l*y*(1-y)
            u = invquadratic(x,1+d,-d)
        case "Q9-C":
            u = invparabolic(x,l)
            v = invquadratic(y*(1+l*u*u),1,l*u*u/2)
        case _: raise ValueError(family)
    return np.stack((u,v),axis=-1)


def transform(family, level, element, uv, matrix, centre, cam):
    values = forward(family,level,uv)
    z=values[...,2]
    xy = (values[...,:2]@matrix.T + z[...,None]*(np.asarray(centre)-cam["principal"]-matrix@anchor(element)))
    return np.concatenate((xy/(cam["focal"]/cam["pitch"]),z[...,None]),axis=-1)


def norm_error(error,matrix):
    return np.linalg.norm(error@matrix.T,axis=-1)


def ref_checks(family,element):
    uv=tensor(element,17)
    for level in (min(p.C_LEVELS),0,max(p.C_LEVELS)):
        xyz=forward(family,level,uv)
        q=xyz[:,:2]/xyz[:,2,None]
        result=inverse(family,level,q)
        if np.max(np.linalg.norm((uv-result)*max(p.C_WIDTHS),axis=-1))>p.REFERENCE_ACCURACY:
            raise ValueError(f"independent inverse closure failed for {family}")
        interp=evaluate(polynomial(element,forward(family,level,NODES[element])),uv)
        if np.max(np.abs(interp-xyz))>p.REFERENCE_ACCURACY/max(p.C_WIDTHS):
            raise ValueError(f"independent interpolation failed for {family}")


def c1_settings(family,smoke):
    base = (500,p.C_BASE_LEVEL,30,1,p.CENTRE)
    if smoke:
        yield "deterministic",base
        return
    axes = (p.C_WIDTHS,p.C_LEVELS,p.C_ROTATIONS,p.C_RATIOS,p.C_POSITIONS)
    yield "deterministic",base
    for i,values in enumerate(axes):
        for value in values:
            if value!=base[i]:
                yield "deterministic",(*base[:i],value,*base[i+1:])
    seed = p.SEED+int.from_bytes(hashlib.sha256(family.encode()).digest()[:4],"little")
    cube=qmc.LatinHypercube(d=6,seed=seed).random(p.C_LHS)
    low=(np.log(min(p.C_WIDTHS)),min(p.C_LEVELS),min(p.C_ROTATIONS),min(p.C_RATIOS),*p.CENTRE)
    high=(np.log(max(p.C_WIDTHS)),max(p.C_LEVELS),max(p.C_ROTATIONS),max(p.C_RATIOS),*p.CORNER)
    for width,level,angle,ratio,x,y in qmc.scale(cube,low,high):
        yield "lhs",(np.exp(width),level,angle,ratio,(x,y))


@lru_cache
def raster_grid(size):
    return pixels(size)


def c1(case,i,element,family,level,matrix,centre,cam,mesh):
    q=anchor(element)+(raster_grid(cam["size"])-centre)@np.linalg.inv(matrix).T
    uv=inverse(family,level,q)
    xyz=forward(family,level,uv)
    forward_q=divide(xyz[...,:2],xyz[...,2,None])
    closure=norm_error(forward_q-q,matrix)
    valid=np.isfinite(uv).all(axis=-1)&(xyz[...,2]>0)&(closure<=p.REFERENCE_ACCURACY)
    signed_distance=distance_to_parent_boundary(element,uv)
    # Scale parent distance conservatively relative to the pixel-space map.
    boundary_tol=p.B1_BOUNDARY_TOL/max(np.linalg.norm(matrix,ord=2),1)
    ties=valid&(abs(signed_distance)<=boundary_tol)
    expected=valid&(signed_distance>=0)
    image=case.image([mesh],cam,fields=True)
    recovered=from_native(element,np.moveaxis(image[:2],0,-1))
    actual=image[2]==1
    both=actual&expected&~ties
    mat=norm_error(recovered[both]-uv[both],matrix)
    rec=forward(family,level,recovered[both])
    rp=norm_error(divide(rec[:,:2],rec[:,2,None])-q[both],matrix)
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
    for lens in (p.PIPELINE_LENSES[:1] if smoke else p.PIPELINE_LENSES):
        for family in names:
            yield lens,family,(500,p.C_BASE_LEVEL,30,1,p.CENTRE)
        if not smoke:
            for family in (names[0],names[-1]):
                for width,centre in ((50,p.CENTRE),(500,p.CORNER),(1000,p.CORNER)):
                    yield lens,family,(width,p.C_BASE_LEVEL,30,1,centre)
            yield lens,names[0],(500,0,30,1,p.CENTRE)


def c2(case,i,element,family,level,matrix,centre,cam,mesh):
    points=tensor(element,3 if case.smoke else p.C2_POINTS,p.C2_MARGIN)
    xyz=transform(family,level,element,points,matrix,centre,cam)
    projected=project(xyz,cam)
    cameras,probes=[],[]
    for uv,node,observed in zip(points,xyz,projected,strict=True):
        if not sensor(observed,cam["size"]):
            case.row(i,"SKIP_NOT_APPLICABLE",reason="off sensor",parent=uv,projected=observed)
            continue
        aligned,pixel,err=align(cam,node,observed)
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
        uv=from_native(element,image[:2])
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


def midside_offset_fraction(element, deformed, undeformed):
    corners = 3 if element.startswith("tri") else 4
    start = deformed[:corners]
    end = np.roll(start,-1,axis=0)
    offset = deformed[corners:2*corners] - (start+end)/2
    original = undeformed[:corners]
    lengths = np.linalg.norm(np.roll(original,-1,axis=0)-original,axis=1)
    return float(np.max(np.linalg.norm(offset,axis=1)/lengths))


def jobs(case):
    excluded = []
    candidate_id = 0
    peak_level = max(map(abs,p.C_LEVELS)) if case.case=="C1" else abs(p.C_BASE_LEVEL)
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
            matrix=rotation(angle)@np.diag((width,width/ratio))
            requested_level = level
            maximum_offset = None
            if element in p.HIGH_ORDER:
                undeformed = transform(family,0,element,NODES[element],matrix,centre,cam)
                if family in p.C_RESCALED_MIDSIDE_FAMILIES:
                    # These manufactured nodal maps are affine in deformation,
                    # so one scale applies to both signs and the entire local sweep.
                    at_peak = transform(family,peak_level,element,NODES[element],matrix,centre,cam)
                    peak_offset = midside_offset_fraction(element,at_peak,undeformed)
                    target = p.C_MAX_MIDSIDE_OFFSET_FRACTION-p.C_MIDSIDE_ROUNDOFF_MARGIN
                    if peak_offset > target:
                        level *= target/peak_offset
                        settings = (width,level,angle,ratio,centre)
                nodes = transform(family,level,element,NODES[element],matrix,centre,cam)
                maximum_offset = midside_offset_fraction(element,nodes,undeformed)
                if maximum_offset > p.C_MAX_MIDSIDE_OFFSET_FRACTION:
                    excluded.append(dict(candidate_id=candidate,element=element,family=family,
                                         study=study,settings=settings,lens=lens,
                                         max_midside_offset_fraction=maximum_offset,
                                         limit=p.C_MAX_MIDSIDE_OFFSET_FRACTION))
                    continue
            else:
                nodes = transform(family,level,element,NODES[element],matrix,centre,cam)
            mesh=scene_mesh(element,nodes)
            condition=lens_condition(cam,nodes[:,:2]/nodes[:,2,None])
            i=case.config(candidate_id=candidate,element=element,family=family,study=study,settings=settings,
                          camera=cam,lens=lens,mesh=mesh,tolerance_px=p.ACCURACY,
                          requested_deformation=requested_level,
                          max_midside_offset_fraction=maximum_offset,sampled_lens_condition=condition)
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
