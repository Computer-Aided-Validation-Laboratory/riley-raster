#!/usr/bin/env python3
# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Generate the Case F multi-root input, classifier, and sample success-rate tables."""

from collections import Counter, defaultdict
import csv
from pathlib import Path

from multiroot_population import ANGLES, OVERLAPS, QUOTAS
import paper_captions as cap
from paper_figs_common import ROOT, finalize_bundle, parse_args
import verif_params as p


DEFAULT_RESULTS_DIR = ROOT / p.OUTPUT_DIR / "multiroot_v5_baseline" / "verification" / "parts"
SYNTHETIC_RESULTS_OVERRIDES = (
    ROOT / p.OUTPUT_DIR / "verif_f_synthetic" / "f_multiroot" / "results.csv",
    ROOT / p.OUTPUT_DIR / "verif_d_synthetic" / "d_multiroot" / "results.csv",
)
# Disabled by default: case-level success/failure rates are misleading when a
# failing geometry has only a very small fraction of failing samples (e.g. < 0.5%).
GENERATE_CASE_SUCCESS_TABLE = False
SOLVER_MODES = (
    ("singleroot", "Single-root"),
    ("multiroot_fast", "Multi-root fast"),
    ("multiroot_robust", "Multi-root robust"),
)
TOPOLOGIES = (
    ("control", "Planar"),
    ("A", "Edge-aligned fold"),
    ("B", "Corner fold"),
    ("C", "Oblique fold"),
    ("D", "Cusp fold"),
    ("E", "Centred interior fold"),
    ("F", "Off-centre interior fold"),
    ("lhs", "Random LHS"),
    ("sphere", "Sphere meshes"),
)


def result_csv_paths(results_dir):
    results_dir = Path(results_dir).expanduser()
    direct = results_dir / "results.csv"
    if direct.is_file():
        return [direct]
    paths = sorted(results_dir.glob("*/f_multiroot/results.csv")) or sorted(
        results_dir.glob("*/d_multiroot/results.csv")
    )
    if paths:
        override = next((cand for cand in SYNTHETIC_RESULTS_OVERRIDES if cand.is_file()), None)
        if override is not None:
            paths = [
                override if path.parents[1].name == "synthetic" else path
                for path in paths
            ]
        return paths
    paths = sorted(results_dir.glob("*/results.csv"))
    if paths:
        return paths
    raise FileNotFoundError(f"No Case F results.csv files found under {results_dir}")


def load_case_f_stats(results_dir):
    wanted = {mode for mode, _ in SOLVER_MODES}
    sample_tot = defaultdict(int)
    sample_pass = defaultdict(int)
    cfg_seen = defaultdict(set)
    cfg_fail = defaultdict(set)
    cls_pred = {}
    cls_el = {}
    cls_has_multi = defaultdict(bool)
    cls_has_front = defaultdict(bool)

    for path in result_csv_paths(results_dir):
        shard = path.parents[1].name if path.parent.name in ("f_multiroot", "d_multiroot") else path.parent.name
        with path.open(newline="", encoding="utf-8") as stream:
            for row in csv.DictReader(stream):
                mode = row["mode"]
                if mode not in wanted or row["status"] not in ("PASS", "FAIL"):
                    continue
                key = (mode, row["family"], row["element"])
                cid = (shard, row["config_id"])
                sample_tot[key] += 1
                cfg_seen[key].add(cid)
                if row["status"] == "PASS":
                    sample_pass[key] += 1
                else:
                    cfg_fail[key].add(cid)
                if mode == "multiroot_robust":
                    pred = row.get("classifier", "")
                    if pred:
                        cls_pred[cid] = pred
                        cls_el[cid] = row["element"]
                        if int(row["root_count"]) > 1:
                            cls_has_multi[cid] = True
                        if int(row["front_facing_roots"]) > 0:
                            cls_has_front[cid] = True

    cls_cm = Counter()
    for cid, pred in cls_pred.items():
        el = cls_el[cid]
        if el not in p.HIGH_ORDER:
            continue
        if cls_has_multi[cid]:
            truth = "multi"
        elif cls_has_front[cid]:
            truth = "single"
        else:
            continue  # Exclude pure back-facing draws from the single/multi table.
        cls_cm[(el, truth, pred)] += 1

    return sample_tot, sample_pass, cfg_seen, cfg_fail, cls_cm


def inputs_table():
    overlaps = ", ".join(f"{int(round(100 * value))}" for value in OVERLAPS)
    higher = ", ".join(rf"\texttt{{{el}}}" for el in p.HIGH_ORDER)
    det_samples = f"{p.F_DETERMINISTIC_RAYS:,}"
    rand_samples = f"{p.F_RANDOM_RAYS:,}"
    rows = (
        ("Planar",
         "All",
         "Face-on planar reference geometry",
         "1",
         det_samples),
        ("Edge-aligned fold",
         higher,
         rf"Overlap ${overlaps}\%$; gentle/moderate/sharp; front-to-front \& back-to-back; {len(ANGLES)} poses",
         str(QUOTAS["A"]),
         det_samples),
        ("Corner fold",
         higher,
         "Same strip sweep",
         str(QUOTAS["B"]),
         det_samples),
        ("Oblique fold",
         higher,
         "Same strip sweep",
         str(QUOTAS["C"]),
         det_samples),
        ("Cusp fold",
         higher,
         "Analytic cubic root scaling and depth stretch",
         str(QUOTAS["D"]),
         det_samples),
        ("Centred interior fold",
         higher,
         r"Graph-surface constant; degree 3 for \texttt{quad8}, 4 for \texttt{quad9}",
         str(QUOTAS["E"]),
         det_samples),
        ("Off-centre interior fold",
         higher,
         r"Graph-surface constant; degree 3 for \texttt{quad8}, 4 for \texttt{quad9}",
         str(QUOTAS["F"]),
         det_samples),
        ("Random LHS",
         higher,
         r"Width $5$--$1000\,\mathrm{px}$, aspect $1$--$5$, depth ratio $2$--$50$, tilt $0^\circ$--$88^\circ$",
         f"{p.F_ACCEPTED:,}",
         rand_samples),
        ("Sphere meshes",
         higher,
         r"Production sphere meshes (200 and 2,000 elements)",
         "2",
         "16,659"),
    )
    body = "\n".join(" & ".join(row) + r" \\" for row in rows)
    return rf"""\begin{{table}}[!htbp]
\centering
\small
\setlength{{\tabcolsep}}{{4pt}}
\caption{{{cap.F_TAB_INPUTS}}}
\label{{tab:verif_f_inputs}}
\begin{{tabulary}}{{\textwidth}}{{llLrr}}
\hline
Fold topology & Elements & Parameters & Num.\ Cases & Samples/Case \\
\hline
{body}
\hline
\end{{tabulary}}
\end{{table}}
"""


def fmt_pct(passed, total, decimals):
    if total == 0:
        return r"\textemdash"
    return f"{100.0 * passed / total:.{decimals}f}"


def classifier_table(cls_cm):
    lines = []
    tot_by_tp = Counter()
    for el in p.HIGH_ORDER:
        for truth, label in (("single", "Single-root"), ("multi", "Multi-root")):
            pred_s = cls_cm[(el, truth, "single")]
            pred_m = cls_cm[(el, truth, "multi")]
            pred_b = cls_cm[(el, truth, "backface")]
            if pred_b != 0:
                raise ValueError(f"Unexpected backface prediction for {el} {truth}: {pred_b}")
            total = pred_s + pred_m
            tot_by_tp[(truth, "single")] += pred_s
            tot_by_tp[(truth, "multi")] += pred_m
            lines.append(
                rf"\texttt{{{el}}} & {label} & {pred_s:,} ({fmt_pct(pred_s, total, 1)}\%) & "
                rf"{pred_m:,} ({fmt_pct(pred_m, total, 1)}\%) & {total:,} \\"
            )

    summary_lines = []
    for truth, label in (("single", "Single-root"), ("multi", "Multi-root")):
        pred_s = tot_by_tp[(truth, "single")]
        pred_m = tot_by_tp[(truth, "multi")]
        total = pred_s + pred_m
        summary_lines.append(
            rf"\textbf{{All}} & \textbf{{{label}}} & \textbf{{{pred_s:,} ({fmt_pct(pred_s, total, 1)}\%)}} & "
            rf"\textbf{{{pred_m:,} ({fmt_pct(pred_m, total, 1)}\%)}} & \textbf{{{total:,}}} \\"
        )

    single_total = tot_by_tp[("single", "single")] + tot_by_tp[("single", "multi")]
    multi_total = tot_by_tp[("multi", "single")] + tot_by_tp[("multi", "multi")]
    overrouted = tot_by_tp[("single", "multi")]
    caption = cap.F_TAB_CLASSIFIER.format(
        multi_total=multi_total,
        overrouted=overrouted,
        single_total=single_total,
        overroute_pct=100.0 * overrouted / single_total if single_total else 0.0,
    )
    body = "\n".join(lines)
    summary = "\n".join(summary_lines)
    return rf"""\begin{{table}}[!htbp]
\centering
\small
\setlength{{\tabcolsep}}{{5pt}}
\caption{{{caption}}}
\label{{tab:verif_f_classifier}}
\begin{{tabular}}{{@{{}}llrrr@{{}}}}
\hline
Element & True class & Pred.\ Single-root & Pred.\ Multi-root & Total \\
\hline
{body}
\hline
{summary}
\hline
\end{{tabular}}
\end{{table}}
"""


def success_table(passed_map, total_map, *, decimals, caption_template, label, count_key):
    lines = []
    tot_by_me = defaultdict(int)
    pass_by_me = defaultdict(int)
    for family, name in TOPOLOGIES:
        cells = [name]
        for mode, _ in SOLVER_MODES:
            for el in p.HIGH_ORDER:
                pt = passed_map[(mode, family, el)]
                tt = total_map[(mode, family, el)]
                pass_by_me[(mode, el)] += pt
                tot_by_me[(mode, el)] += tt
                cells.append(fmt_pct(pt, tt, decimals))
        lines.append(" & ".join(cells) + r" \\")

    total_cells = [r"\textbf{All topologies}"]
    for mode, _ in SOLVER_MODES:
        for el in p.HIGH_ORDER:
            total_cells.append(rf"\textbf{{{fmt_pct(pass_by_me[(mode, el)], tot_by_me[(mode, el)], decimals)}}}")

    overall = {}
    for mode, _ in SOLVER_MODES:
        t = sum(tot_by_me[(mode, el)] for el in p.HIGH_ORDER)
        ok = sum(pass_by_me[(mode, el)] for el in p.HIGH_ORDER)
        overall[mode] = (ok, t, 100.0 * ok / t if t else 0.0)

    caption = caption_template.format(
        **{
            count_key: overall["multiroot_robust"][1],
            "single_pct": overall["singleroot"][2],
            "fast_pct": overall["multiroot_fast"][2],
            "robust_pct": overall["multiroot_robust"][2],
        }
    )
    major_headers = " & ".join(rf"\multicolumn{{3}}{{c}}{{{short}}}" for _, short in SOLVER_MODES)
    elem_headers = " & ".join(rf"\texttt{{{el}}}" for _ in SOLVER_MODES for el in p.HIGH_ORDER)
    body = "\n".join(lines)
    total_row = " & ".join(total_cells) + r" \\"
    return rf"""\begin{{table*}}[!htbp]
\centering
\small
\setlength{{\tabcolsep}}{{3.5pt}}
\caption{{{caption}}}
\label{{{label}}}
\begin{{tabular}}{{@{{}}lrrrrrrrrr@{{}}}}
\hline
 & {major_headers} \\
Fold topology & {elem_headers} \\
\hline
{body}
\hline
{total_row}
\hline
\end{{tabular}}
\end{{table*}}
"""


def load_sphere_stats(results_dir):
    wanted = {mode for mode, _ in SOLVER_MODES}
    tot = defaultdict(int)
    fail = defaultdict(int)
    for path in result_csv_paths(results_dir):
        shard = path.parents[1].name if path.parent.name in ("f_multiroot", "d_multiroot") else path.parent.name
        if not shard.startswith("sphere"):
            continue
        mesh_name, element = shard.split("_", 1)
        with path.open(newline="", encoding="utf-8") as stream:
            for row in csv.DictReader(stream):
                mode = row["mode"]
                if mode not in wanted or row["status"] not in ("PASS", "FAIL"):
                    continue
                key = (mesh_name, element, mode)
                tot[key] += 1
                if row["status"] == "FAIL":
                    fail[key] += 1
    return tot, fail


def sphere_table(results_dir):
    tot, fail = load_sphere_stats(results_dir)
    lines = []
    samples_per_mesh = 0
    for mesh_name in ("sphere200", "sphere2000"):
        for el in p.HIGH_ORDER:
            total = tot[(mesh_name, el, "multiroot_robust")]
            samples_per_mesh = max(samples_per_mesh, total)
            cells = [
                rf"\texttt{{{mesh_name}}}",
                rf"\texttt{{{el}}}",
                *(fmt_pct(total - fail[(mesh_name, el, mode)], total, 2) for mode, _ in SOLVER_MODES),
            ]
            lines.append(" & ".join(cells) + r" \\")
    caption = cap.F_TAB_SPHERE.format(samples_per_mesh=samples_per_mesh)
    mode_headers = " & ".join(short for _, short in SOLVER_MODES)
    body = "\n".join(lines)
    return rf"""\begin{{table}}[!htbp]
\centering
\small
\setlength{{\tabcolsep}}{{5pt}}
\caption{{{caption}}}
\label{{tab:verif_f_sphere}}
\begin{{tabular}}{{@{{}}llrrr@{{}}}}
\hline
Mesh & Element & {mode_headers} \\
\hline
{body}
\hline
\end{{tabular}}
\end{{table}}
"""


def main():
    args = parse_args(__doc__, results_dir=DEFAULT_RESULTS_DIR)
    output = args.output.expanduser()
    paper = args.paper_dir.expanduser()
    output.mkdir(parents=True, exist_ok=True)
    sample_tot, sample_pass, cfg_seen, cfg_fail, cls_cm = load_case_f_stats(args.results)
    case_tot = {k: len(v) for k, v in cfg_seen.items()}
    case_pass = {k: len(cfg_seen[k]) - len(cfg_fail[k]) for k in cfg_seen}

    (output / "verif_f_tab_inputs.tex").write_text(inputs_table(), encoding="utf-8")
    (output / "verif_f_tab_classifier.tex").write_text(classifier_table(cls_cm), encoding="utf-8")
    (output / "verif_f_tab_sample_success.tex").write_text(
        success_table(
            sample_pass, sample_tot, decimals=2,
            caption_template=cap.F_TAB_SAMPLE_SUCCESS,
            label="tab:verif_f_sample_success",
            count_key="total_samples",
        ),
        encoding="utf-8",
    )
    if GENERATE_CASE_SUCCESS_TABLE:
        (output / "verif_f_tab_case_success.tex").write_text(
            success_table(
                case_pass, case_tot, decimals=1,
                caption_template=cap.F_TAB_CASE_SUCCESS,
                label="tab:verif_f_case_success",
                count_key="total_cases",
            ),
            encoding="utf-8",
        )
    else:
        (output / "verif_f_tab_case_success.tex").unlink(missing_ok=True)
        if args.sync_paper:
            (paper / "verif_f_tab_case_success.tex").unlink(missing_ok=True)
            (paper / "review" / "verif_f_tab_case_success.tex").unlink(missing_ok=True)
    (output / "verif_f_tab_sphere.tex").write_text(sphere_table(args.results), encoding="utf-8")
    for obsolete in ("verif_f_tab_results.tex", "verif_f_tab_ray_success.tex"):
        (output / obsolete).unlink(missing_ok=True)
        if args.sync_paper:
            (paper / obsolete).unlink(missing_ok=True)
            (paper / "review" / obsolete).unlink(missing_ok=True)
    finalize_bundle(args)
    print(f"F: wrote inputs, classifier, sample-success, and sphere tables in {output}")


if __name__ == "__main__":
    main()
