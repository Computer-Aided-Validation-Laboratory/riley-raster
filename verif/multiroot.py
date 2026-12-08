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
from multiroot_geometry import FOCAL_PX, geometry_midside_offset_fraction, population, targets
from multiroot_oracle import rays_oracle
from reference import domain, evaluate, from_native, polynomial, reverse_native, scene_mesh, world

GOLD_HEADER = (
    "schema_version", "case_id", "geometry_id", "case_tag", "case_parameters_json",
    "nodes_world_json", "camera_json", "target_sensor_x", "target_sensor_y",
    "target_normalized_x", "target_normalized_y", "expected_roots_json",
    "expected_root_count", "nearest_root_index", "nearest_front_root_index",
    "oracle_status", "oracle_grid", "oracle_diagnostics_json",
)
SOURCE_FILES = ("multiroot.py","multiroot_geometry.py","multiroot_oracle.py","reference.py","verif_params.py")


def gold_settings(smoke):
    return dict(schema=SCHEMA, seed=p.SEED, smoke=smoke, python=sys.version.split()[0],
                numpy=np.__version__, scipy=scipy.__version__,
                sources={name:digest(Path(__file__).with_name(name)) for name in SOURCE_FILES},
                provenance="Independent finite-element polynomial interpolation and refined Newton seed grids")


def entries(element, smoke, rejected):
    for index,(nodes,params) in enumerate(population(element,smoke,rejected)):
        offset = geometry_midside_offset_fraction(element, nodes, params)
        if not offset <= p.D_MAX_MIDSIDE_OFFSET_FRACTION:
            reason = "midside displacement exceeds limit"
            rejected[reason] = rejected.get(reason, 0) + 1
            continue
        params["max_midside_offset_fraction"] = offset
        yield (element,index,nodes,params,smoke)


def work(item):
    element,index,nodes,params,smoke=item
    start=time.monotonic()
    count=p.D_SMOKE_RAYS if smoke else (p.D_RANDOM_RAYS if params["family"]=="lhs" else p.D_DETERMINISTIC_RAYS)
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


def saved_gold(smoke, *, generate=False):
    settings=gold_settings(smoke)
    fingerprint=hashlib.sha256(encode(settings).encode()).hexdigest()
    root=ROOT / p.GOLD_ROOT / "d_multiroot" / ("smoke" if smoke else "full")
    chunks=root / f"chunks_{fingerprint[:16]}"
    manifest=root / "manifest.json"
    old=json.loads(manifest.read_text()) if manifest.exists() else {}
    # The previous scoring policy used the same oracle checkpoints, which
    # store both the nearest geometric root and the nearest front-facing root.
    legacy = dict(settings, sources=settings["sources"].copy())
    legacy["sources"]["multiroot.py"] = "c10ff450ecb9dbb5d5405dcc3e2c8c2b8c219b225f027f9e8546d5282b1189bf"
    legacy_fingerprint=hashlib.sha256(encode(legacy).encode()).hexdigest()
    if old.get("fingerprint") in (fingerprint, legacy_fingerprint):
        checks=old["files"]
        if all((root/file).is_file() and digest(root/file)==value for file,value in checks.items()):
            return [root / file for file in old["checkpoints"]]
    if not generate:
        raise RuntimeError("Missing or incompatible Case D oracle checkpoints. Run gengold_d_multiroot.py explicitly.")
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
                    print(f"D oracle {element}: {len(checkpoints)} geometries queued",flush=True)
            for task in pending:
                task.result()
            data_path=root / f"verif_multiroot_cases_{element.upper()}.csv"
            csv_write(data_path,element,checkpoints,cam)
            print(f"D oracle {element}: {len(checkpoints)} geometries complete",flush=True)
            all_files.extend(checkpoints)
            hashes[data_path.name]=digest(data_path)
    names=[str(path.relative_to(root)) for path in all_files]
    hashes.update((name,digest(root/name)) for name in names)
    temporary=manifest.with_suffix(".tmp")
    temporary.write_text(encode(dict(settings,fingerprint=fingerprint,files=hashes,checkpoints=names,rejected=rejected_by_element))+"\n")
    temporary.replace(manifest)
    return all_files


def compare(element,nodes,ray,value,answer,index):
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
    mat=FOCAL_PX*np.linalg.norm((observed-ref)[:2])/ref[2]
    # A separate parent comparison distinguishes coincident projections and
    # depth comparisons independently test the production interpolated field.
    parent_error=np.linalg.norm(uv-chosen)
    reproj=FOCAL_PX*np.linalg.norm(observed[:2]/observed[2]-ray)
    depth_error=abs(depth-expected["depth"])
    width_px=FOCAL_PX*np.max(np.ptp(nodes[:,:2]/nodes[:,2,None],axis=0))
    parent_px=parent_error*width_px
    passed=(domain(element,uv,-p.D_PARENT_TOL) and max(mat,parent_px,reproj)<=p.ACCURACY
            and depth_error<=p.D_DEPTH_TOL)
    return passed,dict(result,actual_parent=uv,actual_depth_m=depth,material_px=max(mat,parent_px),
                       reprojection_px=reproj,parent_error=parent_error,depth_error_m=depth_error,
                       reason=None if passed else "wrong selected root or accuracy")


def production(case,element,nodes,geo,base):
    mesh=scene_mesh(element,nodes)
    rays=np.asarray(geo["rays"])
    centred=np.asarray(p.D_CROP)//2
    raster=FOCAL_PX*rays+base["principal"]
    targets=[camera(size=p.D_CROP, principal=centred+.5-FOCAL_PX*q, pixel=centred) for q in rays]
    out={}
    for visibility in ("visible", "invisible"):
        prefix="auto" if visibility=="visible" else "invisible"
        for robust in (False,True):
            mode=prefix+("_robust" if robust else "_fast")
            out[mode]=np.stack(list(case.render(
                [mesh],targets,threads=1,robust=robust,depth=True,multiroot_backface=visibility)))
    if element!="tri3":
        out["isolated"]=case.native("solve",[base],meshes=[mesh],targets=raster,
                                     diagnose=True).reshape(-1,10)
    return out


def diagnostic_values(element,nodes,diagnostic):
    poly=polynomial(element,nodes)
    uv=from_native(element,diagnostic[:2])
    single=(*diagnostic[:2],int(np.isfinite(uv).all() and domain(element,uv,-p.D_PARENT_TOL)),
            evaluate(poly,uv)[2])
    any_root=(*diagnostic[4:6],int(np.isfinite(diagnostic[4:7]).all()),diagnostic[6])
    front=(*diagnostic[7:9],int(np.isfinite(diagnostic[7:10]).all()),diagnostic[9])
    return single,any_root,front


def results(case, geo, values, base):
    element=geo["element"]
    nodes=np.asarray(geo["nodes"])
    info=geo["parameters"]
    idx=case.config(element=element,geometry_id=geo["geometry_id"],parameters=info,
                    nodes_world=world(nodes),mesh=scene_mesh(element,nodes),camera=base,
                    oracle_seconds=geo["oracle_seconds"],crop=p.D_CROP)
    rays=np.asarray(geo["rays"])
    for n,(ray,kind,answer) in enumerate(zip(rays,geo["strategies"],geo["results"],strict=True)):
        measurement=dict(ray=n,strategy=kind,normalized_ray=ray,base_raster=FOCAL_PX*ray+base["principal"],
                         reference_status=answer["oracle_status"],oracle_grid=answer["oracle_grid"],
                         geometry_id=geo["geometry_id"],element=element,family=info["family"],quality=info["quality"])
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
        nearest_visible = nearest if nearest >= 0 and roots[nearest]["front_facing"] else -1
        measurement["nearest_geometric_front_facing"] = nearest == nearest_visible if nearest >= 0 else None
        modes = [
            (mode, value[n],
             (nearest_visible if mode.startswith("invisible") else nearest)
             if classified == 2 else answer["nearest_front_root_index"])
            for mode,value in values.items() if mode!="isolated"
        ]
        if "isolated" in values:
            isolated=values["isolated"][n]
            single,any_root,front=diagnostic_values(element,nodes,isolated)
            modes.extend((("forced_single",single,answer["nearest_root_index"]),
                          ("forced_multi_unculled",any_root,answer["nearest_root_index"]),
                          ("forced_multi_culled",front,nearest_visible)))
            measurement["classifier"]=("backface","single","multi")[int(isolated[3])]
            measurement["classifier_multiroot_miss"]=len(roots)>1 and isolated[3]!=2
        for mode,result,wanted in modes:
            ok,details=compare(element,nodes,ray,result,answer,wanted)
            negative=mode=="forced_single" and len(roots)>1
            status="SKIP_NOT_APPLICABLE" if negative else "PASS" if ok else "FAIL"
            case.row(idx,status,mode=mode,negative_control=negative,negative_control_match=ok if negative else None,
                     **measurement,**details)
            if not ok and not negative:
                arrays=dict(expected_roots=encode(roots),returned=np.asarray(result),ray=ray)
                if mode.startswith(("auto", "invisible")) and case.can_save_artifact():
                    centre=np.asarray(p.D_CROP)//2
                    cam=camera(size=p.D_CROP,principal=centre+.5-FOCAL_PX*ray)
                    arrays["image"]=next(case.render([scene_mesh(element,nodes)],[cam],depth=True,
                                                    robust=mode.endswith("_robust"),
                                                    multiroot_backface="invisible" if mode.startswith("invisible") else "visible"))
                case.artifact(f"{idx}_{n}_{mode}",**arrays)


def run(case):
    paths=saved_gold(case.smoke)
    base=camera()
    excluded = []

    def prepare(path):
        geo=open_gold(path)
        element = geo["element"]
        nodes = np.asarray(geo["nodes"])
        offset = geometry_midside_offset_fraction(element, nodes, geo["parameters"])
        geo["parameters"]["max_midside_offset_fraction"] = offset
        if not offset <= p.D_MAX_MIDSIDE_OFFSET_FRACTION:
            return geo, None
        return geo, production(case, element, nodes, geo, base)

    # Each independent renderer receives one Riley worker. Limit queued work so
    # neither native images nor Python result arrays accumulate across the run.
    with ThreadPoolExecutor(max_workers=p.RENDER_THREADS) as pool:
        for start in range(0,len(paths),p.RENDER_THREADS*2):
            for geo,data in pool.map(prepare,paths[start:start+p.RENDER_THREADS*2]):
                if data is None:
                    excluded.append(dict(geometry_id=geo["geometry_id"], element=geo["element"],
                                         family=geo["parameters"]["family"],
                                         max_midside_offset_fraction=geo["parameters"]["max_midside_offset_fraction"],
                                         limit=p.D_MAX_MIDSIDE_OFFSET_FRACTION))
                    continue
                results(case,geo,data,base)
            if start%240==0:
                print(f"D comparison: {min(start+p.RENDER_THREADS*2,len(paths))}/{len(paths)} geometries",flush=True)
    csv_rows(case.path / "excluded_midside_offsets.csv", excluded)
