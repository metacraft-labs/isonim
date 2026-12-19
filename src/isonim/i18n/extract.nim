## The extractor: the compiler-driven list of a program's literal messages,
## written as `templates/literals.pot`, and gettext `msgmerge`'s merge of
## every locale's `literals.po` against it.
##
## `extractLiterals` compiles the program without linking under
## `-d:isonimI18nExtract` (a `nim check` run performs no compile-time file
## output), so every `T` and `Tn` expansion, including those produced by
## templates and macros, writes its record; the records are merged by key.

import std/[os, osproc, json, strutils, algorithm, tables]
import ./po

type
  LiteralRecord* = object
    key*, ctx*, msgid*, id*: string
    hasCtx*: bool
    comments*, sites*: seq[string]

  ExtractError* = object of CatchableError

proc identityCtx(r: LiteralRecord): (bool, string) =
  ## The PO context: `id:<ID>` for a message with an explicit ID.
  if r.id.len > 0: (true, "id:" & r.id) else: (r.hasCtx, r.ctx)

proc relativeSite(site, root: string): string =
  let k = site.rfind(':')
  let file = site[0 ..< k]
  let rel = if root.len > 0 and file.isAbsolute: relativePath(file, root) else: file
  rel.replace('\\', '/') & site[k .. ^1]

proc readRecords*(dir, root: string): seq[LiteralRecord] =
  ## The extraction records under `dir`, one per message, sites and comments
  ## joined, in key order.
  var byKey = initOrderedTable[string, LiteralRecord]()
  var files: seq[string]
  for f in walkFiles(dir / "*.json"): files.add f
  files.sort()
  for f in files:
    let j = parseJson(readFile(f))
    let key = j["key"].getStr
    var r = byKey.getOrDefault(key, LiteralRecord(key: key,
      ctx: j["ctx"].getStr, hasCtx: j["hasCtx"].getBool,
      msgid: j["msgid"].getStr, id: j{"id"}.getStr("")))
    let site = relativeSite(j["site"].getStr, root)
    if site notin r.sites: r.sites.add site
    let c = j["comment"].getStr
    if c.len > 0 and c notin r.comments: r.comments.add c
    byKey[key] = r
  for r in byKey.values:
    var x = r
    x.sites.sort()
    result.add x
  result.sort(proc (a, b: LiteralRecord): int =
    let (ah, ac) = identityCtx(a)
    let (bh, bc) = identityCtx(b)
    result = cmp((ah, ac), (bh, bc))
    if result == 0: result = cmp(a.msgid, b.msgid))

proc templateCatalog*(records: seq[LiteralRecord], sourceLocale = "en"): PoCatalog =
  result.entries.add newHeader(sourceLocale)
  for r in records:
    let (hasCtx, ctx) = identityCtx(r)
    var e = PoEntry(hasCtx: hasCtx, ctx: ctx, msgid: r.msgid)
    for c in r.comments: e.extractedComments.add c.split('\n')
    e.references = r.sites
    result.entries.add e

proc levenshtein(a, b: string): int =
  var prev = newSeq[int](b.len + 1)
  var cur = newSeq[int](b.len + 1)
  for j in 0 .. b.len: prev[j] = j
  for i in 1 .. a.len:
    cur[0] = i
    for j in 1 .. b.len:
      let cost = if a[i - 1] == b[j - 1]: 0 else: 1
      cur[j] = min(min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + cost)
    swap(prev, cur)
  prev[b.len]

proc similarity(a, b: string): float =
  let m = max(a.len, b.len)
  if m == 0: 1.0 else: 1.0 - levenshtein(a, b) / m

const fuzzyThreshold* = 0.6
  ## The least similarity at which a vanished literal's translation is carried
  ## to a new literal of the same context.

proc mergeCatalog*(old, tmpl: PoCatalog, language: string): PoCatalog =
  ## gettext `msgmerge` over MessageFormat 2 PO: an entry whose identity is
  ## still present keeps its translation; a typed ID whose source changed
  ## keeps it marked fuzzy with the old source as `#| msgid`; a vanished
  ## literal's translation moves, fuzzy, to the most similar new literal of
  ## the same context; any other translated entry becomes obsolete (`#~`)
  ## once, and an entry that was already obsolete is dropped.
  if old.entries.len > 0 and old.entries[0].isHeader:
    result.entries.add old.entries[0]
  else:
    result.entries.add newHeader(language)
  var used = newSeq[bool](old.entries.len)
  if old.entries.len > 0 and old.entries[0].isHeader: used[0] = true
  var placed: seq[PoEntry]
  var matched = newSeq[bool](tmpl.entries.len)
  for ti, t in tmpl.entries:
    if t.isHeader: matched[ti] = true; placed.add t; continue
    var e = t
    for oi, o in old.entries:
      if used[oi] or o.obsolete: continue
      if o.hasCtx == t.hasCtx and o.ctx == t.ctx and o.msgid == t.msgid:
        e.msgstr = o.msgstr
        e.flags = o.flags
        e.hasPrevCtx = o.hasPrevCtx; e.prevCtx = o.prevCtx
        e.hasPrevId = o.hasPrevId; e.prevId = o.prevId
        e.translatorComments = o.translatorComments
        used[oi] = true; matched[ti] = true
        break
    if not matched[ti] and t.typedId.len > 0:
      for oi, o in old.entries:
        if used[oi] or o.obsolete or o.ctx != t.ctx: continue
        e.msgstr = o.msgstr
        if o.msgstr.len > 0 and "fuzzy" notin e.flags: e.flags.add "fuzzy"
        e.hasPrevId = true; e.prevId = o.msgid
        e.translatorComments = o.translatorComments
        used[oi] = true; matched[ti] = true
        break
    placed.add e
  # Vanished literals: carry each to the closest unmatched new literal.
  for oi, o in old.entries:
    if used[oi] or o.obsolete or o.msgstr.len == 0 or o.typedId.len > 0: continue
    var best = -1
    var bestScore = fuzzyThreshold
    for ti, t in tmpl.entries:
      if matched[ti] or t.typedId.len > 0: continue
      if t.hasCtx != o.hasCtx or t.ctx != o.ctx: continue
      let s = similarity(o.msgid, t.msgid)
      if s >= bestScore:
        best = ti
        bestScore = s
    if best >= 0:
      var e = placed[best]
      e.msgstr = o.msgstr
      e.flags = @["fuzzy"]
      e.hasPrevCtx = o.hasCtx; e.prevCtx = o.ctx
      e.hasPrevId = true; e.prevId = o.msgid
      e.translatorComments = o.translatorComments
      placed[best] = e
      matched[best] = true
      used[oi] = true
  for e in placed:
    if not e.isHeader: result.entries.add e
  for oi, o in old.entries:
    if used[oi] or o.obsolete or o.msgstr.len == 0: continue
    var e = o
    e.obsolete = true
    e.references = @[]
    e.extractedComments = @[]
    result.entries.add PoEntry(translatorComments: e.translatorComments,
      flags: e.flags, hasCtx: e.hasCtx, ctx: e.ctx, msgid: e.msgid,
      msgstr: e.msgstr, obsolete: true)

proc collect*(mainFile, recordDir: string, nimExe = "nim",
              extraArgs: seq[string] = @[]) =
  ## Compiles `mainFile` without linking so every literal writes its record
  ## into `recordDir`.
  createDir(recordDir)
  var args = @["c", "--compileOnly", "--hints:off",
               "--nimcache:" & (recordDir / ".nimcache"),
               "-d:isonimI18nExtract", "-d:isonimI18nExtractDir=" & recordDir]
  args.add extraArgs
  args.add mainFile
  let (output, code) = execCmdEx(quoteShellCommand(@[nimExe] & args),
                                 options = {poUsePath, poStdErrToStdOut})
  if code != 0:
    raise newException(ExtractError, "the program does not compile:\n" & output)

proc extractLiterals*(mainFile, catalogDir, root: string, nimExe = "nim",
                      extraArgs: seq[string] = @[],
                      sourceLocale = "en"): seq[string] =
  ## Writes `<catalogDir>/templates/literals.pot` from the program's literals
  ## and merges every `<catalogDir>/<locale>/literals.po` against it.
  ## Returns the files written.
  let recordDir = getTempDir() / ("isonim-i18n-extract-" & $getCurrentProcessId())
  removeDir(recordDir)
  try:
    collect(mainFile, recordDir, nimExe, extraArgs)
    let tmpl = templateCatalog(readRecords(recordDir, root), sourceLocale)
    let pot = catalogDir / "templates" / "literals.pot"
    createDir(pot.parentDir)
    writeFile(pot, $tmpl & "\n")
    result.add pot
    for kind, path in walkDir(catalogDir):
      if kind != pcDir or path.extractFilename == "templates": continue
      let po = path / "literals.po"
      if not fileExists(po): continue
      let merged = mergeCatalog(parsePo(readFile(po)), tmpl, path.extractFilename)
      var text = $merged
      if not text.endsWith("\n"): text.add "\n"
      writeFile(po, text)
      result.add po
  finally:
    removeDir(recordDir)
