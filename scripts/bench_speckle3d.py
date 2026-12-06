#!/usr/bin/env python3
"""Freeze and compare 3D speckle replays with mandatory native bit checks."""
import argparse
import io
import json
import os
from pathlib import Path
import platform
import re
import shutil
import statistics
import subprocess
import tarfile

if __package__:
    from . import bench_speckle
    from .bench_common import claim_output, repo_root, require, sha256_file, write_json
else:
    import bench_speckle
    from bench_common import claim_output, repo_root, require, sha256_file, write_json

ROOT = repo_root()
SRC = 'src/riley/zig'
SCOPES = {'disk3d': 'snapped-disk3d-mesh-replay-v1', 'perlin3d': 'xyz-replay-evaluator-v2'}
DISK_KERNEL = f'{SRC}/speckledisk3d.zig'
DISK_TUNING = ('plate_fixed', 'plate_sparse', 'plate_dense', 'curved_fixed', 'curved_sparse', 'curved_dense', 'warped_sparse')
DISK_FULL = (*DISK_TUNING, 'plate_partial_fixed', 'plate_full_jitter', 'curved_partial_fixed', 'curved_full_jitter', 'warped_dense')
DISK_MESH_HASHES = ('mesh_coords_hash', 'mesh_connect_hash')
DISK_IDENTITY = ('scene', 'factors', 'seed', 'mesh_type', 'nodes', 'elements', *DISK_MESH_HASHES)
PERLIN_ORIGINAL = 'eab1c366'
PERLIN_CASES = ('plate_hard', 'plate_soft', 'sphere_hard', 'sphere_soft')
CELL_HASH, GRADIENT_LATTICE = EVALUATORS = ('cell-hash', 'gradient-lattice')
REPLAY_HASHES = ('replay_coords_hash', 'replay_samples_hash')
OUTPUT_HASHES = ('coords_hash', 'samples_hash')


def label(text):
    if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_.-]*', text):
        raise argparse.ArgumentTypeError('expected a name containing only letters, numbers, _, . or -')
    return text


def git(*args):
    return subprocess.check_output(['git', '--no-pager', *args], cwd=ROOT, timeout=60)


def commit(ref):
    return git('rev-parse', '--verify', f'{ref}^{{commit}}').decode().strip()


def campaign(pattern):
    return ROOT / 'out' / f'{pattern}-campaign'


def snapshot(ref, source, driver):
    if ref == 'working':
        files = git('ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', SRC)
        for name in sorted(set(filter(None, files.decode().split('\0')))):
            if (ROOT / name).is_file():
                target = source / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, target)
    else:
        archive = git('archive', ref, SRC)
        with tarfile.open(fileobj=io.BytesIO(archive)) as tree:
            tree.extractall(source, filter='data')
    shutil.copyfile(ROOT / driver, source / driver)


def options_text(precision, simd, original=None):
    text = f'pub const precision = "{precision}";\npub const simd = "{simd}";\n'
    if original is not None:
        text += f'pub const original = {str(original).lower()};\n'
    return text


def source_hashes(source):
    paths = sorted(path for path in (source / 'src').rglob('*') if path.is_file())
    return {path.relative_to(source).as_posix(): sha256_file(path) for path in (*paths, source / 'options.zig')}


def load_artifact(pattern, name, evaluator=None):
    artifact = campaign(pattern) / 'artifacts' / name
    identity = json.loads((artifact / 'identity.json').read_text(encoding='utf-8'))
    cfg = identity['config']
    require(cfg['scope'] == SCOPES[pattern], f'{name}: unexpected campaign scope')
    if evaluator is not None:
        require(evaluator in identity['evaluators'], f'{name} does not contain evaluator {evaluator}')
    exe = artifact / pattern
    require(sha256_file(exe) == identity['binary_sha256'], f'{name}: executable changed after freeze')
    manifest = artifact / 'sources.json'
    require(sha256_file(manifest) == identity['sources_manifest_sha256'], f'{name}: source manifest changed')
    recorded = json.loads(manifest.read_text(encoding='utf-8'))
    source = artifact / 'source'
    actual = source_hashes(source)
    driver = f'src/bench_{pattern}.zig'
    require(actual[driver] == cfg['driver_sha256'], f'{name}: frozen driver changed')
    if pattern == 'perlin3d' and 'options.zig' not in recorded:
        # Earlier Perlin manifests covered only the kernel tree; verify the other two inputs separately.
        original = identity['ref'] == commit(PERLIN_ORIGINAL)
        require((source / 'options.zig').read_bytes() == options_text(cfg['precision'], cfg['simd'], original).encode(),
                f'{name}: frozen build options changed')
        del actual['options.zig'], actual[driver]
    require(actual == recorded, f'{name}: source snapshot changed')
    return exe, identity


def freeze(args):
    pattern = args.pattern
    driver = f'src/bench_{pattern}.zig'
    zig_path = args.zig or shutil.which('zig')
    require(zig_path is not None, 'pass --zig or put Zig 0.17.1 on PATH')
    zig = Path(zig_path).resolve(strict=True)
    version = subprocess.check_output([zig, 'version'], timeout=60, text=True).strip()
    require(version == '0.17.1', f'expected Zig 0.17.1, got {version}')
    artifact = campaign(pattern) / 'artifacts' / args.name
    source = artifact / 'source'
    info = dict(head=commit('HEAD'))
    ref, original, parent_source = 'working', None, None
    if pattern == 'disk3d':
        require(args.kernel is None or args.from_artifact is not None, '--kernel requires --from-artifact')
        info['parent'] = args.from_artifact
        if args.from_artifact:
            parent, frozen = load_artifact(pattern, args.from_artifact)
            require(frozen['config']['driver_sha256'] == sha256_file(ROOT / driver),
                    'frozen replay driver differs from working driver')
            parent_source = parent.parent / 'source'
        else:
            require((ROOT / DISK_KERNEL).is_file(), f'{DISK_KERNEL} does not exist')
    else:
        ref = 'working' if args.ref == 'working' else commit(args.ref)
        original = ref == commit(PERLIN_ORIGINAL)
        info.update(ref=ref, evaluators=(CELL_HASH,) if original else EVALUATORS)
    claim_output(artifact)
    if parent_source:
        shutil.copytree(parent_source / 'src', source / 'src')
        if args.kernel:
            shutil.copyfile(args.kernel, source / DISK_KERNEL)
    else:
        snapshot(ref, source, driver)
    (source / 'options.zig').write_bytes(options_text(args.precision, args.simd, original).encode())

    flags = ['-O', 'ReleaseFast', '-fstrip', '-j1', '-lc', '-mcpu', args.cpu]
    command = [str(zig), 'build-exe', *flags, f'-femit-bin=../{pattern}',
               '--dep', 'campaign_options', f'-Mroot={driver}', '-Mcampaign_options=options.zig']
    sources = source_hashes(source)
    config = dict(scope=SCOPES[pattern], driver_sha256=sources[driver], zig=version, zig_sha256=sha256_file(zig),
                  precision=args.precision, simd=args.simd, flags=flags)
    if pattern == 'disk3d':
        config['experimental'] = True
        info['kernel_sha256'] = sources[DISK_KERNEL]
    manifest = artifact / 'sources.json'
    write_json(manifest, sources)
    with (artifact / 'build.log').open('w', encoding='utf-8') as log:
        log.write(json.dumps(command) + '\n')
        log.flush()
        result = subprocess.run(command, cwd=source, stdout=log, stderr=subprocess.STDOUT, timeout=600)
    require(result.returncode == 0, f'build failed; see {artifact / "build.log"}')
    require(source_hashes(source) == sources, 'frozen sources changed during build')
    write_json(artifact / 'identity.json', dict(info, config=config, command=command,
               binary_sha256=sha256_file(artifact / pattern), sources_manifest_sha256=sha256_file(manifest)))
    print(artifact.relative_to(ROOT))


def run_native(out, scope, target, case, side, mode, bits=None, **fields):
    exe, evaluator = target
    command = [str(exe), mode, *([evaluator] if evaluator else []), case, str(side)]
    if bits is not None:
        command.append(str(bits))
    parts = (case, mode, fields.get('sweep'), fields.get('index'), fields.get('variant'))
    log_label = '-'.join(str(part) for part in parts if part is not None)
    stdout, _ = bench_speckle.run_logged(command, out, log_label, 120, **fields)
    try:
        record = json.loads(stdout)
        require(tuple(record[k] for k in ('scope', 'case', 'side', 'mode')) == (scope, case, side, mode),
                'unexpected native record')
        if evaluator:
            require(record['evaluator'] == evaluator, 'unexpected native evaluator')
        hashes = OUTPUT_HASHES
        if not evaluator:
            hashes += DISK_MESH_HASHES
        if not evaluator or mode != 'bench':
            hashes += REPLAY_HASHES
        for key in hashes:
            require(re.fullmatch(r'[a-f0-9]{32}', record[key]), f'invalid native {key}')
        if evaluator == GRADIENT_LATTICE:
            for key in ('lattice_bytes', 'lattice_build_ns'):
                require(type(record.get(key)) is int and record[key] > 0, f'missing/invalid native {key}')
    except (KeyError, ValueError, TypeError) as exc:
        raise ValueError(f'{case}/{mode}: {exc}; full logs: {out / "logs" / log_label}') from exc
    return record


def compare(args):
    pattern = args.pattern
    disk = pattern == 'disk3d'
    tuning = args.profile == 'tuning'
    if disk:
        if args.classification == 'final':
            require(not tuning and args.incumbent == args.reference and args.case is None and args.repeats is None,
                    'final must compare original vs final with the default full matrix and repeats')
        defaults = DISK_TUNING if tuning else DISK_FULL
        side_default, side_max = (256 if tuning else 512), 1024
        metrics = ('setup_ns', 'eval_ns', 'combined_ns')
        tested = ('combined_ns',) if tuning else metrics[:2]
        workload = dict(setup='Prepared.init plus scratch arena lifetime; static mesh/replay allocation excluded',
                        evaluation='tile-ordered on-surface XYZ loads, Prepared.sample calls and raw bit stores')
        native_identity = DISK_IDENTITY
    else:
        defaults, side_default, side_max = PERLIN_CASES, 1024, 4096
        metrics = tested = ('eval_ns',)
        workload = dict(replay='synthetic tile-ordered reference XYZ; tilted plate and orthographic hemisphere',
                        timed='one native evaluator replay pass: coordinate loads, production sampling, and raw bit stores',
                        excluded='resource preparation, replay generation, page pre-touch, raster, image construction, hashing and I/O')
        native_identity = ('params',)
    cases = tuple(dict.fromkeys(args.case or defaults))
    checks = (*cases, 'empty') if disk and 'empty' not in cases else cases
    side = args.side if args.side is not None else side_default
    repeats = args.repeats if args.repeats is not None else (12 if tuning else 16)
    require(16 <= side <= side_max and side % 16 == 0, f'side must be a multiple of 16 in [16, {side_max}]')
    require(repeats >= 4 and repeats % 4 == 0, 'repeats must be a multiple of four >= 4')
    order = bench_speckle.schedules(repeats)
    alpha = 0.05 if tuning else 0.10
    names = (args.reference, args.incumbent or args.candidate, args.candidate)
    evaluators = (None, None, None) if disk else (CELL_HASH, args.incumbent_evaluator, args.candidate_evaluator)
    targets, identities = {}, {}
    for role, name, evaluator in zip(('reference', 'A', 'B'), names, evaluators):
        exe, identity = load_artifact(pattern, name, evaluator)
        targets[role] = (exe, evaluator)
        identities[role] = dict(identity, name=name)
        if evaluator:
            identities[role]['selected'] = evaluator
    original, incumbent, candidate = (identities[k] for k in ('reference', 'A', 'B'))
    cfg = original['config']
    require(cfg == incumbent['config'] == candidate['config'], 'reference/incumbent/candidate configurations or drivers differ')
    if not disk:
        require(original['ref'] == commit(PERLIN_ORIGINAL), f'--reference must be frozen from {PERLIN_ORIGINAL}')
    elif args.classification in ('minor', 'radical'):
        require(incumbent['binary_sha256'] != candidate['binary_sha256'], 'identical binaries are not candidates')

    out = campaign(pattern) / 'runs' / args.name
    claim_output(out)
    scope = SCOPES[pattern]
    affinity = sorted(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else None
    write_json(out / 'metadata.json', dict(
        workload, scope=scope, profile=args.profile, classification=args.classification, description=args.description,
        platform=platform.platform(), affinity=affinity, workers=1, side=side, cases=cases, check_cases=checks,
        check_only=args.check_only, repeats_per_variant=repeats, schedules=order, alpha=alpha, tested=tested,
        reference=original, incumbent=incumbent, candidate=candidate, runner_sha256=sha256_file(Path(__file__)),
        stats_source_sha256=sha256_file(Path(bench_speckle.__file__))))
    identity_keys = ('build', *native_identity)
    if disk:
        identity_keys += REPLAY_HASHES
    check_keys = (*identity_keys, 'samples', 'edge_samples', *OUTPUT_HASHES,
                  *(('foreground_samples',) if disk else REPLAY_HASHES))
    refs, lattice_bytes = {}, {}
    for case in checks:
        bits = out / f'{case}.bits'
        expected = refs[case] = run_native(out, scope, targets['reference'], case, side, 'capture', bits)
        keys = ('zig', 'precision', 'simd')
        require(all(expected['build'][k] == cfg[k] for k in keys) and expected['build']['optimize'] == 'fast',
                'unexpected native build identity')
        replay_samples = expected['samples'] - expected['edge_samples']
        require(expected['edge_samples'] > 0 and replay_samples > 0, 'empty replay or edge set')
        if disk:
            require(replay_samples == side * side, 'unexpected mesh replay size')
            foreground = expected['foreground_samples']
            require(foreground == 0 if case == 'empty' else 0 < foreground < expected['samples'],
                    f'{case}: unexpected foreground count {foreground}')
        for variant in 'AB':
            got = run_native(out, scope, targets[variant], case, side, 'check', bits, variant=variant)
            for key in check_keys:
                require(got[key] == expected[key], f'{case}/{variant} bit check differs on {key}')
            lattice_bytes[case, variant] = got.get('lattice_bytes')
    print(f'{len(checks)} cases: native bitwise checks passed for A and B', flush=True)
    if args.check_only:
        return

    groups = {case: [{'A': [], 'B': []} for _ in order] for case in cases}
    for sweep, schedule in enumerate(order):
        for case in cases:
            expected = refs[case]
            for index, variant in enumerate(schedule):
                got = run_native(out, scope, targets[variant], case, side, 'bench', variant=variant, sweep=sweep, index=index)
                for key in identity_keys:
                    require(got[key] == expected[key], f'{case}/{variant} measurement differs on {key}')
                require(got['samples'] == expected['samples'] - expected['edge_samples'] and got['edge_samples'] == 0
                        and all(got[k] == expected[f'replay_{k}'] for k in OUTPUT_HASHES),
                        f'{case}/{variant} measurement replay differs from bit-checked replay')
                if not disk:
                    require(got.get('lattice_bytes') == lattice_bytes[case, variant],
                            f'{case}/{variant}: inconsistent prepared lattice size')
                require(all(type(got[k]) is int and got[k] > 0 for k in (metrics[:2] if disk else metrics)), 'invalid timings')
                if disk:
                    got['combined_ns'] = got['setup_ns'] + got['eval_ns']
                groups[case][sweep][variant].append(got)
    report(out, groups, metrics, tested, alpha)


def report(out, groups, metrics, tested, alpha):
    rows = []
    for case, sweeps in groups.items():
        for metric in metrics:
            blocks = [tuple([r[metric] for r in block[v]] for v in 'AB') for block in sweeps]
            a_ns, b_ns, ratio, delta = bench_speckle.timing_summary(blocks)
            row = dict(case=case, metric=metric, incumbent_median_ns=a_ns, candidate_median_ns=b_ns,
                       ratio=ratio, mean_delta_ns=delta)
            if metric in tested:
                row['permutation'] = bench_speckle.permutation(blocks)
            rows.append(row)
    primary = [row for row in rows if 'permutation' in row]
    for row, adjusted in zip(primary, bench_speckle.holm([r['permutation']['p'] for r in primary])):
        row['holm_p'] = adjusted
        direction = 'win' if row['mean_delta_ns'] < 0 else 'loss'
        row['direction'] = direction if adjusted <= alpha else 'inconclusive'
    for row in rows:
        verdict = f"Holm p={row['holm_p']:.4g} ({row['direction']})" if 'holm_p' in row else 'descriptive'
        print(f"{row['case']:21} {row['metric']:11} {row['incumbent_median_ns']:12,.0f} -> "
              f"{row['candidate_median_ns']:12,.0f} ns  B/A={row['ratio']:.4f} {verdict}")
    ratios = {metric: statistics.geometric_mean(r['ratio'] for r in rows if r['metric'] == metric) for metric in metrics}
    write_json(out / 'results.json', dict(cases=rows, geometric_mean_ratios=ratios, alpha=alpha, tested=tested,
               wins=sum(row['direction'] == 'win' for row in primary), losses=sum(row['direction'] == 'loss' for row in primary)))
    print('Geometric B/A of case-median ratios: ' + ', '.join(f'{key}={value:.4f}' for key, value in ratios.items()))
    print(out.relative_to(ROOT))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    patterns = parser.add_subparsers(dest='pattern', required=True)
    for pattern, help_text in (('disk3d', 'mesh preparation and snapped disk evaluation'),
                               ('perlin3d', 'Perlin evaluator on synthetic XYZ')):
        disk = pattern == 'disk3d'
        commands = patterns.add_parser(pattern, help=help_text).add_subparsers(dest='command', required=True)
        build = commands.add_parser('freeze', help='build one immutable source snapshot')
        build.add_argument('name', type=label)
        build.add_argument('--zig', type=Path, help='Zig 0.17.1 executable (defaults to zig on PATH)')
        build.add_argument('--precision', choices=('f64', 'f32'), default='f64')
        build.add_argument('--simd', choices=('on', 'off'), default='on')
        build.add_argument('--cpu', default='native')
        if disk:
            build.add_argument('--from-artifact', type=label, help='build from an existing frozen disk source tree')
            build.add_argument('--kernel', type=Path, help='replace only the disk kernel (requires --from-artifact)')
        else:
            build.add_argument('--ref', default='working', help='Git ref or working (default)')
        run = commands.add_parser('compare', help='fresh-process A/B with mandatory native bit checks')
        run.add_argument('name', type=label)
        run.add_argument('--candidate', type=label, required=True)
        if disk:
            run.add_argument('--reference', type=label, default='baseline')
            run.add_argument('--incumbent', type=label, default='baseline')
            run.add_argument('--case', choices=(*DISK_FULL, 'empty'), action='append')
            run.add_argument('--side', type=int, help='replay side (default: tuning 256, full 512)')
        else:
            run.add_argument('--reference', type=label, required=True)
            run.add_argument('--incumbent', type=label, help='defaults to the candidate artifact')
            run.add_argument('--incumbent-evaluator', choices=EVALUATORS, default=CELL_HASH)
            run.add_argument('--candidate-evaluator', choices=EVALUATORS, default=GRADIENT_LATTICE)
            run.add_argument('--case', choices=PERLIN_CASES, action='append')
            run.add_argument('--side', type=int, help='replay grid side before sphere silhouette clipping (default: 1024)')
        run.add_argument('--classification', choices=('minor', 'radical', 'control', 'final'), required=True)
        run.add_argument('--description', help='candidate change or reason for this run, recorded in metadata')
        run.add_argument('--profile', choices=('tuning', 'full'), default='tuning')
        run.add_argument('--repeats', type=int, help='runs per variant (default: tuning 12, full 16)')
        run.add_argument('--check-only', action='store_true')
    args = parser.parse_args()
    try:
        (freeze if args.command == 'freeze' else compare)(args)
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
