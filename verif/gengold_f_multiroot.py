"""Generate or resume independent F reference files."""
import argparse
from pathlib import Path

from generate_verif_f_cases import generate, print_summary
from multiroot import saved_gold

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--reuse-checkpoints", type=Path)
    args = parser.parse_args()
    if args.smoke:
        print(f"{len(saved_gold(True, generate=True, verbose=args.verbose))} reference geometry checkpoints")
    else:
        manifest = generate(workers=11, reuse_dir=args.reuse_checkpoints, verbose=args.verbose)
        print_summary(manifest, "Generated")
