"""Allow privileged Mix setup only on the checked, current PR head."""

import json
import os
import re
import subprocess
import sys


PINS = ("DRIVER_VERSION", "NODE_VERSION", "SELENIUM_VERSION", "priv/driver_checksums.exs")
GUARDED_BRANCHES = ("upstream/", "upstream-pilot/", "opencode/nightly-", "opencode/flaky-")
NIGHTLY_COMMIT_BODIES = ("Nightly improvement verified with mix check.", "Flaky test fix from OpenCode.")
NIGHTLY_AUTHOR = "219766164+opencode-agent[bot]@users.noreply.github.com"
SHA = r"[0-9a-f]{40}"


def capture(*args):
    return subprocess.check_output(args, text=True).strip()


def git(*args):
    return capture("git", "-c", "core.hooksPath=/dev/null", *args)


def current_head(pr, repo, branch, expected=None, *, review_nightly=False):
    head, base = pr["head"], pr["base"]
    sha = head["sha"]
    if (pr["state"] == "open" and head["ref"] == branch
            and (review_nightly or not branch.startswith(GUARDED_BRANCHES))
            and (head["repo"] or {}).get("full_name") == repo and base["repo"]["full_name"] == repo
            and re.fullmatch(SHA, sha) and (expected is None or sha == expected)):
        return sha
    return None


def same_pins(trusted, head):
    base = git("merge-base", "--all", trusted, head)
    if not re.fullmatch(SHA, base):
        return False
    for path in PINS:
        original = git("ls-tree", base, "--", path)
        candidate = git("ls-tree", head, "--", path)
        if path == "SELENIUM_VERSION" and not original and not candidate:
            continue  # Both trees predate the grid pin.
        if not original.startswith("100644 blob ") or original != candidate:
            return False
    return True


def unmerged_nightly(trusted, head):
    commits = git("log", "-z", "--format=%ae%x00%b", "--fixed-strings", *(f"--grep={body}" for body in NIGHTLY_COMMIT_BODIES),
                  f"{trusted}..{head}").rstrip("\0").split("\0")
    return any(author == NIGHTLY_AUTHOR and body.strip() in NIGHTLY_COMMIT_BODIES
               for author, body in zip(commits[::2], commits[1::2]))


def main(mode):
    trusted = git("rev-parse", "HEAD")
    if git("rev-parse", "--is-shallow-repository") != "false":
        raise ValueError("Expected full default-branch history")
    if mode == "require" and trusted != os.environ["TRUSTED"]:
        raise ValueError("Trusted checkout changed")
    outputs = {"trusted": trusted}
    if mode != "snapshot" or os.environ["IS_PR"] == "true":
        repo = os.environ["GITHUB_REPOSITORY"]
        number = int(os.environ["NUMBER"])
        branch = os.environ["BRANCH"]
        expected = None if mode == "snapshot" else os.environ["EXPECTED_HEAD"]
        pr = json.loads(capture("gh", "api", f"repos/{repo}/pulls/{number}"))
        review_nightly = (mode == "review" and re.fullmatch(r"opencode/(nightly|flaky)-[0-9]+", branch) is not None
                          and pr["user"]["login"] == "opencode-agent[bot]")
        head = current_head(pr, repo, branch, expected, review_nightly=review_nightly)
        if head and subprocess.run(["git", "cat-file", "-e", f"{head}^{{commit}}"],
                                   stderr=subprocess.DEVNULL).returncode:
            git("fetch", "--quiet", "--no-tags", "origin", head)
        if not head or not same_pins(trusted, head) or (not review_nightly and unmerged_nightly(trusted, head)):
            message = "PR moved or contains an unmerged automation change; privileged setup declined."
            if mode == "require":
                raise ValueError(message)
            print(message)
            return
        outputs["head"] = head
        if mode == "review":
            outputs["setup"] = "false" if review_nightly else "true"
    if mode != "require":
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            for key, value in (outputs | {"allowed": "true"}).items():
                print(f"{key}={value}", file=output)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (KeyError, ValueError, subprocess.CalledProcessError):
        sys.exit("Could not verify the trusted checkout and current PR head; privileged setup declined.")
