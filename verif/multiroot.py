# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Gold generation, replay and production comparisons for the pinhole root study."""
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
import csv
import gzip
import hashlib
import json
import os
from pathlib import Path
import sys
import time

# Every process handles independent small dense systems. Avoid nested BLAS teams.
os.environ["OPENBLAS_NUM_THREADS"] = "1"
os.environ["OMP_NUM_THREADS"] = "1"
os.environ["MKL_NUM_THREADS"] = "1"

import numpy as np
import scipy

import verif_params as p
from common import ROOT, SCHEMA, camera, csv_rows, digest, encode, stats
from multiroot_geometry import (FOCAL_PX, MIDSIDE_BULGE_LIMITS, exceeds_midside_limits, facing,
                                geometry_midside_offsets, population, targets)
from multiroot_oracle import rays_oracle
from multiroot_sphere import SOLVER_MODES, SPHERE_CASES, verify_sphere
from reference import domain, evaluate, from_native, polynomial, reverse_native, scene_mesh, world

GOLD_HEADER = (
    "schema_version", "case_id", "geometry_id", "case_tag", "case_parameters_json",
    "nodes_world_json", "camera_json", "target_sensor_x", "target_sensor_y",
    "target_normalized_x", "target_normalized_y", "expected_roots_json",
    "expected_root_count", "nearest_root_index", "nearest_front_root_index",
    "oracle_status", "oracle_grid", "oracle_diagnostics_json",
)
SOURCE_FILES = ("multiroot.py","multiroot_geometry.py","multiroot_oracle.py","reference.py","verif_params.py","midside_bulge_limits.json")
# Full oracle population generated before directional midside limits.
LEGACY_FULL_FINGERPRINT = "e96bc8bb8832a448193a8bee3ac85f9e3b8b3a395f49d30c332a81e8bdd85af2"


def gold_settings(smoke):
    return dict(schema=SCHEMA, seed=p.SEED, smoke=smoke, python=sys.version.split()[0],
                numpy=np.__version__, scipy=scipy.__version__,
                sources={name:digest(Path(__file__).with_name(name)) for name in SOURCE_FILES},
                provenance="Independent finite-element polynomial interpolation and refined Newton seed grids")


def entries(element, smoke, rejected):
    for index,(nodes,params) in enumerate(population(element,smoke,rejected)):
        offsets = geometry_midside_offsets(element, nodes, params)
        if exceeds_midside_limits(element, offsets):
            reason = "midside displacement exceeds limit"
            rejected[reason] = rejected.get(reason, 0) + 1
            continue
        params.update(offsets)
        yield (element,index,nodes,params,smoke)


def work(item):
    element,index,nodes,params,smoke=item
    start=time.monotonic()
    count=p.F_SMOKE_RAYS if smoke else (p.F_RANDOM_RAYS if params["family"]=="lhs" else p.F_DETERMINISTIC_RAYS)
    points=targets(element,nodes,params,count,index)
    rays=np.asarray([q for q,_ in points])
    strategies=[kind for _,kind in points]
    results=rays_oracle(element,nodes,rays,strategies,params)
    return dict(element=element,index=index,geometry_id=f"{element}_{index:05d}",nodes=nodes,
                parameters=params,rays=rays,strategies=strategies,results=results,
                oracle_seconds=time.monotonic()-start)


def gold_file(root, item):
    element,index=item[:2]
    return root / f"{element}_{index:05d}.json.gz"


def checkpoint(item, root):
    path=gold_file(root,item)
    data=work(item)
    tmp=path.with_suffix(".tmp")
    with gzip.open(tmp,"wt",compresslevel=3) as stream:
        stream.write(encode(data))
    tmp.replace(path)
    return data["geometry_id"]


def open_gold(path):
    with gzip.open(path,"rt") as stream:
        return json.load(stream)


def csv_write(path, element, files, cam):
    tmp=path.with_suffix(".tmp")
    with tmp.open("w",newline="") as stream:
        writer=csv.writer(stream)
        writer.writerow(GOLD_HEADER)
        for checkpoint_path in files:
            record=open_gold(checkpoint_path)
            nodes=encode(world(np.asarray(record["nodes"])[scene_mesh(element,record["nodes"])["connect"]]))
            ident=record["geometry_id"]
            for n,(ray,kind,answer) in enumerate(zip(record["rays"],record["strategies"],record["results"],strict=True)):
                target=np.asarray(ray)*FOCAL_PX+cam["principal"]
                roots=answer["roots"]
                if roots is not None:
                    converted=[]
                    for entry in roots:
                        xi,eta=reverse_native(element,np.asarray((entry["xi"],entry["eta"])))
                        converted.append(dict(entry,xi=xi,eta=eta))
                    roots=converted
                writer.writerow((
                    SCHEMA,f"{ident}_{n:04d}",ident,record["parameters"]["family"],
                    encode(dict(record["parameters"],sampling=kind)),nodes,encode(cam),*target,*ray,
                    encode(roots),len(roots) if roots is not None else None,
                    answer["nearest_root_index"],answer["nearest_front_root_index"],
                    answer["oracle_status"],answer["oracle_grid"],encode(answer["history"]),
                ))
    tmp.replace(path)


def saved_gold(smoke, *, generate=False, verbose=False):
    settings=gold_settings(smoke)
    fingerprint=hashlib.sha256(encode(settings).encode()).hexdigest()
    root=ROOT / p.GOLD_ROOT / "f_multiroot" / ("smoke" if smoke else "full")
    chunks=root / f"chunks_{fingerprint[:16]}"
    manifest=root / "manifest.json"
    old=json.loads(manifest.read_text()) if manifest.exists() else {}
    legacy_replay = not generate and not smoke and old.get("fingerprint") == LEGACY_FULL_FINGERPRINT
    if old.get("fingerprint") == fingerprint or legacy_replay:
        checks=old["files"]
        if all((root/file).is_file() and digest(root/file)==value for file,value in checks.items()):
            if legacy_replay and verbose:
                print("Case F is filtering the existing oracle population with the current midside limits.", flush=True)
            return [root / file for file in old["checkpoints"]]
    if not generate:
        raise RuntimeError("Missing or incompatible Case F oracle checkpoints. Run gengold_f_multiroot.py explicitly.")
    chunks.mkdir(parents=True,exist_ok=True)
    hashes={}
    rejected_by_element={}
    all_files=[]
    cam=camera()
    with ProcessPoolExecutor(max_workers=max(1,p.RENDER_THREADS-1)) as pool:
        for element in p.ELEMENTS:
            pending=[]
            checkpoints=[]
            rejected_by_element[element]={}
            collection=entries(element,smoke,rejected_by_element[element])
            for item in collection:
                path=gold_file(chunks,item)
                checkpoints.append(path)
                if path.exists():
                    try:
                        open_gold(path)
                    except (ValueError,OSError,EOFError):
                        pass
                    else:
                        continue
                pending.append(pool.submit(checkpoint,item,chunks))
                if len(pending)>=p.RENDER_THREADS*2:
                    pending.pop(0).result()
                if len(checkpoints)%100==0:
                    if verbose:
                        print(f"D oracle {element}: {len(checkpoints)} geometries queued",flush=True)
            for task in pending:
                task.result()
            data_path=root / f"verif_multiroot_cases_{element.upper()}.csv"
            csv_write(data_path,element,checkpoints,cam)
            if verbose:
                print(f"D oracle {element}: {len(checkpoints)} geometries complete",flush=True)
            all_files.extend(checkpoints)
            hashes[data_path.name]=digest(data_path)
    names=[str(path.relative_to(root)) for path in all_files]
    hashes.update((name,digest(root/name)) for name in names)
    temporary=manifest.with_suffix(".tmp")
    temporary.write_text(encode(dict(settings,fingerprint=fingerprint,files=hashes,checkpoints=names,rejected=rejected_by_element))+"\n")
    temporary.replace(manifest)
    return all_files


def compare(element,nodes,ray,value,answer,index,focal_px=FOCAL_PX):
    roots=answer["roots"]
    expected=roots[index] if index>=0 else None
    hit=bool(value[2])
    result=dict(covered=hit,expected_covered=expected is not None)
    if hit!=(expected is not None):
        return False,dict(result,reason="false hit" if hit else "missed hit")
    if not hit:
        return True,result
    uv=from_native(element,np.asarray(value[:2]))
    chosen=np.array((expected["xi"],expected["eta"]))
    poly=polynomial(element,nodes)
    observed=evaluate(poly,uv)
    depth=float(value[3])
    ref=evaluate(poly,chosen)
    mat=focal_px*np.linalg.norm((observed-ref)[:2])/ref[2]
    # A separate parent comparison distinguishes coincident projections and
    # depth comparisons independently test the production interpolated field.
    parent_error=np.linalg.norm(uv-chosen)
    reproj=focal_px*np.linalg.norm(observed[:2]/observed[2]-ray)
    depth_error=abs(depth-expected["depth"])
    width_px=focal_px*np.max(np.ptp(nodes[:,:2]/nodes[:,2,None],axis=0))
    parent_px=parent_error*width_px
    passed=(domain(element,uv,-p.F_PARENT_TOL) and max(mat,parent_px,reproj)<=p.ACCURACY
            and depth_error<=p.F_DEPTH_TOL)
    return passed,dict(result,actual_parent=uv,actual_depth_m=depth,actual_front_facing=bool(facing(poly,uv)>0),
                       material_px=max(mat,parent_px),
                       reprojection_px=reproj,parent_error=parent_error,depth_error_m=depth_error,
                       reason=None if passed else "wrong selected root or accuracy")


def production(case,element,nodes,geo,base):
    mesh=scene_mesh(element,nodes)
    rays=np.asarray(geo["rays"])
    centred=np.asarray(p.F_CROP)//2
    focal_px=base["focal"]/base["pitch"]
    raster=focal_px*rays+base["principal"]
    targets=[camera(size=p.F_CROP, principal=centred+.5-focal_px*q, pixel=centred) for q in rays]
    for target in targets:
        target["focal"] = base["focal"]
    out={}
    for mode in SOLVER_MODES:
        out[mode] = np.stack(list(case.render([mesh], targets, threads=1, solver_mode=mode, depth=True)))
    if element!="tri3":
        out["isolated"]=case.native("solve",[base],meshes=[mesh],targets=raster,
                                     diagnose=True).reshape(-1,10)
    return out


def diagnostic_values(element,nodes,diagnostic):
    poly=polynomial(element,nodes)
    uv=from_native(element,diagnostic[:2])
    single=(*diagnostic[:2],int(np.isfinite(uv).all() and domain(element,uv,-p.F_PARENT_TOL)),
            evaluate(poly,uv)[2])
    any_root=(*diagnostic[4:6],int(np.isfinite(diagnostic[4:7]).all()),diagnostic[6])
    front=(*diagnostic[7:9],int(np.isfinite(diagnostic[7:10]).all()),diagnostic[9])
    return single,any_root,front


def results(case, geo, values, base):
    element=geo["element"]
    nodes=np.asarray(geo["nodes"])
    info=geo["parameters"]
    case_id=info.get("case_id",geo["geometry_id"])
    focal_px=base["focal"]/base["pitch"]
    idx=case.config(element=element,geometry_id=geo["geometry_id"],case_id=case_id,parameters=info,
                    nodes_world=world(nodes),mesh=scene_mesh(element,nodes),camera=base,
                    oracle_seconds=geo.get("oracle_seconds"),crop=p.F_CROP)
    rays=np.asarray(geo["rays"])
    for n,(ray,kind,answer) in enumerate(zip(rays,geo["strategies"],geo["results"],strict=True)):
        ray_index=geo.get("ray_indices",range(len(rays)))[n]
        ray_id=f"{case_id}:{kind}:{ray_index:04d}"
        measurement=dict(case_id=case_id,ray_id=ray_id,ray=ray_index,strategy=kind,normalized_ray=ray,
                         base_raster=focal_px*ray+base["principal"],pixel=np.asarray(p.F_CROP)//2,
                         reference_status=answer["oracle_status"],oracle_grid=answer["oracle_grid"],
                         geometry_id=geo["geometry_id"],element=element,family=info["family"],quality=info["quality"],
                         population=geo.get("population"),projected_family=geo.get("projected_family"))
        roots=answer["roots"]
        if roots is None:
            case.row(idx,"UNRESOLVED",reason=answer["issues"],**measurement)
            continue
        measurement.update(root_count=len(roots),front_facing_roots=sum(root["front_facing"] for root in roots),
                           reference_residual_px=max((root["reprojection_error_px"] for root in roots),default=None))
        if answer["issues"]:
            case.row(idx,"SKIP_NOT_APPLICABLE",reason=answer["issues"],**measurement)
            continue
        classified = values["isolated"][n,3] if "isolated" in values else 1
        nearest = answer["nearest_root_index"]
        if nearest >= 0:
            expected=roots[nearest]
            measurement.update(nearest_parent=[expected["xi"],expected["eta"]],
                               nearest_depth_m=expected["depth"],nearest_front_facing=expected["front_facing"])
        nearest_if_front = nearest if nearest >= 0 and roots[nearest]["front_facing"] else -1
        measurement["nearest_geometric_front_facing"] = nearest == nearest_if_front if nearest >= 0 else None
        modes = [
            (mode, value[n], nearest if classified == 2 or len(roots) > 1 else answer["nearest_front_root_index"])
            for mode,value in values.items() if mode!="isolated"
        ]
        if "isolated" in values:
            isolated=values["isolated"][n]
            single,any_root,front=diagnostic_values(element,nodes,isolated)
            modes.extend((("forced_single",single,answer["nearest_root_index"]),
                          ("forced_multi_unculled",any_root,answer["nearest_root_index"]),
                          ("forced_multi_culled",front,nearest_if_front)))
            measurement["classifier"]=("backface","single","multi")[int(isolated[3])]
            measurement["classifier_multiroot_miss"]=len(roots)>1 and isolated[3]!=2
        for mode,result,wanted in modes:
            ok,details=compare(element,nodes,ray,result,answer,wanted,focal_px)
            negative=mode=="forced_single" and len(roots)>1
            status="SKIP_NOT_APPLICABLE" if negative else "PASS" if ok else "FAIL"
            case.row(idx,status,mode=mode,negative_control=negative,negative_control_match=ok if negative else None,
                     **measurement,**details)
            if not ok and not negative:
                arrays=dict(expected_roots=encode(roots),returned=np.asarray(result),ray=ray)
                if mode in SOLVER_MODES and case.can_save_artifact():
                    centre=np.asarray(p.F_CROP)//2
                    cam=camera(size=p.F_CROP,principal=centre+.5-focal_px*ray)
                    cam["focal"]=base["focal"]
                    arrays["image"]=next(case.render([scene_mesh(element,nodes)],[cam],depth=True,
                                                    solver_mode=mode))
                case.artifact(f"{idx}_{n}_{mode}",**arrays)


def run(case):
    selected=getattr(case,"selected_case_id",None)
    ray_id=getattr(case,"selected_ray_id",None)
    if ray_id:
        selected=ray_id.rsplit(":",2)[0]
    if selected in ("sphere200", "sphere2000"):
        selected = f"{selected}_quad9"
    if selected in SPHERE_CASES:
        if ray_id:
            raise ValueError("Sphere cases support full-case replay only")
        verify_sphere(case, selected)
        return
    manifest_path=ROOT / "verif" / "verif_f_cases.json"
    inventory={}
    if manifest_path.is_file() and not case.smoke:
        manifest=json.loads(manifest_path.read_text())
        inventory={entry["case_id"]:entry for entry in manifest["cases"]}
    if selected and selected not in inventory:
        raise ValueError(f"Unknown Case F identifier: {selected}")
    entries=[inventory[selected]] if selected else list(inventory.values())
    paths=entries if inventory else saved_gold(case.smoke, verbose=case.verbose)
    excluded = []

    def prepare(entry):
        path=ROOT / entry["ray_set"]["path"] if isinstance(entry,dict) else entry
        if isinstance(entry,dict) and digest(path)!=entry["ray_set"]["sha256"]:
            raise ValueError(f"Oracle checkpoint hash differs for {entry['case_id']}")
        geo=open_gold(path)
        element = geo["element"]
        nodes = np.asarray(geo["nodes"])
        if isinstance(entry,dict):
            geo["parameters"]["case_id"]=entry["case_id"]
            geo["population"]=entry["population"]
            geo["projected_family"]=entry["projected_family"]
        base=camera()
        base["focal"]=geo["parameters"].get("focal_px",FOCAL_PX)*base["pitch"]
        if ray_id:
            case_id, strategy, number=ray_id.rsplit(":",2)
            index=int(number)
            if index<0 or index>=len(geo["rays"]) or geo["strategies"][index]!=strategy:
                raise ValueError(f"Unknown Case F ray: {ray_id}")
            for key in ("rays","strategies","results"):
                geo[key]=geo[key][index:index+1]
            geo["ray_indices"]=[index]
        offsets = geometry_midside_offsets(element, nodes, geo["parameters"])
        geo["parameters"].update(offsets)
        if exceeds_midside_limits(element, offsets):
            return geo, None, base
        return geo, production(case, element, nodes, geo, base), base

    with ThreadPoolExecutor(max_workers=p.RENDER_THREADS) as pool:
        for start in range(0,len(paths),p.RENDER_THREADS*2):
            for geo,data,base in pool.map(prepare,paths[start:start+p.RENDER_THREADS*2]):
                if data is None:
                    excluded.append(dict(geometry_id=geo["geometry_id"], element=geo["element"],
                                         family=geo["parameters"]["family"],
                                         max_midside_offset_fraction=geo["parameters"]["max_midside_offset_fraction"],
                                         max_inward_bulge_fraction=geo["parameters"]["max_inward_bulge_fraction"],
                                         inward_limit=MIDSIDE_BULGE_LIMITS[geo["element"]]["inward"],
                                         total_limit=MIDSIDE_BULGE_LIMITS[geo["element"]]["outward"]))
                    continue
                results(case,geo,data,base)
            if case.verbose and start%240==0:
                print(f"D comparison: {min(start+p.RENDER_THREADS*2,len(paths))}/{len(paths)} geometries",flush=True)
    csv_rows(case.path / "excluded_midside_offsets.csv", excluded)
    if not selected and not case.smoke:
        for case_id in SPHERE_CASES:
            verify_sphere(case, case_id)
