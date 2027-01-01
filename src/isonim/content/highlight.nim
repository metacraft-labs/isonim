## isonim/content/highlight -- build-time code highlighting through a
## language registry.
##
## A pure, filesystem-free tokenizer (`tokenize`) that turns a fenced
## code block's raw text into a flat sequence of typed `Token`s
## (keyword/string/comment/number/plain). A renderer wraps each non-plain
## token in an element carrying a class for its kind (isonim-docs uses
## `<span class="tok-*">`) and leaves plain runs as bare text, so the
## colours come from the theme's stylesheet: no inline colours and no
## client JS. An unrecognized `lang` degrades to a single `tkPlain`
## token (never crashes, never loses text).
##
## Languages live in a `LanguageRegistry`: a name, its aliases, and a
## `LangSpec` (keywords, comment and string delimiters). `builtinLanguages`
## is the registry every `tokenize(lang, code)` call uses. A consumer that
## needs more languages builds its own registry
## from it with `registerLanguage` and calls `tokenize(registry, ...)`;
## there is no mutable global table.
##
## This is a lossless lexical classifier, not a compiler or syntax validator.

import std/[strutils, sets, tables, algorithm]

type
  TokenKind* = enum
    tkPlain
    tkKeyword
    tkString
    tkComment
    tkNumber
    tkAdded
    tkRemoved
    tkMeta

  LexicalMode* = enum
    ## The default preserves custom LangSpec and original-language behavior.
    lmSimple, lmC, lmCpp, lmRust, lmPython, lmNix, lmToml, lmYaml,
    lmGo, lmDiff, lmConsole, lmLean, lmSolidity

  Token* = object
    kind*: TokenKind
    text*: string

  LangSpec* = object
    ## How one language is scanned.
    keywords*: HashSet[string]
    lineComment*: seq[string] ## e.g. `@["#"]`, empty when the language has none (JSON)
    blockCommentOpen*: string ## empty when the language has no block comments
    blockCommentClose*: string
    stringDelims*: set[char]
    mode*: LexicalMode
    nestedComments*: bool

  LanguageRegistry* = object
    ## Language specs by canonical (lowercase) name, plus aliases that map
    ## another fence name onto a canonical one. Lookups ignore ASCII case.
    specs: Table[string, LangSpec]
    aliases: Table[string, string]

const
  nimKeywords = toHashSet([
    "addr", "and", "as", "asm", "bind", "block", "break", "case", "cast",
    "concept", "const", "continue", "converter", "defer", "discard",
    "distinct", "div", "do", "elif", "else", "end", "enum", "except",
    "export", "finally", "for", "from", "func", "if", "import", "in",
    "include", "interface", "is", "isnot", "iterator", "let", "macro",
    "method", "mixin", "mod", "nil", "not", "notin", "object", "of", "or",
    "out", "proc", "ptr", "raise", "ref", "return", "shl", "shr", "static",
    "template", "try", "tuple", "type", "using", "var", "when", "while",
    "xor", "yield", "true", "false"])

  bashKeywords = toHashSet([
    "if", "then", "elif", "else", "fi", "for", "in", "do", "done",
    "while", "until", "case", "esac", "function", "select", "time",
    "coproc", "return", "break", "continue", "local", "export",
    "readonly", "declare", "unset", "shift", "exit", "eval", "exec",
    "source", "trap", "wait", "true", "false", "let"])

  jsonKeywords = toHashSet(["true", "false", "null"])

  typescriptKeywords = toHashSet([
    "abstract", "any", "as", "asserts", "async", "await", "boolean",
    "break", "case", "catch", "class", "const", "continue", "debugger",
    "declare", "default", "delete", "do", "else", "enum", "export",
    "extends", "false", "finally", "for", "from", "function", "get", "if",
    "implements", "import", "in", "infer", "instanceof", "interface",
    "is", "keyof", "let", "module", "namespace", "never", "new", "null",
    "number", "object", "of", "package", "private", "protected", "public",
    "readonly", "return", "set", "static", "string", "super", "switch",
    "symbol", "this", "throw", "true", "try", "type", "typeof",
    "undefined", "unique", "unknown", "var", "void", "while", "with",
    "yield"])

  nimSpec = LangSpec(keywords: nimKeywords, lineComment: @["#"],
    blockCommentOpen: "", blockCommentClose: "", stringDelims: {'"'})
  bashSpec = LangSpec(keywords: bashKeywords, lineComment: @["#"],
    blockCommentOpen: "", blockCommentClose: "", stringDelims: {'"', '\''})
  jsonSpec = LangSpec(keywords: jsonKeywords, lineComment: @[],
    blockCommentOpen: "", blockCommentClose: "", stringDelims: {'"'})
  typescriptSpec = LangSpec(keywords: typescriptKeywords, lineComment: @["//"],
    blockCommentOpen: "/*", blockCommentClose: "*/", stringDelims: {'"', '\'', '`'})

proc languageSpec(words: string; mode: LexicalMode; line: seq[string];
                  opening = ""; closing = ""; nested = false): LangSpec =
  LangSpec(keywords: words.splitWhitespace.toHashSet, mode: mode,
    lineComment: line, blockCommentOpen: opening, blockCommentClose: closing,
    nestedComments: nested, stringDelims: {'"', '\''})

const
  cWords = "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while _Alignas _Alignof _Atomic _Bool _Complex _Generic _Imaginary _Noreturn _Static_assert _Thread_local"
  cppWords = cWords & " alignas alignof and and_eq asm bitand bitor bool catch char8_t char16_t char32_t class compl concept consteval constexpr constinit const_cast co_await co_return co_yield decltype delete dynamic_cast explicit export false friend mutable namespace new noexcept not not_eq nullptr operator or or_eq private protected public reinterpret_cast requires static_assert static_cast template this thread_local throw true try typeid typename using virtual wchar_t xor xor_eq"
  rustWords = "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while abstract become box do final macro override priv typeof unsized virtual yield try"
  pythonWords = "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield"
  nixWords = "assert else if in inherit let or rec then with true false null"
  goWords = "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var true false nil iota"
  leanWords = "abbrev axiom by case cases class constructor def deriving do else end exact example exists export false for from fun have if import in inductive instance intro let match namespace noncomputable opaque open partial private protected return rfl section simp sorry structure theorem then true universe variable where with"
  solidityWords = "abstract address anonymous as assembly bool break bytes calldata catch constant constructor continue contract delete do else emit enum error event external fallback false fixed for function if immutable import indexed interface internal is library mapping memory modifier new override payable pragma private public pure receive return returns revert storage string struct super this true try type ufixed unchecked using var view virtual while"

proc soliditySpec(): LangSpec =
  result = languageSpec(solidityWords, lmSolidity, @["//"], "/*", "*/")
  result.keywords.incl "int"
  result.keywords.incl "uint"
  for width in countup(8, 256, 8):
    result.keywords.incl "int" & $width
    result.keywords.incl "uint" & $width
  for width in 1 .. 32: result.keywords.incl "bytes" & $width

proc registerLanguage*(reg: var LanguageRegistry; name: string; spec: LangSpec;
                       aliases: openArray[string] = []) =
  ## Adds (or replaces) the language `name`, reachable also through each
  ## of `aliases`. Names and aliases are matched case-insensitively.
  let canonical = name.toLowerAscii
  reg.specs[canonical] = spec
  for a in aliases:
    reg.aliases[a.toLowerAscii] = canonical

proc builtinLanguages*(): LanguageRegistry =
  ## The registry `tokenize(lang, code)` uses, retaining the original aliases
  ## (`ts`/`tsx`/`js`/`jsx`/`javascript` share TypeScript's superset
  ## grammar closely enough for span classification; `sh`/`shell` are
  ## Bash by another fence name).
  result.registerLanguage("nim", nimSpec)
  result.registerLanguage("bash", bashSpec, ["sh", "shell"])
  result.registerLanguage("json", jsonSpec)
  result.registerLanguage("typescript", typescriptSpec,
                          ["ts", "tsx", "js", "jsx", "javascript"])
  result.registerLanguage("c", languageSpec(cWords, lmC, @["//"], "/*", "*/"), ["h"])
  result.registerLanguage("cpp", languageSpec(cppWords, lmCpp, @["//"], "/*", "*/"),
                          ["c++", "cxx", "hpp"])
  result.registerLanguage("rust", languageSpec(rustWords, lmRust, @["//"], "/*", "*/", true), ["rs"])
  result.registerLanguage("python", languageSpec(pythonWords, lmPython, @["#"]), ["py"])
  result.registerLanguage("nix", languageSpec(nixWords, lmNix, @["#"], "/*", "*/"))
  result.registerLanguage("toml", languageSpec("true false inf nan", lmToml, @["#"]))
  result.registerLanguage("yaml", languageSpec("true false null True False Null TRUE FALSE NULL", lmYaml, @["#"]), ["yml"])
  result.registerLanguage("go", languageSpec(goWords, lmGo, @["//"], "/*", "*/"), ["golang"])
  result.registerLanguage("diff", LangSpec(mode: lmDiff), ["patch"])
  result.registerLanguage("console", LangSpec(mode: lmConsole), ["shell-session", "shellsession"])
  result.registerLanguage("lean", languageSpec(leanWords, lmLean, @["--"], "/-", "-/", true), ["lean4"])
  result.registerLanguage("solidity", soliditySpec(), ["sol"])

proc tokenClass*(kind: TokenKind): string =
  ## Stable CSS class contract shared by HTML and tree renderers.
  case kind
  of tkPlain: ""
  of tkKeyword: "tok-keyword"
  of tkString: "tok-string"
  of tkComment: "tok-comment"
  of tkNumber: "tok-number"
  of tkAdded: "tok-added"
  of tkRemoved: "tok-removed"
  of tkMeta: "tok-meta"

proc findLangSpec*(reg: LanguageRegistry; lang: string): (bool, LangSpec) =
  ## The spec for `lang` (a name or an alias, any ASCII case), as
  ## `(true, spec)`; `(false, default)` when the registry does not know it.
  let lower = lang.toLowerAscii
  let canonical = reg.aliases.getOrDefault(lower, lower)
  if canonical in reg.specs: (true, reg.specs[canonical])
  else: (false, LangSpec())

proc languages*(reg: LanguageRegistry): seq[string] =
  ## The canonical names the registry knows, sorted.
  for name in reg.specs.keys: result.add name
  result.sort()

proc matchesAt(s: string; i: int; needle: string): bool =
  needle.len > 0 and i + needle.len <= s.len and s[i ..< i + needle.len] == needle

proc scanNumberEnd(code: string; start: int): int =
  ## Returns the end index (exclusive) of the number literal beginning at
  ## `start` -- caller already knows `code[start]` is an ASCII digit.
  var j = start
  if code[j] == '0' and j + 1 < code.len and code[j + 1] in {'x', 'X'}:
    j += 2
    while j < code.len and code[j].isAlphaNumeric: inc j
    return j
  while j < code.len and code[j].isDigit: inc j
  if j < code.len and code[j] == '.' and j + 1 < code.len and code[j + 1].isDigit:
    inc j
    while j < code.len and code[j].isDigit: inc j
  if j < code.len and code[j] in {'e', 'E'}:
    var k = j + 1
    if k < code.len and code[k] in {'+', '-'}: inc k
    if k < code.len and code[k].isDigit:
      j = k
      while j < code.len and code[j].isDigit: inc j
  j

proc identifierChar(c: char): bool =
  c.isAlphaNumeric or c == '_' or ord(c) >= 128

proc quotedEnd(code: string; start: int; delimiter: string;
               escapes = true; doubled = false; closingQuotes = 0): int =
  var j = start + delimiter.len
  while j < code.len:
    if escapes and code[j] == '\\' and j + 1 < code.len:
      j += 2
    elif matchesAt(code, j, delimiter):
      j += delimiter.len
      # TOML permits one/two content quotes immediately before the closing
      # triple, so consume the complete four/five-quote run as one literal.
      # https://toml.io/en/v1.0.0#string
      var extra = 0
      while extra < closingQuotes and j < code.len and code[j] == delimiter[0]:
        inc j
        inc extra
      if doubled and matchesAt(code, j, delimiter): j += delimiter.len
      else: return j
    else: inc j
  code.len

proc commentEnd(code: string; start: int; mode: LexicalMode): int =
  result = start
  # Python and YAML define physical newlines as LF, CRLF or CR. Others keep
  # their own language's LF rule, including the original/custom lmSimple API.
  # https://docs.python.org/3.12/reference/lexical_analysis.html#physical-lines
  # https://yaml.org/spec/1.2.2/#66-comments
  while result < code.len and code[result] != '\n' and
      not (mode in {lmPython, lmYaml} and code[result] == '\r'):
    inc result

proc pythonQuote(code: string; start: int): tuple[pos: int, formatted, raw: bool] =
  ## A quote with an optional Python string prefix, never an identifier tail.
  var q = start
  while q < min(code.len, start + 2) and code[q] in {'r', 'R', 'b', 'B', 'u', 'U', 'f', 'F'}: inc q
  let prefix = code[start ..< q].toLowerAscii
  if q < code.len and code[q] in {'\'', '"'} and
      prefix in ["", "r", "u", "b", "f", "br", "rb", "fr", "rf"]:
    (q, 'f' in prefix, 'r' in prefix)
  else: (-1, false, false)

type
  LiteralFrameKind = enum lfText, lfExpression, lfFormat
  LiteralFrame = object
    kind: LiteralFrameKind
    delimiter: string
    formatted, raw, replacement: bool
    closer: char

proc interpolatedEnd(code: string; start: int; delimiter: string;
                     mode: LexicalMode; formatted = true; raw = false): int =
  ## Find the end without classifying or evaluating interpolation expressions.
  ## Frames follow the literal / expression / format-spec grammar, not a quote
  ## heuristic. An explicit stack handles arbitrary nesting and truncated input
  ## without recursive calls or a language parser dependency.
  ## https://nix.dev/manual/nix/2.28/language/string-interpolation.html
  ## https://nix.dev/manual/nix/2.28/language/string-literals.html
  ## https://docs.python.org/3.12/reference/lexical_analysis.html#f-strings
  var stack = @[LiteralFrame(kind: lfText, delimiter: delimiter,
    formatted: formatted, raw: raw)]
  var j = start + delimiter.len
  while j < code.len and stack.len > 0:
    let frame = stack[^1]
    case frame.kind
    of lfText:
      if mode == lmNix and frame.delimiter == "''" and matchesAt(code, j, "''") and
          j + 2 < code.len and code[j + 2] in {'\'', '$', '\\'}:
        # Nix indented escapes: ''' / ''$ / ''\ plus one character.
        j += 3
        if code[j - 1] == '\\' and j < code.len: inc j
      elif (mode == lmPython or frame.delimiter == "\"") and code[j] == '\\' and j + 1 < code.len:
        if mode == lmPython and frame.formatted and code[j + 1] in {'{', '}'}:
          # Backslash doesn't escape f-string braces, even with an r prefix.
          inc j
        elif mode == lmPython and frame.formatted and not frame.raw and matchesAt(code, j + 1, "N{"):
          # The braces in a named Unicode escape belong to the escape.
          let close = code.find('}', j + 3)
          j = if close < 0: code.len else: close + 1
        else: j += 2
      elif matchesAt(code, j, frame.delimiter):
        j += frame.delimiter.len
        stack.setLen(stack.len - 1)
      elif mode == lmNix and matchesAt(code, j, "$$"):
        j += 2
      elif mode == lmNix and matchesAt(code, j, "${"):
        j += 2
        stack.add LiteralFrame(kind: lfExpression, closer: '}', replacement: true)
      elif mode == lmPython and frame.formatted and
          (matchesAt(code, j, "{{") or matchesAt(code, j, "}}")):
        j += 2
      elif mode == lmPython and frame.formatted and code[j] == '{':
        inc j
        stack.add LiteralFrame(kind: lfExpression, closer: '}', replacement: true)
      else: inc j
    of lfExpression:
      if code[j] == '#':
        j = commentEnd(code, j, mode)
      elif mode == lmNix and matchesAt(code, j, "/*"):
        let close = code.find("*/", j + 2)
        j = if close < 0: code.len else: close + 2
      else:
        var quote = j
        var nestedFormatted = true
        var nestedRaw = false
        var nestedDelimiter = ""
        if mode == lmPython:
          let found = pythonQuote(code, j)
          quote = found.pos
          nestedFormatted = found.formatted
          nestedRaw = found.raw
          if quote >= 0:
            nestedDelimiter = if matchesAt(code, quote, repeat(code[quote], 3)):
              repeat(code[quote], 3) else: $code[quote]
        elif code[j] == '"': nestedDelimiter = "\""
        elif matchesAt(code, j, "''"): nestedDelimiter = "''"
        if nestedDelimiter.len > 0:
          stack.add LiteralFrame(kind: lfText, delimiter: nestedDelimiter,
            formatted: nestedFormatted, raw: nestedRaw)
          j = quote + nestedDelimiter.len
        elif code[j] in {'(', '[', '{'}:
          let closer = case code[j]
            of '(': ')'
            of '[': ']'
            else: '}'
          stack.add LiteralFrame(kind: lfExpression, closer: closer)
          inc j
        elif code[j] == frame.closer:
          stack.setLen(stack.len - 1)
          inc j
        elif mode == lmPython and frame.replacement and code[j] == ':':
          # Quotes and # are ordinary format text; only nested fields switch
          # back to expressions. Dict/slice/lambda colons have another frame.
          stack[^1].kind = lfFormat
          inc j
        elif identifierChar(code[j]):
          inc j
          while j < code.len and (identifierChar(code[j]) or
              (mode == lmNix and code[j] in {'\'', '-'})): inc j
        else: inc j
    of lfFormat:
      if code[j] == '{':
        stack.add LiteralFrame(kind: lfExpression, closer: '}', replacement: true)
      elif code[j] == '}': stack.setLen(stack.len - 1)
      inc j
  j

proc literalEnd(code: string; i: int; spec: LangSpec): int =
  ## Recognize whole literals before identifiers/comments. Prefixes and raw
  ## delimiters belong to the same token; interpolation remains literal text.
  let mode = spec.mode
  var q = i
  if mode in {lmC, lmCpp}:
    for prefix in ["u8", "u", "U", "L"]:
      if matchesAt(code, i, prefix):
        q += prefix.len
        break
    if mode == lmCpp and matchesAt(code, q, "R\""):
      let opening = code.find('(', q + 2)
      if opening >= 0 and opening - (q + 2) <= 16:
        let delimiter = code[q + 2 ..< opening]
        if not delimiter.contains({' ', '\t', '\r', '\n', '\\', ')'}):
          let closing = ")" & delimiter & "\""
          let stop = code.find(closing, opening + 1)
          return if stop < 0: code.len else: stop + closing.len
  elif mode == lmRust:
    if matchesAt(code, q, "b") or matchesAt(code, q, "c"): inc q
    if matchesAt(code, q, "r"):
      inc q
      let hashes = q
      while q < code.len and code[q] == '#': inc q
      if q < code.len and code[q] == '"':
        let closing = "\"" & repeat('#', q - hashes)
        let stop = code.find(closing, q + 1)
        return if stop < 0: code.len else: stop + closing.len
      return 0
  elif mode == lmPython:
    let found = pythonQuote(code, i)
    if found.pos < 0: return 0
    q = found.pos
    if found.formatted:
      let delimiter = if matchesAt(code, q, repeat(code[q], 3)): repeat(code[q], 3) else: $code[q]
      return interpolatedEnd(code, q, delimiter, mode, raw = found.raw)
  elif mode == lmSolidity:
    for prefix in ["unicode", "hex"]:
      if matchesAt(code, i, prefix): q += prefix.len; break

  if q >= code.len: return 0
  if mode == lmGo and code[q] == '`': return quotedEnd(code, q, "`", escapes = false)
  if mode == lmNix and matchesAt(code, q, "''"):
    return interpolatedEnd(code, q, "''", mode)
  if code[q] notin spec.stringDelims: return 0
  if mode == lmNix and code[q] == '\'': return 0
  if mode == lmNix: return interpolatedEnd(code, q, "\"", mode)
  if mode in {lmRust, lmLean} and code[q] == '\'':
    # Lifetimes and identifier primes are not character literals.
    var j = q + 1
    if j < code.len and code[j] == '\\':
      inc j
      if j < code.len and code[j] == 'u' and matchesAt(code, j + 1, "{"):
        let close = code.find('}', j + 2)
        if close < 0: return 0
        j = close + 1
      elif j < code.len and code[j] == 'x': j = min(code.len, j + 3)
      elif j < code.len: inc j
    elif j < code.len:
      inc j
      while j < code.len and ord(code[j]) in 128 .. 191: inc j
    if j < code.len and code[j] == '\'': return j + 1
    return 0
  let delimiter = $code[q]
  let escapes = not (mode in {lmToml, lmYaml} and code[q] == '\'')
  if mode in {lmPython, lmToml} and matchesAt(code, q, repeat(code[q], 3)):
    return quotedEnd(code, q, repeat(code[q], 3), escapes,
      closingQuotes = (if mode == lmToml: 2 else: 0))
  quotedEnd(code, q, delimiter, escapes, doubled = mode == lmYaml and code[q] == '\'')

proc numberEnd(code: string; start: int; mode: LexicalMode): int =
  if mode == lmSimple: return scanNumberEnd(code, start)
  var j = start
  var digits = {'0' .. '9'}
  var hex = false
  if matchesAt(code, j, "0x") or matchesAt(code, j, "0X"):
    digits = {'0' .. '9', 'a' .. 'f', 'A' .. 'F'}
    hex = true
    j += 2
  elif matchesAt(code, j, "0b") or matchesAt(code, j, "0B"):
    digits = {'0', '1'}
    j += 2
  elif matchesAt(code, j, "0o") or matchesAt(code, j, "0O"):
    digits = {'0' .. '7'}
    j += 2
  let separators = if mode == lmCpp: {'\''} else: {'_'}
  while j < code.len and code[j] in digits + separators: inc j
  # YAML decimal floats allow an empty fractional part (0., 1.e+2). Keep
  # this endpoint rule out of other languages and non-decimal radix prefixes.
  # https://yaml.org/spec/1.2.2/#1032-tag-resolution
  if j < code.len and code[j] == '.' and
      ((j + 1 < code.len and code[j + 1] in digits) or
       (mode == lmYaml and digits == {'0' .. '9'})):
    inc j
    while j < code.len and code[j] in digits + separators: inc j
  let exponents = if hex: {'p', 'P'} else: {'e', 'E'}
  if j < code.len and code[j] in exponents:
    var k = j + 1
    if k < code.len and code[k] in {'+', '-'}: inc k
    if k < code.len and code[k].isDigit:
      j = k + 1
      while j < code.len and code[j] in {'0' .. '9', '_'}: inc j
  case mode
  of lmC, lmCpp:
    while j < code.len and code[j] in {'u', 'U', 'l', 'L', 'f', 'F'}: inc j
  of lmRust:
    for suffix in ["isize", "usize", "i128", "u128", "i64", "u64", "i32", "u32", "i16", "u16", "i8", "u8", "f64", "f32"]:
      if matchesAt(code, j, suffix): j += suffix.len; break
  of lmPython:
    if j < code.len and code[j] in {'j', 'J'}: inc j
  of lmGo:
    if j < code.len and code[j] == 'i': inc j
  else: discard
  max(start + 1, j)

proc physicalLineEnd(code: string; start: int): int =
  result = start
  while result < code.len and code[result] notin {'\r', '\n'}: inc result

proc afterLineBreak(code: string; stop: int): int =
  result = stop
  if result < code.len:
    inc result
    if code[stop] == '\r' and result < code.len and code[result] == '\n': inc result

proc yamlBlockEnd(code: string; start, parentIndent: int): int =
  ## A block scalar extends through blank or more-indented lines. Its body is
  ## opaque even when it contains quotes, comments, numbers or another marker.
  ## https://yaml.org/spec/1.2.2/#8111-block-indentation-indicator
  var contentIndent = -1
  var header = start + 1
  while header < code.len and code[header] in {'1' .. '9', '+', '-'}:
    if code[header] in {'1' .. '9'}:
      contentIndent = max(0, parentIndent) + ord(code[header]) - ord('0')
    inc header
  var next = afterLineBreak(code, physicalLineEnd(code, start))
  while next < code.len:
    let stop = physicalLineEnd(code, next)
    var first = next
    while first < stop and code[first] == ' ': inc first
    if first < stop:
      let indentation = first - next
      if contentIndent < 0:
        if indentation <= parentIndent: return next
        contentIndent = indentation
      if indentation < contentIndent: return next
    next = afterLineBreak(code, stop)
  code.len

proc yamlSeparator(code: string; pos: int; inFlow: bool): bool =
  pos >= code.len or code[pos] in {' ', '\t', '\r', '\n'} or
    (inFlow and code[pos] in {',', '[', ']', '{', '}'})

proc yamlDocumentMarker(code: string; pos: int): bool =
  (matchesAt(code, pos, "---") or matchesAt(code, pos, "...")) and
    yamlSeparator(code, pos + 3, false)

proc yamlPlainEnd(code: string; start: int; inFlow: bool; parentIndent: int): int =
  ## Plain is a scalar style, not a word style: whitespace doesn't reopen
  ## quote recognition. Flow delimiters, separated colons/comments and block
  ## indentation determine its boundary. No decoding or schema resolution.
  ## https://yaml.org/spec/1.2.2/#733-plain-style
  var j = start
  result = start
  while j < code.len:
    if inFlow and code[j] in {',', '[', ']', '{', '}'}: break
    if code[j] == ':' and yamlSeparator(code, j + 1, inFlow): break
    if code[j] == '#' and (j == start or code[j - 1] in {' ', '\t', '\r', '\n'}): break
    if code[j] in {'\r', '\n'}:
      var next = afterLineBreak(code, j)
      var first = next
      while next < code.len:
        first = next
        while first < code.len and code[first] in {' ', '\t'}: inc first
        if first >= code.len or code[first] notin {'\r', '\n'}: break
        next = afterLineBreak(code, first)
      if first >= code.len or code[first] == '#' or
          (first == next and yamlDocumentMarker(code, first)) or
          (not inFlow and first - next <= parentIndent): break
      j = first
      continue
    inc j
    if code[j - 1] notin {' ', '\t'}: result = j

proc scanYaml(code: string; spec: LangSpec): seq[Token] =
  ## Track only the lexical context needed to distinguish scalar starts from
  ## plain content. The collection stack holds columns, not YAML values/ASTs.
  var i = 0
  var plainStart = 0
  var lineStart = 0
  var newLine = true
  var nodeStart = true
  var nodeIndent = 0
  var parentIndent = -1
  var completedNode = false
  var flowColumns: seq[int]
  template emit(tokenKind: TokenKind; stop: int) =
    let finish = stop
    if i > plainStart: result.add Token(kind: tkPlain, text: code[plainStart ..< i])
    result.add Token(kind: tokenKind, text: code[i ..< finish])
    i = finish
    plainStart = i
  while i < code.len:
    if code[i] in {'\r', '\n'}:
      i = afterLineBreak(code, i)
      lineStart = i
      newLine = true
      nodeStart = true
      completedNode = false
      continue
    if code[i] in {' ', '\t'}:
      inc i
      continue
    if newLine:
      parentIndent = i - lineStart - 1
      newLine = false
      if i == lineStart and yamlDocumentMarker(code, i):
        i += 3
        continue
    if nodeStart:
      nodeIndent = i - lineStart
      nodeStart = false
    let inFlow = flowColumns.len > 0
    let c = code[i]
    if c == '#' and (i == 0 or code[i - 1] in {' ', '\t', '\r', '\n'}):
      emit(tkComment, commentEnd(code, i, lmYaml))
    elif c in {'[', '{'}:
      flowColumns.add nodeIndent
      inc i
      nodeStart = true
      completedNode = false
    elif inFlow and c in {']', '}'}:
      nodeIndent = flowColumns.pop()
      inc i
      completedNode = true
    elif (inFlow and c == ',') or
        (c == ':' and (completedNode or yamlSeparator(code, i + 1, inFlow))) or
        (c in {'-', '?'} and yamlSeparator(code, i + 1, inFlow)):
      if c == ':': parentIndent = nodeIndent
      elif c in {'-', '?'}: parentIndent = i - lineStart
      inc i
      nodeStart = true
      completedNode = false
    elif c in {'!', '&', '*'}:
      # Tags/anchors precede a scalar; their whitespace isn't plain content.
      # Verbatim tags can contain colons, commas and other URI characters.
      if matchesAt(code, i, "!<"):
        let close = code.find('>', i + 2)
        i = if close < 0: code.len else: close + 1
      else:
        inc i
        while i < code.len and not yamlSeparator(code, i, true): inc i
    elif c in spec.stringDelims:
      emit(tkString, literalEnd(code, i, spec))
      completedNode = true
    elif not inFlow and c in {'|', '>'}:
      emit(tkString, yamlBlockEnd(code, i, parentIndent))
      lineStart = i
      newLine = true
      nodeStart = true
      completedNode = false
    else:
      let stop = yamlPlainEnd(code, i, inFlow, parentIndent)
      if stop <= i:
        inc i # Defensive progress for malformed/truncated indicator text.
        continue
      var next = stop
      while next < code.len and code[next] in {' ', '\t'}: inc next
      let isKey = next < code.len and code[next] == ':' and
        yamlSeparator(code, next + 1, inFlow)
      let scalar = code[i ..< stop]
      var digit = i
      if code[digit] in {'+', '-'} and digit + 1 < stop: inc digit
      # Core-schema decimals may omit the zero before the dot, after a sign.
      # https://yaml.org/spec/1.2.2/#1032-tag-resolution
      let numberStart = code[digit].isDigit or
        (code[digit] == '.' and digit + 1 < stop and code[digit + 1].isDigit)
      if not isKey and scalar in spec.keywords:
        emit(tkKeyword, stop)
      elif not isKey and numberStart and numberEnd(code, digit, lmYaml) == stop:
        emit(tkNumber, stop)
      else: i = stop
      completedNode = false
  if plainStart < code.len: result.add Token(kind: tkPlain, text: code[plainStart .. ^1])

proc scan(code: string; spec: LangSpec): seq[Token] =
  if spec.mode == lmYaml: return scanYaml(code, spec)
  let n = code.len
  var i = 0
  var plainStart = 0

  template flushPlain(upTo: int) =
    if upTo > plainStart:
      result.add Token(kind: tkPlain, text: code[plainStart ..< upTo])

  while i < n:
    block matchSpecial:
      # Block delimiters outrank line prefixes (notably custom registries).
      if matchesAt(code, i, spec.blockCommentOpen):
        flushPlain(i)
        var j = i + spec.blockCommentOpen.len
        var depth = 1
        while j < n and depth > 0:
          if matchesAt(code, j, spec.blockCommentClose):
            dec depth
            j += spec.blockCommentClose.len
          elif spec.nestedComments and matchesAt(code, j, spec.blockCommentOpen):
            inc depth
            j += spec.blockCommentOpen.len
          else: inc j
        result.add Token(kind: tkComment, text: code[i ..< j])
        i = j
        plainStart = i
        break matchSpecial

      for prefix in spec.lineComment:
        if matchesAt(code, i, prefix):
          flushPlain(i)
          let j = commentEnd(code, i, spec.mode)
          result.add Token(kind: tkComment, text: code[i ..< j])
          i = j
          plainStart = i
          break matchSpecial

      let c = code[i]
      var literal = literalEnd(code, i, spec)
      if spec.mode == lmNix and (matchesAt(code, i, "./") or matchesAt(code, i, "../") or
          (c == '/' and i + 1 < n and identifierChar(code[i + 1]))):
        literal = i + 1
        while literal < n and code[literal] notin {' ', '\t', '\n', '\r', ';', ')', '}', ']'}: inc literal
      if literal > i:
        flushPlain(i)
        result.add Token(kind: tkString, text: code[i ..< literal])
        i = literal
        plainStart = i
        break matchSpecial

      if c.isDigit or (spec.mode != lmSimple and c == '.' and i + 1 < n and code[i + 1].isDigit and
          (i == 0 or code[i - 1] != '.')):
        flushPlain(i)
        let j = numberEnd(code, i, spec.mode)
        result.add Token(kind: tkNumber, text: code[i ..< j])
        i = j
        plainStart = i
        break matchSpecial

      if spec.mode == lmRust and matchesAt(code, i, "r#"):
        i += 2
        while i < n and identifierChar(code[i]): inc i
        break matchSpecial
      if spec.mode == lmLean and matchesAt(code, i, "«"):
        let close = code.find("»", i + 2)
        i = if close < 0: n else: close + 2
        break matchSpecial
      if identifierChar(c):
        var j = i
        while j < n and (identifierChar(code[j]) or
            (spec.mode in {lmLean, lmNix} and code[j] in {'\'', '-'})): inc j
        let word = code[i ..< j]
        if word in spec.keywords:
          flushPlain(i)
          result.add Token(kind: tkKeyword, text: word)
          plainStart = j
        i = j
        break matchSpecial

      inc i

  flushPlain(n)

proc hunkCounts(line: string; sourceLength: int): tuple[oldLines, newLines: int] =
  ## Unified headers carry both counts (omitted count means one). Counts are
  ## needed because a removed "-- value" looks exactly like a file header.
  ## Malformed headers leave no active hunk, without raising. Saturate numbers
  ## at the source byte length: a hunk cannot consume more lines than this, so
  ## higher counts need only remain nonzero. This also scans unused positions
  ## without host-width overflow or JS integer-precision differences.
  ## https://www.gnu.org/software/diffutils/manual/html_node/Detailed-Unified.html
  var pos = 3
  proc natural(value: var int): bool =
    let start = pos
    value = 0
    while pos < line.len and line[pos] in {'0' .. '9'}:
      let digit = ord(line[pos]) - ord('0')
      if value > sourceLength div 10 or
          (value == sourceLength div 10 and digit > sourceLength mod 10):
        value = sourceLength
      else: value = value * 10 + digit
      inc pos
    pos > start
  if not line.startsWith("@@ -"): return
  var counts: array[2, int]
  for side in 0 .. 1:
    let sign = if side == 0: '-' else: '+'
    if pos >= line.len or line[pos] != sign: return
    inc pos
    var first: int
    if not natural(first): return
    counts[side] = 1
    if pos < line.len and line[pos] == ',':
      inc pos
      if not natural(counts[side]): return
    if pos >= line.len or line[pos] != ' ': return
    inc pos
  if matchesAt(line, pos, "@@"): result = (counts[0], counts[1])

proc scanLines(code: string; mode: LexicalMode): seq[Token] =
  ## Diff and console are line-oriented formats. Output is deliberately plain;
  ## only a prompt's command is lexed as Bash. Newlines remain separate bytes.
  var start = 0
  var remaining: tuple[oldLines, newLines: int]
  while start < code.len:
    var stop = start
    while stop < code.len and code[stop] notin {'\r', '\n'}: inc stop
    let line = code[start ..< stop]
    if mode == lmDiff:
      var kind = tkPlain
      if line.startsWith("@@"):
        remaining = hunkCounts(line, code.len)
        kind = tkMeta
      elif line.startsWith("\\ "):
        # The no-newline annotation consumes neither side of a hunk.
        kind = tkMeta
      elif line.startsWith("-") and remaining.oldLines > 0:
        dec remaining.oldLines
        kind = tkRemoved
      elif line.startsWith("+") and remaining.newLines > 0:
        dec remaining.newLines
        kind = tkAdded
      elif line.startsWith(" ") and remaining.oldLines > 0 and remaining.newLines > 0:
        dec remaining.oldLines
        dec remaining.newLines
      else:
        # Unknown text or a new file terminates any truncated hunk. Outside
        # a hunk, retain the useful header/prefix classification for snippets.
        remaining = (0, 0)
        if line.startsWith("diff ") or line.startsWith("index ") or
            line.startsWith("--- ") or line.startsWith("+++ "): kind = tkMeta
        elif line.startsWith("+"): kind = tkAdded
        elif line.startsWith("-"): kind = tkRemoved
      if line.len > 0: result.add Token(kind: kind, text: line)
    elif line.startsWith("$ ") or line.startsWith("# ") or line.startsWith("> "):
      result.add Token(kind: tkMeta, text: line[0 .. 1])
      result.add scan(line[2 .. ^1], bashSpec)
    elif line.len > 0: result.add Token(kind: tkPlain, text: line)
    start = stop
    if start < code.len:
      inc start
      if code[stop] == '\r' and start < code.len and code[start] == '\n': inc start
      result.add Token(kind: tkPlain, text: code[stop ..< start])

proc tokenize*(reg: LanguageRegistry; lang: string; code: string): seq[Token] =
  ## Splits `code` into typed spans for `lang`, looked up in `reg`.
  ## Unrecognized/empty `lang` degrades to one `tkPlain` token holding the
  ## whole text unchanged -- a renderer must never crash or drop content
  ## over an unknown fence-info string.
  let (known, spec) = reg.findLangSpec(lang)
  if not known:
    return if code.len > 0: @[Token(kind: tkPlain, text: code)] else: @[]
  if spec.mode in {lmDiff, lmConsole}: scanLines(code, spec.mode)
  else: scan(code, spec)

const builtinRegistry = builtinLanguages()
  ## Evaluated at compile time, like the language specs it holds, so the
  ## two-argument `tokenize` touches no mutable or GC-managed global.

proc tokenize*(lang: string; code: string): seq[Token] =
  ## `tokenize` over `builtinLanguages()`.
  tokenize(builtinRegistry, lang, code)
