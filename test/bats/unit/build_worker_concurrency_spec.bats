#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  WF="/source/.github/workflows/build-worker.yaml"
  assert_spec_subject "${WF}" \
    "the reusable build worker workflow under test"
  EVAL_PY="${BATS_TEST_TMPDIR}/gha_eval.py"
  _write_eval_lexer "${EVAL_PY}"
  _write_eval_parser_core "${EVAL_PY}"
  _write_eval_parser_ops "${EVAL_PY}"
  _write_eval_parser_atom "${EVAL_PY}"
  _write_eval_schema "${EVAL_PY}"
  _write_eval_validate "${EVAL_PY}"
  _write_eval_coercion "${EVAL_PY}"
  _write_eval_format "${EVAL_PY}"
  _write_eval_calls "${EVAL_PY}"
  _write_eval_ast "${EVAL_PY}"
  _write_eval_field "${EVAL_PY}"
  _write_eval_main "${EVAL_PY}"
}

_write_eval_lexer() {
  cat > "$1" <<'PY'
import json
import re
import sys


class EvalError(Exception):
    pass


def split_template(text):
    out, i, n = [], 0, len(text)
    while i < n:
        start = text.find("${{", i)
        if start == -1:
            out.append(("lit", text[i:]))
            break
        if start > i:
            out.append(("lit", text[i:start]))
        j, in_str = start + 3, False
        while j < n:
            if in_str:
                if text[j] == "'":
                    if j + 1 < n and text[j + 1] == "'":
                        j += 2
                        continue
                    in_str = False
                j += 1
            elif text[j] == "'":
                in_str = True
                j += 1
            elif text[j:j + 2] == "}}":
                expr = text[start + 3:j].strip()
                if not expr:
                    raise EvalError("empty expression")
                out.append(("expr", expr))
                i = j + 2
                break
            else:
                j += 1
        else:
            raise EvalError("unclosed expression")
    return out
PY
}

_write_eval_parser_core() {
  cat >> "$1" <<'PY'
TOKEN_RE = re.compile(
    r"\s*(?:(&&|\|\||==|!=|<=|>=|[!(),.\[\]<>])"
    r"|('(?:''|[^'])*')"
    r"|(-?\d+(?:\.\d+)?)"
    r"|([A-Za-z_][A-Za-z0-9_-]*))"
)


def tokenize(expr):
    toks, i, n = [], 0, len(expr)
    while i < n:
        if expr[i].isspace():
            i += 1
            continue
        m = TOKEN_RE.match(expr, i)
        if not m or m.end() == i:
            raise EvalError(f"unrecognized token at: {expr[i:]}")
        i = m.end()
        if m.group(1):
            toks.append(("op", m.group(1)))
        elif m.group(2) is not None:
            toks.append(("str", m.group(2)[1:-1].replace("''", "'")))
        elif m.group(3) is not None:
            raw = m.group(3)
            toks.append(("num", float(raw) if "." in raw else int(raw)))
        else:
            toks.append(("id", m.group(4)))
    return toks


class Parser:
    def __init__(self, toks):
        self.toks, self.pos = toks, 0

    def peek(self):
        return self.toks[self.pos] if self.pos < len(self.toks) else None

    def take(self, kind=None, val=None):
        tok = self.peek()
        if tok is None or (kind and tok[0] != kind) or (val and tok[1] != val):
            raise EvalError(f"unexpected token: {tok}")
        self.pos += 1
        return tok
PY
}

_write_eval_parser_ops() {
  cat >> "$1" <<'PY'
    def parse(self):
        node = self.parse_or()
        if self.peek() is not None:
            raise EvalError(f"trailing token: {self.peek()}")
        return node

    def parse_or(self):
        left = self.parse_and()
        while self.peek() == ("op", "||"):
            self.take("op", "||")
            left = ("bin", "||", left, self.parse_and())
        return left

    def parse_and(self):
        left = self.parse_cmp()
        while self.peek() == ("op", "&&"):
            self.take("op", "&&")
            left = ("bin", "&&", left, self.parse_cmp())
        return left

    def parse_cmp(self):
        left = self.parse_unary()
        ops = ("==", "!=", "<", "<=", ">", ">=")
        while self.peek() and self.peek()[0] == "op" and self.peek()[1] in ops:
            op = self.take("op")[1]
            left = ("bin", op, left, self.parse_unary())
        return left

    def parse_unary(self):
        if self.peek() == ("op", "!"):
            self.take("op", "!")
            return ("not", self.parse_unary())
        return self.parse_atom()
PY
}

_write_eval_parser_atom() {
  cat >> "$1" <<'PY'
    def parse_atom(self):
        tok = self.peek()
        if tok is None:
            raise EvalError("unexpected end of expression")
        if tok == ("op", "("):
            self.take("op", "(")
            node = self.parse_or()
            self.take("op", ")")
            return node
        if tok[0] in ("str", "num"):
            return ("lit", self.take()[1])
        if tok[0] == "id":
            return self.parse_ident()
        raise EvalError(f"unexpected token: {tok}")

    def parse_ident(self):
        low = self.take("id")[1].lower()
        if low in ("true", "false", "null"):
            return ("lit", {"true": True, "false": False, "null": None}[low])
        if self.peek() == ("op", "("):
            self.take("op", "(")
            args = []
            if self.peek() != ("op", ")"):
                args.append(self.parse_or())
                while self.peek() == ("op", ","):
                    self.take("op", ",")
                    args.append(self.parse_or())
            self.take("op", ")")
            return ("call", low, args)
        path = [low]
        while self.peek() in (("op", "."), ("op", "[")):
            if self.peek() == ("op", "."):
                self.take("op", ".")
                path.append(self.take("id")[1].lower())
            else:
                self.take("op", "[")
                path.append(self.take("str")[1].lower())
                self.take("op", "]")
        return ("path", path)
PY
}

_write_eval_schema() {
  cat >> "$1" <<'PY'
ALLOWED_FUNCS = {
    "format": (1, 99),
    "contains": (2, 2),
    "startswith": (2, 2),
    "endswith": (2, 2),
    "join": (1, 2),
    "tojson": (1, 1),
}

BASE_SCHEMA = {
    "github": {
        "event_name": True,
        "workflow": True,
        "run_id": True,
        "run_attempt": True,
        "ref": True,
        "ref_name": True,
        "repository": True,
        "sha": True,
        "event": {"number": True, "pull_request": {"number": True}},
    },
    "inputs": {
        "image_name": True,
        "build_args": True,
        "build_runtime": True,
        "platforms": True,
        "context_path": True,
        "dockerfile_path": True,
        "build_contexts": True,
        "extra_stages": True,
        "cache_variant": True,
        "disable_cache": True,
        "free_disk_space": True,
        "submodules": True,
        "merge_group_same_repo": True,
    },
}
PY
}

_write_eval_validate() {
  cat >> "$1" <<'PY'
def validate_path(schema, path):
    cur = schema
    for seg in path:
        if not isinstance(cur, dict) or seg not in cur:
            raise EvalError(f"disallowed or unknown path: {'.'.join(path)}")
        cur = cur[seg]


def validate_ast(node, schema):
    kind = node[0]
    if kind == "lit":
        return
    if kind == "path":
        validate_path(schema, node[1])
    elif kind == "not":
        validate_ast(node[1], schema)
    elif kind == "bin":
        validate_ast(node[2], schema)
        validate_ast(node[3], schema)
    elif kind == "call":
        fn, args = node[1], node[2]
        if fn not in ALLOWED_FUNCS:
            raise EvalError(f"unknown function: {fn}")
        lo, hi = ALLOWED_FUNCS[fn]
        if not (lo <= len(args) <= hi):
            raise EvalError(f"bad arity for {fn}: {len(args)}")
        for arg in args:
            validate_ast(arg, schema)
    else:
        raise EvalError(f"unknown node: {kind}")
PY
}

_write_eval_coercion() {
  cat >> "$1" <<'PY'
def lookup(ctx, path):
    cur = ctx
    for seg in path:
        if cur is None:
            return None
        if not isinstance(cur, dict) or seg not in cur:
            raise EvalError(f"unknown runtime path: {'.'.join(path)}")
        cur = cur[seg]
    return cur


def gha_truthy(val):
    return not (val is None or val is False or val == 0 or val == "")


def gha_str(val):
    if val is None:
        return ""
    if isinstance(val, bool):
        return "true" if val else "false"
    if isinstance(val, (int, float)):
        return str(val)
    if isinstance(val, str):
        return val
    raise EvalError(f"non-scalar in string context: {type(val).__name__}")


def gha_num(val):
    if val is None:
        return 0.0
    if isinstance(val, bool):
        return 1.0 if val else 0.0
    if isinstance(val, (int, float)):
        return float(val)
    if isinstance(val, str):
        s = val.strip()
        if s == "":
            return 0.0
        try:
            return float(s)
        except ValueError:
            return None
    return None
PY
}

_write_eval_format() {
  cat >> "$1" <<'PY'
def gha_eq(a, b):
    if isinstance(a, str) and isinstance(b, str):
        return a.lower() == b.lower()
    if isinstance(a, bool) and isinstance(b, bool):
        return a == b
    if type(a) is type(b) and isinstance(a, (int, float)):
        return a == b
    if a is None and b is None:
        return True
    na, nb = gha_num(a), gha_num(b)
    return na is not None and nb is not None and na == nb


def gha_format(fmt, args):
    if not isinstance(fmt, str):
        raise EvalError("format first arg must be string")
    out, i, n = [], 0, len(fmt)
    while i < n:
        ch = fmt[i]
        if ch == "{":
            if i + 1 < n and fmt[i + 1] == "{":
                out.append("{")
                i += 2
                continue
            end = fmt.find("}", i + 1)
            if end == -1 or not fmt[i + 1:end].isdigit():
                raise EvalError(f"invalid format placeholder: {fmt[i:]}")
            idx = int(fmt[i + 1:end])
            if idx >= len(args):
                raise EvalError(f"format index out of range: {idx}")
            out.append(gha_str(args[idx]))
            i = end + 1
        elif ch == "}":
            if i + 1 < n and fmt[i + 1] == "}":
                out.append("}")
                i += 2
                continue
            raise EvalError("unmatched closing brace in format")
        else:
            out.append(ch)
            i += 1
    return "".join(out)
PY
}

_write_eval_calls() {
  cat >> "$1" <<'PY'
def eval_call(fn, args):
    if fn == "format":
        return gha_format(args[0], args[1:])
    if fn == "contains":
        if isinstance(args[0], list):
            return any(gha_eq(x, args[1]) for x in args[0])
        return gha_str(args[1]).lower() in gha_str(args[0]).lower()
    if fn == "startswith":
        return gha_str(args[0]).lower().startswith(gha_str(args[1]).lower())
    if fn == "endswith":
        return gha_str(args[0]).lower().endswith(gha_str(args[1]).lower())
    if fn == "join":
        sep = gha_str(args[1]) if len(args) == 2 else ","
        if isinstance(args[0], list):
            return sep.join(gha_str(x) for x in args[0])
        return gha_str(args[0])
    if fn == "tojson":
        return json.dumps(args[0])
    raise EvalError(f"unknown function: {fn}")
PY
}

_write_eval_ast() {
  cat >> "$1" <<'PY'
def eval_ast(node, ctx):
    kind = node[0]
    if kind == "lit":
        return node[1]
    if kind == "path":
        return lookup(ctx, node[1])
    if kind == "not":
        return not gha_truthy(eval_ast(node[1], ctx))
    if kind == "call":
        return eval_call(node[1], [eval_ast(a, ctx) for a in node[2]])
    op, left_n, right_n = node[1], node[2], node[3]
    if op == "&&":
        lv = eval_ast(left_n, ctx)
        return eval_ast(right_n, ctx) if gha_truthy(lv) else lv
    if op == "||":
        lv = eval_ast(left_n, ctx)
        return lv if gha_truthy(lv) else eval_ast(right_n, ctx)
    lv, rv = eval_ast(left_n, ctx), eval_ast(right_n, ctx)
    if op == "==":
        return gha_eq(lv, rv)
    if op == "!=":
        return not gha_eq(lv, rv)
    nl, nr = gha_num(lv), gha_num(rv)
    if nl is None or nr is None:
        raise EvalError(f"non-numeric comparison: {op}")
    return {"<": nl < nr, "<=": nl <= nr, ">": nl > nr, ">=": nl >= nr}[op]
PY
}

_write_eval_field() {
  cat >> "$1" <<'PY'
def schema_for(job):
    schema = dict(BASE_SCHEMA)
    if job == "build":
        schema["matrix"] = {"platform": True, "runner": True, "hardware": True}
    return schema


def eval_field(mode, job, raw, ctx):
    schema = schema_for(job)
    if mode == "cancel":
        if isinstance(raw, bool):
            return "true" if raw else "false"
        if not isinstance(raw, str):
            raise EvalError(f"cancel-in-progress missing or invalid: {raw!r}")
        parts = split_template(raw.strip())
        if len(parts) != 1 or parts[0][0] != "expr":
            raise EvalError(f"cancel-in-progress invalid template: {raw!r}")
        ast = Parser(tokenize(parts[0][1])).parse()
        validate_ast(ast, schema)
        val = eval_ast(ast, ctx)
        if not isinstance(val, bool):
            raise EvalError(f"cancel-in-progress not bool: {val!r}")
        return "true" if val else "false"
    if not isinstance(raw, str) or not raw.strip():
        raise EvalError(f"group missing or empty: {raw!r}")
    out = []
    for kind, body in split_template(raw):
        if kind == "lit":
            out.append(body)
        else:
            ast = Parser(tokenize(body)).parse()
            validate_ast(ast, schema)
            out.append(gha_str(eval_ast(ast, ctx)))
    res = "".join(out)
    if not res:
        raise EvalError("group evaluated to empty string")
    return res
PY
}

_write_eval_main() {
  cat >> "$1" <<'PY'
def apply_overrides(base_ctx, event_name, overrides):
    ctx = json.loads(json.dumps(base_ctx))
    for k, v in overrides.items():
        if k == "workflow":
            ctx["github"]["workflow"] = v
        elif k == "event_key":
            if event_name == "pull_request":
                ctx["github"]["event"]["number"] = int(v)
                ctx["github"]["event"]["pull_request"] = {"number": int(v)}
            else:
                ctx["github"]["run_id"] = v
        elif k == "platform":
            ctx["matrix"]["platform"] = v
        else:
            ctx["inputs"][k] = v
    return ctx


def check_separators(raw, job, event_name, base_ctx):
    fields = ["workflow", "event_key", "platform" if job == "build" else "platforms",
              "image_name", "cache_variant", "context_path", "dockerfile_path"]
    for a in fields:
        for b in fields:
            if a == b:
                continue
            g1 = eval_field("group", job, raw, apply_overrides(base_ctx, event_name, {a: "12", b: "3"}))
            g2 = eval_field("group", job, raw, apply_overrides(base_ctx, event_name, {a: "1", b: "23"}))
            if g1 == g2:
                raise EvalError(f"missing separator between {a} and {b}: {g1!r}")
    return "ok"


def main():
    mode, job, raw_json, ctx_json = sys.argv[1:5]
    raw = json.loads(raw_json)
    ctx = json.loads(ctx_json)
    if mode == "separators":
        print(check_separators(raw, job, sys.argv[5], ctx))
    else:
        print(eval_field(mode, job, raw, ctx))


try:
    main()
except EvalError as exc:
    print(f"eval error: {exc}", file=sys.stderr)
    sys.exit(1)
PY
}

_yq_concurrency_json() {
  local _job="$1" _field="$2"
  JOB="${_job}" FIELD="${_field}" yq -o=json \
    '.jobs[strenv(JOB)].concurrency[strenv(FIELD)]' "${WF}"
}

_make_ctx() {
  python3 -I - "$1" \
    "${CTX_EVENT:-pull_request}" "${CTX_WORKFLOW:-CI}" "${CTX_RUN_ID:-100001}" \
    "${CTX_REF:-refs/pull/27/merge}" \
    "${CTX_SHA:-1111111111111111111111111111111111111111}" "${CTX_PR:-27}" \
    "${CTX_IMAGE:-ros_app}" "${CTX_VARIANT:-}" "${CTX_CONTEXT:-.}" \
    "${CTX_DOCKERFILE:-}" "${CTX_PLATFORMS:-linux/amd64}" \
    "${CTX_PLATFORM:-linux/amd64}" "${CTX_RUNNER:-ubuntu-latest}" \
    "${CTX_HARDWARE:-x86_64}" <<'PY'
import json, sys
(job, ev, wf, run_id, ref, sha, pr, img, var, ctx_p, df_p, plats, plat, runner, hw) = sys.argv[1:]
is_pr = ev == "pull_request" and pr != ""
event = {"number": int(pr), "pull_request": {"number": int(pr)}} if is_pr else {"number": None, "pull_request": None}
ctx = {
    "github": {
        "event_name": ev, "workflow": wf, "run_id": run_id, "run_attempt": "1",
        "ref": ref, "ref_name": ref.split("/", 2)[-1] if "/" in ref else ref,
        "repository": "ycpss91255-lab/app", "sha": sha, "event": event,
    },
    "inputs": {
        "image_name": img, "build_args": "", "build_runtime": True, "platforms": plats,
        "context_path": ctx_p, "dockerfile_path": df_p, "build_contexts": "",
        "extra_stages": "", "cache_variant": var, "disable_cache": False,
        "free_disk_space": False, "submodules": "", "merge_group_same_repo": "false",
    },
}
if job == "build":
    ctx["matrix"] = {"platform": plat, "runner": runner, "hardware": hw}
print(json.dumps(ctx))
PY
}

_eval_raw() {
  local _mode="$1" _job="$2" _raw_json="$3" _ctx
  _ctx="$(_make_ctx "${_job}")"
  python3 -I "${EVAL_PY}" "${_mode}" "${_job}" "${_raw_json}" "${_ctx}"
}

_eval_job() {
  local _mode="$1" _job="$2" _field="group" _raw_json
  [[ "${_mode}" == "cancel" ]] && _field="cancel-in-progress"
  _raw_json="$(_yq_concurrency_json "${_job}" "${_field}")"
  _eval_raw "${_mode}" "${_job}" "${_raw_json}"
}

_common_prefix() {
  local _a="$1" _b="$2" _i=0 _len=${#1}
  (( ${#2} < _len )) && _len=${#2}
  while (( _i < _len )) && [[ "${_a:_i:1}" == "${_b:_i:1}" ]]; do
    _i=$(( _i + 1 ))
  done
  printf '%s' "${_a:0:_i}"
}

@test "build and docker-build define concurrency group and cancel-in-progress with allowed contexts (#3009)" {
  local _bad _job
  for _bad in \
    '"${{ github.workflow + inputs.image_name }}"' \
    '"${{ github.workflow"' \
    '"${{ }}"' \
    '"${{ unknownFn(github.workflow) }}"' \
    '"${{ github.unknown_field }}"' \
    '"${{ inputs.unknown_input }}"' \
    '"${{ env.FOO }}"' \
    '"${{ steps.s.outputs.v }}"' \
    '"${{ secrets.GITHUB_TOKEN }}"' \
    '"${{ runner.os }}"' \
    '"${{ job.status }}"' \
    '"${{ github.event_name == '\''pull_request'\'' && env.BAD || github.run_id }}"'; do
    CTX_EVENT="push" run _eval_raw group build "${_bad}"
    assert_failure
  done
  run _eval_raw group docker-build '"${{ matrix.platform }}"'
  assert_failure
  for _job in build docker-build; do
    run _eval_job group "${_job}"
    assert_success
    [[ -n "${output}" ]]
    run _eval_job cancel "${_job}"
    assert_success
    [[ "${output}" == "true" ]]
  done
}

@test "cancel-in-progress is true only for pull_request and false for other events (#3009)" {
  local _job _ev
  for _job in build docker-build; do
    CTX_EVENT="pull_request" run _eval_job cancel "${_job}"
    assert_success
    assert_output "true"
    for _ev in push merge_group workflow_dispatch schedule pull_request_target; do
      CTX_EVENT="${_ev}" CTX_REF="refs/heads/main" run _eval_job cancel "${_job}"
      assert_success
      assert_output "false"
    done
  done
}

@test "pull_request uses PR number so two runs of the same PR share a group and different PRs differ (#3009)" {
  local _job _g1 _g2 _g3 _g4
  for _job in build docker-build; do
    _g1="$(CTX_EVENT="pull_request" CTX_PR="27" CTX_RUN_ID="100001" \
      CTX_REF="refs/pull/27/merge" CTX_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" \
      _eval_job group "${_job}")"
    _g2="$(CTX_EVENT="pull_request" CTX_PR="27" CTX_RUN_ID="100002" \
      CTX_REF="refs/pull/27/merge" CTX_SHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
      _eval_job group "${_job}")"
    [[ "${_g1}" == "${_g2}" ]]
    _g3="$(CTX_EVENT="pull_request" CTX_PR="28" CTX_RUN_ID="100001" \
      CTX_REF="refs/pull/27/merge" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g3}" ]]
    _g4="$(CTX_EVENT="pull_request" CTX_PR="28" CTX_RUN_ID="100001" \
      CTX_REF="refs/pull/28/merge" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g4}" ]]
  done
}

@test "non-pull_request events isolate distinct runs by run_id (#3009)" {
  local _job _case _ev _ref _g1 _g2
  for _job in build docker-build; do
    for _case in \
      "push|refs/heads/main" \
      "push|refs/tags/v1.0.0" \
      "merge_group|refs/heads/gh-readonly-queue/main/pr-27" \
      "workflow_dispatch|refs/heads/main"; do
      _ev="${_case%%|*}"
      _ref="${_case#*|}"
      _g1="$(CTX_EVENT="${_ev}" CTX_REF="${_ref}" CTX_RUN_ID="200001" _eval_job group "${_job}")"
      _g2="$(CTX_EVENT="${_ev}" CTX_REF="${_ref}" CTX_RUN_ID="200002" _eval_job group "${_job}")"
      [[ "${_g1}" != "${_g2}" ]]
    done
  done
}

@test "build and docker-build have distinct fixed worker and job prefixes and never collide (#3009)" {
  local _ev _gb _gd _a _b _pb _pd
  for _ev in pull_request push; do
    _gb="$(CTX_EVENT="${_ev}" CTX_PLATFORM="linux/amd64" CTX_PLATFORMS="linux/amd64" _eval_job group build)"
    _gd="$(CTX_EVENT="${_ev}" CTX_PLATFORM="linux/amd64" CTX_PLATFORMS="linux/amd64" _eval_job group docker-build)"
    [[ "${_gb}" != "${_gd}" ]]
    [[ "${_gb}" != "CI"* ]]
    [[ "${_gd}" != "CI"* ]]
  done
  _a="$(CTX_EVENT="pull_request" CTX_WORKFLOW="alpha" CTX_PR="11" CTX_IMAGE="imga" \
    CTX_VARIANT="vara" CTX_CONTEXT="ctxa" CTX_DOCKERFILE="dfa" CTX_PLATFORM="plat1" \
    _eval_job group build)"
  _b="$(CTX_EVENT="push" CTX_WORKFLOW="beta" CTX_RUN_ID="22" CTX_REF="refs/heads/main" \
    CTX_IMAGE="imgb" CTX_VARIANT="varb" CTX_CONTEXT="ctxb" CTX_DOCKERFILE="dfb" \
    CTX_PLATFORM="qplat2" _eval_job group build)"
  _pb="$(_common_prefix "${_a}" "${_b}")"
  [[ -n "${_pb}" && "${_pb: -1}" =~ [^A-Za-z0-9] ]]
  _a="$(CTX_EVENT="pull_request" CTX_WORKFLOW="alpha" CTX_PR="11" CTX_IMAGE="imga" \
    CTX_VARIANT="vara" CTX_CONTEXT="ctxa" CTX_DOCKERFILE="dfa" CTX_PLATFORMS="plat1" \
    _eval_job group docker-build)"
  _b="$(CTX_EVENT="push" CTX_WORKFLOW="beta" CTX_RUN_ID="22" CTX_REF="refs/heads/main" \
    CTX_IMAGE="imgb" CTX_VARIANT="varb" CTX_CONTEXT="ctxb" CTX_DOCKERFILE="dfb" \
    CTX_PLATFORMS="qplat2" _eval_job group docker-build)"
  _pd="$(_common_prefix "${_a}" "${_b}")"
  [[ -n "${_pd}" && "${_pd: -1}" =~ [^A-Za-z0-9] ]]
  [[ "${_pb}" != "${_pd}" ]]
}

@test "different platforms produce different groups for build and docker-build (#3009)" {
  local _g1 _g2 _g3
  _g1="$(CTX_PLATFORMS="linux/amd64,linux/arm64" CTX_PLATFORM="linux/amd64" \
    CTX_RUNNER="ubuntu-latest" CTX_HARDWARE="x86_64" _eval_job group build)"
  _g2="$(CTX_PLATFORMS="linux/amd64,linux/arm64" CTX_PLATFORM="linux/arm64" \
    CTX_RUNNER="ubuntu-24.04-arm" CTX_HARDWARE="aarch64" _eval_job group build)"
  [[ "${_g1}" != "${_g2}" ]]
  _g3="$(CTX_PLATFORMS="linux/amd64,linux/arm64" CTX_PLATFORM="linux/arm64" \
    CTX_RUNNER="ubuntu-latest" CTX_HARDWARE="x86_64" _eval_job group build)"
  [[ "${_g1}" != "${_g3}" ]]
  _g1="$(CTX_PLATFORMS="linux/amd64" _eval_job group docker-build)"
  _g2="$(CTX_PLATFORMS="linux/arm64" _eval_job group docker-build)"
  _g3="$(CTX_PLATFORMS="linux/amd64,linux/arm64" _eval_job group docker-build)"
  [[ "${_g1}" != "${_g2}" && "${_g1}" != "${_g3}" && "${_g2}" != "${_g3}" ]]
}

@test "different caller workflows produce different groups for build and docker-build (#3009)" {
  local _job _ev _g1 _g2
  for _job in build docker-build; do
    for _ev in pull_request push; do
      _g1="$(CTX_EVENT="${_ev}" CTX_WORKFLOW="CI" _eval_job group "${_job}")"
      _g2="$(CTX_EVENT="${_ev}" CTX_WORKFLOW="Nightly" _eval_job group "${_job}")"
      [[ "${_g1}" != "${_g2}" ]]
    done
  done
}

@test "varying any of image_name, cache_variant, context_path, or dockerfile_path changes the group (#3009)" {
  local _job _g1 _g2
  for _job in build docker-build; do
    _g1="$(CTX_IMAGE="ros_a" _eval_job group "${_job}")"
    _g2="$(CTX_IMAGE="ros_b" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
    _g1="$(CTX_VARIANT="" _eval_job group "${_job}")"
    _g2="$(CTX_VARIANT="humble" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
    _g1="$(CTX_VARIANT="humble" _eval_job group "${_job}")"
    _g2="$(CTX_VARIANT="jazzy" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
    _g1="$(CTX_CONTEXT="." _eval_job group "${_job}")"
    _g2="$(CTX_CONTEXT="docker" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
    _g1="$(CTX_CONTEXT="docker/a" _eval_job group "${_job}")"
    _g2="$(CTX_CONTEXT="docker/b" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
    _g1="$(CTX_DOCKERFILE="" _eval_job group "${_job}")"
    _g2="$(CTX_DOCKERFILE="docker/Dockerfile.gpu" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
    _g1="$(CTX_DOCKERFILE="Dockerfile.a" _eval_job group "${_job}")"
    _g2="$(CTX_DOCKERFILE="Dockerfile.b" _eval_job group "${_job}")"
    [[ "${_g1}" != "${_g2}" ]]
  done
}

@test "fields in concurrency group are separated so shifting characters across any pair changes the group (#3009)" {
  local _job _ev _raw _ctx
  for _job in build docker-build; do
    _raw="$(_yq_concurrency_json "${_job}" group)"
    for _ev in pull_request push; do
      _ctx="$(CTX_EVENT="${_ev}" CTX_WORKFLOW="wf" CTX_PR="99" CTX_RUN_ID="99" \
        CTX_IMAGE="img" CTX_VARIANT="var" CTX_CONTEXT="ctx" CTX_DOCKERFILE="df" \
        CTX_PLATFORM="plat" CTX_PLATFORMS="plats" _make_ctx "${_job}")"
      run python3 -I "${EVAL_PY}" separators "${_job}" "${_raw}" "${_ctx}" "${_ev}"
      assert_success
      assert_output "ok"
    done
  done
}

_eval_job_as_event_with_pr_payload() {
  local _mode="$1" _job="$2" _event="$3" _field="group" _raw _ctx
  [[ "${_mode}" == "cancel" ]] && _field="cancel-in-progress"
  _raw="$(_yq_concurrency_json "${_job}" "${_field}")"
  _ctx="$(CTX_EVENT="pull_request" _make_ctx "${_job}" \
    | EVENT="${_event}" yq -p=json -o=json '.github.event_name = strenv(EVENT)')"
  python3 -I "${EVAL_PY}" "${_mode}" "${_job}" "${_raw}" "${_ctx}"
}

@test "non-pull_request events whose payload carries a PR number still isolate runs and never cancel (#3009)" {
  local _job _ev _g1 _g2
  for _job in build docker-build; do
    for _ev in pull_request_target pull_request_review; do
      _g1="$(CTX_PR="27" CTX_RUN_ID="300001" _eval_job_as_event_with_pr_payload group "${_job}" "${_ev}")"
      _g2="$(CTX_PR="27" CTX_RUN_ID="300002" _eval_job_as_event_with_pr_payload group "${_job}" "${_ev}")"
      [[ "${_g1}" != "${_g2}" ]]
      run _eval_job_as_event_with_pr_payload cancel "${_job}" "${_ev}"
      assert_success
      assert_output "false"
    done
  done
}

@test "calls and platforms within one non-pull_request run get different groups (#3009)" {
  local _job _ev _override _base _other _platform_var
  for _job in build docker-build; do
    _platform_var="CTX_PLATFORM"
    [[ "${_job}" == "docker-build" ]] && _platform_var="CTX_PLATFORMS"
    for _ev in push merge_group; do
      _base="$(CTX_EVENT="${_ev}" CTX_RUN_ID="400001" _eval_job group "${_job}")"
      for _override in "${_platform_var}=linux/arm64" "CTX_IMAGE=ros_b" \
        "CTX_VARIANT=humble" "CTX_CONTEXT=docker" "CTX_DOCKERFILE=docker/Dockerfile.gpu"; do
        _other="$(export "${_override?}"; CTX_EVENT="${_ev}" CTX_RUN_ID="400001" _eval_job group "${_job}")"
        if [[ "${_base}" == "${_other}" ]]; then
          fail "${_job} on ${_ev}: ${_override} left the group unchanged: ${_base}"
        fi
      done
    done
  done
}

@test "calls stay apart when input values contain hyphens or slashes (#3009)" {
  local _job _ev _g1 _g2
  for _job in build docker-build; do
    for _ev in pull_request push; do
      _g1="$(CTX_EVENT="${_ev}" CTX_IMAGE="ros1_bridge-humble" CTX_VARIANT="desktop" _eval_job group "${_job}")"
      _g2="$(CTX_EVENT="${_ev}" CTX_IMAGE="ros1_bridge" CTX_VARIANT="humble-desktop" _eval_job group "${_job}")"
      [[ "${_g1}" != "${_g2}" ]]
      _g1="$(CTX_EVENT="${_ev}" CTX_CONTEXT="docker/gpu" CTX_DOCKERFILE="Dockerfile" _eval_job group "${_job}")"
      _g2="$(CTX_EVENT="${_ev}" CTX_CONTEXT="docker" CTX_DOCKERFILE="gpu/Dockerfile" _eval_job group "${_job}")"
      [[ "${_g1}" != "${_g2}" ]]
    done
  done
}
