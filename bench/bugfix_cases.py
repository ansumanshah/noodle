"""Regression fixtures for Noodle's local coding benchmark. Amounts and times are integers."""
from dataclasses import dataclass


@dataclass(frozen=True)
class Bug:
    signature: str
    report: str
    body: str
    tests: tuple

    @property
    def name(self):
        return self.signature.split("(")[0]

    @property
    def source(self):
        return "def " + self.signature + ":\n    " + self.body.replace("\n", "\n    ")

    def prompt(self):
        args, expected = self.tests[0]
        return (f"Fix this Python function. {self.report}\n\n{self.source}\n\n"
                f"Failing test: assert {self.name}{args} == {expected!r}\n"
                "Return the entire corrected function only, keeping the signature. No imports or helpers. "
                "Use local assignments, integer arithmetic (+ - * // %), comparisons, bool operators, "
                "if/else, return, min, max, abs and simple for loops over the input tuple. "
                "No indexing, comprehensions, mutation, floats or other calls.")


BUGS = (
    Bug("invoice(cents, discount, vat)",
        "Customers are taxed on the undiscounted price. Apply the fixed discount first, "
        "floor the taxable amount at zero, then round tax to the nearest cent, halves up.",
        "tax = (cents * vat + 50) // 100\nreturn cents - discount + tax",
        (((1000, 200, 20), 960), ((99, 150, 20), 0), ((100, 0, 0), 100),
         ((54, 49, 10), 6), ((53, 49, 10), 4), ((1001, 1, 18), 1180))),
    Bug("resume(saved, status, start, received, total)",
        "A resumed download sometimes duplicates the prefix. A 200 response replaces the partial file. "
        "A 206 appends only when its start equals saved. Return the resulting byte count or -1 for "
        "wrong status, range mismatch, or overflow past total. Byte counts are nonnegative.",
        "if status != 200 and status != 206:\n    return -1\nreturn saved + received",
        (((100, 200, 0, 500, 500), 500), ((100, 206, 100, 399, 500), 499),
         ((100, 206, 99, 1, 500), -1), ((7, 416, 7, 0, 7), -1),
         ((2, 206, 2, 99, 100), -1), ((0, 200, 0, 10, 9), -1))),
    Bug("charge(events, cap)",
        "The usage ledger charges too much after refunds. Events are signed changes in order. "
        "After EACH event clamp the running balance to zero through cap inclusive. Return the final balance.",
        "balance = 0\nfor amount in events:\n    balance += amount\nreturn min(cap, max(0, balance))",
        ((((12, -3), 10), 7), (((-4, 3), 7), 3), (((), 9), 0),
         (((6, -8, 9, 9, -1), 10), 9), (((1, 2), 0), 0), (((5, -2, 1), 8), 4))),
    Bug("outage(samples, limit)",
        "Monitoring misses an outage at the end and treats missing readings as healthy. "
        "Return the longest consecutive run of readings >= limit. Ignore -1 entirely, "
        "including between two high readings. The limit is positive.",
        "best = run = 0\nfor n in samples:\n    if n >= limit:\n        run += 1\n"
        "    else:\n        best = max(best, run)\n        run = 0\nreturn best",
        ((((8, -1, 8, 9), 8), 3), (((), 1), 0), (((-1, -1), 1), 0),
         (((3, 6, 0, 5), 3), 2), (((0, 8, 2, 9, -1, 10), 7), 2), (((3, 3, 2), 3), 2))),
    Bug("reserve(weights, resident, free)",
        "The coding picker rejects a streamed model that fits. All units are MB. With a positive "
        "resident measurement reserve just the resident portion and 500 for buffers. With zero "
        "resident keep the old whole-pack calculation. Return remaining MB, or -1 if too big.",
        "size = resident or weights\nneeded = size * 115 // 100 + 500\nreturn max(-1, free - needed)",
        (((21272, 9752, 11000), 748), ((1000, 0, 1650), 0), ((1000, 0, 1649), -1),
         ((4000, 100, 7000), 6400), ((21272, 9752, 10000), -1), ((200, 0, 800), 70))),
    Bug("expirations(now, lifetime, arrivals)",
        "A rolling rate limiter counts stale and future requests. Count each arrival in "
        "(now - lifetime, now], including duplicates. Timestamps may be out of order. "
        "A nonpositive lifetime means no requests count.",
        "count = 0\nfor stamp in arrivals:\n    if stamp >= now - lifetime:\n        count += 1\nreturn count",
        (((100, 10, (90, 91, 100, 101)), 2), ((5, 0, (5, 6)), 0), ((7, -1, (8, 9)), 0),
         ((2, 4, (2, 1, 2, 0)), 4), ((50, 5, ()), 0), ((10, 1, (9, 10, 12, 10)), 2))),
)
