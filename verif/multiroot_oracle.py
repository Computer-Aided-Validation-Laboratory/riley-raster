# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Independent all-root numerical oracle for the D pinhole study."""
from functools import lru_cache

import numpy as np
from scipy.optimize import root

import verif_params as p
from multiroot_geometry import FOCAL_PX, facing
from reference import (NODES, anchor, derivatives, distance_to_parent_boundary, domain,
                       evaluate, monomials, polynomial, rotation, tensor)


@lru_cache
def start_grid(element, n):
    return np.unique(np.vstack((tensor(element,n),NODES[element],anchor(element))),axis=0)


def horner_matrix(poly):
    powers,coef=poly
    matrix=np.zeros((3,3,3))
    matrix[powers[:,0],powers[:,1]]=coef
    return matrix


def seed_iterations(matrix, rays, seeds, focal_px=FOCAL_PX):
    """Newton equations X-aZ, Y-bZ for each ray and independent seed."""
    coefficients=matrix[None,:,:,:2]-matrix[None,:,:,2,None]*rays[:,None,None,:]
    ray_id=np.repeat(np.arange(len(rays)),len(seeds))
    u,v=np.tile(seeds,(len(rays),1)).T
    converged=np.zeros((len(rays),len(seeds),2))
    converged.fill(np.nan)
    seed_id=np.tile(np.arange(len(seeds)),len(rays))
    tolerance=p.F_ORACLE_TOL/focal_px
    depth_scale=max(abs(matrix[0,0,2]),1e-12)
    for _ in range(p.F_ORACLE_ITERATIONS):
        if not len(u):
            break
        # Keep one copy of the small coefficient matrix per ray, not per seed.
        a,b,c,d,e,f,g,h,i=(coefficients[ray_id,j,k] for j,k in
                          ((0,0),(0,1),(0,2),(1,0),(1,1),(1,2),(2,0),(2,1),(2,2)))
        uc,vc=u[:,None],v[:,None]
        A=a+vc*(b+vc*c)
        B=d+vc*(e+vc*f)
        C=g+vc*(h+vc*i)
        R=A+uc*(B+uc*C)
        U=B+2*uc*C
        V=b+2*vc*c+uc*(e+2*vc*f+uc*(h+2*vc*i))
        done=np.max(np.abs(R),axis=1)<=tolerance*depth_scale/32
        converged[ray_id[done],seed_id[done]]=np.column_stack((u[done],v[done]))
        det=U[:,0]*V[:,1]-U[:,1]*V[:,0]
        keep=(~done)&np.isfinite(det)&(np.abs(det)>1e-28*depth_scale**2)
        if not keep.any():
            break
        du=(R[keep,0]*V[keep,1]-R[keep,1]*V[keep,0])/det[keep]
        dv=(U[keep,0]*R[keep,1]-U[keep,1]*R[keep,0])/det[keep]
        step=np.maximum(1,np.maximum(np.abs(du),np.abs(dv)))
        u,v=u[keep]-du/step,v[keep]-dv/step
        ray_id,seed_id=ray_id[keep],seed_id[keep]
        within=(np.maximum(np.abs(u),np.abs(v))<4)&np.isfinite(u)&np.isfinite(v)
        u,v,ray_id,seed_id=u[within],v[within],ray_id[within],seed_id[within]
    return converged


def select_roots(element,poly,ray,seeds,focal_px=FOCAL_PX):
    if not len(seeds):
        return np.empty((0,2))
    eligible=seeds[np.isfinite(seeds).all(axis=1)&domain(element,seeds,-p.F_PARENT_TOL)]
    if not len(eligible):
        return np.empty((0,2))
    xyz=evaluate(poly,eligible)
    residual=focal_px*np.linalg.norm(xyz[:,:2]/xyz[:,2,None]-ray,axis=1)
    order=np.argsort(residual,kind="stable")
    uv,residual,xyz=eligible[order],residual[order],xyz[order]
    valid=(xyz[:,2]>0)&(residual<=p.F_ORACLE_TOL)
    uv=uv[valid]
    found=[]
    while len(uv):
        candidate=uv[0]
        found.append(candidate)
        uv=uv[np.linalg.norm(uv-candidate,axis=1)>p.F_MERGE]
    return np.asarray(found).reshape(-1,2)


def describe(poly,ray,candidates,focal_px=FOCAL_PX):
    if not len(candidates):
        return []
    xyz=evaluate(poly,candidates)
    residual=focal_px*np.linalg.norm(xyz[:,:2]/xyz[:,2,None]-ray,axis=1)
    cosine=facing(poly,candidates)
    order=np.argsort(xyz[:,2],kind="stable")
    return [dict(xi=float(candidates[i,0]),eta=float(candidates[i,1]),depth=float(xyz[i,2]),
                 facing_cosine=float(cosine[i]),front_facing=bool(cosine[i]>0),
                 reprojection_error_px=float(residual[i])) for i in order]


def scipy_audit(element,poly,ray,seeds,focal_px=FOCAL_PX):
    def equations(uv):
        xyz=evaluate(poly,np.asarray(uv))
        return xyz[:2]-ray*xyz[2]

    def jacobian(uv):
        jac=derivatives(poly,np.asarray(uv))
        return jac[:2]-ray[:,None]*jac[2]

    values=[root(equations,start,jac=jacobian,tol=1e-12).x for start in seeds]
    return select_roots(element,poly,ray,np.asarray(values),focal_px)


def match(old,new):
    if len(old)!=len(new):
        return False
    return all(np.linalg.norm([a["xi"]-b["xi"],a["eta"]-b["eta"]])<=p.F_MERGE
               and a["front_facing"]==b["front_facing"]
               for a,b in zip(old,new,strict=True))


def flags(element,roots):
    if not roots:
        return []
    parent=np.asarray([(item["xi"],item["eta"]) for item in roots])
    depths=np.asarray([item["depth"] for item in roots])
    result=[]
    if np.min(abs(distance_to_parent_boundary(element,parent))) < p.F_PARENT_TOL*10:
        result.append("near parent boundary")
    if min(abs(item["facing_cosine"]) for item in roots)<1e-8:
        result.append("near tangency")
    if len(roots)>1 and np.min(np.diff(depths))<p.F_DEPTH_TOL:
        result.append("near depth tie")
    return result


def rays_oracle(element,nodes,rays,strategies,info, *, grids=p.F_SEED_GRIDS):
    focal_px=info.get("focal_px",FOCAL_PX)
    poly=polynomial(element,nodes)
    matrix=horner_matrix(poly)
    answers=[None]*len(rays)
    history=[[] for _ in rays]
    active=np.arange(len(rays))
    accum=[np.empty((0,2)) for _ in rays]
    previous=[None]*len(rays)
    for level,grid in enumerate(grids):
        if not len(active):
            break
        remaining=[]
        seeds=start_grid(element,grid)
        # Cap work packets as the grid grows rather than multiplying a fine
        # grid by the largest deterministic ray batch.
        width=max(1,65536//len(seeds))
        for offset in range(0,len(active),width):
            batch=active[offset:offset+width]
            candidates=seed_iterations(matrix,rays[batch],seeds, focal_px)
            for row,i in enumerate(batch):
                current=select_roots(element,poly,rays[i],candidates[row], focal_px)
                union=select_roots(element,poly,rays[i],np.concatenate((current,accum[i])), focal_px)
                found=describe(poly,rays[i],current, focal_px)
                roots=describe(poly,rays[i],union, focal_px)
                issues=flags(element,roots)
                same=previous[i] is not None and match(previous[i],found) and match(found,roots)
                history[i].append(dict(grid=grid,seed_count=len(seeds),root_count=len(found),
                                       union_root_count=len(roots),stable=same,flags=issues))
                previous[i]=found
                accum[i]=union
                if same and (not issues or level>=2):
                    answers[i]=oracle_answer(roots,grid,issues,history[i])
                else:
                    remaining.append(i)
        active=np.asarray(remaining,int)
    for i in active:
        audited=scipy_audit(element,poly,rays[i],start_grid(element,5), focal_px)
        history[i].append(dict(scipy_audit_roots=describe(poly,rays[i],audited, focal_px)))
        answers[i]=oracle_answer(None,grids[-1],["root sets failed stability check"],history[i])
    for i,kind in enumerate(strategies):
        if kind=="analytic_cusp":
            expected=[]
            for v in info["analytic_roots"]:
                uv=((v*v+info["analytic_u_shift"])/info["analytic_u_scale"],
                    v/info["analytic_parent_scale"]+info["analytic_v_anchor"])
                if domain(element,np.asarray(uv),-p.F_PARENT_TOL):
                    expected.append(uv)
        elif "fold_axis" in info:
            from multiroot_population import analytic_strip_roots
            expected=analytic_strip_roots(element,rays[i],info)
        elif info["family"] in ("A","B","C"):
            expected=analytic_fold(element,rays[i],info)
        else:
            continue
        exact=describe(poly,rays[i],np.asarray(expected).reshape(-1,2), focal_px)
        current=answers[i]
        if current["roots"] is not None and match(current["roots"],exact):
            current["oracle_status"]="analytic"
        else:
            current["oracle_status"]="unresolved"
            current["roots"]=None
            current["nearest_root_index"]=None
            current["nearest_front_root_index"]=None
            current["issues"]=["analytic manufactured-root check disagrees"]
        current["history"].append(dict(analytic_roots=exact))
    qualify_answers(element, nodes, rays, answers, focal_px)
    return answers


def qualify_answers(element, nodes, rays, answers, focal_px=FOCAL_PX):
    """Reject apparently distinct roots within their numerical uncertainty."""
    limits = {"tri3": 1, "quad4": 2, "tri6": 4, "quad8": 8, "quad9": 8}
    groups = [(i, answer["roots"]) for i, answer in enumerate(answers)
              if answer["roots"] is not None and len(answer["roots"]) > 1]
    if not groups:
        return
    poly = polynomial(element, nodes)
    parent = np.array([(entry["xi"], entry["eta"]) for _, roots in groups for entry in roots])
    target = np.repeat(np.asarray(rays)[[i for i, _ in groups]], [len(roots) for _, roots in groups], axis=0)
    depth = np.array([entry["depth"] for _, roots in groups for entry in roots])
    residual = np.array([entry["reprojection_error_px"] for _, roots in groups for entry in roots])
    jac = derivatives(poly, parent)
    jac = (jac[:, :2] - target[..., None] * jac[:, 2, None]) * (focal_px / depth[:, None, None])
    singular = np.linalg.svd(jac, compute_uv=False)[:, 1]
    powers, coefficients = poly
    masses = monomials(parent, powers) @ np.abs(coefficients)
    residual_mass = (masses[:, :2] + np.abs(target) * masses[:, 2, None]) * (focal_px / depth[:, None])
    rounding = 16 * np.finfo(float).eps * np.linalg.norm(residual_mass, axis=1)
    uncertainty = np.divide(residual + rounding, singular,
                            out=np.full_like(singular, np.inf), where=singular > 0)
    start = 0
    for i, roots in groups:
        stop = start + len(roots)
        position, radius = parent[start:stop], uncertainty[start:stop]
        start = stop
        a, b = np.triu_indices(len(roots), k=1)
        separation = np.linalg.norm(position[a] - position[b], axis=1)
        overlaps = separation <= 4 * (radius[a] + radius[b])
        if len(roots) <= limits[element] and not overlaps.any():
            continue
        answer = answers[i]
        issue = ("root count exceeds polynomial intersection bound" if len(roots) > limits[element]
                 else "root uncertainty intervals overlap")
        answer["history"].append(dict(unqualified_roots=roots, root_uncertainty_parent=radius.tolist(),
                                      qualification=issue))
        answer.update(roots=None, oracle_status="unresolved", issues=[issue],
                      nearest_root_index=None, nearest_front_root_index=None)


def analytic_fold(element,ray,info):
    rotated=np.linalg.solve(info["analytic_transform"],ray+info["analytic_mid"])
    z0=info["analytic_depth"]
    h=.35*info["analytic_scale"]
    fold=info["fold_parameter"]
    b=-2*fold-rotated[1]*h
    c=fold**2-rotated[1]*z0
    disc=b*b-4*c
    if disc<0:
        return []
    stable=-.5*(b+np.copysign(np.sqrt(disc),b))
    roots=(stable,c/stable) if stable!=0 else (0,)
    recovered=[]
    rot=rotation(info["angle_deg"])
    for shifted in roots:
        along=rotated[0]*(z0+h*shifted)-(.23 if info["family"]=="B" else 0)
        uv=np.asarray((along,shifted-.5))@rot+(.5,.5)
        if domain(element,uv,-p.F_PARENT_TOL) and not any(np.linalg.norm(uv-old)<p.F_MERGE for old in recovered):
            recovered.append(uv)
    return recovered


def oracle_answer(roots,grid,issues,history):
    nearest_front=next((i for i,value in enumerate(roots or ()) if value["front_facing"]),-1)
    return dict(roots=roots,oracle_grid=grid,history=history,issues=issues,
                oracle_status="unresolved" if roots is None else "stable",
                nearest_root_index=None if roots is None else 0 if roots else -1,
                nearest_front_root_index=None if roots is None else nearest_front)
