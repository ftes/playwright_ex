"""Open a draft PR from the patch and summary of loop.yml's agent, which are untrusted. Nothing of them is run."""

import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys

# The upstream updater's Git and path helpers.
spec = importlib.util.spec_from_file_location("upstream_port", Path(__file__).with_name("upstream-port.py"))
port = importlib.util.module_from_spec(spec)
spec.loader.exec_module(port)
git, require = port.git, port.require

MAX_FILES, MAX_LINES = 15, 500
# privileged-port-guard.py recognises the commit by it.
COMMIT_BODY = "Flaky test fix from OpenCode."


def allowed(name):
    return (name.startswith(("lib/playwright/", "test/")) or name == "CHANGELOG.md") \
        and name not in ("test/upstream_not_ported.txt", "test/test_helper.exs") and port.allowed(name, "proposal")


def stage(patch):
    require(patch.is_file() and not patch.is_symlink() and 0 < patch.stat().st_size <= 400_000, "Invalid patch")
    git("apply", "--index", "--whitespace=nowarn", patch)
    raw = git("diff", "--cached", "--raw", "--no-renames", "-z", "HEAD").rstrip(b"\0").split(b"\0")
    names = [os.fsdecode(name) for name in raw[1::2]]
    require(0 < len(names) <= MAX_FILES, "Unexpected number of changed files")
    for header, name in zip(raw[::2], names, strict=True):
        # Changed regular files only: none added, removed, executable or a symlink.
        require(allowed(name) and header[1:].split()[:2] == [b"100644"] * 2, f"Unexpected path or mode: {name!r}")
    # Binary changes have no counts, which fails too.
    stats = git("diff", "--cached", "--numstat", "--no-renames", "-z", "HEAD").decode().rstrip("\0").split("\0")
    require(sum(int(count) for line in stats for count in line.split("\t")[:2]) <= MAX_LINES, "The patch is too long")


def summary(path):
    require(path.is_file() and not path.is_symlink(), "The agent left no summary")
    with path.open("rb") as stream:
        text = stream.read(20_000).decode(errors="replace")
    verdict, _, rest = text.partition("\n")
    require(verdict in ("FIXED", "UNCLEAR"), "Unexpected summary")
    # In a code block: no markup, links or mentions from it.
    rest = "".join(char for char in rest if char.isprintable() or char == "\n").replace("`", "'").strip()[:3000]
    return verdict, f"```text\n{rest}\n```"


def main(artifact):
    verdict, text = summary(artifact / "summary.md")
    name = "".join(char for char in os.environ["NAME"] if char.isprintable()).replace("`", "'")
    run = f"https://github.com/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as output:
        print(f"{verdict}: {os.environ['TITLE']}\n\n{text}", file=output)
    if verdict == "UNCLEAR":
        print("::notice::The agent found no fix; see the job summary.")
        return
    commit = os.environ["COMMIT"]
    require(re.fullmatch(port.SHA, commit), "Invalid commit")
    git("merge-base", "--is-ancestor", commit, "HEAD")
    stage(artifact / "fix.patch")
    sys.path.insert(0, os.environ["TRUSTED_PUBLICATION_PATH"])
    import trusted_publication
    url = trusted_publication.publish_draft(
        repository="ftes/playwright_ex", base=os.environ["BASE"], parent=port.rev("HEAD"),
        branch=f"opencode/flaky-{os.environ['GITHUB_RUN_ID']}", title=os.environ["TITLE"], commit_body=COMMIT_BODY,
        body=f"Test: `{name}`\n\nThe agent's summary, unverified:\n\n{text}\n\n**The full `mix check` and CI haven't run.** On RWX, on "
             f"{commit}: parity, the changed test files, the test 20 times in a row, which doesn't prove the fix, and, "
             f"on the newest lane, format, compile and credo. Compare the failure it fixed with CI's, in this run's summary."
             f"\n\nReview it, then mark it ready. [This run]({run})")
    require(url, "The branch or its PR exists already")
    print(url)


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]))
    except subprocess.CalledProcessError as error:
        sys.exit(f"Command failed ({error.returncode}): {error.cmd}")
    except ValueError as error:
        sys.exit(str(error))
