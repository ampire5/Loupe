#!/usr/bin/env python3
"""Compare anonymous DEPTH rows from the opt-in ContextReplayTests catalog replay."""
import argparse
import collections
import csv
import difflib
from pathlib import Path

METRICS = "photos pages unique multi detail returns repeats joint cuts".split()


def load(path):
    result = {}
    for line in path.read_text().splitlines():
        if not line.startswith("DEPTH "):
            continue
        _, folder, mode, depth, *values = line.split()
        key = int(folder), mode, int(depth)
        if key in result or len(values) != len(METRICS):
            raise SystemExit(f"Invalid or duplicate row {key}")
        result[key] = collections.Counter(dict(zip(METRICS, map(int, values))))
    if not result:
        raise SystemExit("No replay rows. Enable LOUPE_SOLO_AUDIT and LOUPE_DEPTH_AUDIT.")
    for folder in {key[0] for key in result}:
        if {key[1] for key in result if key[0] == folder} != {"story", "window"}:
            raise SystemExit(f"Missing or unknown mode for set {folder}")
    for folder, mode, depth in result:
        for level in (40, 70, 85, 100):
            other = result.get((folder, mode, level))
            if not other or other["photos"] != result[folder, mode, depth]["photos"]:
                raise SystemExit(f"Incomplete coverage for set {folder}, {mode}")
    return result


def trace(path):
    result = collections.defaultdict(list)
    for line in path.read_text().splitlines():
        if line.startswith("VIEW "):
            _, folder, mode, depth, lead, step, style, geometry, reason = line.split(maxsplit=8)
            result[folder, mode, depth, lead].append((step, style, geometry, reason))
    if not result:
        raise SystemExit("The input has no VIEW records. Run scripts/director-replay.sh.")
    return result


def compare(old, new, output):
    left, right = trace(old), trace(new)
    with output.open("x", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["set", "mode", "depth", "lead", "change", "step", "style", "slots_and_crops", "reason"])
        for key in sorted(left.keys() | right.keys()):
            a, b = left[key], right[key]
            matcher = difflib.SequenceMatcher(None, [x[1:3] for x in a], [x[1:3] for x in b], autojunk=False)
            for tag, i, j, u, v in matcher.get_opcodes():
                if tag == "equal":
                    continue
                for row in a[i:j]:
                    writer.writerow([*key, "removed", *row])
                for row in b[u:v]:
                    writer.writerow([*key, "added", *row])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--changes", type=Path, help="New CSV file for per-photo edits")
    parser.add_argument("--per-set", action="store_true")
    parser.add_argument("--check-phrases", action="store_true",
                        help="Require unchanged stops, crops, Solo and coverage against a pre-phrase run")
    args = parser.parse_args()
    current = load(args.log)
    before = load(args.baseline) if args.baseline else None
    if before and (current.keys() != before.keys() or any(
            row["photos"] != before[key]["photos"] for key, row in current.items())):
        raise SystemExit("Use the same folder order and catalog for both runs.")
    if args.changes:
        if not before:
            parser.error("--changes requires --baseline")
        compare(args.baseline, args.log, args.changes)
    totals = collections.defaultdict(collections.Counter)
    print("set mode depth", *METRICS)
    for key, row in sorted(current.items()):
        folder, mode, depth = key
        totals[mode, depth].update(row)
        if args.per_set:
            print(*key, *(row[m] for m in METRICS))
        if before:
            changes = [f"{m} {row[m]-before[key][m]:+d}" for m in METRICS if row[m] != before[key][m]]
            if changes:
                print("change", *key, ", ".join(changes))
    failures = []
    for (mode, depth), row in sorted(totals.items()):
        print("all", mode, depth, *(row[m] for m in METRICS))
        if depth == 100 and row["unique"] < totals[mode, 40]["unique"]:
            failures.append(f"{mode} lost distinct views at maximum detail")
    repeats = collections.defaultdict(collections.Counter)
    for line in args.log.read_text().splitlines():
        if line.startswith("REPEATS "):
            _, folder, mode, depth, wide, detail, adjacent = line.split()
            repeats[mode, int(depth)].update(wide=int(wide), detail=int(detail), adjacent=int(adjacent))
    for key in sorted(repeats):
        print("repeat types", *key, dict(repeats[key]))
    if args.check_phrases:
        if not before:
            parser.error("--check-phrases requires --baseline")
        def rows(path, label):
            return [line for line in path.read_text().splitlines() if line.startswith(label + " ")]
        if current != before or trace(args.log) != trace(args.baseline):
            failures.append("Settled coverage, layout or crop changed")
        if rows(args.log, "SOLO") != rows(args.baseline, "SOLO") or len(rows(args.log, "SOLO")) != len(current):
            failures.append("Solo replay changed or incomplete")
        if len(rows(args.log, "ATTENTION")) != len(current):
            failures.append("Missing attention audit")
        phrases = rows(args.log, "PHRASE")
        counts = collections.Counter()
        for line in phrases:
            _, folder, mode, depth, step, name, stage, length, held, gap, layout = line.split()
            if stage == "1":
                counts[name] += 1
        print("phrase starts", dict(sorted(counts.items())))
        if len(counts) != 9:
            failures.append("The combined fixture did not exercise all nine techniques")
    if failures:
        raise SystemExit("\n".join(failures))


if __name__ == "__main__":
    main()
