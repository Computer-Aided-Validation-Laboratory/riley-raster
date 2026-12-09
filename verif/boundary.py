"""Independent boundary masks and manufactured principal-point brackets."""
import hashlib
import itertools
import numpy as np
from scipy.optimize import brentq

import verif_params as p
from common import camera, csv_rows
from reference import (NODES, align, anchor, evaluate, lens_condition, lens_jacobian,
                       polynomial, project, rotation, scene_mesh, sensor)


def configurations(element, smoke):
    high = element in p.HIGH_ORDER
    families = "ABCDE" if high else "ABE"
    if element == "quad9":
        families += "F"
    base = (p.B_DEFAULT_WIDTH, p.B_DEFAULT_ANGLE, p.CENTRE, p.B_SHEARS[0], p.B_BULGES[1])
    for family in families:
        family_base = base
        if family == "D" and element == "tri6":
            family_base = (*base[:-1], p.B_TRI_INWARD_BULGE_MAX)
        width, angle, position, shear, bulge = family_base
        variations = [(w,angle,position,shear,bulge) for w in p.B_WIDTHS] if family != "F" else [base]
        if family == "A":
            variations += [(width,a,position,shear,bulge) for a in p.B_ROTATIONS if a != angle]
        if family in "AC":
            variations.append((width,angle,p.CORNER,shear,bulge))
        if family == "B":
            variations.append((width,angle,position,p.B_SHEARS[1],bulge))
        if family in "CD":
            variations.append((width,angle,position,shear,p.B_BULGES[0]))
        for values in ([family_base] if smoke else variations):
            yield "none", family, values
    for lens in (p.PIPELINE_LENSES[:1] if smoke else p.PIPELINE_LENSES):
        for family,position in itertools.product(("A","C" if high else "B"), (p.CENTRE,p.CORNER)):
            yield lens, family, (base[0],base[1],position,*base[3:])
        yield lens, "E", base
        for width in (p.B_DIST_WIDTHS[0], p.B_DIST_WIDTHS[-1]):
            yield lens, "C" if high else "B", (width,base[1],p.CORNER,*base[3:])


def nodes_for(element, family, settings, cam):
    width, angle, centre, shear, bulge = settings
    parent = NODES[element]
    xy = parent - anchor(element)
    corners = 4
    if element.startswith("tri"):
        corners = 3
        xy = xy @ np.array(((1, 0), (.5, np.sqrt(3) / 2)))
    if family == "B":
        xy[:, 0] += shear * xy[:, 1]
    if element in p.HIGH_ORDER and family in "CDE":
        vertices = xy[:corners]
        sides = np.roll(vertices, -1, axis=0) - vertices
        normals_scaled_by_length = sides[:, (1, 0)] * (1, -1)
        offset = -bulge if family == "D" else bulge
        xy[corners:2*corners] += offset * normals_scaled_by_length
    if family == "F":
        xy[-1, 0] += p.B_CENTRE_BUBBLE

    focal_px = cam["focal"] / cam["pitch"]
    turn = rotation(angle)
    offset = (np.asarray(centre) - cam["principal"]) / focal_px
    transverse = xy * width / focal_px
    z_delta = np.zeros(len(xy))
    if family == "E":
        inclination = np.deg2rad(p.B_INCLINATION)
        z_delta = -transverse[:, 0] * np.sin(inclination)
        transverse[:, 0] *= np.cos(inclination)
    transverse = transverse @ turn.T

    def place(scale):
        depth = 1 + scale * z_delta
        return np.column_stack((scale * transverse + depth[:, None] * offset, depth))

    # Fit the full projected boundary, with room for the half-pixel probe shifts.
    samples = np.linspace(0, 1, 513)
    size = np.asarray(cam["size"])

    def clearance(scale):
        nodes = place(scale)
        boundary = np.concatenate([curve(edge, samples)[0] for edge in edges(element, nodes)])
        raster = project(boundary, cam)
        return min(raster.min(), (size - raster).min()) - p.B_FRAME_MARGIN_PX

    if clearance(1) >= 0:
        return place(1)
    return place(brentq(clearance, 0, 1))


def edges(element, nodes):
    corners = 3 if element.startswith("tri") else 4
    for i in range(corners):
        yield nodes[i], nodes[(i+1)%corners], nodes[corners+i] if len(nodes)>corners else None


def curve(edge,t):
    a,b,m = edge
    t = np.asarray(t)[...,None]
    if m is None:
        return a+(b-a)*t, np.broadcast_to(b-a, (*t.shape[:-1],3))
    return ((1-t)*(1-2*t)*a+4*t*(1-t)*m+t*(2*t-1)*b,
            (4*t-3)*a+(4-8*t)*m+(4*t-1)*b)


def scanline(poly, size, tolerance):
    """Even-odd crossings on half-integer centres, with a half-open y interval."""
    a,b = poly,np.roll(poly,-1,axis=0)
    ymin,ymax = np.minimum(a[:,1],b[:,1]),np.maximum(a[:,1],b[:,1])
    start = np.clip(np.ceil(ymin-.5).astype(int),0,size[1])
    end = np.clip(np.ceil(ymax-.5).astype(int),0,size[1])
    n = end-start
    seg = np.repeat(np.arange(len(a)),n)
    offsets = np.repeat(np.cumsum(n)-n,n)
    row = start[seg]+np.arange(len(seg))-offsets
    xs = a[seg,0]+(row+.5-a[seg,1])*(b[seg,0]-a[seg,0])/(b[seg,1]-a[seg,1])
    ordered = np.lexsort((xs,row))
    masks = np.zeros(size[::-1],dtype=bool)
    ties = np.zeros_like(masks)
    breaks = np.searchsorted(row[ordered],np.arange(size[1]+1))
    for y,(start_idx,end_idx) in enumerate(zip(breaks[:-1],breaks[1:])):
        intersections = xs[ordered[start_idx:end_idx]]
        if len(intersections)%2:
            raise ValueError("odd number of crossings in a closed boundary")
        for lo,hi in intersections.reshape(-1,2):
            left,right = np.clip(np.ceil([lo-.5,hi-.5]).astype(int),0,size[0])
            masks[y,left:right] = True
        near = np.floor(intersections).astype(int)
        tied = (near>=0)&(near<size[0])&(abs(intersections-near-.5)<=tolerance)
        ties[y,near[tied]] = True
    return masks,ties


def converged_mask(element,nodes,cam):
    previous = None
    streak = 0
    changes = []
    for level in range(p.B1_DOUBLINGS+1):
        count = p.B1_EDGE_SAMPLES * 2**level
        t = np.linspace(0,1,count,endpoint=False)
        poly = np.concatenate([project(curve(edge,t)[0],cam) for edge in edges(element,nodes)])
        mask,ties = scanline(poly,cam["size"],p.B1_BOUNDARY_TOL)
        if previous is not None:
            changed = np.count_nonzero(mask!=previous)
            changes.append(changed)
            streak = streak+1 if changed==0 else 0
            if streak>=p.B1_STABLE:
                return mask,ties,changes,count,True
        previous=mask
    return mask,ties,changes,count,False


def b1(case, i, element, nodes, cam, mesh, target_pixel=None):
    expected,ties,changes,samples,stable = converged_mask(element,nodes,cam)
    image = case.image([mesh],cam)[0]
    actual = image == 1
    fp,fn = actual&~expected,expected&~actual
    bad = (fp|fn)&~ties
    invalid = (image != 0)&(image != 1)
    target = {}
    if target_pixel is not None:
        x, y = target_pixel
        target = dict(target_reference_covered=expected[y,x], target_tied=ties[y,x],
                      target_rendered_covered=actual[y,x])
    valid_target = not target or (target["target_reference_covered"] and not target["target_tied"])
    status = ("UNRESOLVED" if not stable or not expected.any() or not valid_target else
              "FAIL" if bad.any() or invalid.any() else "PASS")
    case.row(i,status,reference_samples=samples,reference_changes=changes,
             expected_coverage=expected.sum(),actual_coverage=actual.sum(),
             false_coverage=(fp&~ties).sum(),missed_coverage=(fn&~ties).sum(),
             tied_pixels=ties.sum(),tied_mismatches=((fp|fn)&ties).sum(),invalid_intensities=invalid.sum(),
             failure_pixels=np.argwhere(bad|invalid), reference_stable=stable, **target)
    if status != "PASS":
        case.artifact(str(i),actual=image,expected=expected,ties=ties)
    normalized_actual=np.where(ties,expected,actual)
    return dict(status=status, reference=hashlib.sha256(np.packbits(expected)).hexdigest(),
                actual=hashlib.sha256(np.packbits(normalized_actual)).hexdigest(), config_id=i)


def targeted_b1(case, equivalence):
    """Place a pixel centre on a known interior point near the tilted edge."""
    for element in p.ELEMENTS:
        parent = np.asarray(p.B1_TARGET_PARENT_TRI if element.startswith("tri")
                            else p.B1_TARGET_PARENT_QUAD)
        lenses = {"none": None}
        if element in p.HIGH_ORDER:
            lenses.update(p.B1_STRESS_RADIAL_K1)
        for lens, k1 in lenses.items():
            cam = camera()
            bulge = p.B_BULGES[-1] if k1 is None else p.B1_STRESS_OUTWARD_BULGE
            if k1 is not None:
                cam["lens"] = dict(kind="brown", brown=dict(k1=k1))
            settings = (p.B_DEFAULT_WIDTH,p.B_DEFAULT_ANGLE,p.CENTRE,p.B_SHEARS[0],bulge)
            nodes = nodes_for(element,"E",settings,cam)
            xyz = evaluate(polynomial(element,nodes),parent)
            observed = project(xyz,cam)
            if not sensor(observed,cam["size"]):
                raise ValueError(f"targeted silhouette point is off sensor for {element} {lens}")
            aligned,centre,error = align(cam,xyz,observed)
            pixel = aligned["pixel"]
            aligned["pixel"] = None
            mesh = scene_mesh(element,nodes)
            condition = lens_condition(aligned,nodes[:,:2]/nodes[:,2,None])
            i = case.config(element=element,family="E",study="targeted_pixel_centre",lens=lens,
                            settings=settings,camera=aligned,mesh=mesh,
                            target_parent=parent,target_pixel=pixel,target_centre=centre,
                            alignment_error_px=error,tolerance_px=p.B1_BOUNDARY_TOL,
                            sampled_lens_condition=condition)
            if error > p.ALIGNMENT or condition <= 0:
                case.row(i,"UNRESOLVED",reason="target alignment or lens condition")
                continue
            result = b1(case,i,element,nodes,aligned,mesh,pixel)
            if element in ("quad8","quad9"):
                key = (lens,"targeted_E",settings)
                equivalence.setdefault(key,{})[element] = (nodes[:8],result)


def b2(case, i, element, nodes, cam, mesh):
    n = 3 if case.smoke else p.B2_POINTS
    t_list = np.linspace(0,1,n) if n>1 else np.array([.5])
    if n>1:
        t_list[[0,-1]] = p.B2_MARGIN,1-p.B2_MARGIN
        if np.any(np.diff(t_list)<=0):
            t_list = np.linspace(p.B2_MARGIN,1-p.B2_MARGIN,n)
    cameras, probes = [], []
    edge_list = list(edges(element,nodes))
    sampled = [project(curve(edge,np.linspace(0,1,129))[0],cam) for edge in edge_list]
    for edge_id, edge in enumerate(edge_list):
        for t in t_list:
            xyz,tangent = curve(edge,t)
            pt = project(xyz,cam)
            details = dict(edge=edge_id,t=t,raster=pt)
            if not sensor(pt,cam["size"]):
                # Alignment uses the containing pixel, which must be on the sensor.
                case.row(i,"SKIP_NOT_APPLICABLE",reason="off sensor",**details)
                continue
            jac = lens_jacobian(xyz[:2]/xyz[2],cam["lens"])
            tangent = (cam["focal"]/cam["pitch"])*jac@((tangent[:2]-xyz[:2]*tangent[2]/xyz[2])/xyz[2])
            magnitude = np.linalg.norm(tangent)
            if not magnitude:
                case.row(i,"UNRESOLVED",reason="singular projected edge tangent",**details)
                continue
            normal = np.array((tangent[1],-tangent[0]))/magnitude
            distances=[]
            for other_id, samples in enumerate(sampled):
                if other_id == edge_id:
                    continue
                line = np.diff(samples,axis=0)
                scale = np.sum(line*line,axis=1)
                along = np.clip(np.sum((pt-samples[:-1])*line,axis=1)/scale,0,1)
                distances.append(np.linalg.norm(pt-samples[:-1]-along[:,None]*line,axis=1).min())
            clearance = min(distances)
            if clearance < 100*p.B2_TOL:
                case.row(i,"UNRESOLVED",reason="near another edge",clearance=clearance,**details)
                continue
            for axis in range(2):
                if abs(normal[axis])<p.B2_MIN_NORMAL:
                    # This axis gives too little normal separation for a reliable edge bracket.
                    case.row(i,"SKIP_NOT_APPLICABLE",reason="near tangent interrogation",axis=axis,**details)
                    continue
                for sign in (-1,1):
                    shift = np.eye(2)[axis]*sign*p.B2_TOL
                    manufactured,pixel,error = align(cam,xyz,pt,shift)
                    probe = dict(details,axis=axis,sign=sign,pixel=pixel,camera=manufactured,
                                 alignment_error_px=error,normal=normal,expected=int(sign*normal[axis]>0),
                                 clearance_px=clearance)
                    # Solve a scalar crossing on the independent forward edge.
                    # This checks the sign at the actual represented pixel and
                    # does not use a coarse polygon at a submicropixel scale.
                    cross_axis = 1-axis
                    step = min(.001,t/2,(1-t)/2)
                    local = project(curve(edge,np.linspace(t-step,t+step,5))[0],manufactured)
                    progression = np.diff(local[:,cross_axis])
                    signed_distance = None
                    if np.all(progression>0) or np.all(progression<0):
                        def crossing(parameter):
                            return project(curve(edge,parameter)[0],manufactured)[cross_axis]-pixel[cross_axis]
                        try:
                            at = brentq(crossing,t-step,t+step,xtol=5e-15)
                        except ValueError:
                            pass
                        else:
                            point = project(curve(edge,at)[0],manufactured)
                            signed_distance = (point[axis]-pixel[axis])*normal[axis]
                    probe["crossing_sign_margin_px"] = signed_distance
                    if (error>p.ALIGNMENT or signed_distance is None or
                            abs(signed_distance)<10*p.ALIGNMENT or
                            (signed_distance>0)!=probe["expected"]):
                        case.row(i,"UNRESOLVED",reason="reference alignment or transverse crossing",**probe)
                        continue
                    cameras.append(manufactured)
                    probes.append(probe)
    if not probes:
        case.row(i,"UNRESOLVED",reason="no eligible brackets")
        return
    values = [image[0] for image in case.render([mesh],cameras)]
    pair_results = {}
    for actual,probe in zip(values,probes,strict=True):
        key=(probe["edge"],probe["t"],probe["axis"])
        pair_results.setdefault(key,{})[probe["sign"]]=bool(actual==probe["expected"])
    for actual,probe in zip(values,probes,strict=True):
        passed = actual == probe["expected"]
        key=(probe["edge"],probe["t"],probe["axis"])
        pair=pair_results[key]
        case.row(i,"PASS" if passed else "FAIL",actual=actual,
                 pair_complete=len(pair)==2,pair_passed=all(pair.values()) if len(pair)==2 else None,
                 reason=None if passed else "bracket coverage",**probe)
        if not passed:
            arrays = dict(pixel=probe["pixel"],expected=probe["expected"])
            if case.can_save_artifact():
                retry = dict(probe["camera"],pixel=None)
                arrays["image"] = case.image([mesh],retry)
            case.artifact(f"{i}_{len(case.rows)}",**arrays)


def run(case):
    equivalence={}
    for element in p.ELEMENTS:
        for lens,family,settings in configurations(element,case.smoke):
            cam = camera(lens=lens)
            nodes = nodes_for(element,family,settings,cam)
            mesh = scene_mesh(element,nodes)
            condition = lens_condition(cam,nodes[:,:2]/nodes[:,2,None])
            i = case.config(element=element,family=family,settings=settings,lens=lens,camera=cam,
                            mesh=mesh,tolerance_px=p.B2_TOL if case.case=="B2" else p.B1_BOUNDARY_TOL,
                            sampled_lens_condition=condition)
            if condition <= 0:
                case.row(i,"UNRESOLVED",reason="lens failed sampled injectivity check")
                continue
            if case.case=="B1":
                comparison=b1(case,i,element,nodes,cam,mesh)
                if element in ("quad8","quad9"):
                    boundary_nodes=nodes[:8]
                    key=(lens,family,settings)
                    equivalence.setdefault(key,{})[element]=(boundary_nodes,comparison)
            else:
                b2(case,i,element,nodes,cam,mesh)
    if case.case=="B1":
        targeted_b1(case,equivalence)
        check_equivalence(case,equivalence)


def check_equivalence(case,groups):
    audit=[]
    def record(label,left,right):
        lnodes,lrow=left
        rnodes,rrow=right
        identical_geometry=bool(np.array_equal(lnodes,rnodes))
        identical_reference=lrow["reference"]==rrow["reference"]
        identical_render=lrow["actual"]==rrow["actual"]
        row=dict(check=label,first_config_id=lrow["config_id"],second_config_id=rrow["config_id"],
                 identical_boundary_nodes=identical_geometry,identical_reference_mask=identical_reference,
                 identical_render_mask=identical_render)
        audit.append(row)
        if not identical_geometry or not identical_reference or (
                not identical_render and lrow["status"]==rrow["status"]=="PASS"):
            case.row(lrow["config_id"],"FAIL",reason="shared-boundary equivalence",**row)

    for (lens,family,settings),entries in groups.items():
        if "quad8" in entries and "quad9" in entries:
            record("QUAD8 vs QUAD9",entries["quad8"],entries["quad9"])
        if family=="F":
            regular=groups[(lens,"A",settings)]
            for element,peer in regular.items():
                record(f"QUAD9 centre perturbation vs {element.upper()}",entries["quad9"],peer)
    csv_rows(case.path/"boundary_equivalence.csv",audit)
