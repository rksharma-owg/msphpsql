"""Compare findings using matched source lines across the two commits."""

from collections import Counter
import json
import os
from pathlib import Path
import subprocess


def findings(report, revision):
    results = json.loads(Path(report).read_text())
    assert results["runs"], f"{report} contains no scan run"
    source_files = {}
    matches = Counter()
    for run in results["runs"]:
        for result in run.get("results", []):
            for location in result["locations"]:
                physical = location["physicalLocation"]
                path = physical["artifactLocation"]["uri"]
                line_number = physical["region"]["startLine"]
                if path not in source_files:
                    source_files[path] = subprocess.check_output(
                        ["git", "show", f"{revision}:{path}"], text=True, errors="replace"
                    ).splitlines()
                line = source_files[path][line_number - 1].strip()
                matches[result["ruleId"], path, line] += 1
    return matches


baseline = findings("devskim-baseline.sarif", os.environ["BASE"])
patch = findings("devskim-results.sarif", os.environ["PATCH"])
added = patch - baseline
print(f"Baseline findings: {baseline.total()}. Patch findings: {patch.total()}. Added: {added.total()}.")
for (rule, path, _), count in added.items():
    print(f"{rule} in {path}, {count} new finding(s)")
raise SystemExit(bool(added))
