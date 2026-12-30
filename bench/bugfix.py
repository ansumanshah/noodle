"""Check full Python fixes with unit tests. Model output is parsed as data, never run by Python."""
import ast
import math
import operator
import re
import statistics
import unittest

from bugfix_cases import BUGS

SUITE = "python-bugfix-v1"
LIMIT = 2048
OPS = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
       ast.FloorDiv: operator.floordiv, ast.Mod: operator.mod, ast.USub: operator.neg,
       ast.UAdd: operator.pos, ast.Not: operator.not_, ast.Eq: operator.eq, ast.NotEq: operator.ne,
       ast.Lt: operator.lt, ast.LtE: operator.le, ast.Gt: operator.gt, ast.GtE: operator.ge}
CALLS = {"min": min, "max": max, "abs": abs}
ALLOWED = (ast.FunctionDef, ast.arguments, ast.arg, ast.Return, ast.For, ast.If, ast.Assign,
           ast.AugAssign, ast.Expr, ast.Name, ast.Load, ast.Store, ast.Constant, ast.BinOp,
           ast.UnaryOp, ast.Compare, ast.BoolOp, ast.And, ast.Or, ast.IfExp, ast.Call, *OPS)


def parse(bug, answer):
    if len(answer) > 16384:
        raise ValueError()
    text = answer.rsplit("</think>", 1)[-1].strip()
    fenced = re.search(r"^```(?:python|py)?[ \t]*\n(.*?)^```", text, re.M | re.S)
    tree = ast.parse(fenced[1] if fenced else text)
    fn, = tree.body
    original = ast.parse(bug.source).body[0]
    if (not isinstance(fn, ast.FunctionDef) or fn.name != bug.name or fn.decorator_list
            or fn.returns or getattr(fn, "type_params", []) or ast.dump(fn.args) != ast.dump(original.args)):
        raise ValueError()
    if ast.get_docstring(fn) is not None:
        fn.body.pop(0)
    nodes = list(ast.walk(fn))
    if len(nodes) > 320:
        raise ValueError()
    for node in nodes:
        if not isinstance(node, ALLOWED) or (isinstance(node, ast.FunctionDef) and node is not fn):
            raise ValueError()
        if isinstance(node, ast.Constant) and type(node.value) not in (int, bool):
            raise ValueError()
        if isinstance(node, ast.Call) and (not isinstance(node.func, ast.Name) or node.func.id not in CALLS):
            raise ValueError()
        if isinstance(node, ast.Name) and node.id in CALLS and isinstance(node.ctx, ast.Store):
            raise ValueError()
    return fn


def scalar(n):
    if type(n) not in (int, bool) or n.bit_length() > 128:
        raise ValueError()
    return n


def evaluate(fn, args):
    env = dict(zip((a.arg for a in fn.args.args), args, strict=True))
    remaining = 3000

    def tick():
        nonlocal remaining
        remaining -= 1
        if remaining < 0:
            raise ValueError()

    def expr(node):
        tick()
        match node:
            case ast.Name():
                return scalar(env[node.id])
            case ast.Constant():
                return scalar(node.value)
            case ast.Call():
                return scalar(CALLS[node.func.id](*(expr(a) for a in node.args)))
            case ast.BinOp():
                return scalar(OPS[type(node.op)](expr(node.left), expr(node.right)))
            case ast.UnaryOp():
                return scalar(OPS[type(node.op)](expr(node.operand)))
            case ast.Compare():
                left = expr(node.left)
                for op, right in zip(node.ops, node.comparators):
                    nxt = expr(right)
                    if not OPS[type(op)](left, nxt):
                        return False
                    left = nxt
                return True
            case ast.IfExp():
                return expr(node.body if expr(node.test) else node.orelse)
            case ast.BoolOp():
                for part in node.values:
                    result = expr(part)
                    if bool(result) == isinstance(node.op, ast.Or):
                        break
                return result
        raise ValueError()

    def block(body):
        for stmt in body:
            tick()
            match stmt:
                case ast.Return():
                    return expr(stmt.value)
                case ast.Assign():
                    result = expr(stmt.value)
                    for target in stmt.targets:
                        env[target.id] = result
                case ast.AugAssign():
                    key = stmt.target.id
                    env[key] = scalar(OPS[type(stmt.op)](scalar(env[key]), expr(stmt.value)))
                case ast.If():
                    result = block(stmt.body if expr(stmt.test) else stmt.orelse)
                    if result is not None:
                        return result
                case ast.For(target=ast.Name(id=name), iter=ast.Name(id=key), orelse=[]):
                    for n in env[key]:
                        env[name] = n
                        result = block(stmt.body)
                        if result is not None:
                            return result
                case _:
                    raise ValueError()
    return block(fn.body)


def check(bug, answer):
    try:
        fn = parse(bug, answer)
        test = unittest.TestCase()
        failure = None
        for args, expected in bug.tests:
            actual = evaluate(fn, args)
            try:
                test.assertIs(type(actual), type(expected))
                test.assertEqual(actual, expected)
            except AssertionError:
                failure = failure or f"{bug.name}{args} expected {expected!r}, got {actual!r}."
        return failure
    except (ArithmeticError, AttributeError, LookupError, TypeError, ValueError, SyntaxError, RecursionError):
        return "Invalid function or unsupported operation. Use the specified Python subset."


def measure(bug, ask):
    attempts = []
    prompt = bug.prompt()
    for _ in range(2):
        answer, metrics = ask(prompt, LIMIT)
        if (not isinstance(answer, str) or metrics["finish"] not in ("stop", "length")
                or not 1 <= metrics["tokens"] <= LIMIT or not 0 < metrics["decode_tps"] < 10000
                or not math.isfinite(metrics["seconds"]) or metrics["seconds"] <= 0):
            raise ValueError("Missing or invalid measurement")
        error = "Reply truncated." if metrics["finish"] == "length" else check(bug, answer)
        attempts.append(dict(metrics, answer=answer, error=error))
        if not error:
            break
        prompt = f"{bug.prompt()}\nPrevious answer:\n{answer[-800:]}\nUnit test feedback: {error}\nTry again."
    return dict(name=bug.name, attempts=attempts)


def summary(rows):
    if len(rows) != len(BUGS):
        raise ValueError("Incomplete benchmark")
    first = solved = 0
    samples = []
    for bug, row in zip(BUGS, rows, strict=True):
        replay = iter(row["attempts"])

        def ask(prompt, limit):
            a = next(replay)
            return a["answer"], {k: a[k] for k in ("tokens", "finish", "seconds", "decode_tps")}

        if row != measure(bug, ask):
            raise ValueError("Result failed replay")
        attempts = row["attempts"]
        first += attempts[0]["error"] is None
        solved += attempts[-1]["error"] is None
        samples.extend(attempts)
    return dict(suite=SUITE, max_tokens=LIMIT, total=len(rows), first_pass=first, solved=solved,
                seconds=round(sum(a["seconds"] for a in samples), 3),
                median_decode_tps=round(statistics.median(a["decode_tps"] for a in samples), 2),
                outcomes=[next((i for i, a in enumerate(row["attempts"], 1) if a["error"] is None), 0)
                          for row in rows])
