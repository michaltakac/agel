"""Calls that can only fail: of a function nothing defines, or with a number
of arguments it does not take.

The core is one namespace of (def name (fn (parameters) ...)) forms, and the
evaluator looks a name up and checks its arity only when the call runs, so a
wrong one in a rare branch waits there. This reads every file of the manifest
and checks each call. A name bound by an enclosing fn, let or with-handler is
left alone.

  python3 ultimate/tests/calls.py
"""
import os
import re
import sys

CORE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOKEN = re.compile(r"""\s+ | ;[^\n]* | "(?:\\.|[^"\\])*" | [()'] | [^\s()'";]+""", re.X | re.S)


# The language's own words, and the host contract's by their namespaces.
LANGUAGE = set("""* + - / < = apply assoc begin car cdr cons count def dict dissoc eval fn get
has-key? if int->text keys let list quote signal symbol->text text->int text-byte text-bytes
text-concat text-from-bytes text-slice text-symbol type-of with-handler""".split())
HOST = ("agel/", "clock/", "env/", "fs/", "io/", "net/", "proc/", "text/")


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
    if len(form) > 1 and form[0] == "with-handler" and isinstance(form[1], Form):
        return {name for name in form[1] if isinstance(name, str)}
    return set()


def definitions(form):
    """Every name a def anywhere in the form gives a value."""
    if len(form) > 1 and form[0] == "def" and isinstance(form[1], str):
        yield form[1]
    for part in form:
        if isinstance(part, Form):
            yield from definitions(part)


def check(form, takes, known, local, report):
    if form and isinstance(form[0], str):
        local = local | bound(form)
        name = form[0]
        if name not in local and name not in known and not name.startswith(HOST) and name[0] not in '"0123456789':
            report(form, "nothing defines it")
        given = len([part for part in form[1:] if part != "'"])
        expected = takes.get(form[0])
        if expected and form[0] not in local and given not in expected:
            report(form, "it takes %s arguments, given %d" % (" or ".join(map(str, sorted(expected))), given))
    for before, part in zip([None] + form, form):
        if isinstance(part, Form) and before != "'":
            check(part, takes, known, local, report)


def main():
    names = [name for name in open(os.path.join(CORE, "manifest")).read().split()]
    trees = {name: read(open(os.path.join(CORE, name)).read()) for name in names}
    takes = {}
    for tree in trees.values():
        for form in tree:
            if isinstance(form, Form) and len(form) == 3 and form[0] == "def" and function(form[2]):
                takes.setdefault(form[1], set()).add(len(form[2][1]))
    takes.update({"if": {3}, "def": {2}})
    known = LANGUAGE.union(*(definitions(tree) for tree in trees.values()))
    wrong = []
    for name, tree in trees.items():
        def report(form, problem):
            wrong.append("%s:%d: (%s ...): %s" % (name, form.line, form[0], problem))
        for form in tree:
            if isinstance(form, Form):
                check(form, takes, known, set(), report)
    print("\n".join(["calls: FAIL"] + wrong) if wrong else "calls: ok")
    return bool(wrong)


if __name__ == "__main__":
    sys.exit(main())
