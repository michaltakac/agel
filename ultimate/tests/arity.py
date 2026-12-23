"""Calls whose number of arguments cannot be right.

The core is one namespace of (def name (fn (parameters) ...)) forms, and the
evaluator checks a call's arity only when it runs, so a wrong one in a rare
branch waits there. This reads every file of the manifest and compares each
call of a named function, of `if` and of `def` with what it takes. A name
bound by an enclosing fn or let is left alone.

  python3 ultimate/tests/arity.py
"""
import os
import re
import sys

CORE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOKEN = re.compile(r"""\s+ | ;[^\n]* | "(?:\\.|[^"\\])*" | [()'] | [^\s()'";]+""", re.X | re.S)


class Form(list):
    line = 0


def read(text):
    """Forms are lists; atoms are strings; a quote is its own atom."""
    top = Form()
    stack, line = [top], 1
    for token in TOKEN.findall(text):
        if token == "(":
            form = Form()
            form.line = line
            stack[-1].append(form)
            stack.append(form)
        elif token == ")":
            stack.pop()
        elif not token.isspace() and token[0] != ";":
            stack[-1].append(token)
        line += token.count("\n")
    return top


def function(form):
    return isinstance(form, Form) and len(form) > 1 and form[0] == "fn" and isinstance(form[1], Form)


def bound(form):
    """The names a fn or let binds inside itself."""
    if function(form):
        return {name for name in form[1] if isinstance(name, str)}
    if len(form) > 1 and form[0] == "let" and isinstance(form[1], Form):
        return {b[0] for b in form[1] if isinstance(b, Form) and b and isinstance(b[0], str)}
    return set()


def check(form, takes, local, report):
    if form and isinstance(form[0], str):
        local = local | bound(form)
        given = len([part for part in form[1:] if part != "'"])
        expected = takes.get(form[0])
        if expected and form[0] not in local and given not in expected:
            report(form, given, expected)
    for before, part in zip([None] + form, form):
        if isinstance(part, Form) and before != "'":
            check(part, takes, local, report)


def main():
    names = [name for name in open(os.path.join(CORE, "manifest")).read().split()]
    trees = {name: read(open(os.path.join(CORE, name)).read()) for name in names}
    takes = {}
    for tree in trees.values():
        for form in tree:
            if isinstance(form, Form) and len(form) == 3 and form[0] == "def" and function(form[2]):
                takes.setdefault(form[1], set()).add(len(form[2][1]))
    takes.update({"if": {3}, "def": {2}})
    wrong = []
    for name, tree in trees.items():
        def report(form, given, expected):
            wrong.append("%s:%d: (%s) takes %s, given %d" % (
                name, form.line, form[0], " or ".join(map(str, sorted(expected))), given))
        check(tree, takes, set(), report)
    print("\n".join(["arity: FAIL"] + wrong) if wrong else "arity: ok")
    return bool(wrong)


if __name__ == "__main__":
    sys.exit(main())
