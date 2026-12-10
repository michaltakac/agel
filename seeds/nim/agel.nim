## A second Agel seed, written in Nim.
##
## It implements the core language — reader, values, special forms,
## builtins, proper tail calls, conditions and restarts, transactional
## top-level evaluation and deterministic fuel — so that it produces the
## same values, the same step counts and the same condition kinds as the
## Rust runtime on the shared corpus in `conformance/`.
##
## Not yet here: macros, agents, model requests and
## capabilities. A program that uses them gets `unsupported/seed`.
##
##   nim c -d:release agel.nim
##   ./agel conform ../../conformance/core
##   ./agel run file.agel

import std/[algorithm, os, strutils, tables, unicode, times, monotimes, posix]

# ------------------------------------------------------------- values

type
  ExprKind = enum ekNil, ekBool, ekInt, ekStr, ekSym, ekList
  Expr = ref object
    case kind: ExprKind
    of ekNil: discard
    of ekBool: b: bool
    of ekInt: i: int64
    of ekStr, ekSym: s: string
    of ekList: items: seq[Expr]

  Builtin = enum
    bAdd = "+", bSub = "-", bMul = "*", bDiv = "/", bEq = "=", bLt = "<",
    bList = "list", bCons = "cons", bCar = "car", bCdr = "cdr",
    bDict = "dict", bGet = "get", bHasKey = "has-key?", bAssoc = "assoc",
    bDissoc = "dissoc", bKeys = "keys", bCount = "count", bTypeOf = "type-of",
    bTextBytes = "text-bytes", bTextByte = "text-byte",
    bTextFromBytes = "text-from-bytes", bTextSlice = "text-slice",
    bTextConcat = "text-concat", bTextSymbol = "text-symbol",
    bApply = "apply", bSignal = "signal"

  ValueKind = enum vkNil, vkBool, vkInt, vkStr, vkSym, vkList, vkMap, vkClosure, vkBuiltin, vkHost, vkProtocol, vkModule
  Value = ref object
    case kind: ValueKind
    of vkNil: discard
    of vkBool: b: bool
    of vkInt: i: int64
    of vkStr, vkSym, vkModule: s: string
    of vkList:
      ## A shared cons cell: `len` elements from here; the empty list has
      ## `len == 0` and no head. `tail` is nil at the end.
      head: Value
      tail: Value
      len: int
    of vkMap: entries: seq[(Value, Value)]
    of vkClosure:
      params: seq[string]
      body: seq[Expr]
      env: Env
      module: string
    of vkBuiltin: builtin: Builtin
    of vkHost: host: int
    of vkProtocol:
      protocolName: string
      messages: seq[(string, seq[string])] ## sorted by tag

  ## A lexical frame: a few names, searched linearly, then the parent.
  Env = ref object
    names: seq[string]
    values: seq[Value]
    parent: Env
    module: string ## the module being evaluated in; "" at the top level

  ModuleData = object
    bindings: Table[string, Value]
    exports: seq[string] ## sorted, no repeats

  HostProc = proc (args: seq[Value]): Value

  AgelCondition = object of CatchableError
    kind: string
    data: Value
  AgelRestart = object of CatchableError
    restartName: string
    arguments: seq[Value]
  ReadFailure = object of CatchableError
    offset: int

  Runtime = object
    fuel, budget: int64
    callDepth: int

var
  maxCallDepth = 256
  maxCollection = 65_536
  maxParseDepth = 256
  maxSourceBytes = 1_048_576
  defaultFuel = 100_000'i64

let nilValue = Value(kind: vkNil)

proc condition(kind, message: string, data: Value = nilValue): ref AgelCondition =
  result = newException(AgelCondition, message)
  result.kind = kind
  result.data = data

proc int64Value(n: int64): Value = Value(kind: vkInt, i: n)
proc boolValue(b: bool): Value = Value(kind: vkBool, b: b)
proc symValue(s: string): Value = Value(kind: vkSym, s: s)
proc strValue(s: string): Value = Value(kind: vkStr, s: s)

proc emptyList(): Value = Value(kind: vkList, len: 0)

proc consValue(head, tail: Value): Value =
  ## `head` in front of `tail` (a list or nil), which is shared.
  let rest = if tail.kind == vkList and tail.len > 0: tail else: nil
  Value(kind: vkList, head: head, tail: rest, len: (if rest.isNil: 1 else: rest.len + 1))

iterator elements(list: Value): Value =
  var cell = list
  if cell.kind == vkList:
    while cell != nil and cell.len > 0:
      yield cell.head
      cell = cell.tail

proc listOf(items: openArray[Value]): Value =
  ## A list of `items` in order; the empty list for none.
  result = emptyList()
  for index in countdown(items.high, 0): result = consValue(items[index], result)

proc toSeq(list: Value): seq[Value] =
  for item in elements(list): result.add item

# ------------------------------------------------------------- reader

proc parseInt64(text: string, value: var int64): bool =
  ## Rust's `i64::from_str`: an optional sign, then one or more digits.
  var index = 0
  var negative = false
  if index < text.len and text[index] in {'+', '-'}:
    negative = text[index] == '-'
    inc index
  if index >= text.len: return false
  var magnitude: uint64 = 0
  while index < text.len:
    let c = text[index]
    if c notin {'0'..'9'}: return false
    let digit = uint64(ord(c) - ord('0'))
    if magnitude > (high(uint64) - digit) div 10: return false
    magnitude = magnitude * 10 + digit
    inc index
  if negative:
    if magnitude > uint64(high(int64)) + 1: return false
    value = if magnitude == uint64(high(int64)) + 1: low(int64) else: -int64(magnitude)
  else:
    if magnitude > uint64(high(int64)): return false
    value = int64(magnitude)
  true

proc readFail(offset: int, message: string): ref ReadFailure =
  result = newException(ReadFailure, message)
  result.offset = offset

const lispWhitespace = {' ', '\t', '\n', '\r', '\f'}

proc readAll(source: string): seq[Expr] =
  if source.len > maxSourceBytes: raise readFail(maxSourceBytes, "source too large")
  var offset = 0
  proc skipTrivia() =
    while true:
      while offset < source.len and source[offset] in lispWhitespace: inc offset
      if offset < source.len and source[offset] == ';':
        while offset < source.len and source[offset] != '\n': inc offset
      else: break
  proc readExpr(depth: int): Expr =
    if depth > maxParseDepth: raise readFail(offset, "nesting")
    skipTrivia()
    let start = offset
    if offset >= source.len: raise readFail(start, "expected an expression")
    let c = source[offset]
    inc offset
    case c
    of '(':
      if depth >= maxParseDepth: raise readFail(start, "nesting")
      var items: seq[Expr]
      while true:
        skipTrivia()
        if offset >= source.len: raise readFail(start, "unterminated list")
        if source[offset] == ')':
          inc offset
          return Expr(kind: ekList, items: items)
        items.add readExpr(depth + 1)
    of ')': raise readFail(start, "unexpected ')'")
    of '\'':
      let quoted = readExpr(depth + 1)
      return Expr(kind: ekList, items: @[Expr(kind: ekSym, s: "quote"), quoted])
    of '"':
      var value = ""
      while true:
        if offset >= source.len: raise readFail(start, "unterminated string")
        let ch = source[offset]
        inc offset
        if ch == '"': return Expr(kind: ekStr, s: value)
        if ch == '\\':
          if offset >= source.len: raise readFail(start, "unterminated string")
          let escape = source[offset]
          inc offset
          case escape
          of 'n': value.add '\n'
          of 'r': value.add '\r'
          of 't': value.add '\t'
          of '"': value.add '"'
          of '\\': value.add '\\'
          else: raise readFail(offset - 1, "unknown escape")
        else: value.add ch
    else:
      offset = start
      while offset < source.len and source[offset] notin lispWhitespace + {'(', ')', ';'}:
        inc offset
      let atom = source[start ..< offset]
      if validateUtf8(atom) != -1: raise readFail(start, "symbols must be UTF-8")
      case atom
      of "nil": return Expr(kind: ekNil)
      of "#t": return Expr(kind: ekBool, b: true)
      of "#f": return Expr(kind: ekBool, b: false)
      else:
        var n: int64
        if parseInt64(atom, n): return Expr(kind: ekInt, i: n)
        return Expr(kind: ekSym, s: atom)
  skipTrivia()
  while offset < source.len:
    result.add readExpr(0)
    skipTrivia()

# ------------------------------------------------------------ printing

proc escapeString(s: string): string =
  for c in s:
    case c
    of '\\': result.add "\\\\"
    of '"': result.add "\\\""
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else: result.add c

proc `$`(value: Value): string =
  case value.kind
  of vkNil: "nil"
  of vkBool: (if value.b: "#t" else: "#f")
  of vkInt: $value.i
  of vkStr: "\"" & escapeString(value.s) & "\""
  of vkSym: value.s
  of vkList:
    var parts: seq[string]
    for item in elements(value): parts.add $item
    "(" & parts.join(" ") & ")"
  of vkMap:
    var parts: seq[string]
    for (key, entry) in value.entries: parts.add($key & " " & $entry)
    "{" & parts.join(" ") & "}"
  of vkClosure: "#<closure>"
  of vkBuiltin, vkHost: "#<builtin>"
  of vkProtocol: "#<protocol:" & value.protocolName & ">"
  of vkModule: "#<module:" & value.s & ">"

proc `==`(a, b: Value): bool =
  if a.isNil or b.isNil: return a.isNil and b.isNil
  if a.kind != b.kind: return false
  case a.kind
  of vkNil: true
  of vkBool: a.b == b.b
  of vkInt: a.i == b.i
  of vkStr, vkSym, vkModule: a.s == b.s
  of vkList:
    if a.len != b.len: return false
    var (left, right) = (a, b)
    while left != nil and right != nil and left.len > 0:
      if system.`==`(left, right): return true
      if not (left.head == right.head): return false
      left = left.tail
      right = right.tail
    true
  of vkMap:
    if a.entries.len != b.entries.len: return false
    for index in 0 ..< a.entries.len:
      if not (a.entries[index][0] == b.entries[index][0]) or
         not (a.entries[index][1] == b.entries[index][1]): return false
    true
  of vkClosure: system.`==`(a, b) # identity; the Rust runtime compares contents
  of vkBuiltin: a.builtin == b.builtin
  of vkHost: a.host == b.host
  of vkProtocol: a.protocolName == b.protocolName and a.messages == b.messages

proc typeName(value: Value): string =
  case value.kind
  of vkNil: "nil"
  of vkBool: "bool"
  of vkInt: "int"
  of vkStr: "string"
  of vkSym: "symbol"
  of vkList: "list"
  of vkMap: "map"
  of vkClosure, vkBuiltin, vkHost: "callable"
  of vkProtocol: "protocol"
  of vkModule: "module"

proc truthy(value: Value): bool =
  not (value.kind == vkNil or (value.kind == vkBool and not value.b))

# ------------------------------------------------------------ runtime

var globals: Table[string, Value]
var modules: Table[string, ModuleData]

proc tick(rt: var Runtime) =
  if rt.fuel == 0:
    raise condition("resource/fuel-exhausted", "evaluation exhausted its deterministic fuel budget")
  dec rt.fuel

proc charge(rt: var Runtime, amount: int64) =
  if amount > rt.fuel:
    raise condition("resource/fuel-exhausted", "evaluation exhausted its deterministic fuel budget")
  rt.fuel -= amount

proc checkCollection(length: int) =
  if length > maxCollection:
    raise condition("resource/collection-limit", "collection length exceeds limit")

proc expectArity(name: string, actual, expected: int) =
  if actual != expected:
    raise condition("arity", name & " expects " & $expected & " argument(s), got " & $actual)

proc lookup(env: Env, name: string): Value =
  var scope = env
  while scope != nil:
    for index in countdown(scope.names.high, 0):
      if scope.names[index] == name: return scope.values[index]
    scope = scope.parent
  if env.module.len > 0 and modules.hasKey(env.module):
    let found = modules[env.module].bindings.getOrDefault(name, nil)
    if found != nil: return found
  globals.getOrDefault(name, nil)

proc child(env: Env): Env = Env(parent: env, module: env.module)

proc bindName(env: Env, name: string, value: Value) =
  for index in 0 ..< env.names.len:
    if env.names[index] == name:
      env.values[index] = value
      return
  env.names.add name
  env.values.add value

proc exprSymbol(context: string, expression: Expr): string =
  if expression.kind == ekSym: expression.s
  else: raise condition("syntax", context & " expects a symbol")

proc exprName(expression: Expr, context: string): string =
  if expression.kind in {ekSym, ekStr}: expression.s
  else: raise condition("syntax", context & " expects a symbol or string name")

proc parseParams(context: string, expression: Expr): seq[string] =
  if expression.kind != ekList:
    raise condition("syntax", context & " expects a parameter list")
  for param in expression.items:
    let name = exprSymbol(context, param)
    if name in result:
      raise condition("syntax/duplicate-parameter", context & " repeats parameter " & name)
    result.add name

proc quote(expression: Expr): Value =
  case expression.kind
  of ekNil: nilValue
  of ekBool: boolValue(expression.b)
  of ekInt: int64Value(expression.i)
  of ekStr: strValue(expression.s)
  of ekSym: symValue(expression.s)
  of ekList:
    if expression.items.len == 0: return nilValue
    checkCollection(expression.items.len)
    var items: seq[Value]
    for item in expression.items: items.add quote(item)
    listOf(items)

proc valueToExpr(value: Value): Expr =
  case value.kind
  of vkNil: Expr(kind: ekNil)
  of vkBool: Expr(kind: ekBool, b: value.b)
  of vkInt: Expr(kind: ekInt, i: value.i)
  of vkStr: Expr(kind: ekStr, s: value.s)
  of vkSym: Expr(kind: ekSym, s: value.s)
  of vkList:
    checkCollection(value.len)
    var items: seq[Expr]
    for item in elements(value): items.add valueToExpr(item)
    Expr(kind: ekList, items: items)
  else: raise condition("type", "eval expects a value that is code")

type
  TailKind = enum tkValue, tkCall
  Tail = object
    case kind: TailKind
    of tkValue: value: Value
    of tkCall:
      function: Value
      arguments: seq[Value]

proc eval(expression: Expr, env: Env, rt: var Runtime): Value
proc evalTail(expression: Expr, env: Env, rt: var Runtime): Tail
proc apply(function: Value, arguments: seq[Value], rt: var Runtime): Value

proc applyArguments(arguments: seq[Value]): (Value, seq[Value]) =
  expectArity("apply", arguments.len, 2)
  let list = arguments[1]
  case list.kind
  of vkNil: (arguments[0], newSeq[Value]())
  of vkList: (arguments[0], toSeq(list))
  else: raise condition("type", "apply expects an argument list, got " & $list)

proc evalApplication(items: seq[Expr], env: Env, rt: var Runtime): (Value, seq[Value]) =
  var function = eval(items[0], env, rt)
  var arguments: seq[Value]
  for index in 1 ..< items.len: arguments.add eval(items[index], env, rt)
  while function.kind == vkBuiltin and function.builtin == bApply:
    (function, arguments) = applyArguments(arguments)
  (function, arguments)

proc evalSequence(items: openArray[Expr], env: Env, rt: var Runtime): Value =
  result = nilValue
  for item in items: result = eval(item, env, rt)

proc evalBody(items: openArray[Expr], env: Env, rt: var Runtime): Tail =
  if items.len == 0: return Tail(kind: tkValue, value: nilValue)
  for index in 0 ..< items.len - 1: discard eval(items[index], env, rt)
  evalTail(items[^1], env, rt)

proc letBindings(items: seq[Expr], env: Env, rt: var Runtime): Env =
  if items.len < 3: raise condition("arity", "let expects bindings and a body")
  if items[1].kind != ekList: raise condition("type", "let expects a binding list")
  let bindings = items[1].items
  checkCollection(bindings.len)
  var evaluated: seq[(string, Value)]
  for binding in bindings:
    if binding.kind != ekList or binding.items.len != 2:
      raise condition("syntax", "let bindings must be pairs")
    let name = exprSymbol("let", binding.items[0])
    evaluated.add (name, eval(binding.items[1], env, rt))
  result = env.child
  for (name, value) in evaluated: result.bindName(name, value)

proc defineValue(module, name: string, value: Value) =
  if module.len == 0: globals[name] = value
  elif modules.hasKey(module): modules[module].bindings[name] = value
  else: raise condition("module/not-found", "module does not exist: " & module)

const protocolTypes = ["any", "nil", "bool", "int", "string", "symbol", "list", "map",
                       "agent", "module", "capability", "callable", "protocol"]

proc unsupported(name: string): ref AgelCondition =
  condition("unsupported/seed", "the Nim seed does not implement " & name & " yet")

proc conditionValue(error: ref AgelCondition): Value =
  Value(kind: vkMap, entries: @[
    (symValue("kind"), symValue(error.kind)),
    (symValue("message"), strValue(error.msg)),
    (symValue("data"), error.data)])

proc evalSpecial(items: seq[Expr], env: Env, rt: var Runtime, handled: var bool): Value =
  handled = true
  let head = items[0]
  if head.kind != ekSym:
    handled = false
    return
  case head.s
  of "quote":
    expectArity("quote", items.len - 1, 1)
    quote(items[1])
  of "eval":
    expectArity("eval", items.len - 1, 1)
    let code = valueToExpr(eval(items[1], env, rt))
    eval(code, Env(), rt)
  of "if":
    expectArity("if", items.len - 1, 3)
    if eval(items[1], env, rt).truthy: eval(items[2], env, rt)
    else: eval(items[3], env, rt)
  of "begin": evalSequence(items.toOpenArray(1, items.high), env, rt)
  of "def":
    expectArity("def", items.len - 1, 2)
    let name = exprSymbol("def", items[1])
    let value = eval(items[2], env, rt)
    defineValue(env.module, name, value)
    value
  of "fn":
    if items.len < 3: raise condition("arity", "fn expects parameters and a body")
    let params = parseParams("fn", items[1])
    Value(kind: vkClosure, params: params, body: items[2 .. ^1], env: env, module: env.module)
  of "let":
    let local = letBindings(items, env, rt)
    evalSequence(items.toOpenArray(2, items.high), local, rt)
  of "with-handler":
    if items.len < 4:
      raise condition("arity", "with-handler expects (kind variable), a handler, and a body")
    if items[1].kind != ekList: raise condition("syntax", "with-handler requires a handler spec")
    let spec = items[1].items
    if spec.len != 2: raise condition("syntax", "handler spec must contain a kind and variable")
    let kind = exprName(spec[0], "with-handler")
    let variable = exprSymbol("with-handler", spec[1])
    try:
      evalSequence(items.toOpenArray(3, items.high), env, rt)
    except AgelCondition as caught:
      if kind != "*" and kind != caught.kind: raise
      let handlerEnv = env.child
      handlerEnv.bindName(variable, conditionValue(caught))
      eval(items[2], handlerEnv, rt)
  of "with-restart":
    if items.len < 4:
      raise condition("arity", "with-restart expects (name parameters), a handler, and a body")
    if items[1].kind != ekList: raise condition("syntax", "with-restart requires a restart spec")
    let spec = items[1].items
    if spec.len == 0: raise condition("syntax", "restart spec cannot be empty")
    let name = exprName(spec[0], "with-restart")
    var params: seq[string]
    for index in 1 ..< spec.len: params.add exprSymbol("with-restart", spec[index])
    try:
      evalSequence(items.toOpenArray(3, items.high), env, rt)
    except AgelRestart as invoked:
      if invoked.restartName != name: raise
      expectArity("restart", invoked.arguments.len, params.len)
      let restartEnv = env.child
      for index, param in params: restartEnv.bindName(param, invoked.arguments[index])
      eval(items[2], restartEnv, rt)
  of "invoke-restart":
    if items.len < 2: raise condition("arity", "invoke-restart expects a name")
    let name = exprName(items[1], "invoke-restart")
    var arguments: seq[Value]
    for index in 2 ..< items.len: arguments.add eval(items[index], env, rt)
    var restart = newException(AgelRestart, "restart " & name)
    restart.restartName = name
    restart.arguments = arguments
    raise restart
  of "defprotocol":
    if items.len < 2: raise condition("arity", "defprotocol expects a name")
    let name = exprSymbol("defprotocol", items[1])
    var messages: seq[(string, seq[string])]
    for clause in items[2 .. ^1]:
      if clause.kind != ekList:
        raise condition("protocol/syntax", "protocol message declarations must be lists")
      if clause.items.len == 0:
        raise condition("protocol/syntax", "protocol message declarations cannot be empty")
      let tag = exprSymbol("defprotocol", clause.items[0])
      if tag.startsWith("system/"):
        raise condition("protocol/reserved-tag", "message tags beginning with system/ are reserved")
      var types: seq[string]
      for typeExpr in clause.items[1 .. ^1]:
        let typeName = exprSymbol("defprotocol", typeExpr)
        if typeName notin protocolTypes:
          raise condition("protocol/unknown-type", "unknown protocol type: " & typeName)
        types.add typeName
      for known in messages:
        if known[0] == tag:
          raise condition("protocol/duplicate-message", "protocol " & name & " repeats message " & tag)
      messages.add (tag, types)
    messages.sort(proc (a, b: (string, seq[string])): int = cmp(a[0], b[0]))
    let protocol = Value(kind: vkProtocol, protocolName: name, messages: messages)
    defineValue(env.module, name, protocol)
    protocol
  of "module":
    if items.len < 2: raise condition("arity", "module expects a name and body")
    let name = exprSymbol("module", items[1])
    modules[name] = ModuleData()
    let inner = Env(parent: env, module: name)
    discard evalSequence(items.toOpenArray(2, items.high), inner, rt)
    for exported in modules[name].exports:
      if not modules[name].bindings.hasKey(exported):
        raise condition("module/missing-export", "module " & name & " exports undefined name " & exported)
    Value(kind: vkModule, s: name)
  of "export":
    if env.module.len == 0:
      raise condition("module/context", "export is only valid inside a module")
    for item in items[1 .. ^1]:
      let name = exprSymbol("export", item)
      if name notin modules[env.module].exports:
        modules[env.module].exports.add name
        modules[env.module].exports.sort()
    nilValue
  of "import":
    expectArity("import", items.len - 1, 1)
    let sourceName = exprSymbol("import", items[1])
    if not modules.hasKey(sourceName):
      raise condition("module/not-found", "module does not exist: " & sourceName)
    let source = modules[sourceName]
    for name in source.exports:
      if source.bindings.hasKey(name):
        defineValue(env.module, name, source.bindings[name])
        defineValue(env.module, sourceName & "/" & name, source.bindings[name])
    Value(kind: vkModule, s: sourceName)
  of "defmacro", "macroexpand-1":
    raise unsupported(head.s)
  else:
    handled = false
    nilValue

proc eval(expression: Expr, env: Env, rt: var Runtime): Value =
  rt.tick()
  case expression.kind
  of ekNil: nilValue
  of ekBool: boolValue(expression.b)
  of ekInt: int64Value(expression.i)
  of ekStr: strValue(expression.s)
  of ekSym:
    let value = lookup(env, expression.s)
    if value.isNil: raise condition("name/unbound", "unbound symbol: " & expression.s)
    value
  of ekList:
    if expression.items.len == 0: return nilValue
    var handled: bool
    let special = evalSpecial(expression.items, env, rt, handled)
    if handled: return special
    let (function, arguments) = evalApplication(expression.items, env, rt)
    apply(function, arguments, rt)

proc evalTail(expression: Expr, env: Env, rt: var Runtime): Tail =
  if expression.kind != ekList or expression.items.len == 0:
    return Tail(kind: tkValue, value: eval(expression, env, rt))
  rt.tick()
  let items = expression.items
  if items[0].kind == ekSym:
    case items[0].s
    of "if":
      expectArity("if", items.len - 1, 3)
      let branch = if eval(items[1], env, rt).truthy: items[2] else: items[3]
      return evalTail(branch, env, rt)
    of "begin":
      return evalBody(items.toOpenArray(1, items.high), env, rt)
    of "let":
      let local = letBindings(items, env, rt)
      return evalBody(items.toOpenArray(2, items.high), local, rt)
    else: discard
  var handled: bool
  let special = evalSpecial(items, env, rt, handled)
  if handled: return Tail(kind: tkValue, value: special)
  let (function, arguments) = evalApplication(items, env, rt)
  Tail(kind: tkCall, function: function, arguments: arguments)

# ------------------------------------------------------------ builtins

proc expectInt(name: string, value: Value): int64 =
  if value.kind == vkInt: value.i
  else: raise condition("type", name & " expects integers, got " & $value)

proc overflow(name: string): ref AgelCondition =
  condition("arithmetic/overflow", name & ": integer overflow")

proc checkedAdd(a, b: int64, name: string): int64 =
  if (b > 0 and a > high(int64) - b) or (b < 0 and a < low(int64) - b): raise overflow(name)
  a + b

proc checkedSub(a, b: int64, name: string): int64 =
  if (b < 0 and a > high(int64) + b) or (b > 0 and a < low(int64) + b): raise overflow(name)
  a - b

proc checkedMul(a, b: int64, name: string): int64 =
  if a == 0 or b == 0: return 0
  if (a == -1 and b == low(int64)) or (b == -1 and a == low(int64)): raise overflow(name)
  let product = a * b # wraps only if the check below fails
  if product div b != a: raise overflow(name)
  product

proc mapInsert(entries: var seq[(Value, Value)], key, value: Value) =
  for entry in entries.mitems:
    if entry[0] == key:
      entry[1] = value
      return
  entries.add (key, value)

proc isBoundary(s: string, offset: int): bool =
  offset == 0 or offset == s.len or (offset < s.len and (ord(s[offset]) and 0xC0) != 0x80)

proc textOperation(op: Builtin, args: seq[Value], rt: var Runtime): Value =
  let arity = case op
    of bTextByte, bTextConcat: 2
    of bTextSlice: 3
    else: 1
  expectArity("text operation", args.len, arity)
  if args[0].kind != vkStr: raise condition("type", "expected text")
  let s = args[0].s
  proc offset(v: Value): int =
    if v.kind != vkInt: raise condition("type", "expected byte offset")
    if v.i < 0: raise condition("text/range", "negative offset")
    if v.i > int64(high(int)): return high(int)
    int(v.i)
  case op
  of bTextBytes: return int64Value(int64(s.len))
  of bTextByte:
    let index = offset(args[1])
    if index >= s.len: raise condition("text/range", "byte out of range")
    return int64Value(int64(ord(s[index])))
  else: discard
  var part, suffix: string
  case op
  of bTextSlice:
    let first = offset(args[1])
    let last = offset(args[2])
    if first > last or last > s.len or not isBoundary(s, first) or not isBoundary(s, last):
      raise condition("text/range", "invalid UTF-8 slice")
    part = s[first ..< last]
  of bTextConcat:
    if args[1].kind != vkStr: raise condition("type", "expected text")
    part = s
    suffix = args[1].s
  else: part = s
  let size = part.len + suffix.len
  checkCollection(size)
  rt.charge(int64(size))
  if op == bTextSymbol: symValue(part & suffix) else: strValue(part & suffix)

proc applyBuiltin(builtin: Builtin, args: seq[Value], rt: var Runtime): Value =
  case builtin
  of bAdd:
    var total = 0'i64
    for value in args: total = checkedAdd(total, expectInt("+", value), "+")
    int64Value(total)
  of bMul:
    var total = 1'i64
    for value in args: total = checkedMul(total, expectInt("*", value), "*")
    int64Value(total)
  of bSub:
    if args.len == 0: raise condition("arity", "- expects at least one argument")
    let first = expectInt("-", args[0])
    if args.len == 1:
      if first == low(int64): raise overflow("-")
      return int64Value(-first)
    var total = first
    for index in 1 ..< args.len: total = checkedSub(total, expectInt("-", args[index]), "-")
    int64Value(total)
  of bDiv:
    if args.len < 2: raise condition("arity", "/ expects at least two arguments")
    var total = expectInt("/", args[0])
    for index in 1 ..< args.len:
      let right = expectInt("/", args[index])
      if right == 0: raise condition("arithmetic/division-by-zero", "division by zero")
      if total == low(int64) and right == -1: raise overflow("/")
      total = total div right
    int64Value(total)
  of bEq:
    expectArity("=", args.len, 2)
    boolValue(args[0] == args[1])
  of bLt:
    expectArity("<", args.len, 2)
    if args[0].kind != vkInt or args[1].kind != vkInt:
      raise condition("type", "< expects two integers")
    boolValue(args[0].i < args[1].i)
  of bList:
    checkCollection(args.len)
    if args.len == 0: nilValue else: listOf(args)
  of bCons:
    expectArity("cons", args.len, 2)
    case args[1].kind
    of vkList:
      checkCollection(args[1].len + 1)
      consValue(args[0], args[1])
    of vkNil: consValue(args[0], nilValue)
    else: raise condition("type", "cons expects a list, got " & $args[1])
  of bCar:
    expectArity("car", args.len, 1)
    case args[0].kind
    of vkList: (if args[0].len > 0: args[0].head else: nilValue)
    of vkNil: nilValue
    else: raise condition("type", "car expects a list, got " & $args[0])
  of bCdr:
    expectArity("cdr", args.len, 1)
    case args[0].kind
    of vkList:
      if args[0].len <= 1: nilValue
      else: args[0].tail
    of vkNil: nilValue
    else: raise condition("type", "cdr expects a list, got " & $args[0])
  of bDict:
    if args.len mod 2 != 0: raise condition("arity", "dict expects key/value pairs")
    checkCollection(args.len div 2)
    var entries: seq[(Value, Value)]
    var index = 0
    while index < args.len:
      mapInsert(entries, args[index], args[index + 1])
      index += 2
    Value(kind: vkMap, entries: entries)
  of bGet:
    expectArity("get", args.len, 2)
    if args[0].kind != vkMap: raise condition("type", "get expects a map")
    for (key, value) in args[0].entries:
      if key == args[1]: return value
    nilValue
  of bHasKey:
    expectArity("has-key?", args.len, 2)
    if args[0].kind != vkMap: raise condition("type", "has-key? expects a map")
    for (key, _) in args[0].entries:
      if key == args[1]: return boolValue(true)
    boolValue(false)
  of bAssoc:
    expectArity("assoc", args.len, 3)
    if args[0].kind != vkMap: raise condition("type", "assoc expects a map")
    var entries = args[0].entries
    mapInsert(entries, args[1], args[2])
    checkCollection(entries.len)
    Value(kind: vkMap, entries: entries)
  of bDissoc:
    expectArity("dissoc", args.len, 2)
    if args[0].kind != vkMap: raise condition("type", "dissoc expects a map")
    var entries: seq[(Value, Value)]
    for entry in args[0].entries:
      if not (entry[0] == args[1]): entries.add entry
    Value(kind: vkMap, entries: entries)
  of bKeys:
    expectArity("keys", args.len, 1)
    if args[0].kind != vkMap: raise condition("type", "keys expects a map")
    checkCollection(args[0].entries.len)
    var items: seq[Value]
    for (key, _) in args[0].entries: items.add key
    listOf(items)
  of bCount:
    expectArity("count", args.len, 1)
    case args[0].kind
    of vkNil: int64Value(0)
    of vkList: int64Value(int64(args[0].len))
    of vkMap: int64Value(int64(args[0].entries.len))
    of vkStr: int64Value(int64(args[0].s.runeLen))
    else: raise condition("type", "count cannot inspect " & $args[0])
  of bTypeOf:
    expectArity("type-of", args.len, 1)
    symValue(typeName(args[0]))
  of bTextFromBytes:
    expectArity("text-from-bytes", args.len, 1)
    var bytes: seq[Value]
    case args[0].kind
    of vkNil: discard
    of vkList: bytes = toSeq(args[0])
    else: raise condition("type", "text-from-bytes expects a byte list")
    checkCollection(bytes.len)
    rt.charge(int64(bytes.len))
    var text = newString(bytes.len)
    for index, value in bytes:
      if value.kind != vkInt: raise condition("type", "expected an integer byte")
      if value.i < 0 or value.i > 255: raise condition("text/range", "byte out of range")
      text[index] = chr(int(value.i))
    if validateUtf8(text) != -1: raise condition("text/range", "invalid UTF-8 bytes")
    strValue(text)
  of bTextBytes, bTextByte, bTextSlice, bTextConcat, bTextSymbol:
    textOperation(builtin, args, rt)
  of bApply:
    let (function, values) = applyArguments(args)
    apply(function, values, rt)
  of bSignal:
    if args.len < 2 or args.len > 3:
      raise condition("arity", "signal expects kind, message, and optional data")
    if args[0].kind notin {vkSym, vkStr}: raise condition("type", "signal expects a symbol or string")
    if args[1].kind != vkStr: raise condition("type", "signal message must be a string")
    raise condition(args[0].s, args[1].s, if args.len == 3: args[2] else: nilValue)

var hostProcs: seq[HostProc]

proc applyHost(index: int, arguments: seq[Value]): Value =
  hostProcs[index](arguments)

proc apply(function: Value, arguments: seq[Value], rt: var Runtime): Value =
  case function.kind
  of vkBuiltin: return applyBuiltin(function.builtin, arguments, rt)
  of vkHost: return applyHost(function.host, arguments)
  of vkClosure:
    var closure = function
    expectArity("function", arguments.len, closure.params.len)
    if rt.callDepth >= maxCallDepth:
      raise condition("resource/call-depth", "call depth exceeds limit " & $maxCallDepth)
    inc rt.callDepth
    defer: dec rt.callDepth
    var arguments = arguments
    # One frame for a whole chain of tail calls, as in the Rust runtime.
    while true:
      let callEnv = Env(parent: closure.env, names: closure.params, values: arguments, module: closure.module)
      let outcome = evalBody(closure.body, callEnv, rt)
      if outcome.kind == tkValue: return outcome.value
      let next = outcome.function
      case next.kind
      of vkClosure:
        expectArity("function", outcome.arguments.len, next.params.len)
        closure = next
        arguments = outcome.arguments
      of vkBuiltin: return applyBuiltin(next.builtin, outcome.arguments, rt)
      of vkHost: return applyHost(next.host, outcome.arguments)
      else: raise condition("type/not-callable", "value is not callable: " & $next)
  else: raise condition("type/not-callable", "value is not callable: " & $function)

# --------------------------------------------------------- transactions

type
  Outcome = object
    values: seq[Value]
    steps: int64
    failure: string ## a condition kind, "read", or empty on commit
    message: string

proc freshWorld() =
  globals = initTable[string, Value]()
  modules = initTable[string, ModuleData]()
  for builtin in Builtin: globals[$builtin] = Value(kind: vkBuiltin, builtin: builtin)

proc evaluate(source: string, fuel = defaultFuel): Outcome =
  ## One transaction: every form commits, or none does.
  var forms: seq[Expr]
  try:
    forms = readAll(source)
  except ReadFailure as error:
    return Outcome(failure: "read", message: "read error at byte " & $error.offset & ": " & error.msg)
  if forms.len == 0: return Outcome()
  let saved = globals
  let savedModules = modules
  var rt = Runtime(fuel: fuel, budget: fuel)
  let env = Env()
  try:
    for form in forms: result.values.add eval(form, env, rt)
    result.steps = rt.budget - rt.fuel
  except AgelCondition as error:
    globals = saved
    modules = savedModules
    result = Outcome(failure: error.kind, message: error.msg)
  except AgelRestart:
    globals = saved
    modules = savedModules
    result = Outcome(failure: "control/unhandled-restart")


# -------------------------------------------------------- host contract
#
# The same words, arities and answers as `crates/agel-host` (see
# docs/host-contract.md), so programs such as `ultimate/` run on both.

const outputLimit = 4 * 1024 * 1024

var hostNames: seq[string]
let hostStart = getMonoTime()

proc hostWord(name: string, fn: HostProc) =
  hostNames.add name
  hostProcs.add fn

proc installHost() =
  for index, name in hostNames: globals[name] = Value(kind: vkHost, host: index)

proc hostArity(word: string, args: seq[Value], expected: int) =
  if args.len != expected:
    raise condition("arity", word & " expects " & $expected & " arguments, got " & $args.len)

proc hostText(word: string, value: Value): string =
  if value.kind != vkStr: raise condition("type", word & " expects text, got " & $value)
  value.s

proc hostInt(word: string, value: Value): int64 =
  if value.kind != vkInt: raise condition("type", word & " expects an integer, got " & $value)
  value.i

proc hostList(word: string, value: Value): seq[Value] =
  case value.kind
  of vkNil: @[]
  of vkList: toSeq(value)
  else: raise condition("type", word & " expects a list, got " & $value)

proc hostMap(entries: openArray[(string, Value)]): Value =
  result = Value(kind: vkMap)
  for (key, value) in entries: result.entries.add (symValue(key), value)

proc listOrNil(items: seq[Value]): Value =
  if items.len == 0: nilValue else: listOf(items)

proc ioError(word: string, error: ref Exception): ref AgelCondition =
  condition("host/io", word & ": " & error.msg)

proc ensureParent(path: string) =
  let parent = path.parentDir
  if parent.len > 0: createDir(parent)

proc readCapped(path: string): string =
  result = readFile(path)
  if result.len > outputLimit:
    result.setLen(outputLimit)
    result.add "\n[output truncated]\n"
  if validateUtf8(result) != -1:
    var cleaned = newStringOfCap(result.len)
    for rune in result.runes: cleaned.add rune.toUTF8
    result = cleaned

{.emit: "extern char **environ;".}
var environ {.importc, nodecl.}: cstringArray

proc posix_spawn_file_actions_addchdir_np(actions: var Tposix_spawn_file_actions,
    path: cstring): cint {.importc, header: "<spawn.h>".}

proc spawnProcess(word: string, argv: seq[Value], cwd: Value, stdinPath, outPath, errPath: string,
                  ownGroup: bool, outFd: cint = -1, errFd: cint = -1, inFd: cint = -1): Pid =
  if argv.len == 0: raise condition("proc/argv", word & " needs a program")
  var strings: seq[string]
  for argument in argv: strings.add hostText(word, argument)
  let cargs = allocCStringArray(strings)
  defer: deallocCStringArray(cargs)
  var actions: Tposix_spawn_file_actions
  var attributes: Tposix_spawnattr
  discard posix_spawn_file_actions_init(actions)
  discard posix_spawnattr_init(attributes)
  defer:
    discard posix_spawn_file_actions_destroy(actions)
    discard posix_spawnattr_destroy(attributes)
  if stdinPath.len > 0:
    discard posix_spawn_file_actions_addopen(actions, 0, stdinPath.cstring, O_RDONLY, 0)
  if outPath.len > 0:
    discard posix_spawn_file_actions_addopen(actions, 1, outPath.cstring,
      O_WRONLY or O_CREAT or O_TRUNC, 0o600)
  if errPath.len > 0:
    discard posix_spawn_file_actions_addopen(actions, 2, errPath.cstring,
      O_WRONLY or O_CREAT or O_TRUNC, 0o600)
  if inFd >= 0: discard posix_spawn_file_actions_adddup2(actions, inFd, 0)
  if outFd >= 0: discard posix_spawn_file_actions_adddup2(actions, outFd, 1)
  if errFd >= 0: discard posix_spawn_file_actions_adddup2(actions, errFd, 2)
  if cwd.kind != vkNil:
    discard posix_spawn_file_actions_addchdir_np(actions, hostText(word, cwd).cstring)
  # The host ignores SIGPIPE (for proc/write); children get the default
  # back, as Rust's Command gives it.
  var defaults: Sigset
  discard sigemptyset(defaults)
  discard sigaddset(defaults, SIGPIPE)
  discard posix_spawnattr_setsigdefault(attributes, defaults)
  if ownGroup:
    discard posix_spawnattr_setflags(attributes, POSIX_SPAWN_SETPGROUP or POSIX_SPAWN_SETSIGDEF)
    discard posix_spawnattr_setpgroup(attributes, 0)
  else:
    discard posix_spawnattr_setflags(attributes, POSIX_SPAWN_SETSIGDEF)
  var pid: Pid
  let status = posix_spawnp(pid, cargs[0], actions, attributes, cargs, environ)
  if status != 0:
    raise condition("proc/spawn", word & ": " & $strerror(status))
  pid

proc exitCode(status: cint): Value =
  if WIFEXITED(status): int64Value(int64(WEXITSTATUS(status))) else: nilValue

var tempCounter = 0

proc tempPath(tag: string): string =
  inc tempCounter
  getTempDir() / ("agel-nim-" & $getCurrentProcessId() & "-" & $tempCounter & "-" & tag)

proc procRun(args: seq[Value]): Value =
  hostArity("proc/run", args, 4)
  let argv = hostList("proc/run", args[0])
  let inputPath = if args[2].kind == vkNil: "/dev/null" else: tempPath("in")
  if args[2].kind != vkNil: writeFile(inputPath, hostText("proc/run", args[2]))
  let timeout = if args[3].kind == vkNil: -1'i64 else: hostInt("proc/run", args[3])
  let outPath = tempPath("out")
  let errPath = tempPath("err")
  defer:
    if args[2].kind != vkNil: discard tryRemoveFile(inputPath)
    discard tryRemoveFile(outPath)
    discard tryRemoveFile(errPath)
  let pid = spawnProcess("proc/run", argv, args[1], inputPath, outPath, errPath, true)
  let begun = getMonoTime()
  var status: cint
  var timedOut = false
  while true:
    let waited = waitpid(pid, status, WNOHANG)
    if waited == pid: break
    if waited < 0: raise condition("host/io", "proc/run: waitpid failed")
    if timeout >= 0 and (getMonoTime() - begun).inMilliseconds >= timeout:
      timedOut = true
      discard kill(-pid, SIGKILL)
      discard kill(pid, SIGKILL)
      discard waitpid(pid, status, 0)
      break
    sleep(1)
  hostMap([("code", (if timedOut: nilValue else: exitCode(status))),
           ("out", strValue(readCapped(outPath))),
           ("err", strValue(readCapped(errPath))),
           ("timed-out", boolValue(timedOut))])

proc procExec(args: seq[Value]): Value =
  hostArity("proc/exec", args, 2)
  let pid = spawnProcess("proc/exec", hostList("proc/exec", args[0]), args[1], "", "", "", false)
  var status: cint
  discard waitpid(pid, status, 0)
  exitCode(status)

# ------------------------------------------------------------- events
#
# Sockets and background processes, all non-blocking, in one thread. A
# stream's bytes wait in `raw` until a read takes the complete UTF-8 prefix.
# `io/wait` polls the listed descriptors; while a listed process has not
# been reaped it polls in short slices, so an exit is noticed promptly.

type
  HandleKind = enum hkListener, hkConn, hkProc
  Stream = object
    fd: cint
    raw: string
    eof: bool
  Handle = ref object
    case kind: HandleKind
    of hkListener: listenFd: cint
    of hkConn: conn: Stream
    of hkProc:
      pid: Pid
      input: cint    # proc/open's stdin, -1 when closed or never open
      output, errors: Stream
      reaped: bool
      status: cint

var handles = initTable[int64, Handle]()
var lastHandle = 0'i64

const replacement = "\xEF\xBF\xBD"
const pumpLimit = 1 shl 20
const netWaitMs = 5000

proc register(handle: Handle): Value =
  inc lastHandle
  handles[lastHandle] = handle
  int64Value(lastHandle)

proc findHandle(word: string, value: Value, kinds: set[HandleKind]): Handle =
  let id = hostInt(word, value)
  result = handles.getOrDefault(id)
  if result.isNil or result.kind notin kinds:
    raise condition(word, word & ": no such handle " & $id)

proc prepareFd(fd: cint) =
  discard fcntl(fd, F_SETFD, FD_CLOEXEC)
  discard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) or O_NONBLOCK)

proc prepareSocket(fd: cint) =
  prepareFd(fd)
  when declared(SO_NOSIGPIPE):
    var one: cint = 1
    discard setsockopt(SocketHandle(fd), SOL_SOCKET, SO_NOSIGPIPE, addr one, SockLen(sizeof(one)))

proc remainingMs(deadline: MonoTime): int =
  int((deadline - getMonoTime()).inMilliseconds)

# The lead byte's sequence width and the allowed range of its second byte,
# as Rust's UTF-8 validation has them; width 0 is never valid.
proc utf8Lead(c: uint8): (int, uint8, uint8) =
  case c
  of 0xC2'u8..0xDF'u8: (2, 0x80'u8, 0xBF'u8)
  of 0xE0'u8: (3, 0xA0'u8, 0xBF'u8)
  of 0xE1'u8..0xEC'u8, 0xEE'u8, 0xEF'u8: (3, 0x80'u8, 0xBF'u8)
  of 0xED'u8: (3, 0x80'u8, 0x9F'u8)
  of 0xF0'u8: (4, 0x90'u8, 0xBF'u8)
  of 0xF1'u8..0xF3'u8: (4, 0x80'u8, 0xBF'u8)
  of 0xF4'u8: (4, 0x80'u8, 0x8F'u8)
  else: (0, 0'u8, 0'u8)

proc continues(raw: string, at, index: int, low, high: uint8): bool =
  let b = raw[at + index].uint8
  if index == 1: b >= low and b <= high else: b >= 0x80'u8 and b <= 0xBF'u8

# Where a trailing sequence that is valid so far but incomplete begins;
# raw.len when there is none.
proc cutPoint(raw: string): int =
  for k in countdown(raw.len - 1, max(0, raw.len - 3)):
    let c = raw[k].uint8
    if c >= 0x80'u8 and c <= 0xBF'u8: continue
    let (width, low, high) = utf8Lead(c)
    if width == 0 or raw.len - k >= width: return raw.len
    for index in 1 ..< raw.len - k:
      if not continues(raw, k, index, low, high): return raw.len
    return k
  raw.len

# Decodes as String::from_utf8_lossy: each maximal invalid subpart becomes
# one U+FFFD.
proc lossy(raw: string): string =
  result = newStringOfCap(raw.len)
  var i = 0
  while i < raw.len:
    let c = raw[i].uint8
    if c < 0x80'u8:
      result.add raw[i]
      inc i
      continue
    let (width, low, high) = utf8Lead(c)
    if width == 0:
      result.add replacement
      inc i
      continue
    var j = 1
    while j < width and i + j < raw.len and continues(raw, i, j, low, high): inc j
    if j == width: result.add raw[i ..< i + width]
    else: result.add replacement
    i += j

proc hasText(stream: Stream): bool =
  stream.raw.len > 0 and (stream.eof or cutPoint(stream.raw) > 0)

proc takeText(stream: var Stream): string =
  let cut = if stream.eof: stream.raw.len else: cutPoint(stream.raw)
  result = lossy(stream.raw[0 ..< cut])
  stream.raw = stream.raw[cut .. ^1]

proc pump(stream: var Stream, closeAtEnd: bool) =
  if stream.eof or stream.fd < 0: return
  var buffer: array[65536, char]
  var total = 0
  while total < pumpLimit:
    let n = read(stream.fd, addr buffer[0], buffer.len)
    if n > 0:
      let start = stream.raw.len
      stream.raw.setLen(start + n)
      copyMem(addr stream.raw[start], addr buffer[0], n)
      total += n
    elif n < 0 and errno == EINTR: continue
    elif n < 0 and (errno == EAGAIN or errno == EWOULDBLOCK): return
    else:
      stream.eof = true
      if closeAtEnd:
        discard close(stream.fd)
        stream.fd = -1
      return

proc reap(handle: Handle) =
  if handle.reaped: return
  var status: cint
  let waited = waitpid(handle.pid, status, WNOHANG)
  if waited == handle.pid:
    handle.reaped = true
    handle.status = status
  elif waited < 0 and errno == ECHILD:
    handle.reaped = true

proc pumpHandle(handle: Handle) =
  case handle.kind
  of hkListener: discard
  of hkConn: pump(handle.conn, false)
  of hkProc:
    pump(handle.output, true)
    pump(handle.errors, true)
    reap(handle)

proc procFinished(handle: Handle): bool =
  handle.reaped and handle.output.eof and handle.errors.eof

proc isReady(handle: Handle): bool =
  case handle.kind
  of hkListener:
    var fds = TPollfd(fd: handle.listenFd, events: POLLIN)
    poll(addr fds, 1, 0) > 0 and (fds.revents and POLLIN) != 0
  of hkConn: handle.conn.eof or hasText(handle.conn)
  of hkProc: hasText(handle.output) or hasText(handle.errors) or procFinished(handle)

proc killGroup(handle: Handle) =
  if not procFinished(handle): discard kill(-handle.pid, SIGKILL)

proc closeStream(stream: var Stream) =
  if stream.fd >= 0:
    discard close(stream.fd)
    stream.fd = -1

proc netListen(args: seq[Value]): Value =
  hostArity("net/listen", args, 1)
  let port = hostInt("net/listen", args[0])
  if port < 0 or port > 65535: raise condition("net/listen", "net/listen: bad port " & $port)
  let fd = cint(socket(AF_INET, SOCK_STREAM, 0))
  if fd < 0: raise condition("net/listen", "net/listen: " & $strerror(errno))
  var one: cint = 1
  discard setsockopt(SocketHandle(fd), SOL_SOCKET, SO_REUSEADDR, addr one, SockLen(sizeof(one)))
  var address: Sockaddr_in
  zeroMem(addr address, sizeof(address))
  address.sin_family = TSa_Family(AF_INET)
  address.sin_port = htons(uint16(port))
  address.sin_addr.s_addr = inet_addr("127.0.0.1")
  if bindSocket(SocketHandle(fd), cast[ptr SockAddr](addr address), SockLen(sizeof(address))) != 0:
    let error = errno
    discard close(fd)
    if error == EADDRINUSE: return nilValue
    raise condition("net/listen", "net/listen: " & $strerror(error))
  if listen(SocketHandle(fd), 128) != 0:
    let error = errno
    discard close(fd)
    raise condition("net/listen", "net/listen: " & $strerror(error))
  prepareFd(fd)
  register(Handle(kind: hkListener, listenFd: fd))

proc netPort(args: seq[Value]): Value =
  hostArity("net/port", args, 1)
  let handle = findHandle("net/port", args[0], {hkListener, hkConn})
  let fd = if handle.kind == hkListener: handle.listenFd else: handle.conn.fd
  var address: Sockaddr_in
  var length = SockLen(sizeof(address))
  if getsockname(SocketHandle(fd), cast[ptr SockAddr](addr address), addr length) != 0:
    raise condition("net/port", "net/port: " & $strerror(errno))
  int64Value(int64(ntohs(address.sin_port)))

proc netAccept(args: seq[Value]): Value =
  hostArity("net/accept", args, 1)
  let handle = findHandle("net/accept", args[0], {hkListener})
  while true:
    let fd = cint(accept(SocketHandle(handle.listenFd), nil, nil))
    if fd >= 0:
      prepareSocket(fd)
      return register(Handle(kind: hkConn, conn: Stream(fd: fd)))
    if errno == EINTR or errno == ECONNABORTED: continue
    if errno == EAGAIN or errno == EWOULDBLOCK: return nilValue
    raise condition("net/accept", "net/accept: " & $strerror(errno))

proc connectOne(info: ptr AddrInfo, deadline: MonoTime): cint =
  let fd = cint(socket(info.ai_family, info.ai_socktype, info.ai_protocol))
  if fd < 0: return -1
  prepareSocket(fd)
  if connect(SocketHandle(fd), info.ai_addr, info.ai_addrlen) == 0: return fd
  if errno == EINPROGRESS or errno == EINTR:
    var fds = TPollfd(fd: fd, events: POLLOUT)
    while true:
      let wait = remainingMs(deadline)
      if wait <= 0: break
      let polled = poll(addr fds, 1, cint(wait))
      if polled < 0 and errno == EINTR: continue
      if polled > 0:
        var error: cint
        var length = SockLen(sizeof(error))
        if getsockopt(SocketHandle(fd), SOL_SOCKET, SO_ERROR, addr error, addr length) == 0 and
           error == 0:
          return fd
      break
  discard close(fd)
  -1

proc netConnect(args: seq[Value]): Value =
  hostArity("net/connect", args, 2)
  let host = hostText("net/connect", args[0])
  let port = hostInt("net/connect", args[1])
  if port < 0 or port > 65535: raise condition("net/connect", "net/connect: bad port " & $port)
  var hints: AddrInfo
  zeroMem(addr hints, sizeof(hints))
  hints.ai_family = AF_UNSPEC
  hints.ai_socktype = SOCK_STREAM
  var found: ptr AddrInfo
  if getaddrinfo(host.cstring, cstring($port), addr hints, found) != 0: return nilValue
  defer: freeaddrinfo(found)
  let deadline = getMonoTime() + initDuration(milliseconds = netWaitMs)
  var info = found
  while info != nil:
    let fd = connectOne(info, deadline)
    if fd >= 0: return register(Handle(kind: hkConn, conn: Stream(fd: fd)))
    info = info.ai_next
  nilValue

proc netRecv(args: seq[Value]): Value =
  hostArity("net/recv", args, 1)
  let handle = findHandle("net/recv", args[0], {hkConn})
  pump(handle.conn, false)
  if handle.conn.eof and handle.conn.raw.len == 0: return nilValue
  strValue(takeText(handle.conn))

proc netSend(args: seq[Value]): Value =
  hostArity("net/send", args, 2)
  let handle = findHandle("net/send", args[0], {hkConn})
  let data = hostText("net/send", args[1])
  let deadline = getMonoTime() + initDuration(milliseconds = netWaitMs)
  var sent = 0
  while sent < data.len:
    let n = send(SocketHandle(handle.conn.fd), unsafeAddr data[sent], data.len - sent, MSG_NOSIGNAL)
    if n > 0:
      sent += n
    elif n < 0 and errno == EINTR: discard
    elif n < 0 and (errno == EAGAIN or errno == EWOULDBLOCK):
      let wait = remainingMs(deadline)
      if wait <= 0: return boolValue(false)
      var fds = TPollfd(fd: handle.conn.fd, events: POLLOUT)
      discard poll(addr fds, 1, cint(wait))
    else: return boolValue(false)
  boolValue(true)

proc netClose(args: seq[Value]): Value =
  hostArity("net/close", args, 1)
  if args[0].kind == vkInt and not handles.hasKey(args[0].i): return nilValue  # closing twice is harmless
  let handle = findHandle("net/close", args[0], {hkListener, hkConn})
  if handle.kind == hkListener: discard close(handle.listenFd)
  else: closeStream(handle.conn)
  handles.del(args[0].i)
  nilValue

proc makePipe(word: string): array[2, cint] =
  if pipe(result) != 0: raise condition(word, word & ": " & $strerror(errno))
  for fd in result: discard fcntl(fd, F_SETFD, FD_CLOEXEC)

proc procSpawn(args: seq[Value]): Value =
  hostArity("proc/spawn", args, 3)
  let argv = hostList("proc/spawn", args[0])
  # Stdin goes through a file, as for proc/run: the child reads it at its own
  # pace and a child that writes before it reads cannot deadlock us.
  let inputPath = if args[2].kind == vkNil: "/dev/null" else: tempPath("in")
  if args[2].kind != vkNil: writeFile(inputPath, hostText("proc/spawn", args[2]))
  defer:
    if args[2].kind != vkNil: discard tryRemoveFile(inputPath)
  let output = makePipe("proc/spawn")
  let errors = makePipe("proc/spawn")
  var pid: Pid
  try:
    pid = spawnProcess("proc/spawn", argv, args[1], inputPath, "", "", true, output[1], errors[1])
  finally:
    discard close(output[1])
    discard close(errors[1])
  prepareFd(output[0])
  prepareFd(errors[0])
  register(Handle(kind: hkProc, pid: pid, input: -1, output: Stream(fd: output[0]), errors: Stream(fd: errors[0])))

proc procOpen(args: seq[Value]): Value =
  hostArity("proc/open", args, 2)
  let argv = hostList("proc/open", args[0])
  let input = makePipe("proc/open")
  let output = makePipe("proc/open")
  let errors = makePipe("proc/open")
  var pid: Pid
  try:
    pid = spawnProcess("proc/open", argv, args[1], "", "", "", true, output[1], errors[1], input[0])
  except CatchableError:
    discard close(input[1])
    raise
  finally:
    discard close(input[0])
    discard close(output[1])
    discard close(errors[1])
  prepareFd(input[1])
  prepareFd(output[0])
  prepareFd(errors[0])
  discard signal(SIGPIPE, SIG_IGN)
  register(Handle(kind: hkProc, pid: pid, input: input[1], output: Stream(fd: output[0]), errors: Stream(fd: errors[0])))

proc closeInput(handle: Handle) =
  if handle.input >= 0:
    discard close(handle.input)
    handle.input = -1

# Writes it all, reading the process's output meanwhile, so a child that
# writes before it reads cannot deadlock us.
proc procWrite(args: seq[Value]): Value =
  hostArity("proc/write", args, 2)
  let handle = findHandle("proc/write", args[0], {hkProc})
  if args[1].kind == vkNil:
    let open = handle.input >= 0
    closeInput(handle)
    return boolValue(open)
  let data = hostText("proc/write", args[1])
  if handle.input < 0: return boolValue(false)
  var sent = 0
  while sent < data.len:
    let n = write(handle.input, unsafeAddr data[sent], data.len - sent)
    if n > 0:
      sent += n
    elif n < 0 and errno == EINTR: discard
    elif n < 0 and (errno == EAGAIN or errno == EWOULDBLOCK):
      pumpHandle(handle)
      if handle.reaped:
        closeInput(handle)
        return boolValue(false)
      var fds = TPollfd(fd: handle.input, events: POLLOUT)
      discard poll(addr fds, 1, 20)
    else:
      closeInput(handle)
      return boolValue(false)
  boolValue(true)

proc procRead(args: seq[Value]): Value =
  hostArity("proc/read", args, 1)
  let handle = findHandle("proc/read", args[0], {hkProc})
  pumpHandle(handle)
  hostMap([("out", strValue(takeText(handle.output))), ("err", strValue(takeText(handle.errors)))])

proc procStatus(args: seq[Value]): Value =
  hostArity("proc/status", args, 1)
  let handle = findHandle("proc/status", args[0], {hkProc})
  pumpHandle(handle)
  if not procFinished(handle): return nilValue
  if WIFEXITED(handle.status): int64Value(int64(WEXITSTATUS(handle.status))) else: int64Value(-1)

proc procKill(args: seq[Value]): Value =
  hostArity("proc/kill", args, 1)
  killGroup(findHandle("proc/kill", args[0], {hkProc}))
  nilValue

proc procClose(args: seq[Value]): Value =
  hostArity("proc/close", args, 1)
  if args[0].kind == vkInt and not handles.hasKey(args[0].i): return nilValue  # closing twice is harmless
  let handle = findHandle("proc/close", args[0], {hkProc})
  closeInput(handle)
  killGroup(handle)
  if not handle.reaped:
    var status: cint
    discard waitpid(handle.pid, status, 0)
    handle.reaped = true
  closeStream(handle.output)
  closeStream(handle.errors)
  handles.del(args[0].i)
  nilValue

proc ioWait(args: seq[Value]): Value =
  hostArity("io/wait", args, 2)
  let items = hostList("io/wait", args[0])
  var waiting: seq[Handle]
  for item in items: waiting.add findHandle("io/wait", item, {hkListener, hkConn, hkProc})
  let timeout = if args[1].kind == vkNil: -1'i64 else: hostInt("io/wait", args[1])
  let deadline = getMonoTime() + initDuration(milliseconds = max(timeout, 0))
  while true:
    var ready: seq[Value]
    for index, handle in waiting:
      pumpHandle(handle)
      if isReady(handle): ready.add items[index]
    if ready.len > 0: return listOf(ready)
    var wait = if timeout < 0: -1 else: remainingMs(deadline)
    if timeout >= 0 and wait <= 0: return nilValue
    var fds: seq[TPollfd]
    for handle in waiting:
      case handle.kind
      of hkListener: fds.add TPollfd(fd: handle.listenFd, events: POLLIN)
      of hkConn:
        if not handle.conn.eof: fds.add TPollfd(fd: handle.conn.fd, events: POLLIN)
      of hkProc:
        for fd in [handle.output.fd, handle.errors.fd]:
          if fd >= 0: fds.add TPollfd(fd: fd, events: POLLIN)
        if not handle.reaped: wait = if wait < 0: 20 else: min(wait, 20)
    discard poll(if fds.len > 0: addr fds[0] else: nil, Tnfds(fds.len), cint(wait))

proc datum(expression: Expr): Value =
  case expression.kind
  of ekNil: nilValue
  of ekBool: boolValue(expression.b)
  of ekInt: int64Value(expression.i)
  of ekStr: strValue(expression.s)
  of ekSym: symValue(expression.s)
  of ekList:
    var items: seq[Value]
    for item in expression.items: items.add datum(item)
    listOrNil(items)

proc agelEval(args: seq[Value]): Value


# Durable to the drive, as Rust's sync_data is: on macOS fsync leaves data in
# the drive's cache, and F_FULLFSYNC (51) flushes it.
proc durableSync(fd: FileHandle) =
  when defined(macosx):
    if fcntl(fd.cint, 51.cint) == -1: discard fsync(fd)
  else:
    discard fdatasync(fd)

proc defineHost() =
  hostWord("io/print", proc (args: seq[Value]): Value =
    hostArity("io/print", args, 1)
    stdout.write hostText("io/print", args[0])
    flushFile(stdout)
    nilValue)
  hostWord("io/eprint", proc (args: seq[Value]): Value =
    hostArity("io/eprint", args, 1)
    stderr.write hostText("io/eprint", args[0])
    flushFile(stderr)
    nilValue)
  hostWord("io/read-line", proc (args: seq[Value]): Value =
    hostArity("io/read-line", args, 0)
    var line: string
    if not readLine(stdin, line): return nilValue
    while line.len > 0 and line[^1] in {'\r', '\n'}: line.setLen(line.len - 1)
    strValue(line))
  hostWord("fs/read", proc (args: seq[Value]): Value =
    hostArity("fs/read", args, 1)
    let path = hostText("fs/read", args[0])
    if not fileExists(path) and not dirExists(path): return nilValue
    var contents: string
    try: contents = readFile(path)
    except IOError as error: raise ioError("fs/read", error)
    if validateUtf8(contents) != -1:
      raise condition("host/encoding", "fs/read: " & path & " is not UTF-8")
    strValue(contents))
  hostWord("fs/write", proc (args: seq[Value]): Value =
    hostArity("fs/write", args, 2)
    let path = hostText("fs/write", args[0])
    let temporary = path & ".agel-tmp"
    try:
      ensureParent(path)
      writeFile(temporary, hostText("fs/write", args[1]))
      moveFile(temporary, path)
    except OSError, IOError:
      raise ioError("fs/write", getCurrentException())
    nilValue)
  hostWord("fs/append-sync", proc (args: seq[Value]): Value =
    hostArity("fs/append-sync", args, 2)
    let path = hostText("fs/append-sync", args[0])
    try:
      ensureParent(path)
      var file = open(path, fmAppend)
      file.write hostText("fs/append-sync", args[1])
      flushFile(file)
      durableSync(getFileHandle(file))
      file.close()
    except OSError, IOError:
      raise ioError("fs/append-sync", getCurrentException())
    nilValue)
  hostWord("fs/list", proc (args: seq[Value]): Value =
    hostArity("fs/list", args, 1)
    let path = hostText("fs/list", args[0])
    if not dirExists(path): return nilValue
    var names: seq[string]
    for kind, entry in walkDir(path, relative = true):
      names.add(if kind in {pcDir, pcLinkToDir}: entry & "/" else: entry)
    names.sort(system.cmp[string])
    var items: seq[Value]
    for name in names: items.add strValue(name)
    listOrNil(items))
  hostWord("fs/exists?", proc (args: seq[Value]): Value =
    hostArity("fs/exists?", args, 1)
    let path = hostText("fs/exists?", args[0])
    boolValue(fileExists(path) or dirExists(path)))
  hostWord("fs/dir?", proc (args: seq[Value]): Value =
    hostArity("fs/dir?", args, 1)
    boolValue(dirExists(hostText("fs/dir?", args[0]))))
  hostWord("fs/mkdir", proc (args: seq[Value]): Value =
    hostArity("fs/mkdir", args, 1)
    try: createDir(hostText("fs/mkdir", args[0]))
    except OSError as error: raise ioError("fs/mkdir", error)
    nilValue)
  hostWord("fs/remove", proc (args: seq[Value]): Value =
    hostArity("fs/remove", args, 1)
    let path = hostText("fs/remove", args[0])
    try:
      if dirExists(path):
        removeDir(path)
        boolValue(true)
      elif fileExists(path) or symlinkExists(path):
        removeFile(path)
        boolValue(true)
      else: boolValue(false)
    except OSError as error: raise ioError("fs/remove", error))
  hostWord("fs/copy", proc (args: seq[Value]): Value =
    hostArity("fs/copy", args, 2)
    let source = hostText("fs/copy", args[0])
    let target = hostText("fs/copy", args[1])
    try:
      if dirExists(source): copyDir(source, target)
      else:
        ensureParent(target)
        copyFile(source, target)
    except OSError, IOError: raise ioError("fs/copy", getCurrentException())
    nilValue)
  hostWord("fs/size", proc (args: seq[Value]): Value =
    hostArity("fs/size", args, 1)
    let path = hostText("fs/size", args[0])
    if not fileExists(path) and not dirExists(path): return nilValue
    int64Value(getFileSize(path)))
  hostWord("proc/run", procRun)
  hostWord("proc/exec", procExec)
  hostWord("net/listen", netListen)
  hostWord("net/port", netPort)
  hostWord("net/accept", netAccept)
  hostWord("net/connect", netConnect)
  hostWord("net/recv", netRecv)
  hostWord("net/send", netSend)
  hostWord("net/close", netClose)
  hostWord("proc/spawn", procSpawn)
  hostWord("proc/open", procOpen)
  hostWord("proc/write", procWrite)
  hostWord("proc/read", procRead)
  hostWord("proc/status", procStatus)
  hostWord("proc/kill", procKill)
  hostWord("proc/close", procClose)
  hostWord("io/wait", ioWait)
  hostWord("clock/ms", proc (args: seq[Value]): Value =
    hostArity("clock/ms", args, 0)
    int64Value((getMonoTime() - hostStart).inMilliseconds))
  hostWord("clock/us", proc (args: seq[Value]): Value =
    hostArity("clock/us", args, 0)
    int64Value((getMonoTime() - hostStart).inMicroseconds))
  hostWord("clock/epoch-ms", proc (args: seq[Value]): Value =
    hostArity("clock/epoch-ms", args, 0)
    int64Value(int64(epochTime() * 1000)))
  hostWord("clock/sleep-ms", proc (args: seq[Value]): Value =
    hostArity("clock/sleep-ms", args, 1)
    sleep(int(max(0'i64, hostInt("clock/sleep-ms", args[0]))))
    nilValue)
  hostWord("env/get", proc (args: seq[Value]): Value =
    hostArity("env/get", args, 1)
    let name = hostText("env/get", args[0])
    if existsEnv(name): strValue(getEnv(name)) else: nilValue)
  hostWord("env/cwd", proc (args: seq[Value]): Value =
    hostArity("env/cwd", args, 0)
    strValue(getCurrentDir()))
  hostWord("text/find", proc (args: seq[Value]): Value =
    hostArity("text/find", args, 3)
    let haystack = hostText("text/find", args[0])
    let needle = hostText("text/find", args[1])
    let start = hostInt("text/find", args[2])
    if start < 0: raise condition("text/range", "text/find: negative start")
    if start > haystack.len: return nilValue
    let at = haystack.find(needle, int(start))
    if at < 0: nilValue else: int64Value(int64(at)))
  hostWord("text/split", proc (args: seq[Value]): Value =
    hostArity("text/split", args, 2)
    let source = hostText("text/split", args[0])
    let separator = hostText("text/split", args[1])
    if separator.len == 0: raise condition("text/range", "text/split: empty separator")
    var items: seq[Value]
    for part in source.split(separator): items.add strValue(part)
    listOrNil(items))
  hostWord("text/join", proc (args: seq[Value]): Value =
    hostArity("text/join", args, 2)
    let separator = hostText("text/join", args[1])
    var parts: seq[string]
    for part in hostList("text/join", args[0]): parts.add hostText("text/join", part)
    strValue(parts.join(separator)))
  hostWord("text/replace-all", proc (args: seq[Value]): Value =
    hostArity("text/replace-all", args, 3)
    let old = hostText("text/replace-all", args[1])
    if old.len == 0: raise condition("text/range", "text/replace-all: empty pattern")
    strValue(hostText("text/replace-all", args[0]).replace(old, hostText("text/replace-all", args[2]))))
  hostWord("text/trim", proc (args: seq[Value]): Value =
    hostArity("text/trim", args, 1)
    strValue(unicode.strip(hostText("text/trim", args[0]))))
  hostWord("int->text", proc (args: seq[Value]): Value =
    hostArity("int->text", args, 1)
    strValue($hostInt("int->text", args[0])))
  hostWord("text->int", proc (args: seq[Value]): Value =
    hostArity("text->int", args, 1)
    var value: int64
    if parseInt64(hostText("text->int", args[0]), value): int64Value(value) else: nilValue)
  hostWord("symbol->text", proc (args: seq[Value]): Value =
    hostArity("symbol->text", args, 1)
    if args[0].kind != vkSym:
      raise condition("type", "symbol->text expects a symbol, got " & $args[0])
    strValue(args[0].s))
  hostWord("agel/read", proc (args: seq[Value]): Value =
    hostArity("agel/read", args, 1)
    var forms: seq[Expr]
    try: forms = readAll(hostText("agel/read", args[0]))
    except ReadFailure as error:
      raise condition("read", "read error at byte " & $error.offset & ": " & error.msg)
    var items: seq[Value]
    for form in forms: items.add datum(form)
    listOrNil(items))
  hostWord("agel/print", proc (args: seq[Value]): Value =
    hostArity("agel/print", args, 1)
    strValue($args[0]))
  hostWord("agel/eval", agelEval)

proc agelEval(args: seq[Value]): Value =
  hostArity("agel/eval", args, 2)
  let source = hostText("agel/eval", args[0])
  let fuel = max(0'i64, hostInt("agel/eval", args[1]))
  let savedGlobals = globals
  let savedModulesOuter = modules
  let savedDepth = maxCallDepth
  freshWorld()
  installHost()
  maxCallDepth = 512
  let outcome = evaluate(source, fuel)
  globals = savedGlobals
  modules = savedModulesOuter
  maxCallDepth = savedDepth
  if outcome.failure.len == 0:
    hostMap([("ok", boolValue(true)), ("values", listOrNil(outcome.values)),
             ("steps", int64Value(outcome.steps))])
  else:
    hostMap([("ok", boolValue(false)), ("kind", strValue(outcome.failure)),
             ("message", strValue(outcome.message))])

type HostRun = object
  fuel: int64
  stats: bool
  files: seq[string]
  arguments: seq[string]
  status: int

proc runHost(run: var HostRun) =
  freshWorld()
  defineHost()
  installHost()
  maxCollection = high(int)
  maxSourceBytes = 64 shl 20
  maxParseDepth = 4096
  var steps = 0'i64
  for file in run.files:
    var source: string
    try: source = readFile(file)
    except IOError as error:
      stderr.writeLine "agel-host: " & file & ": " & error.msg
      run.status = 1
      return
    let outcome = evaluate(source, run.fuel)
    if outcome.failure.len > 0:
      stderr.writeLine "agel-host: " & file & ": " & outcome.failure & ": " & outcome.message
      run.status = 1
      return
    steps += outcome.steps
  if globals.hasKey("main"):
    var arguments: seq[Value]
    for argument in run.arguments: arguments.add strValue(argument)
    var rt = Runtime(fuel: run.fuel, budget: run.fuel)
    try:
      let answer = apply(globals["main"], @[listOrNil(arguments)], rt)
      # `(main ARGS)` as the Rust host evaluates it: the form, `main`, ARGS.
      steps += rt.budget - rt.fuel + 3
      if answer.kind == vkInt: run.status = int(answer.i)
    except AgelCondition as error:
      stderr.writeLine "agel-host: main: " & error.kind & ": " & error.msg
      run.status = 1
      return
  if run.stats:
    stderr.writeLine "agel-host: ms=" & $(getMonoTime() - hostStart).inMilliseconds &
      " steps=" & $steps

proc hostThread(argument: pointer): pointer {.noconv.} =
  setupForeignThreadGc()
  runHost(cast[ptr HostRun](argument)[])
  nil

proc startHost(args: seq[string]): int =
  var run = HostRun(fuel: 1'i64 shl 62)
  maxCallDepth = 20_000
  var index = 0
  while index < args.len:
    case args[index]
    of "--fuel":
      inc index
      run.fuel = parseBiggestInt(args[index])
    of "--depth":
      inc index
      maxCallDepth = parseInt(args[index])
    of "--stats": run.stats = true
    of "--":
      run.arguments = args[index + 1 .. ^1]
      break
    else: run.files.add args[index]
    inc index
  if run.files.len == 0:
    stderr.writeLine "usage: agel host [--fuel N] [--depth N] [--stats] FILE... [-- ARG...]"
    return 2
  var attributes {.noinit.}: Pthread_attr
  discard pthread_attr_init(addr attributes)
  discard pthread_attr_setstacksize(addr attributes, 1 shl 30)
  var thread: Pthread
  if existsEnv("AGEL_NIM_MAIN_THREAD") or
     pthread_create(addr thread, addr attributes, hostThread, addr run) != 0:
    runHost(run)
  else:
    discard pthread_join(thread, nil)
  run.status and 0xff

proc runCase(source: string): string =
  freshWorld()
  for index, chunk in pairs(source.split("\n;---\n")):
    result.add "--- " & $(index + 1) & "\n"
    let outcome = evaluate(chunk)
    if outcome.failure.len > 0:
      result.add "! " & outcome.failure & "\n"
    else:
      for value in outcome.values: result.add "= " & $value & "\n"
      result.add "steps " & $outcome.steps & "\n"

proc conform(directory: string): int =
  var cases: seq[string]
  for path in walkFiles(directory / "*.agel"): cases.add path
  cases.sort()
  var failed = 0
  for path in cases:
    let actual = runCase(readFile(path))
    let expected = readFile(path.changeFileExt("out"))
    if actual == expected:
      echo "ok    ", path.extractFilename
    else:
      inc failed
      echo "FAIL  ", path.extractFilename
      let a = actual.splitLines
      let e = expected.splitLines
      for index in 0 ..< max(a.len, e.len):
        let left = if index < e.len: e[index] else: ""
        let right = if index < a.len: a[index] else: ""
        if left != right:
          echo "      line ", index + 1, ": expected `", left, "`, got `", right, "`"
          break
  echo cases.len - failed, "/", cases.len, " cases match"
  if failed > 0: 1 else: 0

when isMainModule:
  let args = commandLineParams()
  if args.len == 2 and args[0] == "conform":
    quit conform(args[1])
  elif args.len == 2 and args[0] == "run":
    stdout.write runCase(readFile(args[1]))
  elif args.len >= 1 and args[0] == "host":
    quit startHost(args[1 .. ^1])
  else:
    echo "usage: agel conform DIRECTORY | agel run FILE | agel host FILE... [-- ARG...]"
    quit 2
