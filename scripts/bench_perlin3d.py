#!/usr/bin/env python3
"""Freeze or compare Perlin3D evaluator replays under the shared scheduler."""
import argparse
import io
import json
import math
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
OUT = ROOT / 'out/perlin3d-campaign'

ORIGINAL = 'eab1c366'
SRC = 'src/riley/zig'
DRIVER = 'src/bench_perlin3d.zig'
SCOPE = 'xyz-replay-evaluator-v1'
CASES = ('plate_hard', 'plate_soft', 'sphere_hard', 'sphere_soft')


def git(*args):
    return subprocess.check_output(['git', '--no-pager', *args], cwd=ROOT, timeout=60)


def commit(ref):
    return git('rev-parse', '--verify', f'{ref}^{{commit}}').decode().strip()


def label(text):
    if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_.-]*', text):
        raise argparse.ArgumentTypeError('expected a name containing only letters, numbers, _, . or -')
    return text


def snapshot(ref, dest):
    if ref == 'working':
        files = git('ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', SRC)
        for name in sorted(set(filter(None, files.decode().split('\0')))):
            source = ROOT / name
            if source.is_file():
                target = dest / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target)
    else:
        archive = git('archive', ref, SRC)
        with tarfile.open(fileobj=io.BytesIO(archive)) as source:
            source.extractall(dest, filter='data')
    shutil.copyfile(ROOT / DRIVER, dest / DRIVER)
    return {str(path.relative_to(dest)): sha256_file(path)
            for path in sorted((dest / SRC).rglob('*')) if path.is_file()}


def freeze(args):
    zig_path = args.zig or shutil.which('zig')
    require(zig_path is not None, 'pass --zig or put Zig 0.17.1 on PATH')
    zig = Path(zig_path).resolve(strict=True)
    version = subprocess.check_output([zig, 'version'], timeout=60, text=True).strip()
    require(version == '0.17.1', f'expected Zig 0.17.1, got {version}')
    artifact = OUT / 'artifacts' / args.name
    claim_output(artifact)
    source = artifact / 'source'
    head = commit('HEAD')
    ref = 'working' if args.ref == 'working' else commit(args.ref)
    sources = snapshot(ref, source)
    evaluators = list(dict.fromkeys(['baseline', *args.evaluator]))
    (source / 'options.zig').write_text(f'pub const precision = "{args.precision}";\n'
                       f'pub const simd = "{args.simd}";\n'
                       'pub const evaluators = .{' + ', '.join(map(json.dumps, evaluators)) + '};\n',
                       encoding='utf-8')

    flags = ['-O', 'ReleaseFast', '-fstrip', '-j1', '-lc', '-mcpu', args.cpu]
    command = [str(zig), 'build-exe', *flags, '-femit-bin=../perlin3d',
               '--dep', 'campaign_options', f'-Mroot={DRIVER}', '-Mcampaign_options=options.zig']
    config = dict(scope=SCOPE, driver_sha256=sha256_file(source / DRIVER), zig=version, zig_sha256=sha256_file(zig),
                  precision=args.precision, simd=args.simd, experimental=True, flags=flags)
    write_json(artifact / 'sources.json', sources)
    with (artifact / 'build.log').open('w', encoding='utf-8') as log:
        log.write(json.dumps(command) + '\n')
        log.flush()
        result = subprocess.run(command, cwd=source, stdout=log, stderr=subprocess.STDOUT, timeout=600)
    require(result.returncode == 0, f'build failed; see {artifact / "build.log"}')
    write_json(artifact / 'identity.json', dict(config=config, command=command, ref=ref, head=head,
               evaluators=evaluators, binary_sha256=sha256_file(artifact / 'perlin3d'),
               sources_manifest_sha256=sha256_file(artifact / 'sources.json')))
    print(artifact.relative_to(ROOT))


def load_artifact(name, evaluator):
    artifact = OUT / 'artifacts' / name
    identity = json.loads((artifact / 'identity.json').read_text(encoding='utf-8'))
    require(evaluator in identity['evaluators'], f'{name} does not contain evaluator {evaluator}')
    exe = artifact / 'perlin3d'
    require(sha256_file(exe) == identity['binary_sha256'], f'{name} executable changed after freeze')
    return exe, identity


def run_native(out, exe, evaluator, case, side, mode, reference=None, **fields):
    command = [str(exe), mode, evaluator, case, str(side)]
    command += [str(reference)] if reference is not None else []
    label_parts = (case, mode, fields.get('sweep'), fields.get('index'), fields.get('variant'))
    log_label = '-'.join(str(part) for part in label_parts if part is not None)
    stdout, _ = bench_speckle.run_logged(command, out, log_label, 120, **fields)
    try:
        record = json.loads(stdout)
        require((record['case'], record['evaluator'], record['mode'], record['side'], record['scope'])
                == (case, evaluator, mode, side, SCOPE), 'unexpected native record')
        for key in ('coords_hash', 'samples_hash'):
            require(re.fullmatch(r'[a-f0-9]{32}', record[key]), f'missing/invalid native {key}')
        if evaluator.startswith('lattice_'):
            for key in ('lattice_bytes', 'lattice_build_ns'):
                require(type(record.get(key)) is int and record[key] > 0, f'{case}: missing {key}')
    except (KeyError, ValueError, TypeError) as exc:
        raise ValueError(f'{case}/{evaluator}/{mode}: {exc}; full logs: {out / "logs" / log_label}') from exc
    return record


def compare(args):
    out = OUT / 'runs' / args.name
    claim_output(out)
    reference, original = load_artifact(args.reference, 'baseline')
    require(original['ref'] == commit(ORIGINAL), f'--reference must be frozen from {ORIGINAL}')
    incumbent_name = args.incumbent or args.reference
    a, incumbent = load_artifact(incumbent_name, args.incumbent_evaluator)
    b, candidate = load_artifact(args.candidate, args.candidate_evaluator)
    require(original['config'] == incumbent['config'] == candidate['config'],
            'reference/incumbent/candidate toolchain, build flags, or replay driver differ')
    case_order = tuple(dict.fromkeys(args.case or CASES))
    repeats = args.repeats if args.repeats is not None else (12 if args.profile == 'tuning' else 16)
    require(repeats >= 4 and repeats % 4 == 0, 'repeats per variant must be a positive multiple of four')
    require(16 <= args.side <= 4096 and args.side % 16 == 0, 'side must be a multiple of 16 in [16, 4096]')
    alpha = 0.05 if args.profile == 'tuning' else 0.10
    order = bench_speckle.schedules(repeats)
    variants = {'A': (a, args.incumbent_evaluator), 'B': (b, args.candidate_evaluator)}
    write_json(out / 'metadata.json', dict(
        scope=SCOPE, replay='synthetic tile-ordered reference XYZ; tilted plate and orthographic hemisphere',
        timed='one native evaluator replay pass: coordinate loads, sampling, and raw bit stores',
        excluded='resource preparation, replay generation, page pre-touch, raster, image construction, hashing and I/O',
        workers=1, platform=platform.platform(), affinity=sorted(os.sched_getaffinity(0)),
        profile=args.profile, classification=args.classification, side=args.side, cases=case_order,
        check_only=args.check_only, repeats_per_variant=repeats, order=order, alpha=alpha,
        reference={**original, 'name': args.reference, 'selected': 'baseline'},
        incumbent={**incumbent, 'name': incumbent_name, 'selected': variants['A'][1]},
        candidate={**candidate, 'name': args.candidate, 'selected': variants['B'][1]},
        runner_sha256=sha256_file(Path(__file__)),
        stats_source_sha256=sha256_file(Path(bench_speckle.__file__))))
    blocks = {case: [{'A': [], 'B': []} for _ in order] for case in case_order}
    refs = {}
    lattice_bytes = {}
    for case in case_order:
        bits = out / f'{case}.bits'
        refs[case] = expected = run_native(out, reference, 'baseline', case, args.side, 'capture', bits)
        build = expected['build']
        require((build['zig'], build['precision'], build['simd'], build['experimental'], build['optimize'])
                == (original['config']['zig'], original['config']['precision'], original['config']['simd'], True, 'fast'),
                'unexpected native build identity')
        require(expected['edge_samples'] > 0 and expected['samples'] > expected['edge_samples'], 'empty replay or edge set')
        for side, (exe, evaluator) in variants.items():
            actual = run_native(out, exe, evaluator, case, args.side, 'check', bits, variant=side)
            lattice_bytes[case, side] = actual.get('lattice_bytes')
            for key in ('build', 'params', 'samples', 'edge_samples', 'coords_hash', 'samples_hash',
                        'replay_coords_hash', 'replay_samples_hash'):
                require(actual[key] == expected[key], f'{case}/{side} differs on {key}')
    print(f'{len(case_order)} cases: native bitwise checks passed for A and B', flush=True)
    if args.check_only:
        return
    for sweep, schedule in enumerate(order):
        for case in case_order:
            expected = refs[case]
            for index, side in enumerate(schedule):
                exe, evaluator = variants[side]
                got = run_native(out, exe, evaluator, case, args.side, 'bench',
                                 variant=side, sweep=sweep, index=index)
                require(got['build'] == expected['build'] and got['params'] == expected['params'],
                        f'{case}/{side}: measurement identity changed')
                require(got['samples'] == expected['samples'] - expected['edge_samples']
                        and got['edge_samples'] == 0 and got['coords_hash'] == expected['replay_coords_hash']
                        and got['samples_hash'] == expected['replay_samples_hash'],
                        f'{case}/{side}: measurement replay fingerprint differs')
                require(got.get('lattice_bytes') == lattice_bytes[case, side],
                        f'{case}/{side}: inconsistent prepared lattice size')
                require(type(got['eval_ns']) is int and got['eval_ns'] > 0, 'invalid evaluator time')
                blocks[case][sweep][side].append(got['eval_ns'])
    rows = []
    for case, sweeps in blocks.items():
        measurements = [(block['A'], block['B']) for block in sweeps]
        a_ns, b_ns, ratio, delta = bench_speckle.timing_summary(measurements)
        rows.append(dict(case=case, incumbent_median_ns=a_ns, candidate_median_ns=b_ns,
                         ratio=ratio, mean_delta_ns=delta,
                         permutation=bench_speckle.permutation(measurements)))
    for row, adjusted in zip(rows, bench_speckle.holm([row['permutation']['p'] for row in rows])):
        row['holm_p'] = adjusted
        direction = 'win' if row['mean_delta_ns'] < 0 else 'loss'
        row['direction'] = direction if adjusted <= alpha else 'inconclusive'
        print(f"{row['case']:12} {row['incumbent_median_ns']:12,.0f} -> {row['candidate_median_ns']:12,.0f} ns"
              f"  B/A={row['ratio']:.4f} Holm p={adjusted:.4g} ({row['direction']})")
    ratio = math.exp(statistics.mean(math.log(row['ratio']) for row in rows))
    write_json(out / 'results.json', dict(cases=rows, geometric_mean_ratio=ratio, alpha=alpha,
               wins=sum(row['direction'] == 'win' for row in rows),
               losses=sum(row['direction'] == 'loss' for row in rows)))
    print(f'Geometric mean B/A={ratio:.4f}; ratios use medians, Holm tests and directions use means.')
    print(out.relative_to(ROOT))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    build = commands.add_parser('freeze', help='build one immutable artifact from a git ref or working source')
    build.add_argument('name', type=label)
    build.add_argument('--ref', default='working')
    build.add_argument('--zig', type=Path, help='Zig 0.17.1 executable (defaults to zig on PATH)')
    build.add_argument('--precision', choices=('f64', 'f32'), default='f64')
    build.add_argument('--simd', choices=('on', 'off'), default='on')
    build.add_argument('--cpu', default='native')
    build.add_argument('--evaluator', action='append', default=[], help='compile tag in addition to baseline; repeatable')
    run = commands.add_parser('compare', help='one-shot A/B with mandatory native checks and fingerprints')
    run.add_argument('name', type=label)
    run.add_argument('--reference', type=label, required=True)
    run.add_argument('--incumbent', type=label, help='defaults to the original reference artifact')
    run.add_argument('--candidate', type=label, required=True)
    run.add_argument('--incumbent-evaluator', default='baseline')
    run.add_argument('--candidate-evaluator', required=True)
    run.add_argument('--classification', choices=('minor', 'radical', 'control', 'final'), required=True)
    run.add_argument('--profile', choices=('tuning', 'full'), default='tuning')
    run.add_argument('--case', choices=CASES, action='append')
    run.add_argument('--side', type=int, default=1024, help='replay grid side before sphere silhouette clipping')
    run.add_argument('--repeats', type=int, help='per variant; tuning 12, full 16')
    run.add_argument('--check-only', action='store_true')
    args = parser.parse_args()
    try:
        (freeze if args.command == 'freeze' else compare)(args)
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
