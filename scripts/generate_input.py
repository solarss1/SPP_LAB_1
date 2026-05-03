#!/usr/bin/env python3
import argparse
import random

WORDS = """
parallel distributed cloud azure parcs java word count map reduce algorithm worker daemon host server
performance benchmark sequential input output university laboratory experiment computation data text frequency
""".split()

parser = argparse.ArgumentParser()
parser.add_argument("--out", default="input_large.txt")
parser.add_argument("--words", type=int, default=500000)
args = parser.parse_args()

random.seed(42)
with open(args.out, "w", encoding="utf-8") as f:
    for i in range(args.words):
        f.write(random.choice(WORDS))
        f.write("\n" if i % 20 == 19 else " ")
print(f"Generated {args.words} words in {args.out}")
