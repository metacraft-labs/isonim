#!/usr/bin/env python3
"""Hand-rolled mutation pass over src/isonim/dsl.

Applies ONE textual mutation at a time to a module of `src/isonim/dsl`,
runs the suites that exercise that module (cheapest first, stopping at the
first failure), records the mutant as killed or survived, and restores the
file. A manual tool, not a gate: run it after changing the DSL or its tests
to see which mutants the suites no longer kill.

    python3 tools/dsl_mutants.py            # every mutant
    python3 tools/dsl_mutants.py SP01 UI02  # only these

Needs `nim` on PATH (the dev shell), the sibling checkouts `tests/config.nims`
names and `build/tailwind-styles.json` (`just build-tailwind`). Runs the
suites one at a time and writes `build/dsl-mutants/results.json` and a log per
mutant under `build/dsl-mutants/logs/`. "killed-compile" means valid test
code stopped compiling under the mutant, which is an observable change for a
macro. The mutants in EQUIVALENT cannot change observable behaviour; TR03
survives because of a known defect (a `$"..."` style value is recorded with an
empty provenance value). Exits 1 when a mutant outside both survives, and 2
without running any mutant when a suite fails on the unmutated tree.
"""
import json, os, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TIMEOUT = 900
O = "--hints:off --warnings:off"
TESTS = {
    "dsl_c": f"nim c -r {O} --out:build/dsl-mutants/test_dsl tests/test_dsl.nim",
    "dsl_js": f"nim js -r {O} -o:build/dsl-mutants/test_dsl.js tests/test_dsl.nim",
    "dsl_ssr": f"nim c -r {O} --out:build/dsl-mutants/test_dsl_ssr tests/test_dsl_ssr.nim",
    "hyd_js": f"nim js -r {O} -o:build/dsl-mutants/test_hydration_dsl_markup.js tests/test_hydration_dsl_markup.nim",
    "vocab": f"nim c -r {O} --out:build/dsl-mutants/test_dsl_vocabulary tests/test_dsl_vocabulary.nim",
    "hook": f"nim c -r {O} --out:build/dsl-mutants/test_dsl_element_hook tests/test_dsl_element_hook.nim",
    "helper_c": f"nim c -r {O} --out:build/dsl-mutants/test_dsl_helper_calls tests/test_dsl_helper_calls.nim",
    "templates": f"nim c -r {O} --out:build/dsl-mutants/test_dsl_templates tests/test_dsl_templates.nim",
    "tw_plain": f"nim c -r {O} -d:tailwindStylesPathOverride={ROOT}/tests/dsl/tailwind/variant-styles.json --out:build/dsl-mutants/test_tw1 tests/test_dsl_tailwind_variants.nim",
    "tw_var": f"nim c -r {O} -d:tailwindStylesPathOverride={ROOT}/tests/dsl/tailwind/variant-styles.json -d:isonimTailwindVariants --out:build/dsl-mutants/test_tw2 tests/test_dsl_tailwind_variants.nim",
    "sheet": f"nim c -r {O} -d:tailwindStylesPathOverride={ROOT}/tests/dsl/tailwind/stylesheet-styles.json --out:build/dsl-mutants/test_sheet tests/test_dsl_stylesheet_classes.nim",
    "sg_hooks": f"nim c -r {O} --out:build/dsl-mutants/test_scene_graph_hooks tests/test_scene_graph_hooks.nim",
    "provenance": f"nim c -r {O} --out:build/dsl-mutants/test_style_provenance tests/test_style_provenance.nim",
    "iid_stab": f"nim c -r {O} --out:build/test_iid_stability tests/test_iid_stability.nim",
    "iid_inst": f"nim c -r {O} --out:build/test_iid_instances tests/test_iid_instances.nim",
    "record": f"nim c -r {O} --out:build/dsl-mutants/test_record_directive tests/test_record_directive.nim",
    "iid_keyed": f"nim c -r {O} -d:isonimStableIds --out:build/test_iid_keyed tests/test_iid_keyed.nim",
}

D = "src/isonim/dsl/"
SP = D + "style_provenance.nim"
SB = D + "style_binding.nim"
TW = D + "tailwind.nim"
SI = D + "stable_ids.nim"
TR = D + "transform.nim"
TP = D + "templates.nim"
UI = D + "ui.nim"
VO = D + "vocabulary.nim"
CO = D + "components.nim"

PROV = ["provenance"]
TWT = ["tw_plain", "tw_var", "sheet", "dsl_c"]
IID = ["iid_stab", "iid_inst", "iid_keyed"]
TRT = ["dsl_c", "dsl_ssr", "templates", "provenance"]
TPT = ["templates", "dsl_c"]
UIT = ["dsl_c", "dsl_ssr", "templates", "hook", "record", "hyd_js", "vocab"]
VOT = ["vocab"]
COT = ["dsl_c", "iid_keyed"]

def mu(id, file, old, new, tests, desc=""):
    return dict(id=id, file=file, old=old, new=new, tests=tests, desc=desc)

MUTANTS = [
    # ---- style_provenance.nim --------------------------------------------
    mu("SP01", SP, 'of fieldSep: result.add "\\\\p"', 'of fieldSep: result.add "|"', PROV, "escapeField stops escaping |"),
    mu("SP02", SP, 'of recordSep: result.add "\\\\s"', 'of recordSep: result.add ";"', PROV, "escapeField stops escaping ;"),
    mu("SP03", SP, 'of \'\\\\\': result.add "\\\\\\\\"', 'of \'\\\\\': result.add "\\\\"', PROV, "escapeField stops doubling backslash"),
    mu("SP04", SP, "of '\\n', '\\r': result.add ' '", "of '\\n', '\\r': result.add c", PROV, "escapeField keeps newlines"),
    mu("SP05", SP, "of 'p': result.add fieldSep", "of 'p': result.add 'p'", PROV, "unescapeField drops \\p"),
    mu("SP06", SP, "of 's': result.add recordSep", "of 's': result.add 's'", PROV, "unescapeField drops \\s"),
    mu("SP07", SP, "if fields.len < 3:", "if fields.len <= 3:", PROV, "decode drops 3-field records"),
    mu("SP08", SP, "if fields.len > 5: b.note", "if fields.len > 6: b.note", PROV, "decode drops note"),
    mu("SP09", SP, "      return k\n  sbkUnresolved", "      return k\n  sbkConstant", PROV, "unknown tag decodes as constant"),
    mu("SP10", SP, "escapeField(b.detail) & fieldSep &\n      escapeField(b.token)", "escapeField(b.token) & fieldSep &\n      escapeField(b.detail)", PROV, "encode swaps detail/token"),
    mu("SP11", SP, "of '\"': result.add \"&quot;\"", "of '\"': result.add \"\\\"\"", PROV, "htmlAttrEscape leaves quote"),
    mu("SP12", SP, "of '<': result.add \"&lt;\"", "of '<': result.add '<'", PROV, "htmlAttrEscape leaves <"),
    mu("SP13", SP, "of ',', ')': break", "of ')': break", PROV, "var() name includes fallback"),
    mu("SP14", SP, "of '\\\\': i += 2", "of '\\\\': inc i", PROV, "var() name ignores escapes"),
    mu("SP15", SP, "if i + 1 < inner.len and inner[i + 1] == '*': break", "if false: break", PROV, "var() name runs into comment"),
    mu("SP16", SP, "if text.startsWith(\"$\") and text.len > 1:", "if text.startsWith(\"$\") and text.len > 0:", PROV, "$ alone"),
    mu("SP17", SP, "if ch in Whitespace: return \"\"", "if ch in Whitespace: discard", PROV, "$key with whitespace"),
    mu("SP18", SP, "return text[6 ..< text.len - 1].strip()", "return text[6 ..< text.len - 1]", PROV, "token( ) not stripped"),
    mu("SP19", SP, "let text = rawValue.strip()", "let text = rawValue", PROV, "raw value not stripped"),
    mu("SP20", SP, "  if encoded.len == 0:\n    return @[]", "  if encoded.len == 0:\n    return @[StyleBinding()]", PROV, "empty decodes to one record"),
    # ---- style_binding.nim -----------------------------------------------
    mu("SB01", SB, "if styles.len == 0:", "if styles.len < 0:", PROV, "unresolved class not recorded"),
    mu("SB02", SB, "if classIndexLoaded():", "if not classIndexLoaded():", PROV, "unresolved note swapped"),
    mu("SB03", SB, "if token.len > 0:", "if token.len > 1:", PROV, "one-char token treated as literal"),
    mu("SB04", SB, "if colon <= 0:", "if colon < 0:", PROV, "': red' accepted with empty prop"),
    mu("SB05", SB, "    if text.len == 0:\n      continue", "    if text.len == 0:\n      discard", PROV, "empty declaration reported"),
    mu("SB06", SB, "let val = text[colon + 1 .. ^1].strip()", "let val = text[colon + 1 .. ^1]", PROV, "inline value not stripped"),
    mu("SB07", SB, "if b.kind == sbkUnresolved:", "if b.kind != sbkUnresolved:", PROV, "unresolvedBindings inverted"),
    mu("SB08", SB, "constantOrTokenBinding(cssName, value, \"attr:\" & cssName, sbkStyleAttr)", "constantOrTokenBinding(cssName, value, \"attr:\" & cssName, sbkInlineStyle)", PROV, "style attr kind"),
    mu("SB09", SB, "\"style-attr:\" & prop,", "\"style-attr:\" & text,", PROV, "inline detail names whole decl"),
    mu("SB10", SB, "  StyleBinding(kind: sbkUnresolved, detail: detail,", "  StyleBinding(kind: sbkConstant, detail: detail,", PROV, "dynamic binding kind"),
    # ---- tailwind.nim ----------------------------------------------------
    mu("TW01", TW, "  for cls in classStr.splitWhitespace():\n    let styles = parseTailwindClass(cls)", "  for cls in classStr.split(' '):\n    let styles = parseTailwindClass(cls)", TWT, "expandTailwindClasses splits on space only"),
    mu("TW02", TW, "    if s.len == 0:\n      return false", "    if s.len == 0:\n      return true", TWT, "empty value is a bare number"),
    mu("TW03", TW, "if c notin {'0' .. '9', '.'}:", "if c notin {'0' .. '9'}:", TWT, "decimal not bare"),
    mu("TW04", TW, "prefix = \"@\" & tailwindVariants[cls] & \":\"", "prefix = tailwindVariants[cls] & \":\"", TWT, "variant prefix without @"),
    mu("TW05", TW, "if u.prop == prop:", "if u.prop != prop:", TWT, "unit for wrong prop"),
    mu("TW06", TW, "if isBareNumber(v) and cls in tailwindUnits:", "if cls in tailwindUnits:", TWT, "unit appended to non-number"),
    mu("TW07", TW, "      if cls in tailwindStyles:\n        result.add(tailwindStyles[cls])", "      if cls in tailwindStyles and cls.len > 3:\n        result.add(tailwindStyles[cls])", TWT, "short classes dropped (compile-time)"),
    mu("TW08", TW, "if prop == \"variant\":", "if prop == \"variants\":", TWT, "variant key not read"),
    # ---- stable_ids.nim --------------------------------------------------
    mu("SI01", SI, "for i in countdown(11, 0):", "for i in countdown(11, 1):", IID, "iid first char unset"),
    mu("SI02", SI, "h = h shr 5", "h = h shr 4", IID, "iid base32 shift"),
    mu("SI03", SI, 'stableKeyPath.add("#" & key.replace("%", "%25").replace("#", "%23"))', 'stableKeyPath.add("#" & key.replace("#", "%23"))', IID, "key % not escaped"),
    mu("SI04", SI, 'stableKeyPath.add("#" & key.replace("%", "%25").replace("#", "%23"))', 'stableKeyPath.add("#" & key.replace("%", "%25"))', IID, "key # not escaped"),
    mu("SI05", SI, "      if result in stableSeen:\n        raise", "      if false:\n        raise", IID, "duplicate live iid not detected"),
    mu("SI06", SI, "  proc endStableRender*(previous: StableRenderScope) =\n    stableSeen = previous.seen\n    stableRenderActive = previous.active", "  proc endStableRender*(previous: StableRenderScope) =\n    stableSeen = previous.seen\n    stableRenderActive = true", IID, "render scope not restored"),
    mu("SI07", SI, 'in ["input", "select", "textarea", "button"]', 'in ["input", "select", "button"]', IID, "textarea not stamped"),
    mu("SI08", SI, 'segment = resolveTagName(child[0].strVal) & ":key=" & arg[1].strVal', 'segment = resolveTagName(child[0].strVal) & ":" & $(ordinal - 1)', IID, "key ignored in identity"),
    mu("SI09", SI, "if head.len > 0: head[0].strVal else: \"\"", "\"\"", ["helper_c", "dsl_c"] + IID, "sym-choice head unnamed"),
    mu("SI10", SI, "  for i in common ..< r.len: parts.add(\"..\")", "  for i in common ..< r.len: discard", IID, "relativeSource drops .."),
    mu("SI11", SI, "      stableInstancePath = scope.instancePath\n      stableKeyPath = scope.keyPath", "      stableInstancePath = scope.instancePath", IID, "withStableScope key not restored"),
    # ---- transform.nim ---------------------------------------------------
    mu("TR01", TR, '"tdl": "dl",', '"tdl": "tdl",', TRT, "tdl alias"),
    mu("TR02", TR, '"tvar": "var",', '"tvar": "tvar",', TRT, "tvar alias"),
    mu("TR03", TR, 'if node[0].kind == nnkIdent and node[0].strVal == "$":\n      return isDynamic(node[1])', 'if node[0].kind == nnkIdent and node[0].strVal == "$":\n      return true', TRT, "$\"lit\" dynamic"),
    mu("TR04", TR, 'name.len > 2 and name.startsWith("on")', 'name.len > 1 and name.startsWith("on")', TRT, "attr 'on' is a handler"),
    mu("TR05", TR, 'attrName[2 .. ^1].toLowerAscii()', 'attrName[2 .. ^1]', TRT, "event name case kept"),
    mu("TR06", TR, 'nimName.replace("_", "-")', 'nimName', TRT, "underscore names not styles"),
    mu("TR07", TR, '"pointer-events", "box-sizing", "user-select", "touch-action",', '"box-sizing", "user-select", "touch-action",', TRT, "pointer-events not a style"),
    mu("TR08", TR, '"letter-spacing", "line-height", "white-space", "word-wrap",', '"line-height", "white-space", "word-wrap",', TRT, "letter-spacing not a style"),
    mu("TR09", TR, "  of nnkCharLit:\n    return false", "  of nnkCharLit:\n    return true", TRT, "char lit dynamic"),
    # ---- templates.nim ---------------------------------------------------
    mu("TP01", TP, 'if i > 0: result.add "; "', 'if i > 0: result.add ";"', TPT, "styleText separator"),
    mu("TP02", TP, "if node.classes.len > 0:", "if node.classes.len >= 0:", TPT, "empty class set"),
    mu("TP03", TP, "if node.parent >= 0:", "if node.parent > 0:", TPT, "root children not appended"),
    mu("TP04", TP, "result[node.hole + 1] = created", "result[node.hole] = created", TPT, "hole off by one"),
    mu("TP05", TP, "      for (prop, value) in node.styles:\n        r.setStyle(created, prop, value)", "      for (prop, value) in node.styles:\n        discard", TPT, "template styles dropped"),
    # ---- ui.nim ----------------------------------------------------------
    mu("UI01", UI, '"source", "track", "wbr",\n]', '"source", "track",\n]', UIT, "wbr not void"),
    mu("UI02", UI, 'attrName == "hydrate" or attrName == "needsId"', 'attrName == "hydrate"', UIT, "needsId flag"),
    mu("UI03", UI, "  of nnkIntLit .. nnkFloat128Lit: node.repr\n  else: \"\"", "  of nnkIntLit .. nnkFloat128Lit: \"\"\n  else: \"\"", UIT + PROV, "literalText int empty"),
    mu("UI04", UI, "  if isEventHandler(attrName):\n    return\n  if attrName == \"class\":", "  if attrName == \"class\":", UIT + PROV, "handler provenance"),
    mu("UI05", UI, 'file.startsWith(frameworkSourceRoot & "/")', 'file.startsWith(frameworkSourceRoot)', UIT, "framework prefix test"),
    mu("UI06", UI, "      if child.kind != nnkCommentStmt:\n        seenMarkup = true", "      seenMarkup = true", UIT, "comment before doctype"),
    mu("UI07", UI, "    of '\"': result.add \"&quot;\"\n    of '&': result.add \"&amp;\"\n    else: result.add c\n\nproc collectNode", "    of '\"': result.add \"&quot;\"\n    else: result.add c\n\nproc collectNode", UIT, "stream attr & unescaped"),
    mu("UI08", UI, '    if name in ["text", "raw", "fragment"]:\n      return true', '    if name in ["text", "fragment"]:\n      return true', UIT, "raw not markup statement"),
    mu("UI09", UI, '  of nnkWhileStmt: "while"', '  of nnkWhileStmt: "loop"', UIT, "while keyword in message"),
    mu("UI10", UI, "  for i in 1 ..< node.len:\n    if node[i].kind in {nnkExprEqExpr, nnkStmtList}:\n      return true\n\n  return false", "  for i in 1 ..< node.len:\n    if node[i].kind in {nnkExprEqExpr}:\n      return true\n\n  return false", UIT, "block call not element"),
    mu("UI11", UI, "  if accum.len > 0:\n    result.add(StreamOp(kind: sokStatic, text: accum))\n\n#", "  discard\n\n#", UIT, "coalesce drops trailing static"),
    mu("UI12", UI, "const markuplessControlFlow = {nnkWhileStmt, nnkTryStmt, nnkBlockStmt}", "const markuplessControlFlow = {nnkWhileStmt, nnkTryStmt}", UIT, "block markup check (pattern)"),
    mu("UI13", UI, 'tagParts.add(newStrLitNode(if isVoid: " />" else: ">"))', 'tagParts.add(newStrLitNode(if isVoid: ">" else: ">"))', UIT, "ssr void self-close"),
    mu("UI14", UI, '          error("use the typed record = true/false directive", arg)\n        let authoredVal = arg[1]\n        # Only raw string literals were validated by inputPrivacy. Other\n        # forms, including dollar-prefix literals, need the exact value guard.\n        let attrVal = if authoredVal.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:\n            checkedPrivacyValue(privacy, htmlTag, attrName, authoredVal)\n          else: authoredVal\n        if attrName != "record"', '          discard\n        let authoredVal = arg[1]\n        # Only raw string literals were validated by inputPrivacy. Other\n        # forms, including dollar-prefix literals, need the exact value guard.\n        let attrVal = if authoredVal.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:\n            checkedPrivacyValue(privacy, htmlTag, attrName, authoredVal)\n          else: authoredVal\n        if attrName != "record"', UIT, "ssr data-isonim-record allowed"),
    mu("UI15", UI, "  if value: \"true\" else: \"false\"", "  if value: \"true\" else: \"\"", UIT, "record false empty"),
    # ---- vocabulary.nim --------------------------------------------------
    mu("VO01", VO, "    if c == '_':\n      result.add('-')", "    if c == '_':\n      result.add('_')", VOT, "attr _ not canonical"),
    mu("VO02", VO, "      if t.allowedParents.len == 0:\n        return true", "      if t.allowedParents.len == 0:\n        return false", VOT, "no parents means none allowed"),
    mu("VO03", VO, "  # Unknown children are reported by hasTag; nesting says nothing about them.\n  return true", "  # Unknown children are reported by hasTag; nesting says nothing about them.\n  return false", VOT, "unknown child nesting"),
    mu("VO04", VO, "return (if f.code.len > 0: f.code else: DefaultForbiddenCode)", "return DefaultForbiddenCode", VOT, "forbidden code ignored"),
    mu("VO05", VO, "      let cost = if a[i - 1] == b[j - 1]: 0 else: 1", "      let cost = if a[i - 1] == b[j - 1]: 0 else: 2", VOT, "substitution cost 2"),
    mu("VO06", VO, "    if best < 0 or d < best:", "    if best < 0 or d <= best:", VOT, "nearest ties pick last"),
    mu("VO07", VO, "  for p in t.allowedParents:\n    if p.len > 0:\n      return false\n  return true", "  for p in t.allowedParents:\n    if p.len >= 0:\n      return false\n  return true", VOT, "document-root-only never"),
    mu("VO08", VO, "  if t.nestingAlternative.len > 0:\n    result.add", "  if t.nestingAlternative.len > 1000:\n    result.add", VOT, "nesting alternative omitted"),
    mu("VO09", VO, "  for attr in attrs:\n    if attr != \"class\" and v.attrKind(tag, attr) == akUnknown:", "  for attr in attrs:\n    if v.attrKind(tag, attr) == akUnknown:", VOT, "class attr checked"),
    mu("VO10", VO, "  if parentKnown and not v.allowedChild(parentTag, tag):", "  if not v.allowedChild(parentTag, tag):", VOT, "parentKnown ignored"),
    mu("VO11", VO, "  if not v.tagAllowsAnyStyle(tag):", "  if v.tagAllowsAnyStyle(tag):", VOT, "anyStyle inverted"),
    mu("VO12", VO, "      allowed.add(\"the top level\")", "      allowed.add(\"''\")", VOT, "top-level parent named"),
    mu("VO13", VO, "      return a.kind\n      return akUnknown", "      return a.kind", VOT, "attrKind continues past tag (equiv?)"),
    # ---- components.nim --------------------------------------------------
    mu("CO01", CO, "let canKeep = newItems.len > 0 and currentItems.len > 0", "let canKeep = false", COT, "keyed rows never kept"),
    mu("CO02", CO, "          `val=`(indexSignals[oldIdx], i)\n", "", COT, "kept row index not updated"),
    mu("CO03", CO, "      for i in countdown(oldLen - 1, newLen):\n        renderer.removeChild(parent, currentNodes[i])", "      for i in countdown(oldLen - 1, newLen):\n        discard", COT, "indexEach shrink keeps nodes"),
    mu("CO04", CO, "    for i in 0 ..< updateLen:\n      `val=`(itemSignals[i], newItems[i])", "    for i in 0 ..< updateLen:\n      discard", COT, "indexEach no in-place update"),
    mu("CO05", CO, "    if newState == currentState and hasNode:\n      return", "    if newState == currentState and hasNode:\n      discard", COT, "show rebuilds same branch"),
    mu("CO06", CO, "    for i, dispose in itemDisposers:\n      if not retained[i]: dispose()", "    for i, dispose in itemDisposers:\n      discard", COT, "removed rows not disposed"),
]

EQUIVALENT = {
    "SP16": "the token read from a lone `$` is \"\" either way",
    "TW02": "the extractor never records a unit for an empty value",
    "TW06": "the extractor records a unit only for a value it stripped `px` from",
    "TR04": "`on = \"...\"` is written as the attribute either way; nothing else compiles",
    "TR09": "a char literal renders the same DOM as static or as an effect",
    "UI03": "numeric attribute values do not compile in string or client mode",
    "UI04": "no `on*` name is `class`, `style` or a style property",
    "VO13": "differs only for a vocabulary that lists the same tag twice",
}
KNOWN_SURVIVORS = {
    "TR03": "defect: `$\"...\"` style values are recorded with an empty value",
    "UI05": "observable only in an editor build with project code under src/isonim_*",
}


def run(cmd, log):
    t0 = time.time()
    try:
        p = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True,
                           timeout=TIMEOUT, cwd=ROOT)
        rc, out = p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired as e:
        rc, out = 124, "TIMEOUT\n" + str(e.stdout or "") + str(e.stderr or "")
    log.write(f"$ {cmd}\n{out}\n[exit {rc} in {time.time() - t0:.1f}s]\n")
    return rc, out


def main(only):
    out_dir = os.path.join(ROOT, "build", "dsl-mutants")
    os.makedirs(os.path.join(out_dir, "logs"), exist_ok=True)
    # A suite that fails unmutated would "kill" every mutant it runs on.
    selected = [m for m in MUTANTS if not only or m["id"] in only]
    needed = sorted({t for m in selected for t in m["tests"]})
    with open(os.path.join(out_dir, "logs", "_unmutated.log"), "w") as log:
        broken = [name for name in needed if run(TESTS[name], log)[0] != 0]
    if broken:
        print("suites failing without a mutant (see logs/_unmutated.log): " +
              " ".join(broken))
        return 2
    results = {}
    for mut in selected:
        mid = mut["id"]
        path = os.path.join(ROOT, mut["file"])
        src = open(path).read()
        if src.count(mut["old"]) != 1:
            results[mid] = {"status": "bad-pattern", "count": src.count(mut["old"])}
            print(f"{mid}: BAD PATTERN", flush=True)
            continue
        t0 = time.time()
        status, by = "survived", None
        with open(os.path.join(out_dir, "logs", mid + ".log"), "w") as log:
            try:
                open(path, "w").write(src.replace(mut["old"], mut["new"]))
                for name in mut["tests"]:
                    rc, out = run(TESTS[name], log)
                    if rc != 0:
                        compiled = "[OK]" in out or "[FAILED]" in out
                        status = "killed" if compiled or "Error:" not in out else "killed-compile"
                        by = name
                        break
            finally:
                open(path, "w").write(src)
        results[mid] = {"status": status, "by": by, "file": mut["file"],
                        "desc": mut["desc"], "secs": round(time.time() - t0)}
        print(f"{mid}: {status} {by or ''} ({results[mid]['secs']}s)", flush=True)
    json.dump(results, open(os.path.join(out_dir, "results.json"), "w"), indent=1)
    ran = [k for k, v in results.items() if v["status"] != "bad-pattern"]
    killed = [k for k in ran if results[k]["status"].startswith("killed")]
    survived = [k for k in ran if results[k]["status"] == "survived"]
    unexpected = [k for k in survived if k not in EQUIVALENT and k not in KNOWN_SURVIVORS]
    bad = [k for k, v in results.items() if v["status"] == "bad-pattern"]
    print(f"mutants {len(ran)}, killed {len(killed)}, survived {len(survived)} "
          f"(equivalent {len([k for k in survived if k in EQUIVALENT])}, "
          f"known {len([k for k in survived if k in KNOWN_SURVIVORS])}, "
          f"unexpected {len(unexpected)}: {' '.join(unexpected)})")
    if bad:
        print("patterns no longer found (update the mutant): " + " ".join(bad))
    return 1 if unexpected or bad else 0


if __name__ == "__main__":
    sys.exit(main(set(sys.argv[1:])))
