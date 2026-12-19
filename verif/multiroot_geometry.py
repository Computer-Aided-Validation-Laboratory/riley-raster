# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Independent D geometry population, topology measurements and ray sampling."""
import hashlib
import json
from itertools import product
from pathlib import Path

import numpy as np
from scipy.ndimage import label
from scipy.optimize import brentq
from scipy.stats import qmc

import verif_params as p
from reference import (NODES, anchor, derivatives, domain, evaluate,
                       polynomial, rotation, tensor)

FOCAL_PX = p.FOCAL/p.PITCH
MIDSIDE_BULGE_LIMITS = json.loads(Path(__file__).with_name("midside_bulge_limits.json").read_text())
MIDSIDE_LIMIT_ROUNDOFF = 64 * np.finfo(float).eps


def stream_seed(*parts):
    return p.SEED+int.from_bytes(hashlib.sha256(repr(parts).encode()).digest()[:8],"little")


def matrix(element, width, aspect, depth_ratio, roll=0):
    scale=width/FOCAL_PX
    depth=depth_ratio*scale
    transverse=width*depth/FOCAL_PX
    return transverse,rotation(roll)@np.diag((transverse,transverse/aspect)),depth


def manufactured(element,family,width=500,aspect=1,depth_ratio=5,angle=0,fold=.25,roll=0,
                 depth_stretch=1):
    uv=NODES[element]
    scale,transform,z0=matrix(element,width,aspect,depth_ratio,roll)
    info=dict(family=family,width_px=width,aspect=aspect,depth_ratio=depth_ratio,
              fold_parameter=fold,angle_deg=angle,roll_deg=roll)
    if family=="control":
        xy=(uv-anchor(element))@transform.T
        return np.column_stack((xy,np.full(len(uv),z0))),info
    if family=="D":
        roots=np.array((-.70,-.13,.83))*fold/.25
        parent_scale=3.
        v_anchor=.4
        u_scale=4.
        u_shift=.12
        v=parent_scale*(uv[:,1]-v_anchor)
        u=u_scale*uv[:,0]-u_shift
        z=z0+scale*.25*v
        lam=-sum(roots[i]*roots[j] for i,j in ((0,1),(0,2),(1,2)))
        mu=np.prod(roots)
        xy=np.column_stack((u-v*v,u*v-lam*v-mu))@transform.T
        info.update(analytic_roots=roots,analytic_parent_scale=parent_scale,
                    analytic_v_anchor=v_anchor,analytic_u_scale=u_scale,analytic_u_shift=u_shift)
        # Stretch the linear depth coordinate so the edge chords are longer.
        # The projection is uniformly scaled and the analytic cusp ray stays at zero.
        info["depth_stretch"] = depth_stretch
        return np.column_stack((xy,z*depth_stretch)),info
    # Affine coordinates before the quadratic bend preserve each polynomial space.
    along,across=((uv-(.5,.5))@rotation(angle).T).T
    if family=="B":
        along+=.23
    shifted=across+.5
    z=z0+.35*scale*shifted
    xy=np.column_stack((along,(shifted-fold)**2))@transform.T
    # Recentring in raster space is an affine shear in 3D.
    mid=(xy/z[:,None]).mean(axis=0)
    xy-=z[:,None]*mid
    info.update(analytic_mid=mid,analytic_depth=z0,analytic_scale=scale,
                analytic_transform=transform)
    return np.column_stack((xy,z)),info


def interior_fold(element,family,constant):
    # Use a graph Z(X,Y) whose perspective-facing numerator is
    # Z-X*dZ/dX-Y*dZ/dY. Build that polynomial with an interior minimum
    # at (1,1) and positive values on the parent boundary. Linear or
    # affine shears of the camera coordinates preserve physical injectivity.
    uv=NODES[element]
    lower,upper=(.65,1.35) if family=="E" else (.73,1.45)
    x,y=(lower+(upper-lower)*uv).T
    if element=="quad8":
        quadratic=x*x+y*y-5*x*y
        higher=x*x*y+x*y*y
        degree=3
    else:
        quadratic=x*x+y*y-4*x*y
        higher=x*x*y*y
        degree=4
    z=constant-quadratic-higher/(degree-1)
    # Keep transverse coordinates affine to retain the graph's straight edges
    # in XY. Doubling XY scales the projection without changing the fold topology.
    xy=2*np.column_stack((x,y))
    return np.column_stack((xy,z)),dict(family=family,interior_constant=constant,
                                      graph_degree=degree,base_interval=(lower,upper))


def random_geometry(element, vector, severe):
    # Local XY is nominally affine, Z receives independent corner/midside warpage.
    # Rigid rotation and scale are applied after the planar injectivity check.
    uv=NODES[element]
    count=len(uv)
    aspect=1+4*vector[0]
    shear=vector[1]-.5
    distance=2*25**vector[2]
    width=5*200**vector[3]
    inclination=(35+53*vector[4]) if severe else 60*vector[4]
    azimuth=360*vector[5]
    roll=360*vector[6]
    local=uv-anchor(element)
    local=local @ np.array(((1,0),(shear,1/aspect)))
    variations=(2*vector[7:7+count*3]-1).reshape(count,3)
    limits=p.F_STRESS_RANGES if severe else p.F_ORDINARY_RANGES
    local=np.column_stack((local,np.zeros(count)))
    planar_amplitude=limits[1]
    corner_count=3 if element.startswith("tri") else 4
    local[:corner_count,:2]+=limits[0]*variations[:corner_count,:2]/aspect
    local[corner_count:,:2]+=planar_amplitude*variations[corner_count:,:2]/aspect
    local[:,2]=limits[2]*variations[:,2]
    scale=width*distance/FOCAL_PX
    y=np.deg2rad(inclination)
    tilt=np.array(((np.cos(y),0,np.sin(y)),(0,1,0),(-np.sin(y),0,np.cos(y))))
    az=np.eye(3)
    az[:2,:2]=rotation(azimuth)
    rot=np.eye(3)
    rot[:2,:2]=rotation(roll)
    transform=rot@tilt@az
    nodes=(local@transform.T)*scale+(0,0,distance*scale)
    info=dict(family="lhs",projected_width_px=FOCAL_PX*np.ptp(nodes[:,0]/nodes[:,2]),aspect=aspect,shear=shear,width_px=width,depth_ratio=distance,
              inclination_deg=inclination,azimuth_deg=azimuth,roll_deg=roll,scale=scale,
              quality="stress" if severe else "ordinary",candidate_vector=vector)
    return nodes, info, transform


def geometry_midside_offsets(element, nodes, parameters):
    if element not in MIDSIDE_BULGE_LIMITS:
        return dict(max_midside_offset_fraction=0.0, max_inward_bulge_fraction=0.0)

    corners = 3 if element == "tri6" else 4
    start = nodes[:corners]
    end = np.roll(start, -1, axis=0)
    midpoints = (start + end) / 2
    offsets = nodes[corners:2 * corners] - midpoints

    # Orient each chord's transverse direction toward the corner centroid.
    edges = end - start
    tangent = edges / np.linalg.norm(edges, axis=1, keepdims=True)
    inward = start.mean(axis=0) - midpoints
    inward -= np.sum(inward * tangent, axis=1, keepdims=True) * tangent
    inward /= np.linalg.norm(inward, axis=1, keepdims=True)

    original = start
    if "candidate_vector" in parameters:
        vector = np.array(parameters["candidate_vector"], copy=True)
        vector[7:] = .5  # Keep the pose and shape, with nodal perturbations zeroed.
        baseline, _, _ = random_geometry(element, vector, severe=False)
        original = baseline[:corners]
    lengths = np.linalg.norm(np.roll(original, -1, axis=0) - original, axis=1)
    return dict(
        max_midside_offset_fraction=float(np.max(np.linalg.norm(offsets, axis=1) / lengths)),
        max_inward_bulge_fraction=float(max(np.max(np.sum(offsets * inward, axis=1) / lengths), 0.0)),
    )


def exceeds_midside_limits(element, offsets):
    limits = MIDSIDE_BULGE_LIMITS.get(element)
    if limits is None:
        return False
    # Keep the existing magnitude cap for outward and mixed 3D offsets.
    return not (
        offsets["max_midside_offset_fraction"] <= limits["outward"] + MIDSIDE_LIMIT_ROUNDOFF
        and offsets["max_inward_bulge_fraction"] <= limits["inward"] + MIDSIDE_LIMIT_ROUNDOFF
    )


def planar_certificate(element, nodes):
    """Bound the symmetric preconditioned planar Jacobian over the full domain."""
    poly=polynomial(element,nodes[:,:2])
    powers,coeffs=poly
    baseline=derivatives(poly,anchor(element))
    if abs(np.linalg.det(baseline))<1e-15:
        return -np.inf
    precondition=np.linalg.inv(baseline)
    coefficients=coeffs@precondition.T
    # On [0,1]^2, all monomials are bounded by one. Bound the
    # per-coordinate Hessian to extend regular lattice checks globally.
    first=np.zeros((2,2,2))
    for i in range(2):
        for j in range(2):
            multiplier=powers[:,i]*(powers[:,j]-(i==j))
            first[:,:,i][:,j]=np.abs(coefficients).T@multiplier
    lipschitz=sum(np.linalg.norm(first[:,:,i],ord=2) for i in range(2))
    for grid in (9,17,33):
        jac=precondition@derivatives(poly,tensor(element,grid))
        lower=np.min(np.linalg.eigvalsh((jac+np.swapaxes(jac,-1,-2))/2)[...,0])
        bound=lower-lipschitz/(grid-1)
        if bound>0 or lower<=0:
            return float(bound)
    return float(bound)


def facing(poly,uv):
    xyz=evaluate(poly,uv)
    jac=derivatives(poly,uv)
    # Reversing native parent axes and converting camera axes makes + projected
    # canonical Jacobian correspond to a front-facing native normal.
    normal=np.cross(jac[...,0],jac[...,1])
    return np.sum(normal*xyz,axis=-1)/(np.linalg.norm(normal,axis=-1)*np.linalg.norm(xyz,axis=-1))


def topology(element,poly,grid):
    if element.startswith("tri"):
        return False,False
    uv=tensor(element,grid)
    front=facing(poly,uv).reshape(grid,grid)>0
    if not (front[0].all() and front[-1].all() and front[:,0].all() and front[:,-1].all()):
        return False,False
    components,count=label(~front)
    if count==0:
        return False,False
    at_centre=components[grid//2,grid//2]>0
    return bool(at_centre),bool(not at_centre)


def validate(element,nodes,scale,transform=None):
    if not np.isfinite(nodes).all() or len(np.unique(nodes,axis=0))!=len(nodes):
        return "nonfinite or duplicate nodes",{}
    poly=polynomial(element,nodes)
    # Convex-domain global injectivity certificate in local XY when available.
    # Manufactured A–D are injective in their independent coordinate/depth pair.
    margin=None
    if transform is not None:
        local=(nodes-nodes.mean(axis=0))@transform
        margin=planar_certificate(element,local)
        if margin<=0:
            return "planar global injectivity certificate inconclusive",dict(certificate_margin=margin)
    min_z,min_singular,min_area=np.inf,np.inf,np.inf
    levels=[]
    for grid in p.F_VALIDITY_GRIDS:
        uv=tensor(element,grid)
        pts=evaluate(poly,uv)
        jac=derivatives(poly,uv)
        metric=np.swapaxes(jac,-1,-2)@jac
        singular=np.sqrt(np.maximum(np.linalg.eigvalsh(metric),0))/scale
        min_z=min(min_z,pts[:,2].min())
        min_singular=min(min_singular,singular[:,0].min())
        min_area=min(min_area,np.prod(singular,axis=1).min())
        faces=facing(poly,uv)
        levels.append(dict(grid=grid,back_facing_fraction=np.mean(faces<0),
                           centred_or_off_centre=topology(element,poly,grid)))
    metrics=dict(min_depth_m=min_z,min_scaled_singular=min_singular,min_scaled_area=min_area,
                 certificate_margin=margin,validity_levels=levels,
                 back_facing_fraction=levels[-1]["back_facing_fraction"])
    if min_z<=0 or min_singular<p.F_MIN_SINGULAR:
        return "invalid depth or singular physical surface",metrics
    return None,metrics


def deterministic(element,smoke):
    if element not in p.HIGH_ORDER:
        yield manufactured(element,"control")
        return
    for family in ("control","A","B","C","D"):
        angle={"B":45,"C":30}.get(family,0)
        if family == "D":
            yield manufactured(element,family,angle=angle,depth_stretch=32)
        elif smoke and family in ("A","C"):
            yield manufactured(element,family,angle=angle,aspect=5 if family=="A" else 2)
        else:
            yield manufactured(element,family,angle=angle)
        if family=="control" or smoke:
            continue
        sweeps={"width":p.F_PIXEL_WIDTHS,"aspect":p.F_ASPECTS,
                "depth_ratio":p.F_DEPTH_RATIOS}
        if family in ("A","B","C"):
            sweeps.update(angle=p.F_FOLD_ANGLES,fold=p.F_FOLD_LOCATIONS)
        baseline=dict(width=500,aspect=1,depth_ratio=5,angle=angle,fold=.25)
        for key,levels in sweeps.items():
            for value in levels:
                if value!=baseline[key]:
                    yield manufactured(element,family,**dict(baseline,**{key:value}))
        # Interacting variations complement the deterministic one-factor sweeps.
        lhs=qmc.LatinHypercube(4,seed=stream_seed(element,family,"deterministic")).random(p.F_FAMILY_LHS)
        for w,a,z,f in lhs:
            yield manufactured(element,family,width=5*200**w,aspect=1+4*a,depth_ratio=2*25**z,
                               angle=angle,fold=.03+.7*f if family!="D" else .25)
    if element in ("quad8","quad9"):
        for tag,constants in (("E",(.98,.995)),("F",(.998,.9995))):
            for constant in constants[:1] if smoke else constants:
                yield interior_fold(element,tag,constant)


def fold_points(element,poly,count):
    nodes=tensor(element,17)
    faces=facing(poly,nodes)
    pairs=[]
    # Find sign changes between neighbours on the parent lattice.
    lookup={tuple(uv):i for i,uv in enumerate(nodes)}
    for i,uv in enumerate(nodes):
        for step in ((1/16,0),(0,1/16)):
            j=lookup.get(tuple(uv+step))
            if j is not None and faces[i]*faces[j]<0:
                pairs.append((uv,nodes[j]))
    if not pairs:
        return np.empty((0,2))
    out=[]
    for i in np.linspace(0,len(pairs)-1,min(len(pairs),max(3,count)),dtype=int):
        a,b=pairs[i]
        try:
            t=brentq(lambda t:facing(poly,a+(b-a)*t),0,1)
        except ValueError:
            # At a near-zero lattice value, batched and scalar evaluation
            # can round to opposite signs. This pair has no resolved bracket.
            continue
        root=a+(b-a)*t
        direction=(b-a)/np.linalg.norm(b-a)
        for offset in (-.005,.005,-.0001,.0001):
            uv=root+offset*direction
            if domain(element,uv,1e-7):
                out.append(uv)
    return np.asarray(out).reshape(-1,2)


def targets(element,nodes,info,count,index):
    poly=polynomial(element,nodes)
    rng=np.random.default_rng(stream_seed(element,index,"rays"))
    sample=rng.random((2*count,2))
    if element.startswith("tri"):
        reflected=sample.sum(axis=1)>1
        sample[reflected]=1-sample[reflected]
    uv=sample[:count//2]
    edge_sample=sample[count//2:]
    # Move a distinct set of points to an interior strip near each parent edge.
    r=np.arange(len(edge_sample))%(3 if element.startswith("tri") else 4)
    for i,values in enumerate(edge_sample):
        distance=10**rng.uniform(-5,-2)
        if r[i]<2:
            values[r[i]]=distance
        elif element.startswith("tri"):
            values[:]*=(1-distance)/values.sum()
        else:
            values[r[i]-2]=1-distance
    fine=tensor(element,33)
    xyz=evaluate(poly,fine)
    box=xyz[:,:2]/xyz[:,2,None]
    lo,hi=box.min(axis=0),box.max(axis=0)
    margin=.04*(hi-lo)
    out=[]
    if info["family"]=="D":
        out.append((np.zeros(2),"analytic_cusp"))
    folds=fold_points(element,poly,max(1,count//16))
    budget=min(count//4,len(folds))
    for kind,pts in (("near_fold",folds[:budget]),("near_edge",edge_sample[:count//8]),("forward",uv)):
        xyz=evaluate(poly,pts)
        out.extend((q,kind) for q in xyz[:,:2]/xyz[:,2,None])
    out.extend((q,"projected_box") for q in rng.uniform(lo-margin,hi+margin,(count-len(out),2)))
    return out


def population(element,smoke, rejects=None):
    if rejects is None:
        rejects={}
    for nodes,info in deterministic(element,smoke):
        scale=np.max(np.ptp(nodes,axis=0))
        reason,metrics=validate(element,nodes,scale)
        if reason:
            raise ValueError(f"invalid manufactured geometry: {reason}, {info}, {metrics}")
        if info["family"] in ("E","F"):
            index=int(info["family"]=="F")
            if not all(level["centred_or_off_centre"][index] for level in metrics["validity_levels"]):
                raise ValueError(f"interior fold topology did not match {info}: {metrics}")
        yield nodes,dict(info,quality="deterministic",**metrics)
    if element not in p.HIGH_ORDER:
        return
    goal=p.F_SMOKE_GEOMETRIES if smoke else p.F_ACCEPTED
    accepted=0
    seeds={}
    for batch in range(p.F_ATTEMPT_FACTOR):
        seed=stream_seed(element,batch,"geometry")
        vectors=qmc.LatinHypercube(7+3*len(NODES[element]),seed=seed).random(goal)
        for candidate,vector in enumerate(vectors):
            severe=(candidate+batch)%2==1
            nodes,info,transform=random_geometry(element,vector,severe)
            offsets = geometry_midside_offsets(element, nodes, info)
            if exceeds_midside_limits(element, offsets):
                reason = "midside displacement exceeds limit"
                rejects[reason] = rejects.get(reason, 0) + 1
                continue
            reason,metrics=validate(element,nodes,info["scale"],transform)
            if reason:
                rejects[reason]=rejects.get(reason,0)+1
                continue
            info.update(seed=seed,batch=batch,candidate=candidate,acceptance_index=accepted,**metrics)
            for tag,t in zip(("E","F"),np.asarray([row["centred_or_off_centre"]
                                                     for row in info["validity_levels"]]).all(axis=0)):
                if t and tag not in seeds:
                    seeds[tag]=(nodes,dict(info,family=tag,quality="deterministic interior-fold seed"))
            yield nodes,info
            accepted+=1
            if accepted==goal:
                for item in seeds.values():
                    yield item
                return rejects
    raise ValueError(f"{element}: accepted {accepted}/{goal}; rejection counts: {rejects}")
