"""Stdio MCP server for the manual flake worker. Only the controller talks to RWX."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


CONTROL = Path(__file__).resolve().parents[1]
BROWSERS = ["chromium", "firefox", "webkit"]
SCHEMA = {"type": "object", "additionalProperties": False, "required": ["test"], "properties": {
    "test": {"type": "string", "description": "ExUnit test/file_test.exs:line"},
    "browser": {"type": "string", "enum": BROWSERS},
    "repeats": {"type": "integer", "minimum": 1, "maximum": 3, "default": 1},
}}


def run_tests(workspace, test, browser, repeats):
    if not re.fullmatch(r"test/[a-z0-9_/]+_test\.exs:[1-9][0-9]*", test):
        raise ValueError("Expected a test file and line")
    if browser not in BROWSERS or type(repeats) is not int or not 1 <= repeats <= 20:
        raise ValueError("Invalid browser or repeats")
    start = time.monotonic()
    if subprocess.check_output(["git", "ls-files", "--others", "--exclude-standard"], cwd=workspace):
        raise ValueError("Only changes to existing files can be tested")
    if subprocess.check_output(["git", "diff", "--diff-filter=ACDRTUXB", "--name-only", "HEAD"], cwd=workspace):
        raise ValueError("Only edits to existing files can be tested")
    changed = subprocess.check_output(["git", "diff", "--name-only", "-z", "HEAD"], cwd=workspace)
    for path in changed.decode().split("\0"):
        if path and not (path.startswith(("test/", "lib/playwright/")) or path in ("CHANGELOG.md", "PORTING.md")):
            raise ValueError(f"Outside the permitted patch: {path}")
    patch = subprocess.check_output(["git", "diff", "--binary", "HEAD", "--",
                                     "lib/playwright", "test", "CHANGELOG.md", "PORTING.md"], cwd=workspace)
    if len(patch) > 100_000:
        raise ValueError("Candidate too large")
    sha = hashlib.sha256(patch).hexdigest()
    lane = os.environ["LANE"]
    base = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=workspace, text=True).strip()
    with tempfile.TemporaryDirectory() as tmp:
        checkout = Path(tmp, "submission")
        subprocess.run(["git", "clone", "-q", "--local", "--no-checkout", str(workspace), str(checkout)], check=True)
        subprocess.run(["git", "checkout", "-q", "--detach", base], cwd=checkout, check=True)
        subprocess.run(["git", "remote", "set-url", "origin", "https://github.com/ftes/playwright_ex.git"],
                       cwd=checkout, check=True)
        for name in ("loop.yml", "measure.py"):
            (checkout / ".rwx" / name).write_bytes((CONTROL / ".rwx" / name).read_bytes())
        (checkout / ".rwx/candidate.patch").write_bytes(patch)
        args = ["rwx", "run", ".rwx/loop.yml", "--target", "run-tests", "--wait", "--json"]
        # An explicit ref disables RWX's upload of uncommitted changes.
        for key, value in dict(test=test, browser=browser, lane=lane, repeat=repeats,
                               cpus=4 if browser == "webkit" else 2, patch_sha=sha, command="false").items():
            args.extend(["--init", f"{key}={value}"])
        env = {k: os.environ[k] for k in ("PATH", "HOME", "USER", "TMPDIR", "RWX_ACCESS_TOKEN") if k in os.environ}
        run = subprocess.run(args, cwd=checkout, env=env, capture_output=True, timeout=2400)
        if run.returncode:
            detail = run.stderr[-1200:].decode(errors="replace")
            if run.stdout.startswith(b"{"):
                detail += f" RWX run: {json.loads(run.stdout).get('ID')}"
            raise RuntimeError(f"No measurement: {detail}")
        run_id = json.loads(run.stdout)["ID"]
        output = Path(tmp, "result.json")
        subprocess.run(["rwx", "artifacts", "download", run_id, "--task", "run-tests", "measurement.json",
                        "--output", str(output)], cwd=checkout, env=env, check=True, stdout=sys.stderr)
        result = json.loads(output.read_bytes())
        if result["patch_sha"] != sha or len(result["attempts"]) != repeats:
            raise ValueError("Unexpected remote patch or invocation count")
    return dict(**result, run=run_id, test=test, browser=browser, lane=lane, elapsed_s=round(time.monotonic()-start, 2))


def handle(method, params):
    if method == "initialize":
        return {"protocolVersion": params["protocolVersion"], "capabilities": {"tools": {}},
                "serverInfo": {"name": "flake", "version": "1"}}
    if method == "tools/list":
        return {"tools": [{"name": "run_tests", "description": "Run the current patch on RWX. Defaults to the selected browser and lane.",
                           "inputSchema": SCHEMA}]}
    if method == "tools/call":
        args = params["arguments"]
        try:
            if params["name"] != "run_tests" or args.get("repeats", 1) not in (1, 2, 3):
                raise ValueError("Expected run_tests with 1 to 3 invocations")
            value = run_tests(Path.cwd(), args["test"], args.get("browser", os.environ["BROWSER"]), args.get("repeats", 1))
            return {"content": [{"type": "text", "text": json.dumps(value)}]}
        except (ValueError, KeyError, OSError, RuntimeError, subprocess.SubprocessError) as error:
            return {"isError": True, "content": [{"type": "text", "text": str(error)}]}
    if method == "ping":
        return {}
    raise ValueError("Unknown method")


def verify(pick_file):
    """Relocate the original test after edits; measure the final patch in a separate RWX run."""
    pick = json.loads(Path(pick_file).read_bytes())
    file, line = pick["at"].split(":")
    original = subprocess.check_output(["git", "show", f"HEAD:{file}"]).decode().splitlines()[int(line)-1]
    lines = Path(file).read_text().splitlines()
    if lines[int(line)-1:int(line)] != [original]:
        if lines.count(original) != 1:
            raise ValueError("Cannot locate the selected test after the change")
        line = str(lines.index(original) + 1)
    result = run_tests(Path.cwd(), f"{file}:{line}", pick["browser"], 20)
    print(json.dumps(result))
    if not all(row["measured"] and row["failed"] == 0 for row in result["attempts"]):
        raise SystemExit("Independent verification failed")


if __name__ == "__main__" and sys.argv[1:2] == ["verify"]:
    verify(sys.argv[2])
elif __name__ == "__main__":
    for line in sys.stdin:
        request = json.loads(line)
        if "id" not in request:
            continue
        response = {"jsonrpc": "2.0", "id": request["id"]}
        try:
            response["result"] = handle(request["method"], request.get("params", {}))
        except ValueError as error:
            response["error"] = {"code": -32601, "message": str(error)}
        print(json.dumps(response), flush=True)
