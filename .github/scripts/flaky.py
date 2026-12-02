"""Pick one flaky test, let OpenCode investigate it without credentials, and publish its checked patch."""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

# The upstream updater's Git and path helpers.
spec = importlib.util.spec_from_file_location("upstream_port", Path(__file__).with_name("upstream-port.py"))
port = importlib.util.module_from_spec(spec)
spec.loader.exec_module(port)
git, require, report = port.git, port.require, port.report

ID = r"[A-Z]{2}-\d{3}"
MAX_FILES, MAX_LINES = 15, 500
# 500 scattered lines with their context.
MAX_PATCH = 400_000
VERDICTS = {"upstream": "Record upstream flake", "port": "Fix flaky", "test": "Fix flaky"}
# In the changed lines of a test file. Never: test_helper.exs excludes these tags.
HIDES = r"^\+.*(skip|exclude|retr(y|ies)|tag\W+(stress|perf|headed)\b)"
ASSERTIONS = "edits or removes assertions"
# Allowed where upstream's source has it: the PR points the reviewer to them.
NOTES = {
    ASSERTIONS: r"^-.*(assert|refute|expect)",
    "adds or changes a timeout": r"^\+.*timeout",
    "adds or changes a sleep": r"^\+.*sleep",
    "adds or changes a tag": r"^\+.*@\w*tag\b",
}


def slug(flake):
    test = flake["test"]
    if not re.fullmatch(ID, test):
        test = "test-" + hashlib.sha256(test.encode()).hexdigest()[:8]
    return f"{test}-{flake['browser']}"


def branch(flake):
    """One PR per test, browser and driver: a bump makes it eligible again."""
    return f"flaky/{Path('DRIVER_VERSION').read_text().strip()}/{slug(flake)}"


def publication():
    sys.path.insert(0, os.environ["TRUSTED_PUBLICATION_PATH"])
    import trusted_publication
    return trusted_publication


def attempted(flake):
    """Whether a run looked at it: its artifact, which expires, on this repo's default branch."""
    name = f"flaky-attempt-{slug(flake)}"
    artifacts = json.loads(subprocess.check_output(
        ["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/artifacts?name={name}&per_page=100"]))["artifacts"]
    return any(not item["expired"] and item["workflow_run"]["head_branch"] == os.environ["BASE"]
               and item["workflow_run"]["head_repository_id"] == item["workflow_run"]["repository_id"]
               for item in artifacts)


def failure(log, test):
    """The failed test's exact name and ExUnit's report of it in a task's log, without the timestamp
    and stream columns. `test` is an identifier, or Captain's name: describe and title, as ExUnit's."""
    lines = [line.split("\t", 2)[-1] for line in log.splitlines()]
    heading = re.compile(r"\s+\d+\) (test (.+)) \([\w.]+\)$")
    for start, line in enumerate(lines):
        match = heading.match(line)
        if match and (match[2] == test or re.fullmatch(ID, test) and test in match[2].split()):
            end = next((n for n in range(start + 1, len(lines))
                        if heading.match(lines[n]) or lines[n].startswith("Finished in ")), len(lines))
            return {"name": match[1], "log": "\n".join(lines[start:min(end, start + 80)])}
    return None


def locate(flake, name):
    """How many tests `name` selects in the flake's file: 0 unless they are one, or its parameter sets."""
    env = {key: value for key, value in os.environ.items() if key not in ("GH_TOKEN", "RWX_ACCESS_TOKEN")}
    output = subprocess.run(["mix", "test", flake["file"], "--only", f"test:{name}", "--dry-run"],
                            env=env | {"BROWSER": flake["browser"]}, capture_output=True, text=True, check=False).stdout
    found = re.findall(rf"^{re.escape(flake['file'])}:\d+$", output, re.MULTILINE)
    return len(found) if len(set(found)) == 1 else 0


def main_failure(flake, runs, logs):
    """A failure on main, not only on a (maybe broken) PR branch: the newest."""
    for item in [entry for entry in runs if entry["Branch"] == os.environ["BASE"]][:10]:
        for task in flake["tasks"]:
            target = logs / item["ID"] / task
            if not target.exists():
                target.mkdir(parents=True)
                result = subprocess.run(["rwx", "logs", item["ID"], "--task", task, "--output", target],
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
                if result.returncode:
                    print(f"No logs of {task} in {item['ID']}.")
            for path in sorted(target.rglob("*.log")):
                found = failure(path.read_text(errors="replace"), flake["test"])
                if found:
                    return {"run": item["ID"], "commit": item["CommitSha"], "task": task} | found
    return None


def pick(data, context):
    runs = json.loads((data / "runs.json").read_text())
    available = publication().available
    candidates = [flake for flake in json.loads((data / "ranking.json").read_text()) if flake["status"] in ("new", "risen")]
    searched = 0
    for flake in candidates:
        # verify runs neither headed nor with the Selenium tools: there these tests would be skipped.
        flake["tasks"] = [task for task in flake["tasks"] if task.startswith(("test-", "connect-"))]
        if not flake["tasks"]:
            print(f"{slug(flake)} failed only in headed or Selenium tasks.")
            continue
        if not available(branch(flake)) or attempted(flake):
            print(f"{slug(flake)} has a PR or was looked at recently.")
            continue
        searched += 1
        if searched > 10:
            break
        found = main_failure(flake, runs, data / "logs")
        if not found:
            print(f"{slug(flake)} has no failure on {os.environ['BASE']}.")
            continue
        found["tests"] = locate(flake, found["name"])
        if not found["tests"]:
            print(f"{slug(flake)} can't be run on its own: not found, or several tests have its name.")
            continue
        context.mkdir()
        (context / "flake.json").write_text(json.dumps(flake | {"failure": found}, indent=2))
        report("slug", slug(flake))
        report("browser", flake["browser"])
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            print(f"\nPicked {slug(flake)}.", file=summary)
        return
    print("::notice::No flaky test to look at.")


def allowed(name):
    return name == "PORTING.md" or (port.allowed(name, "proposal") and name != "test/upstream_not_ported.txt"
                                    and name.startswith(("lib/playwright/", "test/", "CHANGELOG.md")))


def changes(name, **options):
    """A file's removed and added lines, with their sign. Only hunks: a line can look like a header."""
    diff = git("--literal-pathspecs", "diff", "--cached", "--text", "--unified=0", "--no-renames", "--no-ext-diff",
               "--no-textconv", "HEAD", "--", name, **options).decode()
    lines = diff.split("\n")
    start = next((number for number, line in enumerate(lines) if line.startswith("@@")), len(lines))
    return [line for line in lines[start:] if line.startswith(("+", "-"))]


def check(verdict, flake, **options):
    """Check the staged patch, which the model wrote, on both sides of the artifact.

    Returns what a reviewer should look at closely: `[(note, file)]`."""
    raw = git("diff", "--cached", "--raw", "--no-renames", "-z", "HEAD", **options)
    fields = raw.rstrip(b"\0").split(b"\0") if raw else []
    names = [os.fsdecode(name) for name in fields[1::2]]
    require(0 < len(names) <= MAX_FILES, "Unexpected number of changed files")
    for header, name in zip(fields[::2], names, strict=True):
        # The names go into the PR's Markdown.
        require(allowed(name) and re.fullmatch(r"[\w./-]+", name, re.ASCII)
                and header[1:].split()[:2] == [b"100644"] * 2, f"Unexpected path or mode: {name!r}")
    lines = {name: changes(name, **options) for name in names}
    require(sum(map(len, lines.values())) <= MAX_LINES, "The patch is too long")
    if verdict == "upstream":
        require(names == ["PORTING.md"], "An upstream flake changes PORTING.md only")
        entry = lines["PORTING.md"]
        added = " ".join(" ".join(line[1:].split()) for line in entry)
        require(all(line[0] == "+" for line in entry) and flake["evidence"] and flake["evidence"] in added
                and flake["test"] in added, "Expected a PORTING.md entry with the given evidence")
        return []
    require("PORTING.md" not in names, "A fix doesn't record an upstream flake")
    notes = []
    for name in names:
        if not name.startswith("test/"):
            continue
        text = "\n".join(lines[name])
        require(not re.search(HIDES, text, re.IGNORECASE | re.MULTILINE), "The patch adds a skip, exclude or retry to a test")
        found = [(note, name) for note, pattern in NOTES.items() if re.search(pattern, text, re.IGNORECASE | re.MULTILINE)]
        # Changed code can weaken an assertion it doesn't name: one of its later lines, `|| true`, `if`.
        if (ASSERTIONS, name) not in found and re.search(r"^[+-][^\S\n]*[^\s#]", text, re.MULTILINE):
            found.append(("changes other test code, maybe around an assertion", name))
        notes += found
    return notes


def infer(context, proposal):
    flake = json.loads((context / "flake.json").read_text())
    sys.path.insert(0, str(Path(os.environ["TRUSTED_PUBLICATION_PATH"]).parent / "opencode"))
    import run

    os.environ["OPENCODE_MODEL"] = run.model(claude_only=True)  # No OIDC here.
    settings = run.config()
    settings["permissions"] += [
        run.permission("external_directory", effect="deny"),
        *(run.permission("edit", path) for path in ("lib/playwright/*", "test/*", "PORTING.md", "CHANGELOG.md")),
    ]
    # Before the session: the artifact records an attempt that fails, too.
    proposal.mkdir()
    (proposal / "flake.json").write_text(json.dumps(flake, indent=2))
    prompt = (Path.cwd() / ".github/prompts/flaky.md").read_text()
    repository = Path.cwd()
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory).resolve() / "tree"
        source.mkdir()
        git("checkout-index", "--all", f"--prefix={source}/")
        for path in source.rglob("*"):
            require(not path.is_symlink() or path.resolve().is_relative_to(source), "Symlink outside the workspace")
        (source / "tmp").mkdir()
        shutil.copyfile(context / "flake.json", source / "tmp/flake.json")
        with tarfile.open(context / "upstream.tar.gz") as archive:
            archive.extractall(source / "tmp/upstream", filter="data")
        os.chdir(source)
        try:
            answer = run.agent(prompt, '{"verdict": "upstream|port|test|unclear", "summary": "..."}', settings=settings)
        finally:
            os.chdir(repository)
        run.fields(answer, "verdict", "summary")
        require(answer["verdict"] in (*VERDICTS, "unclear"), "Unexpected verdict")
        answer["summary"] = run.text(answer["summary"], 4000).replace(os.environ["CLAUDE_CODE_OAUTH_TOKEN"], "[redacted]")
        shutil.rmtree(source / "tmp")
        env = dict(os.environ, GIT_DIR=port.rev("--absolute-git-dir"), GIT_WORK_TREE=str(source),
                   GIT_INDEX_FILE=f"{directory}/index", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        git("read-tree", "HEAD", env=env, cwd=source)
        git("add", "-A", env=env, cwd=source)
        patch = git("diff", "--cached", "--binary", "--full-index", "--no-ext-diff", "--no-textconv", "HEAD",
                    env=env, cwd=source)
        (proposal / "patch").write_bytes(patch)
        (proposal / "flake.json").write_text(json.dumps(flake | answer, indent=2))
        if answer["verdict"] == "unclear":
            print("::notice::No clear result; see the run's artifact.")
            return
        try:
            check(answer["verdict"], flake, env=env, cwd=source)
        except ValueError as error:
            print(f"::warning::Not published: {error}. See the run's artifact.")
            return
    report("verdict", answer["verdict"])


def load(proposal):
    flake = json.loads((proposal / "flake.json").read_text())
    require(flake["verdict"] in VERDICTS, "Unexpected verdict")
    require((proposal / "patch").stat().st_size <= MAX_PATCH, "The patch is too large")
    git("apply", "--index", "--whitespace=nowarn", proposal / "patch")
    return flake, check(flake["verdict"], flake)


def load_result():
    """How the test did under CPU load. From the job that ran the patch, so only a number."""
    passed = os.environ.get("LOADED_PASSES", "")
    if not re.fullmatch(r"1?[0-9]|20", passed):
        return "The runs under CPU load didn't finish."
    return f"Under CPU load it passed {passed} of 20 runs (not compared with the unpatched code)."


def body(flake, notes, text):
    files = {}
    for note, name in notes:
        files.setdefault(note, []).append(f"`{name}`")
    warning = "; ".join(f"{note} ({', '.join(names)})" for note, names in files.items())
    warning = f"> [!WARNING]\n> Check closely: {warning}.\n\n" if warning else ""
    summary = flake["summary"]
    # The model read logs and upstream's output: no markup, links or mentions from it.
    if re.search(r"[<>`@#\[\]]|://|/agent\b", summary) or len(summary) > 3000:
        summary = "The agent's summary is in the run's artifact."
    upstream = f"\n\nUpstream: {flake['evidence']}." if flake["evidence"] else ""
    return (f"{warning}{summary}{upstream}\n\nOurs: {flake['count']} flakes in 7 days on RWX (all branches, Captain's retries), e.g. "
            f"[this run](https://cloud.rwx.com/ftes/runs/{flake['failure']['run']}). {text}\n\n"
            f"Investigated in https://github.com/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}")


def publish(proposal, context):
    # Not the proposal's copy: the job that ran the model wrote that one.
    trusted = json.loads((context / "flake.json").read_text())
    flake, notes = load(proposal)
    require(all(flake[key] == value for key, value in trusted.items()), "The proposal is for another test")
    fix = flake["verdict"] != "upstream"
    url = publication().publish_draft(
        repository="ftes/playwright_ex", base=os.environ["BASE"], parent=os.environ["EXPECTED_BASE"], branch=branch(flake),
        title=f"{VERDICTS[flake['verdict']]} {slug(flake)}",
        body=body(flake, notes, f"The test passed 20 times in a row; that doesn't prove the fix. {load_result()}" if fix else ""),
        commit_body=f"Verdict: {flake['verdict']}",
    )
    print(url or "Already handled.")


def main(phase):
    require(port.rev("HEAD") == os.environ["EXPECTED_BASE"], "Unexpected checkout")
    root = Path(os.environ["RUNNER_TEMP"])
    context, proposal = root / "flaky-context", root / "flaky-proposal"
    if phase == "pick":
        pick(root / "flaky-data", context)
    elif phase == "infer":
        infer(context, proposal)
    elif phase == "apply":
        failed = load(proposal)[0]
        report("file", failed["file"])
        report("name", failed["failure"]["name"])
        report("tests", failed["failure"]["tests"])
    elif phase == "publish":
        publish(proposal, context)
    else:
        raise ValueError("Unknown phase")


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except subprocess.CalledProcessError as error:
        sys.exit(f"Command failed ({error.returncode}): {error.cmd[0]}")
    except ValueError as error:
        sys.exit(str(error))
