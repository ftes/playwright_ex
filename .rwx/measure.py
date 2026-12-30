"""Measure fresh test processes on the RWX browser runner, without a model login."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time


def cases(suites, parents=()):
    for suite in suites:
        titles = (*parents, suite["title"])
        yield from cases(suite.get("suites") or [], titles)
        for spec in suite["specs"]:
            for test in spec["tests"]:
                for result in test["results"]:
                    yield {
                        "name": " / ".join((*titles, spec["title"])),
                        "project": test["projectName"],
                        "status": result["status"],
                        "errors": result["errors"],
                        "failure_stack": (result.get("error") or {}).get("stack") or
                        "\n".join(error.get("message", "") for error in result["errors"]),
                    }


def attempt(test, directory):
    report = Path(directory, "report.json")
    report.unlink(missing_ok=True)
    start = time.monotonic()
    proc = subprocess.run(
        ["mix", "test", "--formatter", "Playwright.Test.JSONFormatter", test],
        env={**os.environ, "PLAYWRIGHT_JSON_OUTPUT_FILE": str(report)},
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    data = json.loads(report.read_bytes()) if report.exists() else {}
    tests = list(cases(data.get("suites", [])))
    statuses = [case["status"] for case in tests]
    passed = statuses.count("passed")
    skipped = statuses.count("skipped")
    failed = sum(status in ("failed", "timedOut") for status in statuses)
    measured = (
        passed + failed > 0 and not skipped and passed + failed == len(tests)
        and not data.get("errors") and (proc.returncode == 0) == (failed == 0)
    )
    return dict(tests=tests, passed=passed, failed=failed, skipped=skipped, measured=measured,
                elapsed_s=round(time.monotonic() - start, 2),
                diagnostic="" if measured else proc.stdout[-4000:].decode(errors="replace"),
                suite_errors=data.get("errors", []))


def main():
    test = os.environ["TEST"]
    repeats = int(os.environ["REPEAT"])
    if not re.fullmatch(r"test/[a-z0-9_/]+_test\.exs:[1-9][0-9]*", test) or not 1 <= repeats <= 20:
        raise ValueError("Invalid selector or repeats")
    patch = Path(".rwx/candidate.patch")
    digest = hashlib.sha256(patch.read_bytes()).hexdigest()
    if digest != os.environ["PATCH_SHA"]:
        raise ValueError("Candidate patch does not match submission")
    if patch.stat().st_size:
        subprocess.run(["git", "apply", str(patch)], check=True)
    if os.environ.get("VERIFY") == "true":
        subprocess.run(["mix", "playwright.parity"], check=True)
        if os.environ["LANE"] == "newest":
            for args in (["format", "--check-formatted"], ["compile", "--warnings-as-errors"], ["credo"]):
                subprocess.run(["mix", *args], check=True)
        changed = subprocess.check_output(["git", "apply", "--numstat", "-z", str(patch)]).decode()
        tests = {test.split(":")[0]}
        tests.update(row.split("\t", 2)[2] for row in changed.split("\0") if row.endswith("_test.exs"))
        subprocess.run(["mix", "test", *sorted(tests)], check=True)
    with tempfile.TemporaryDirectory() as directory:
        results = [attempt(test, directory) for _ in range(repeats)]
    Path(os.environ["RWX_ARTIFACTS"], "measurement.json").write_text(
        json.dumps(dict(patch_sha=digest, attempts=results))
    )


if __name__ == "__main__":
    main()
