import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys


WRITE_SCOPES = ("contents", "packages", "deployments", "pages", "id-token", "attestations")
ACTIONS = {
    "docker/login-action", "aws-actions/amazon-ecr-login", "azure/docker-login",
    "softprops/action-gh-release", "ncipollo/release-action", "actions/create-release",
    "actions/upload-release-asset", "pypa/gh-action-pypi-publish", "js-devtools/npm-publish",
    "svenstaro/upload-release-action", "marvinpinto/action-automatic-releases",
}
WORKER = re.compile(r"(?:^|/)\.github/workflows/(?:publish|release)-worker\.ya?ml$")
NEGATIVE = {"false", "0", "no", "off"}
EXPRESSION = r"\$\{\{(?:[^'\n}]|'[^'\n]*'|}(?!}))*}}"
ARGUMENT = rf"""(?:{EXPRESSION}|(?!{EXPRESSION})[^\s'";|&]|'[^']*'|"[^"]*")+"""
GIT_OPTIONS = r"(?:-[Cc]|--(?:git-dir|work-tree|namespace))"
PACKAGE_OPTIONS = r"(?:-C|--(?:config|prefix|filter|dir|cwd))"
OTHER_OPTIONS = (
    r"(?:-[CcRfHpl]|--(?:config|context|host|builder|file|env-file|repo|"
    r"project-name|project-directory|profile|namespace|log-level|address|connection|"
    r"progress|ansi|parallel))"
)
OPTIONS = re.compile(
    r"\b((?P<git>git)|(?P<package>npm|pnpm|yarn|cargo)|"
    r"docker|podman|nerdctl|buildah|skopeo|oras|crane|helm|gh|compose|buildx|"
    r"imagetools|registry|release|image|manifest|twine|ctr|regctl)"
    r"(?:[ \t]+(?:"
    rf"(?(git){GIT_OPTIONS}|(?(package){PACKAGE_OPTIONS}|{OTHER_OPTIONS}))"
    rf"(?:=|[ \t]+){ARGUMENT}"
    r"|(?!--?(?:push|output|o|dry-run)\b)--?[\w-]+(?:=[^\s;|&]+)?))+(?=[ \t])"
)
BUILDX = re.compile(r"\bdocker\s+buildx\s+(build|imagetools\s+create)\b", re.IGNORECASE)
OUTPUT = re.compile(rf"(?:^|\s)(?:--output|-o)(?:=|\s+)({ARGUMENT})")
COMMAND = re.compile(
    r"\b(?:"
    r"(?:docker|podman|nerdctl|buildah|skopeo|oras|crane(?:\s+auth)?|helm\s+registry)\s+login"
    r"|(?:docker|podman|nerdctl|buildah)\s+(?:(?:image|compose|manifest)\s+)?push"
    r"|docker\s+(?:buildx\s+)?(?:build|bake)\b(?=[^\n]*[ \t]--push\b(?!=(?:false|0)\b))"
    r"|ctr\s+(?:images?|i)\s+push|helm\s+push"
    r"|gh\s+release\s+(?:create|upload|edit)"
    r"|gh\s+api\b(?=[^\n]*(?:-X|--method)[= \t]*(?:POST|PUT|PATCH|DELETE)\b)"
    r"(?=[^\n]*\b(?:releases|packages)\b)"
    r"|git\s+push|(?:npm|pnpm|yarn|cargo)\s+publish|twine\s+upload"
    r"|(?:oras|crane)\s+(?:push|copy)|skopeo\s+copy"
    r"|regctl\s+(?:artifact|image|index|manifest|tag)\s+(?:copy|import|put|create|mod|delete)"
    r"|regctl\s+registry\s+login|curl\b[^\n]*?\s(?:-T|--upload-file)"
    r")\b", re.IGNORECASE,
)


def unique_mapping(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate YAML key")
    return result


def permissions(value):
    if value in ("read-all", "write-all"):
        return value
    if not isinstance(value, dict) or any(
        level not in ("read", "write", "none") for level in value.values()
    ):
        raise ValueError("invalid permissions")
    return value


def validate_node(node):
    if not isinstance(node, dict):
        raise ValueError("expected job or step mapping")
    for field in ("uses", "run"):
        if field in node and (not isinstance(node[field], str) or not node[field].strip()):
            raise ValueError(f"invalid {field}")
    for field in ("env", "with"):
        values = node.get(field, {})
        if not isinstance(values, dict) or any(isinstance(v, (dict, list)) for v in values.values()):
            raise ValueError(f"invalid {field}")


def validate_job(job):
    validate_node(job)
    if "uses" in job:
        if "steps" in job or "runs-on" in job:
            raise ValueError("reusable workflow job cannot have steps or runs-on")
        return
    steps = job.get("steps")
    if not job.get("runs-on") or not isinstance(steps, list) or not steps:
        raise ValueError("expected runs-on and nonempty steps")
    for step in steps:
        validate_node(step)
        if ("run" in step) == ("uses" in step):
            raise ValueError("expected either run or uses in step")


def publishes_output(outputs):
    for field in re.split(r"[,\n]", str(outputs)):
        key, separator, value = field.strip().strip("'\"").partition("=")
        if not separator:
            continue
        value = value.strip().strip("'\"").lower()
        if key.strip() == "type" and value == "registry":
            return True
        if key.strip() == "push" and value not in NEGATIVE:
            return True
    return False


def split_commands(text):
    joined = re.sub(r"\\\r?\n", "", str(text))
    start = 0
    tokens = rf"""{EXPRESSION}|'[^'\n]*'|"(?:\\.|[^"\\\n])*"|\\['"\\]|([\n;|&])"""
    for token in re.finditer(tokens, joined):
        if token[1]:
            yield joined[start:token.start()]
            start = token.end()
    yield joined[start:]


def command_reason(text):
    for command in split_commands(text):
        normalized = OPTIONS.sub(r"\1", command)
        match = COMMAND.search(normalized)
        if match:
            return " ".join(match.group().split())
        for build in BUILDX.finditer(normalized):
            args = normalized[build.end():]
            if build[1].lower() == "build":
                if any(publishes_output(option[1]) for option in OUTPUT.finditer(args)):
                    return "docker buildx build with publishing output"
            elif not re.search(r"(?:^|\s)--dry-run(?:=true)?(?:\s|$)", args):
                return "docker buildx imagetools create"
    return None


def node_reason(node):
    action = node.get("uses", "").partition("@")[0].lower()
    if action in ACTIONS or WORKER.search(action):
        return ": ".join(("uses", action))
    for field, text in [("run", node.get("run", "")), *node.get("env", {}).items()]:
        reason = command_reason(text)
        if reason:
            return f"{field}: {reason}"
    return None


def job_reason(job, defaults):
    access = permissions(job.get("permissions", defaults))
    if access == "write-all":
        return "permissions: write-all"
    if isinstance(access, dict):
        for scope in WRITE_SCOPES:
            if access.get(scope) == "write":
                return f"permissions: {scope}: write"
    reason = node_reason(job)
    if reason:
        return reason
    for step in job.get("steps", []):
        inputs = step.get("with", {})
        if str(inputs.get("push", False)).strip().lower() not in NEGATIVE:
            return "with.push may be true"
        if publishes_output(inputs.get("outputs", "")):
            return "with.outputs may publish"
        reason = node_reason(step)
        if reason:
            return reason
    return None


def inspect_workflow(path):
    with path.open("rb") as source:
        result = subprocess.run(["yq", "-o", "json", ".", "-"], stdin=source, capture_output=True)
    if result.returncode:
        raise ValueError(result.stderr.decode(errors="replace").strip() or "yq failed")
    workflow = json.loads(result.stdout, object_pairs_hook=unique_mapping)
    if not isinstance(workflow, dict) or not workflow.get("on"):
        raise ValueError("expected workflow with triggers")
    jobs = workflow.get("jobs")
    if not isinstance(jobs, dict) or not jobs:
        raise ValueError("expected nonempty jobs mapping")
    defaults = permissions(workflow.get("permissions", {}))
    for name, job in jobs.items():
        if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9-]*", name):
            raise ValueError("invalid job identifier")
        validate_job(job)
        reason = job_reason(job, defaults)
        if reason:
            yield f"{path.name}: job '{name}' can publish: {reason}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("release")
    args = parser.parse_args()
    try:
        paths = sorted(args.directory.iterdir())
    except OSError as error:
        parser.error(str(error))
    if not any(p.name == args.release and p.suffix in (".yaml", ".yml") and p.is_file()
               for p in paths):
        parser.error(f"missing release workflow: {args.release}")
    if not shutil.which("yq"):
        parser.error("yq not found")
    status = 0
    for path in paths:
        if path.name == args.release or path.suffix not in (".yaml", ".yml"):
            continue
        try:
            if path.is_dir():
                continue
            if not path.is_file():
                raise ValueError("expected regular file")
            for violation in inspect_workflow(path):
                print(violation, file=sys.stderr)
                status = max(status, 1)
        except (ValueError, OSError, RecursionError) as error:
            print(f"{path.name}: {error}", file=sys.stderr)
            status = 2
    return status


if __name__ == "__main__":
    sys.exit(main())
