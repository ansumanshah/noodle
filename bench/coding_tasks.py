"""Small Python repairs. Interpret a bounded expression language, never execute a model's program."""
import ast
from dataclasses import dataclass
import operator
import re


@dataclass(frozen=True)
class Repair:
    name: str
    spec: str
    broken: str
    cases: tuple

    def prompt(self):
        return (f"Fix this Python function. {self.spec}\n"
                f"def {self.name}:\n    return {self.broken}\n"
                "Output only the corrected return expression on one line. No explanation. "
                "Use integer arithmetic, comparisons, and/or/not, if-else, min, max or abs.")

    def check(self, answer):
        try:
            params = self.name.split("(")[1][:-1].split(", ")
            tree = expression(answer)
            for args, expected in self.cases:
                got = value(tree, dict(zip(params, args, strict=True)))
                if type(got) is not type(expected) or got != expected:
                    return f"Input {args} should return {expected}, got {got}."
        except (ArithmeticError, LookupError, ValueError, SyntaxError, TypeError, RecursionError):
            return "Invalid or unsupported expression. Use only the listed operations."
        return None


TASKS = (
    Repair("pages(items, size)", "Count pages needed for nonnegative items, size > 0.",
           "items // size", (((0, 5), 0), ((1, 5), 1), ((10, 5), 2), ((11, 5), 3), ((19, 1), 19))),
    Repair("overlap(a, b, c, d)", "Length of intersection of half-open intervals [a,b) and [c,d).",
           "min(b, d) - max(a, c)", (((1, 3, 6, 7), 0), ((1, 8, 2, 4), 2), ((-3, 5, 2, 7), 3), ((1, 3, 3, 5), 0))),
    Repair("total(cents, discount, tax)", "Subtract the fixed discount in cents, floor at zero, "
           "then add tax percent rounded down to whole cents.", "cents + cents * tax // 100 - discount",
           (((100, 25, 20), 90), ((101, 2, 5), 103), ((50, 80, 5), 0), ((200, 0, 0), 200))),
    Repair("delta(start, end)", "Shortest signed turn in degrees from start to end. Return an integer "
           "in [-180, 180), including -180 for ties.", "(end - start) % 360",
           (((350, 10), 20), ((10, 350), -20), ((0, 180), -180), ((360, 0), 0), ((45, 315), -90))),
    Repair("retry(status, safe, sent)", "Return a bool. Retry only 429 or 5xx responses, "
           "and only when safe is True or sent is False.", "status == 429 or status >= 500 and safe",
           (((429, False, True), False), ((500, False, False), True), ((599, True, True), True),
            ((600, True, False), False), ((409, True, True), False), ((429, True, True), True))),
    Repair("round_div(n, d)", "Return n divided by positive d rounded to nearest integer. "
           "Round exact halves away from zero, including negative n.", "(n + d // 2) // d",
           (((-5, 2), -3), ((5, 2), 3), ((-4, 3), -1), ((4, 3), 1), ((0, 9), 0), ((-1, 2), -1))),
)

OPS = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
       ast.FloorDiv: operator.floordiv, ast.Mod: operator.mod, ast.USub: operator.neg,
       ast.UAdd: operator.pos, ast.Not: operator.not_, ast.Eq: operator.eq, ast.NotEq: operator.ne,
       ast.Lt: operator.lt, ast.LtE: operator.le, ast.Gt: operator.gt, ast.GtE: operator.ge}
CALLS = {"min": min, "max": max, "abs": abs}


def expression(answer):
    text = answer.strip()
    fenced = re.fullmatch(r"```(?:python|py)?\s*(.*?)\s*```", text, re.S)
    text = (fenced[1] if fenced else text).strip().removeprefix("return ").strip()
    if len(text) > 512:
        raise ValueError()
    tree = ast.parse(text, mode="eval")
    nodes = list(ast.walk(tree))
    if len(nodes) > 96:
        raise ValueError()
    for node in nodes:
        if type(node) not in OPS and not isinstance(node, (ast.Expression, ast.Constant, ast.Name, ast.Load,
                ast.BinOp, ast.UnaryOp, ast.IfExp, ast.BoolOp, ast.And, ast.Or, ast.Compare, ast.Call)):
            raise ValueError()
        if isinstance(node, ast.Call) and (not isinstance(node.func, ast.Name) or node.func.id not in CALLS):
            raise ValueError()
        if isinstance(node, ast.Constant) and type(node.value) not in (int, bool):
            raise ValueError()
    return tree.body


def value(node, env):
    def get(child):
        return value(child, env)

    match node:
        case ast.Constant():
            result = node.value
        case ast.Name():
            result = env[node.id]
        case ast.Call():
            result = CALLS[node.func.id](*(get(a) for a in node.args))
        case ast.UnaryOp():
            result = OPS[type(node.op)](get(node.operand))
        case ast.BinOp():
            result = OPS[type(node.op)](get(node.left), get(node.right))
        case ast.IfExp():
            result = get(node.body if get(node.test) else node.orelse)
        case ast.BoolOp():
            for item in node.values:
                result = get(item)
                if bool(result) == isinstance(node.op, ast.Or):
                    break
        case ast.Compare():
            left = get(node.left)
            for op, right in zip(node.ops, node.comparators):
                right = get(right)
                if not OPS[type(op)](left, right):
                    return False
                left = right
            return True
        case _:
            raise ValueError()
    if result.bit_length() > 128:
        raise ValueError()
    return result


def measure(task, ask):
    prompt = task.prompt()
    attempts = []
    for _ in range(2):
        answer, stats = ask(prompt, 128)
        error = task.check(answer)
        attempts.append(dict(stats, answer=answer, error=error))
        if not error:
            break
        prompt = f"{task.prompt()}\nPrevious answer: {answer[:256]}\nTest feedback: {error}\nTry again."
    return {"task": task.name, "attempts": attempts, "passed": not error}
