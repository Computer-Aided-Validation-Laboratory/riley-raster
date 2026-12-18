# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate and validate the canonical Case F inventory and oracle checkpoints."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
import gzip
import hashlib
from itertools import product
import json
import shutil
from pathlib import Path

from common import ROOT, camera, digest, encode
import numpy as np
import verif_params as p
from multiroot import open_gold, saved_gold
from multiroot_geometry import (
    FOCAL_PX, MIDSIDE_BULGE_LIMITS, MIDSIDE_LIMIT_ROUNDOFF, exceeds_midside_limits,
    facing, geometry_midside_offsets, random_geometry, stream_seed, targets, validate,
)
from multiroot_oracle import rays_oracle
from multiroot_population import (
    ANGLES, CORNER_DISTANCE, CURVATURE_SEARCH, DISTANCE, EDGE_ALIGNMENT_DEG, QUOTAS,
    corners, enriched_rays, manufactured_strips, rare_candidates, rare_classification,
    rare_measurements, supplemental_strips,
)
from reference import derivatives, evaluate, polynomial, scene_mesh, tensor

MANIFEST = ROOT / "verif/verif_f_cases.json"
RAY_ROOT = ROOT / p.GOLD_ROOT / "f_multiroot/balanced"
SOURCES = ("generate_verif_f_cases.py", "multiroot_population.py", "multiroot_geometry.py",
           "multiroot_oracle.py", "reference.py", "verif_params.py",
           "midside_bulge_limits.json")


def fit(key):
    element, family = key
    rejected = []
    cases = list(manufactured_strips(element, family, rejected))
    supplemental = list(supplemental_strips(element, cases, QUOTAS[family] - len(cases)))
    return element, cases + supplemental, rejected


def rare(element):
    for nodes, info in rare_candidates(element):
        offsets = geometry_midside_offsets(element, nodes, info)
        scale = float(np.ptp(nodes, axis=0).max())
        witness = None if info["family"]=="D" else np.eye(3)
        reason, validity = validate(element, nodes, scale, witness)
        classification = rare_classification(element, nodes, info)
        if reason or classification is None or exceeds_midside_limits(element, offsets):
            yield None, dict(case_id=info["case_id"], element=element, target_family=info["family"],
                             sweep="rare", reason=reason or "midside or projected topology check failed")
            continue
        overlap, sharpness, overlap_regions = rare_measurements(element,nodes,info)
        info.update(classification=classification, overlap=overlap, sharpness=sharpness,
                    overlap_probe_regions=overlap_regions,
                    scale=scale, quality="deterministic", **offsets, **validity)
        yield (nodes, info), None


def per_node_deformation(element, nodes, info, connect):
    if element not in MIDSIDE_BULGE_LIMITS:
        return None, None
    baseline = None
    if "candidate_vector" in info:
        vector = np.array(info["candidate_vector"], copy=True)
        vector[7:] = .5
        baseline, _, _ = random_geometry(element, vector, severe=False)
    coords = nodes[connect]
    reference = coords if baseline is None else baseline[connect]
    n = len(corners(element))
    centre = coords[:n].mean(axis=0)
    limit = MIDSIDE_BULGE_LIMITS[element]
    entries = []
    to_world = np.array((1, -1, -1))
    for i in range(n):
        j = (i + 1) % n
        mid = (coords[i] + coords[j]) / 2
        delta = coords[n + i] - mid
        length = np.linalg.norm(reference[j] - reference[i])
        edge = coords[j] - coords[i]
        tangent = edge / np.linalg.norm(edge)
        inward = centre - mid - tangent * ((centre - mid) @ tangent)
        inward /= np.linalg.norm(inward)
        magnitude = np.linalg.norm(delta)
        signed = delta @ inward / length
        usage = max(magnitude / length / limit["outward"], signed / limit["inward"])
        entries.append(dict(node_index=n+i, edge_endpoints=[i,j], reference_kind="current_edge_midpoint",
                            reference_position=mid*to_world, final_position=coords[n+i]*to_world,
                            displacement_vector=delta*to_world, displacement_magnitude=magnitude,
                            generator_reference_position=reference[n+i]*to_world if baseline is not None else None,
                            generator_displacement_vector=(coords[n+i]-reference[n+i])*to_world if baseline is not None else None,
                            reference_edge_length=length, normalized_displacement=magnitude/length,
                            inward_fraction=signed, tangential_displacement_m=delta@tangent,
                            out_of_plane_displacement_m=delta@np.cross(tangent, inward),
                            limit=limit, utilization=usage,
                            passes_limit=magnitude/length <= limit["outward"]+MIDSIDE_LIMIT_ROUNDOFF
                            and signed <= limit["inward"]+MIDSIDE_LIMIT_ROUNDOFF))
    worst = max(entries, key=lambda row: row["utilization"])
    interior = None
    if element == "quad9":
        interior = dict(node_index=8, final_position=coords[8]*to_world, limit=None,
                        reference_position=reference[8]*to_world if baseline is not None else None,
                        displacement_vector=(coords[8]-reference[8])*to_world if baseline is not None else None,
                        note="Separate interior node. Geometry quality checks apply.")
    return dict(nodes=entries, maximum_utilization=worst["utilization"], limiting_node=worst["node_index"]), interior


def oracle_summary(answers):
    root_count, nearest, paired_nearest = Counter(), Counter(), Counter()
    depth_gaps, parent_gaps = [], []
    unresolved = ambiguous = 0
    for ans in answers:
        roots = ans["roots"]
        if roots is None:
            unresolved += 1
            continue
        ambiguous += bool(ans["issues"])
        root_count[len(roots)] += 1
        if roots:
            face = "front" if roots[ans["nearest_root_index"]]["front_facing"] else "back"
            nearest[face] += 1
            if len(roots) >= 2:
                paired_nearest[face] += 1
                depth_gaps.append(roots[1]["depth"] - roots[0]["depth"])
                parent_gaps.append(np.linalg.norm([roots[1]["xi"]-roots[0]["xi"], roots[1]["eta"]-roots[0]["eta"]]))
    def distribution(values):
        return dict(minimum=min(values), median=float(np.median(values)), maximum=max(values)) if values else None
    return dict(root_count=root_count, nearest_facing=nearest, overlap_nearest_facing=paired_nearest,
                unresolved=unresolved, ambiguous=ambiguous, nearest_two_depth_gap_m=distribution(depth_gaps),
                nearest_two_parent_gap=distribution(parent_gaps))


def inventory(element, nodes, info, path, checkpoint, population):
    base = camera()
    focal_px = info.get("focal_px", FOCAL_PX)
    base["focal"] = focal_px * p.PITCH
    mesh = scene_mesh(element,nodes)
    midside, interior = per_node_deformation(element, nodes, info, mesh["connect"])
    poly = polynomial(element, nodes)
    samples = tensor(element,129)
    xyz = evaluate(poly,samples)
    projected = focal_px*xyz[:,:2]/xyz[:,2:] + base["principal"]
    lo, hi = np.min(projected,axis=0), np.max(projected,axis=0)
    validity = {k: info.get(k) for k in
                ("min_depth_m","min_scaled_singular","min_scaled_area","certificate_margin","validity_levels")}
    validity.update(status="pass", physical_singular_values_m=None,
                    method="Existing physical validity checks and independent sampled extrema",
                    min_positive_depth_sampled_m=np.min(xyz[:,2]))
    singular = np.linalg.svd(derivatives(poly,samples),compute_uv=False)
    validity.update(physical_singular_values_m=[np.min(singular,axis=0),np.max(singular,axis=0)],
                    minimum_area_m2=np.min(np.prod(singular,axis=1)),
                    worst_condition_number=np.max(singular[:,0]/singular[:,1]), sampled_parent_grid=129)
    family = info["family"]
    actual = family if population != "randomized" else "unknown_or_mixed"
    classification = info.get("classification")
    if family in "ABC":
        classification = dict(status="confirmed", family=family, method="Exact strip critical polynomial",
                              critical_components=1, critical_level=info["critical_level"],
                              boundary_crossings=info["critical_crossings"], cusp=False,
                              corner_endpoint_fraction_threshold=CORNER_DISTANCE,
                              edge_parallel_angle_threshold_deg=EDGE_ALIGNMENT_DEG)
    elif classification is None:
        classification = dict(status="control" if population=="control" else "unclassified",
                              method="Flat control" if population=="control" else "Legacy random population")
    summary = oracle_summary(checkpoint["results"])
    if population == "randomized":
        validity_levels = info.get("validity_levels", ())
        for index, interior_family in enumerate(("E", "F")):
            if validity_levels and all(level["centred_or_off_centre"][index] for level in validity_levels):
                evidence = rare_classification(element, nodes, dict(info,family=interior_family))
                if evidence is not None:
                    actual, classification = interior_family, evidence
                    break
        if actual == "unknown_or_mixed":
            classification["oracle_confirmed_overlap"] = sum(count for roots,count in summary["root_count"].items()
                                                               if roots>1)>0
    if family in "ABC":
        expected = "back" if info["direction"]=="front_to_front" else "front"
        observed = summary["overlap_nearest_facing"]
        if observed.get(expected,0) == 0 or observed.get("front" if expected=="back" else "back",0):
            raise ValueError(f"{info['case_id']}: projected branch orientation disagrees: {observed}")
    sharpness = dict(info["sharpness"]) if info.get("sharpness") else None
    if "fold_axis" in info:
        bend = sharpness["bend_setting"]
        q = info["critical_level"] - info["construction_level"]
        sharpness["maximum_at_strip_apex_per_m"] = sharpness["curvature_per_m"]
        sharpness["curvature_per_m"] /= (1 + 4*bend*bend*q*q)**1.5
        sharpness["method"] = "Physical transverse curvature at the projected critical line"
    reproduction = {k:v for k,v in info.items() if k!="overlap_probe_regions"}
    return dict(
        case_id=info["case_id"], population=population, element_type=element,
        node_order="Riley native connectivity, zero-based", nodes=mesh["xyz"][mesh["connect"]],
        connectivity=list(range(len(nodes))), generation_seed=info.get("seed",p.SEED),
        generator_parameters=reproduction, sweep=info.get("sweep",population), parent_case_id=info.get("parent_case_id"),
        target_family=family if population=="manufactured" else None, projected_family=actual,
        classification=classification,
        fold_direction=dict(requested=info.get("direction"), achieved=info.get("direction"),
                            nearest_facing=summary["overlap_nearest_facing"]),
        fold_overlap=dict(info.get("overlap") or {}, target=info.get("target_overlap")),
        fold_sharpness=sharpness, midside_deformation=midside, interior_node_deformation=interior,
        camera=dict(base, camera_to_world=np.eye(4), geometry_rotation_deg=info.get("angles"),
                    geometry_rotation_order="active extrinsic X, Y, Z around local strip origin before translation"
                    if "fold_axis" in info else None, reference_distance_m=info.get("distance_m"),
                    sampled_depth_range_m=[xyz[:,2].min(),xyz[:,2].max()],
                    sampled_relative_depth_range=np.ptp(xyz[:,2])/np.mean(xyz[:,2])),
        projected_size=dict(target_px=info.get("target_span_px"), achieved_span_px=max(hi-lo),
                            bounding_box_px=[lo,hi], clipped=bool((lo<0).any() or (hi>p.SIZE).any())),
        geometry_validity=validity,
        ray_set=dict(path=path.relative_to(ROOT).as_posix(), sha256=digest(path),
                     probe_counts=Counter(checkpoint["strategies"]), generation_seed=info.get("ray_seed"),
                     ray_id_scheme="{case_id}:{probe_class}:{zero_based_total_ray_index:04d}"),
        oracle_summary=summary,
    )


def solve_manufactured(task):
    element, nodes, info, cache_dir, reuse_dir = task
    seed_index = stream_seed(info["case_id"],"target-index")
    info["ray_seed"] = stream_seed(element,seed_index,"rays")
    path = cache_dir / (info["case_id"] + ".json.gz")
    if not path.exists() and reuse_dir is not None:
        prior = reuse_dir / path.name
        if prior.is_file():
            old = open_gold(prior)
            if np.array_equal(np.asarray(old["nodes"]),nodes) and encode(old["parameters"])==encode(info):
                shutil.copyfile(prior,path)
    if path.exists():
        geo = open_gold(path)
    else:
        probes = targets(element,nodes,info,p.F_DETERMINISTIC_RAYS,seed_index)
        rays, strategies = enriched_rays(element,nodes,info,np.asarray([q for q,_ in probes]),
                                         [tag for _,tag in probes],info["ray_seed"])
        answers = rays_oracle(element,nodes,rays,strategies,info)
        geo = dict(element=element, geometry_id=info["case_id"], nodes=nodes, parameters=info,
                   rays=rays, strategies=strategies, results=answers)
        with path.with_suffix(".tmp").open("wb") as raw:
            with gzip.GzipFile(filename="",mode="wb",fileobj=raw,compresslevel=3,mtime=0) as stream:
                stream.write(encode(geo).encode())
        path.with_suffix(".tmp").replace(path)
    try:
        return inventory(element,nodes,info,path,geo,"manufactured"), None
    except ValueError as error:
        return None, dict(case_id=info["case_id"],element=element,target_family=info["family"],
                          sweep=info["sweep"],reason=str(error))


def solve_randomized(task):
    element, nodes, info, cache_dir, reuse_dir = task
    seed_index = stream_seed(info["case_id"], "target-index")
    info["ray_seed"] = stream_seed(element, seed_index, "rays")
    path = cache_dir / (info["case_id"] + ".json.gz")
    if not path.exists() and reuse_dir is not None:
        prior = reuse_dir / path.name
        if prior.is_file():
            old = open_gold(prior)
            if np.array_equal(np.asarray(old["nodes"]), nodes) and encode(old["parameters"]) == encode(info):
                shutil.copyfile(prior, path)
    if path.exists():
        geo = open_gold(path)
    else:
        probes = targets(element, nodes, info, p.F_RANDOM_RAYS, seed_index)
        rays = np.asarray([q for q, _ in probes])
        strategies = [tag for _, tag in probes]
        answers = rays_oracle(element, nodes, rays, strategies, info)
        geo = dict(element=element, geometry_id=info["case_id"], nodes=nodes, parameters=info,
                   rays=rays, strategies=strategies, results=answers)
        with path.with_suffix(".tmp").open("wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=3, mtime=0) as stream:
                stream.write(encode(geo).encode())
        path.with_suffix(".tmp").replace(path)
    return inventory(element, nodes, info, path, geo, "randomized")


def is_pure_backfacing_gold(geo):
    has_multi = False
    has_front = False
    for ans in geo["results"]:
        roots = ans["roots"]
        if not roots or ans["issues"]:
            continue
        if len(roots) > 1:
            has_multi = True
        if any(r["front_facing"] for r in roots):
            has_front = True
    return (not has_multi) and (not has_front)


def topup_randomized_candidates(element, existing_count, next_index):
    from scipy.stats import qmc
    from reference import NODES
    needed = p.F_ACCEPTED - existing_count
    accepted = []
    idx = next_index
    uv_check = tensor(element, 17)
    for batch in range(p.F_ATTEMPT_FACTOR, 2 * p.F_ATTEMPT_FACTOR):
        seed = stream_seed(element, batch, "geometry-topup")
        vectors = qmc.LatinHypercube(7 + 3 * len(NODES[element]), seed=seed).random(p.F_ACCEPTED)
        for candidate, vector in enumerate(vectors):
            severe = (candidate + batch) % 2 == 1
            nodes, info, transform = random_geometry(element, vector, severe)
            offsets = geometry_midside_offsets(element, nodes, info)
            if exceeds_midside_limits(element, offsets):
                continue
            if float(facing(polynomial(element, nodes), uv_check).max()) <= 0.0:
                continue
            reason, metrics = validate(element, nodes, info["scale"], transform)
            if reason:
                continue
            info.update(seed=seed, batch=batch, candidate=candidate, acceptance_index=idx,
                        case_id=f"{element}-random-{idx:04}", **metrics)
            accepted.append((element, nodes, info))
            idx += 1
            if len(accepted) == needed:
                return accepted
    raise ValueError(f"{element}: top-up accepted {len(accepted)}/{needed}")


def generate(workers, reuse_dir=None, verbose=False):
    hashes = {name:digest(MANIFEST.with_name(name)) for name in SOURCES}
    cache_dir = RAY_ROOT / hashlib.sha256(encode(hashes).encode()).hexdigest()[:16]
    cache_dir.mkdir(parents=True,exist_ok=True)
    legacy_paths = saved_gold(False, verbose=verbose)
    found = []
    rejected = []
    tasks = []
    for path in legacy_paths:
        geo = open_gold(path)
        element = geo["element"]
        info = geo["parameters"]
        if info["family"] not in ("control", "lhs"):
            continue
        population = "control" if info["family"]=="control" else "randomized"
        info["case_id"] = f"{element}-control" if population=="control" else f"{element}-random-{info['acceptance_index']:04}"
        info["ray_seed"] = stream_seed(element,geo["index"],"rays")
        nodes = np.asarray(geo["nodes"])
        offsets = geometry_midside_offsets(element,nodes,info)
        if exceeds_midside_limits(element,offsets):
            rejected.append(dict(case_id=info["case_id"],element=element,population=population,
                                 reason="current directional midside limits",**offsets))
            continue
        if population=="randomized" and is_pure_backfacing_gold(geo):
            rejected.append(dict(case_id=info["case_id"],element=element,population=population,
                                 reason="pure back-facing LHS geometry"))
            continue
        found.append(inventory(element,nodes,info,path,geo,population))
    rand_tasks = []
    for element in p.HIGH_ORDER:
        existing = [r for r in found if r["population"] == "randomized" and r["element_type"] == element]
        if len(existing) < p.F_ACCEPTED:
            next_idx = max((int(r["case_id"].rsplit("-", 1)[-1]) for r in existing), default=-1) + 1
            for el, nodes, info in topup_randomized_candidates(element, len(existing), next_idx):
                rand_tasks.append((el, nodes, info, cache_dir, reuse_dir))
    with ProcessPoolExecutor(max_workers=workers) as pool:
        for item in pool.map(solve_randomized, rand_tasks):
            found.append(item)
        for element, cases, misses in pool.map(fit,product(p.HIGH_ORDER,"ABC")):
            rejected.extend(misses)
            tasks.extend((element,nodes,info,cache_dir,reuse_dir) for nodes,info in cases)
            if verbose:
                print(element,cases[0][1]["family"] if cases else "",len(cases),len(misses),flush=True)
        for element in p.HIGH_ORDER:
            for case, miss in rare(element):
                if miss:
                    rejected.append(miss)
                else:
                    tasks.append((element,*case,cache_dir,reuse_dir))
        for index,(item,miss) in enumerate(pool.map(solve_manufactured,tasks),1):
            if item:
                found.append(item)
            else:
                rejected.append(miss)
            if verbose and index%25 == 0:
                print(f"Manufactured oracle {index}/{len(tasks)}",flush=True)
    ids = {row["case_id"] for row in found}
    for row in found:
        parent = row["parent_case_id"]
        if parent is not None and parent not in ids:
            row["requested_parent_case_id"] = parent
            row["parent_case_id"] = None
    counts = []
    for population in ("control","randomized","manufactured"):
        for element in p.ELEMENTS:
            families = QUOTAS if population=="manufactured" and element in p.HIGH_ORDER else (None,)
            for family in families:
                accepted = Counter(row["sweep"] for row in found if row["population"]==population
                                   and row["element_type"]==element and row["target_family"]==family)
                misses = [r for r in rejected if r["element"]==element
                          and (r.get("population")=="randomized" if population=="randomized"
                               else family is not None and r.get("target_family")==family)]
                goal = QUOTAS[family] if family is not None else (1 if population=="control" else
                       (p.F_ACCEPTED if population=="randomized" and element in p.HIGH_ORDER else 0))
                if goal or accepted:
                    counts.append(dict(population=population,element_type=element,target_family=family,target=goal,
                                       attempted=sum(accepted.values())+len(misses),accepted=sum(accepted.values()),
                                       rejected=len(misses),sweeps=dict(accepted)))
    import scipy
    import shapely
    import contourpy
    manifest = dict(schema_version=1, generator_version=hashes, master_seed=p.SEED,
                    numerical_dependencies=dict(numpy=np.__version__,scipy=scipy.__version__,
                                                shapely=shapely.__version__,contourpy=contourpy.__version__),
                    units=dict(nodes="m", angle="deg", image="px", indexing="zero-based"),
                    coordinate_conventions=dict(world="Riley camera at origin looks along -Z",
                                                parent="Oracle canonical [0,1] or unit triangle; native mesh ordering stored",
                                                node_order="Riley native, connectivity indexes local nodes",
                                                ray="Ideal normalized pinhole before principal point and focal scaling"),
                    generation_config=dict(quotas=QUOTAS,midside_bulge_limits=MIDSIDE_BULGE_LIMITS,
                                           midside_roundoff=MIDSIDE_LIMIT_ROUNDOFF, minimum_scaled_singular=p.F_MIN_SINGULAR,
                                           validity_grids=p.F_VALIDITY_GRIDS, oracle_seed_grids=p.F_SEED_GRIDS,
                                           oracle_tolerance_px=p.F_ORACLE_TOL,parent_tolerance=p.F_PARENT_TOL,
                                           root_merge_tolerance=p.F_MERGE, production_material_tolerance_px=p.ACCURACY,
                                           production_depth_tolerance_m=p.F_DEPTH_TOL,
                                           overlap_tolerance="max(0.0025, 10% of target)",
                                           fold_bend_search=CURVATURE_SEARCH, rotation_settings_deg=ANGLES,
                                           nominal_distance_m=DISTANCE, nominal_focal_m=p.FOCAL,
                                           random_population="Existing ordered 1000 per type replayed under current limits",
                                           supplemental="Explicit in-plane views of feasible primary cases to reach weighting"),
                    counts=counts,rejection_summary=rejected,cases=found)
    validate_inventory(manifest,check_files=False)
    temporary = MANIFEST.with_suffix(".tmp")
    with temporary.open("w") as file:
        file.write(encode({k:v for k,v in manifest.items() if k!="cases"})[:-1]+',"cases":[\n')
        file.write(",\n".join(encode(record) for record in found))
        file.write("\n]}\n")
    temporary.replace(MANIFEST)
    return manifest


def print_summary(manifest, action):
    populations = Counter(row["population"] for row in manifest["cases"])
    counts = ", ".join(f"{name}={populations[name]}" for name in ("control", "randomized", "manufactured"))
    target = sum(row["target"] for row in manifest["counts"] if row["population"] == "manufactured")
    print(f"{action} {len(manifest['cases'])} Case F cases ({counts}; manufactured target={target})")


def validate_inventory(manifest,check_files=True):
    ids = {row["case_id"] for row in manifest["cases"]}
    assert len(ids)==len(manifest["cases"])
    assert {row["element_type"] for row in manifest["cases"] if row["population"]=="control"}==set(p.ELEMENTS)
    assert len([row for row in manifest["cases"] if row["population"]=="control"])==5
    for row in manifest["cases"]:
        assert row["parent_case_id"] is None or row["parent_case_id"] in ids
        assert len(row["nodes"])==int(row["element_type"][-1])
        assert row["connectivity"]==list(range(len(row["nodes"])))
        mid = row["midside_deformation"]
        assert mid is None or all(node["passes_limit"] for node in mid["nodes"]), row["case_id"]
        assert row["geometry_validity"]["min_positive_depth_sampled_m"]>0
        assert row["camera"]["focal"]>0
        if row["target_family"] in ("A","B","C"):
            measure = row["fold_overlap"]
            assert abs(measure["target"]-measure["achieved"])<=max(.0025,.1*measure["target"])
            assert measure["uncertainty"]<=.0001
            assert abs(row["projected_size"]["achieved_span_px"]/row["projected_size"]["target_px"]-1)<.05
            assert row["target_family"]==row["projected_family"]
        if check_files:
            path = ROOT / row["ray_set"]["path"]
            assert digest(path)==row["ray_set"]["sha256"], row["case_id"]
            geo = open_gold(path)
            mesh = scene_mesh(row["element_type"],np.asarray(geo["nodes"]))
            assert np.array_equal(np.asarray(row["nodes"]),mesh["xyz"][mesh["connect"]]), row["case_id"]
            assert len(geo["rays"])==sum(row["ray_set"]["probe_counts"].values()), row["case_id"]
    assert manifest["schema_version"] == 1
    assert manifest["units"]["nodes"] == "m" and manifest["units"]["indexing"] == "zero-based"
    for count in manifest["counts"]:
        assert count["attempted"] == count["accepted"] + count["rejected"]
        assert count["accepted"]==sum(row["population"]==count["population"] and
                                      row["element_type"]==count["element_type"] and
                                      row["target_family"]==count["target_family"] for row in manifest["cases"])


if __name__=="__main__":
    parser=argparse.ArgumentParser(__doc__)
    parser.add_argument("--workers",type=int,default=11)
    parser.add_argument("--validate",action="store_true")
    parser.add_argument("--verbose", action="store_true", help="Show fitting and oracle progress")
    parser.add_argument("--reuse-checkpoints",type=Path,
                        help="Reuse a prior directory from the same oracle version after checking exact case inputs")
    args=parser.parse_args()
    if args.validate:
        manifest=json.loads(MANIFEST.read_text())
        validate_inventory(manifest)
        print_summary(manifest, "Validated")
    else:
        manifest=generate(args.workers,args.reuse_checkpoints,args.verbose)
        print_summary(manifest, "Generated")
