## The extractor: the compiler-driven list of a program's literal messages,
## written as `templates/literals.pot`, and gettext `msgmerge`'s merge of
## every locale's `literals.po` against it.
##
## `extractLiterals` compiles the program without linking under
## `-d:isonimI18nExtract` (a `nim check` run performs no compile-time file
## output), so every `T` and `Tn` expansion, including those produced by
## templates and macros, writes its record; the records are merged by key.

import std/[os, osproc, json, strutils, algorithm, tables, tempfiles]
when defined(posix):
  import std/posix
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
    # Kept with its site, so the order depends on the sites, not on the
    # record files' names (which hash the absolute path).
    if c.len > 0: r.comments.add site & "\x00" & c
    byKey[key] = r
  for r in byKey.values:
    var x = r
    x.sites.sort()
    x.comments.sort()
    var ordered: seq[string]
    for sc in x.comments:
      let c = sc.split('\x00', 1)[1]
      if c notin ordered: ordered.add c
    x.comments = ordered
    result.add x
  result.sort(proc (a, b: LiteralRecord): int =
    let (ah, ac) = identityCtx(a)
    let (bh, bc) = identityCtx(b)
    result = cmp((ah, ac), (bh, bc))
    if result == 0: result = cmp(a.msgid, b.msgid))
  for i in 1 ..< result.len:
    let (a, b) = (result[i - 1], result[i])
    if identityCtx(a) == identityCtx(b) and a.msgid == b.msgid:
      raise newException(ExtractError, "two messages have one PO entry, " &
        b.msgid.escape & ": " & a.sites.join(", ") & " and " & b.sites.join(", ") &
        "; give one of them a ctx")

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
    # A live entry first; an obsolete one comes back when its message does.
    for revive in [false, true]:
      if matched[ti]: break
      for oi, o in old.entries:
        if used[oi] or o.obsolete != revive: continue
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

proc privateTempDir*(): string =
  ## A fresh directory for the extraction records: created under a random,
  ## never reused name, then checked to be a directory (not a link) owned by
  ## this user and restricted to its owner before anything is written to it.
  result = createTempDir("isonim-i18n-extract-", "")
  if getFileInfo(result, followSymlink = false).kind != pcDir:
    raise newException(ExtractError, result & " is not a directory")
  setFilePermissions(result, {fpUserRead, fpUserWrite, fpUserExec},
                     followSymlinks = false)
  when defined(posix):
    var st: Stat
    if lstat(result.cstring, st) != 0 or st.st_uid != getuid() or
       (int(st.st_mode) and 0o077) != 0:
      raise newException(ExtractError, result & " is not private to this user")

proc replaceFile(path, text: string) =
  ## Writes `text` beside `path` and renames it over `path`, so a reader sees
  ## the old file or the new one, never a partial one.
  let tmp = path & ".tmp-" & $getCurrentProcessId()
  try:
    writeFile(tmp, text)
    moveFile(tmp, path)
  except CatchableError:
    if fileExists(tmp): removeFile(tmp)
    raise

proc extractLiterals*(mainFile, catalogDir, root: string, nimExe = "nim",
                      extraArgs: seq[string] = @[],
                      sourceLocale = "en"): seq[string] =
  ## Writes `<catalogDir>/templates/literals.pot` from the program's literals
  ## and merges every `<catalogDir>/<locale>/literals.po` against it. Every
  ## catalog is read and merged before any file is written, so a catalog that
  ## does not parse leaves all of them unchanged. Returns the files written.
  let recordDir = privateTempDir()
  var outputs: seq[(string, string)]
  try:
    collect(mainFile, recordDir, nimExe, extraArgs)
    let tmpl = templateCatalog(readRecords(recordDir, root), sourceLocale)
    outputs.add (catalogDir / "templates" / "literals.pot", $tmpl & "\n")
    var locales: seq[string]
    for kind, path in walkDir(catalogDir):
      if kind == pcDir and path.extractFilename != "templates" and
         fileExists(path / "literals.po"):
        locales.add path
    locales.sort()
    for path in locales:
      let po = path / "literals.po"
      var old: PoCatalog
      try: old = parsePo(readFile(po))
      except PoError as e:
        raise newException(ExtractError, po & ": " & e.msg & "; no file was changed")
      var text = $mergeCatalog(old, tmpl, path.extractFilename)
      if not text.endsWith("\n"): text.add "\n"
      outputs.add (po, text)
  finally:
    removeDir(recordDir)
  createDir(catalogDir / "templates")
  for (path, text) in outputs:
    replaceFile(path, text)
    result.add path
