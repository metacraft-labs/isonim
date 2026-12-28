## Matching a value against a CSS value definition (CSS Values 4 §2,
## https://drafts.csswg.org/css-values-4/#value-defs).
##
## A definition such as `none | [ <length> || <color> ]#` is read once into a
## tree, on first use. Matching asks each node of the tree where a match that
## starts at a token can end, and keeps the answer, so a value is never tried
## twice against the same node at the same place: the work grows with the
## length of the value and not with the number of ways to read it.

import std/[algorithm, parseutils, sequtils, strutils, tables]
import isonim/css/values/definitions
import isonim/css/values/known_parts
import isonim/css/values/math
import isonim/css/values/prose
import isonim/css/values/tokenizer
import isonim/css/values/types

type
  NodeKind = enum
    nkWord        ## A keyword.
    nkCall        ## The name and the `(` of a function.
    nkMark        ## `,`, `/`, `)` and other characters that stand for themselves.
    nkBasic       ## `<name>` of a type that types.nim judges.
    nkType        ## `<name>` of a type with a definition.
    nkProperty    ## `<'name'>`
    nkSequence    ## Parts after one another.
    nkAll         ## `&&`: all parts, in any order.
    nkSome        ## `||`: one part or more, in any order.
    nkOne         ## `|`: exactly one part.
    nkRepeat      ## `*`, `+`, `?`, `{A,B}` and `#`.
    nkNotEmpty    ## `!`

  Ends = ref object
    ## Where a match can end; nil when there is none. A reference, because the
    ## JS backend copies a sequence each time it is handed on.
    places: seq[int]

  Node = ref object
    kind: NodeKind
    name: string
      ## Of a word, a call, a mark, a type or a property.
    reserved: seq[string]
      ## Of a custom name: what it may not be here.
    parts: seq[Node]
    least, most: int
    commas: bool
      ## Of a repetition: commas between the items.
    range: CssRange
    percentages: CssPercentages
      ## Of a number that stands beside a percentage: what that one means.
    target: Node
      ## Of a reference: what it stands for, once that was looked up.
    run: int
      ## The match that ``ends`` is of.
    ends: seq[Ends]
      ## By the token a match of this node starts at: where it can end.
    tried: seq[bool]

  Reader = object
    text, owner: string
    at: int
    inArguments: bool
      ## Between the parentheses of a function and in no bracket there.

  CssMatch* = object
    ok*: bool
    broken*: CssRule
      ## Of a value that fits the definition: the rule in prose it breaks.
    farthest*: int
      ## The first significant token no reading of the value got past. The
      ## number of tokens when the value ends too early.
    expected*: seq[string]
      ## What could have stood there, in the words of the definition.
    steps*: int
      ## How many times a node was tried at a place.

  Matcher = object
    text: string
    tokens: seq[CssToken]
    names: seq[string]
      ## Of each token its value in lower case.
    known: seq[CssKnownPart]
    run: int
    match: CssMatch
    missed: seq[Node]
      ## What did not match at the farthest place.

const
  many = high(int32).int
    ## The upper end of a repetition that has none.

func reservedNames(definition: string): seq[string] =
  ## Names a specification reserves in prose in a place that otherwise takes
  ## any `<custom-ident>`. One that ends in `*` is the start of names.
  case definition
  of "color-scheme": @["normal", "light", "dark", "only"]
    # CSS Color Adjust 1 §2.2
  of "flow-from", "flow-into": @["none", "auto"]  # CSS Regions 1
  of "view-transition-class": @["none"]       # CSS View Transitions 2 §10.3
  of "view-transition-name": @["none", "auto", "match-element", "-ua-*"]
    # CSS View Transitions 2; the last stands for every name that starts so.
  of "animateable-feature": @["will-change", "none", "all", "auto"]
    # CSS Will Change 1 §2.2
  of "container-name": @["none", "and", "or", "not"]
    # CSS Conditional 5, container-name
  of "counter-name": @["none"]                # CSS Lists 3 §4
  of "counter-style-name": @["none"]          # CSS Counter Styles 3 §3
  of "grid-line": @["span", "auto"]           # CSS Grid 2 §8.3
  of "keyframes-name": @["none"]              # CSS Animations 1 §3
  of "line-names": @["span", "auto"]          # CSS Grid 2 §7.2.1
  of "single-transition-property": @["none"]  # CSS Transitions 1 §2.1
  else: @[]

func isReserved(name, written: string; reserved: openArray[string]): bool =
  ## ``name`` is the lower case of ``written``: a keyword is excluded in any
  ## case, the start of a name as it is.
  for word in reserved:
    if name == word or word[^1] == '*' and written.startsWith(word[0 .. ^2]):
      return true

var
  # Definitions are read on first use. Each thread has its own.
  roots {.threadvar.}: Table[string, Node]
    ## By the name of the definition: `name` for a property, `<name>` for a
    ## type.
  sources {.threadvar.}: Table[string, string]
  runs {.threadvar.}: int

func skipSpace(r: var Reader) =
  while r.at < r.text.len and r.text[r.at] in Whitespace: inc r.at

func takes(r: var Reader; text: string): bool =
  r.skipSpace()
  if r.text.continuesWith(text, r.at):
    r.at += text.len
    return true

func bound(text: string): float =
  if text.endsWith("∞"): (if text.startsWith("-"): NegInf else: Inf)
  else:
    var value: float
    discard parseFloat(text, value)
    value

proc readReference(r: var Reader): Node =
  ## What follows a `<`.
  let last = r.text.find('>', r.at)
  doAssert last > 0, "`<` is not closed in " & r.owner
  var body = r.text[r.at ..< last]
  r.at = last + 1
  var node = Node(kind: nkType, range: anyRange)
  let bracket = body.find('[')
  if bracket >= 0:
    let bounds = body[bracket + 1 ..< body.find(']')].split(',')
    node.range = CssRange(lo: bound(bounds[0].strip()), hi: bound(bounds[1].strip()))
    body = body[0 ..< bracket].strip()
  if body.startsWith("'"):
    node.kind = nkProperty
    body = body[1 ..< body.high]
  elif body in cssPrimitiveTypes:
    node.kind = nkBasic
    if body == "custom-ident": node.reserved = reservedNames(r.owner)
  node.name = body
  node

proc readChoice(r: var Reader): Node

proc group(r: Reader; kind: NodeKind; parts: seq[Node]): Node =
  doAssert parts.len > 0, "an empty group in " & r.owner
  if parts.len == 1: parts[0]
  else: Node(kind: kind, parts: parts)

proc readArguments(r: var Reader; name: string): Node =
  ## A function, after its `(`. Its arguments are a group of their own, and
  ## its commas separate them before any combinator does:
  ## `anchor( <anchor-name>? && <anchor-side>, <length-percentage>? )`.
  var parts = @[Node(kind: nkCall, name: name)]
  let outer = r.inArguments
  r.inArguments = true
  while not r.takes(")"):
    doAssert r.at < r.text.len, name & "( is not closed in " & r.owner
    if r.takes(","): parts.add Node(kind: nkMark, name: ",")
    else: parts.add r.readChoice()
  r.inArguments = outer
  parts.add Node(kind: nkMark, name: ")")
  r.group(nkSequence, parts)

proc readPrimary(r: var Reader): Node =
  ## A component without its multipliers, or nil at the end of a group.
  r.skipSpace()
  if r.at >= r.text.len or r.text[r.at] in {']', ')', '|', '&'} or
      (r.inArguments and r.text[r.at] == ','):
    return nil
  case r.text[r.at]
  of '[':
    inc r.at
    let outer = r.inArguments
    r.inArguments = false
    result = r.readChoice()
    r.inArguments = outer
    doAssert r.takes("]"), "`[` is not closed in " & r.owner
  of '<':
    inc r.at
    result = r.readReference()
  of '\'':
    let last = r.text.find('\'', r.at + 1)
    result = Node(kind: nkMark, name: r.text[r.at + 1 ..< last].strip())
    r.at = last + 1
  of ',', '/', ':':
    result = Node(kind: nkMark, name: $r.text[r.at])
    inc r.at
  else:
    let first = r.at
    while r.at < r.text.len and r.text[r.at] in Letters + Digits + {'-', '_'}:
      inc r.at
    doAssert r.at > first, "cannot read " & r.owner & " at: " & r.text[first .. ^1]
    let name = asciiLower(r.text[first ..< r.at])
    if r.at < r.text.len and r.text[r.at] == '(':
      inc r.at
      result = r.readArguments(name)
    else:
      result = Node(kind: nkWord, name: name)

proc readCount(r: var Reader): tuple[least, most: int] =
  ## What follows a `{`.
  let last = r.text.find('}', r.at)
  let counts = r.text[r.at ..< last].split(',')
  r.at = last + 1
  result.least = parseInt(counts[0].strip())
  result.most =
    if counts.len == 1: result.least
    elif counts[1].strip().len == 0: many
    else: parseInt(counts[1].strip())

proc readComponent(r: var Reader): Node =
  result = r.readPrimary()
  if result.isNil: return
  while r.at < r.text.len:
    var node = Node(kind: nkRepeat, parts: @[result], most: many)
    case r.text[r.at]
    of '*': inc r.at
    of '+': (inc r.at; node.least = 1)
    of '?': (inc r.at; node.most = 1)
    of '{':
      inc r.at
      (node.least, node.most) = r.readCount()
    of '#':
      inc r.at
      node.commas = true
      node.least = 1
      if r.at < r.text.len and r.text[r.at] == '{':
        inc r.at
        (node.least, node.most) = r.readCount()
    of '!': (inc r.at; node.kind = nkNotEmpty)
    else: return
    result = node

proc readSequence(r: var Reader): Node =
  var parts: seq[Node]
  while (let part = r.readComponent(); not part.isNil): parts.add part
  r.group(nkSequence, parts)

proc readAll(r: var Reader): Node =
  var parts = @[r.readSequence()]
  while r.takes("&&"): parts.add r.readSequence()
  r.group(nkAll, parts)

proc readSome(r: var Reader): Node =
  var parts = @[r.readAll()]
  while r.takes("||"): parts.add r.readAll()
  r.group(nkSome, parts)

proc readChoice(r: var Reader): Node =
  var parts = @[r.readSome()]
  while true:
    r.skipSpace()
    if r.text.continuesWith("||", r.at) or not r.takes("|"): break
    parts.add r.readSome()
  # `<number> | <percentage>`: the percentages of a math function are values
  # here also when the function as a whole is a number.
  var percentages = cpNone
  for part in parts:
    if part.kind == nkBasic and percentages == cpNone:
      percentages = percentagesOf(part.name)
  for part in parts: part.percentages = percentages
  r.group(nkOne, parts)

proc root(name: string): Node =
  ## The tree of a definition, or nil when there is none.
  if sources.len == 0:
    for (property, syntax) in cssPropertyDefinitions: sources[property] = syntax
    for (kind, syntax) in cssTypeDefinitions: sources["<" & kind & ">"] = syntax
  if name in roots: return roots[name]
  if name notin sources:
    # One type with its range, as a definition writes it.
    if not name.startsWith("<"): return nil
    sources[name] = name
  var r = Reader(text: sources[name], owner: name.strip(chars = {'<', '>'}))
  result = r.readChoice()
  r.skipSpace()
  doAssert r.at == r.text.len, "cannot read " & name & " at: " & r.text[r.at .. ^1]
  roots[name] = result

func isBoundaryBefore(m: Matcher; at: int): bool =
  at == 0 or m.tokens[at - 1].kind in {ctkComma, ctkFunction, ctkOpenParen}

func isEnd(m: Matcher; at: int): bool =
  at >= m.tokens.len or m.tokens[at].kind == ctkCloseParen

func miss(m: var Matcher; node: Node; at: int) =
  ## Notes what could have stood at the farthest place reached.
  if at < m.match.farthest: return
  if at > m.match.farthest:
    m.match.farthest = at
    m.missed.setLen 0
  m.missed.add node

func written(bound: float): string =
  if bound == Inf: "∞" elif bound == NegInf: "-∞" else: $bound.int

func written(node: Node): string =
  case node.kind
  of nkBasic:
    "<" & node.name & (if node.range == anyRange: ""
      else: " [" & node.range.lo.written & "," & node.range.hi.written & "]") & ">"
  of nkCall: node.name & "()"
  else: node.name

func isMark(token: CssToken; name: string): bool =
  case token.kind
  of ctkComma: name == ","
  of ctkColon: name == ":"
  of ctkOpenParen: name == "("
  of ctkCloseParen: name == ")"
  of ctkOpenSquare: name == "["
  of ctkCloseSquare: name == "]"
  of ctkSemicolon: name == ";"
  of ctkDelim: name == token.value
  else: false

func add(ends: var Ends; place: int) =
  ## Adds a place that is not there yet.
  if ends.isNil: ends = Ends(places: @[place])
  elif place notin ends.places: ends.places.add place

iterator items(ends: Ends): int =
  if not ends.isNil:
    for place in ends.places: yield place

proc endsOf(m: var Matcher; node: Node; at: int): Ends

proc terminalEnds(m: var Matcher; node: Node; at: int): Ends =
  if node.kind == nkMark and node.name == ",":
    # A comma of the definition is left out where what it separates is (§2.1).
    if m.isBoundaryBefore(at) or m.isEnd(at): result.add at
    elif m.tokens[at].kind == ctkComma and not m.isEnd(at + 1) and
        m.tokens[at + 1].kind != ctkComma:
      result.add at + 1
  elif at < m.tokens.len:
    template token: CssToken = m.tokens[at]
      # In place: the JS backend would copy the token and its strings.
    case node.kind
    of nkWord:
      # `0deg`, `100` and the like are keywords too where a definition lists
      # them.
      if (token.kind == ctkIdent and m.names[at] == node.name) or
          (token.kind in {ctkNumber, ctkDimension} and
          token.number & asciiLower(token.unit) == node.name):
        result.add at + 1
    of nkCall:
      if token.kind == ctkFunction and m.names[at] == node.name:
        result.add at + 1
    of nkMark:
      if token.isMark(node.name): result.add at + 1
    else:
      if node.reserved.len == 0 or not m.names[at].isReserved(token.value, node.reserved):
        for place in matchCssType(node.name, m.text, m.tokens, at, node.range,
            node.percentages, m.known): result.add place
  if result.isNil: m.miss(node, at)

proc unorderedEnds(m: var Matcher; node: Node; at: int): Ends =
  ## `&&` and `||`: each part at most once. A state is the parts used so far
  ## and the place reached.
  let full = (1 shl node.parts.len) - 1
  var states = @[(0, at)]
  var k = 0
  while k < states.len:
    let (used, place) = states[k]
    inc k
    if (if node.kind == nkAll: used == full else: used != 0): result.add place
    for i, part in node.parts:
      if (used and (1 shl i)) != 0: continue
      for after in m.endsOf(part, place):
        let state = (used or (1 shl i), after)
        if state notin states: states.add state

proc repeatedEnds(m: var Matcher; node: Node; at: int): Ends =
  # Beyond ``least`` the count matters only while there is an upper end.
  let cap = if node.most == many: node.least else: node.most
  var states = @[(0, at)]
  var k = 0
  while k < states.len:
    let (count, place) = states[k]
    inc k
    if count >= node.least: result.add place
    if count == node.most: continue
    var next = place
    if node.commas and place > at:
      if place >= m.tokens.len or m.tokens[place].kind != ctkComma:
        m.miss(Node(kind: nkMark, name: ","), place)
        continue
      inc next
    for after in m.endsOf(node.parts[0], next):
      if after == next and count >= node.least: continue
      let state = (min(count + 1, cap), after)
      if state notin states: states.add state

proc resolved(node: Node): Node =
  ## What a reference stands for. `<'name'>` is one item of a property that is
  ## a list (§2.1).
  result = root(if node.kind == nkType: "<" & node.name & ">" else: node.name)
  doAssert not result.isNil, node.name & " has no definition"
  if node.kind == nkProperty and result.kind == nkRepeat and result.commas:
    result = result.parts[0]

proc nodeEnds(m: var Matcher; node: Node; at: int): Ends =
  case node.kind
  of nkWord, nkCall, nkMark, nkBasic: m.terminalEnds(node, at)
  of nkType, nkProperty:
    if node.target.isNil: node.target = node.resolved
    m.endsOf(node.target, at)
  of nkSequence:
    var places = m.endsOf(node.parts[0], at)
    for k in 1 ..< node.parts.len:
      var next: Ends
      for place in places:
        for after in m.endsOf(node.parts[k], place): next.add after
      places = next
    places
  of nkOne:
    var places: Ends
    for part in node.parts:
      for after in m.endsOf(part, at): places.add after
    places
  of nkAll, nkSome: m.unorderedEnds(node, at)
  of nkRepeat: m.repeatedEnds(node, at)
  of nkNotEmpty:
    var places: Ends
    for after in m.endsOf(node.parts[0], at):
      if after > at: places.add after
    places

proc endsOf(m: var Matcher; node: Node; at: int): Ends =
  if node.kind in {nkWord, nkCall, nkMark}:
    # One comparison costs less than keeping its answer.
    inc m.match.steps
    return m.terminalEnds(node, at)
  if node.run != m.run:
    node.run = m.run
    node.ends = newSeq[Ends](m.tokens.len + 1)
    node.tried = newSeq[bool](m.tokens.len + 1)
  if not node.tried[at]:
    # Set first: a definition that names itself before it takes a token
    # matches nothing that way.
    node.tried[at] = true
    inc m.match.steps
    node.ends[at] = m.nodeEnds(node, at)
  node.ends[at]

func withoutSpace*(tokens: openArray[CssToken]): seq[CssToken] =
  ## The tokens a definition is matched against.
  for token in tokens:
    if token.kind notin {ctkWhitespace, ctkComment}: result.add token

proc hasCssDefinition*(property: string): bool =
  not root(property).isNil

proc readCssDefinitions*(): int =
  ## Reads every definition at once and returns how many there are. One that
  ## cannot be read, or that names a type nothing defines, is an assertion
  ## failure. Matching reads what it needs by itself; this is for a test.
  proc visit(node: Node) =
    if node.kind in {nkType, nkProperty}: discard node.resolved
    for part in node.parts: visit(part)
  for (property, _) in cssPropertyDefinitions: visit(root(property))
  for (kind, _) in cssTypeDefinitions: visit(root("<" & kind & ">"))
  roots.len

proc mentions(node: Node; kind: string): bool =
  ## Whether the definition of a property, or of one it refers to, names this
  ## type.
  case node.kind
  of nkType: node.name == kind
  of nkProperty: node.resolved.mentions(kind)
  else: node.parts.anyIt(it.mentions(kind))

proc addAnchors(m: var Matcher; definition: Node) =
  ## `anchor()` and `anchor-size()` are lengths, also in a calculation, where
  ## the property takes them (CSS Anchor Positioning 1 §3.2 and §5.1).
  # From the last one: the fallback of one may hold another, of either kind.
  for at in countdown(m.tokens.high, 0):
    if m.tokens[at].kind != ctkFunction or
        m.names[at] notin ["anchor", "anchor-size"]: continue
    let kind = m.names[at] & "()"
    if definition.mentions(kind) and not m.endsOf(root("<" & kind & ">"), at).isNil:
      m.known.add CssKnownPart(first: m.tokens[at].first,
        after: m.tokens[afterBlock(m.tokens, at) - 1].after, isLength: true)
  # What was tried so far says nothing of the value as a whole.
  m.match = CssMatch(steps: m.match.steps)
  m.missed.setLen 0
  inc runs
  m.run = runs

proc matchCssProperty*(property, text: string; tokens: seq[CssToken]): CssMatch

proc keepsSizeKeywords(m: Matcher; property: string): bool =
  ## CSS Sizing 4, calc-size(): a keyword it starts from is one the property
  ## takes by itself. Every property that takes `calc-size()` takes
  ## `fit-content()` and `stretch()`.
  for at, token in m.tokens:
    if token.kind != ctkFunction or m.names[at] != "calc-size": continue
    let basis = m.tokens[at + 1]
    if basis.kind == ctkIdent and m.names[at + 1] != "any" and
        not matchCssProperty(property, basis.value, @[basis]).ok: return false
  true

proc cssTypeStarts*(kind: string): seq[string] =
  ## What a value of a defined type can start with, written as in
  ## `CssMatch.expected`.
  let definition = root("<" & kind & ">")
  doAssert not definition.isNil, kind & " has no definition"
  inc runs
  var m = Matcher(run: runs)
  discard m.endsOf(definition, 0)
  for node in m.missed: result.add node.written
  result = result.deduplicate()

proc matchCssProperty*(property, text: string; tokens: seq[CssToken]): CssMatch =
  ## Whether ``text`` matches the definition of ``property``, which must have
  ## one. ``tokens`` are its tokens without whitespace and comments and must
  ## be a declaration value. CSS-wide keywords and substitution functions are
  ## not looked at.
  let definition = root(property)
  doAssert not definition.isNil, property & " has no definition"
  inc runs
  var m = Matcher(text: text, tokens: tokens, run: runs)
  for token in tokens: m.names.add asciiLower(token.value)
  m.known = knownParts(tokens, m.names)
  if tokens.anyIt(it.kind == ctkFunction): m.addAnchors(definition)
  var farthest = -1
  var whole = false
  for place in m.endsOf(definition, 0):
    farthest = max(farthest, place)
    if place == tokens.len: whole = true
  if tokens.len > 0 and whole:
    m.match.broken = brokenRule(property, text, tokens, m.known)
    if m.match.broken == crlNone and not m.keepsSizeKeywords(property):
      m.match.broken = crlSizeKeyword
    m.match.ok = m.match.broken == crlNone
  if farthest > m.match.farthest:
    # A whole value ends before the text does, and nothing may follow it.
    m.match.farthest = farthest
    m.missed.setLen 0
  if not m.match.ok:
    for node in m.missed: m.match.expected.add node.written
    m.match.expected.sort()
    m.match.expected = m.match.expected.deduplicate(isSorted = true)
  m.match
