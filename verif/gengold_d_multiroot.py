"""Generate or resume independent D reference files."""
import argparse

from multiroot import saved_gold

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true")
    args = parser.parse_args()
    print(f"{len(saved_gold(args.smoke, generate=True))} reference geometry checkpoints")
