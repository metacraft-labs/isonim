"""Real native inspector source transactions against private files/Nim/SSR builds.

No storage, patcher, adapter, compiler or worker is mocked. The project fixture's
compile-time assertion deliberately rejects one valid CSS width, exercising
rollback after an actual compiler failure rather than a fabricated failure result.
Browser authentication and mounted gestures are covered by the registered route
and full GUI suites; this file verifies the authoritative native transaction.
"""
import json
import hashlib
import re
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parent.parent

class InspectorSourceTransactionTests(unittest.TestCase):
    def setUp(self):
        self.directory = Path(tempfile.mkdtemp(prefix="inspector-native-", dir=os.environ.get("ISONIM_POPUP_ARTIFACTS")))
        self.project = self.directory / "project"
        shutil.copytree(REPO / "tests/fixtures/editor_inspector_project", self.project)
        self.binary = REPO / "build/bin/isonim-review"
        self.env = {**os.environ, "ISONIM_SOURCE_FRAMEWORK": str(REPO)}
        build = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                                env=self.env, capture_output=True, text=True, timeout=70)
        (self.directory / "initial-build.log").write_text(build.stdout + build.stderr)
        self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
        self.source = self.project / "stories.nim"
        self.catalog = self.project / ".isonim/catalog.json"
        self.original = self.source.read_bytes()
        self.original_catalog = self.catalog.read_bytes()

    def metadata(self):
        result = subprocess.run([str(self.binary), "source-project", str(self.project), "--describe"],
                                env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout)["editableStyles"]

    def request(self, target="action", property="width", value="240px"):
        entry = next(entry for entry in self.metadata() if entry["elementId"] == target and property in entry["values"])
        return {"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                "schemaKey": entry["key"], "target": entry["elementId"], "storyId": entry["storyId"],
                "property": property, "value": value, "expectedValue": entry["values"][property],
                "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440}

    def operate(self, request, expected=0):
        payload = self.directory / "request.json"
        payload.write_text(json.dumps(request))
        result = subprocess.run([str(self.binary), "source-project", str(self.project), str(payload)],
                                env=self.env, capture_output=True, text=True, timeout=120)
        (self.directory / "operation.log").write_text(result.stdout + result.stderr)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def unchanged(self):
        self.assertEqual(self.source.read_bytes(), self.original)
        self.assertEqual(self.catalog.read_bytes(), self.original_catalog)
        self.assertFalse((self.project / ".isonim/source-transaction.json").exists())

    def test_equal_literal_validates_real_source_without_write_or_build(self):
        request = self.request(value="120px")
        # Temporarily make the actual project compiler entry unavailable. A
        # validated no-op must not invoke it or publish/write anything.
        build_entry = self.project / "build_catalog.py"
        parked_entry = self.project / "build_catalog.py.parked"
        build_entry.rename(parked_entry)
        before_times = (self.source.stat().st_mtime_ns, self.catalog.stat().st_mtime_ns)
        try:
            result = self.operate(request)
        finally:
            parked_entry.rename(build_entry)
        self.assertTrue(result["ok"])
        self.assertTrue(result["sourceEdit"]["unchanged"])
        self.assertEqual(result["sourceEdit"]["before"], "120px")
        self.assertEqual(result["sourceEdit"]["after"], "120px")
        self.assertEqual((self.source.stat().st_mtime_ns, self.catalog.stat().st_mtime_ns), before_times)
        self.unchanged()
        external = self.original.replace(b"width:120px", b"width:121px")
        self.source.write_bytes(external)
        refused = self.operate(request, expected=4)
        self.assertFalse(refused["ok"])
        self.assertIn("Source changed", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), external)
        self.assertEqual(self.catalog.read_bytes(), self.original_catalog)
        self.assertFalse((self.project / ".isonim/source-transaction.json").exists())

    def test_distinct_declared_targets_and_properties_compile_and_persist(self):
        for target, property, value in [("action", "width", "240px"),
                                          ("secondary-action", "height", "64px"),
                                          ("alternate-action", "background-color", "#abcdef80")]:
            with self.subTest(target=target, property=property):
                result = self.operate(self.request(target, property, value))
                self.assertTrue(result["ok"])
                metadata = next(row for row in result["editableStyles"] if row["elementId"] == target)
                self.assertEqual(metadata["values"][property], value)
                self.assertEqual(json.loads(self.catalog.read_text()), result["catalog"])
                rendered = next(story["documentHtml"] for story in result["catalog"]["stories"]
                                if story["group"] + " / " + story["name"] == metadata["storyId"])
                self.assertIn(value, rendered)
                self.assertNotIn("<rawHtml>", rendered)
        self.assertIn("#action { width:240px; height:48px;", self.source.read_text())
        self.assertIn("#secondary-action { width:160px; height:64px;", self.source.read_text())

    def test_real_compiler_failure_restores_exact_source_and_published_catalog(self):
        result = self.operate(self.request(value="777px"), expected=4)
        self.assertFalse(result["ok"])
        self.assertIn("AssertionDefect", result["diagnostic"])
        self.unchanged()

    def test_project_cache_recompiles_edits_failure_retry_and_isolates_copies(self):
        self.operate(self.request(value="130px"))
        self.assertIn("width:130px;", self.catalog.read_text())
        before_source, before_catalog = self.source.read_bytes(), self.catalog.read_bytes()
        self.operate(self.request(value="777px"), expected=4)
        self.assertEqual(self.source.read_bytes(), before_source)
        self.assertEqual(self.catalog.read_bytes(), before_catalog)
        self.operate(self.request(value="140px"))
        self.assertIn("width:140px;", self.catalog.read_text())
        other = self.directory / "other-project"
        shutil.copytree(REPO / "tests/fixtures/editor_inspector_project", other)
        build = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(other)],
                                env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
        self.assertIn("width:120px;", (other / ".isonim/catalog.json").read_text())
        first_cache, other_cache = self.project / ".isonim/native-cache", other / ".isonim/native-cache"
        self.assertTrue(first_cache.is_dir() and other_cache.is_dir())
        self.assertNotEqual(first_cache.resolve(), other_cache.resolve())
        first_objects = {item.name: item for item in first_cache.glob("*.o")}
        other_objects = {item.name: item for item in other_cache.glob("*.o")}
        common = first_objects.keys() & other_objects.keys()
        self.assertTrue(common)
        for name in common:
            self.assertNotEqual(first_objects[name].stat().st_ino, other_objects[name].stat().st_ino)

    def test_stale_source_hash_does_not_overwrite_a_human_edit(self):
        request = self.request()
        self.source.write_bytes(self.original + b"\n# independent human edit\n")
        human = self.source.read_bytes()
        result = self.operate(request, expected=4)
        self.assertIn("Source changed", result["diagnostic"])
        self.assertEqual(self.source.read_bytes(), human)
        self.assertEqual(self.catalog.read_bytes(), self.original_catalog)

    # spec:isonim issue 2026-11-15-edit-target-at-width-ignores-important-and-
    # never-targets-a-rule-in-layer, round 2: the worker writes with the
    # preview's answers for the stylesheet's conditions, describes each
    # declaration for every combination of them, and says why it refuses.
    def conditional(self, block):
        self.source.write_bytes(self.original.replace(b"#secondary-action {", block + b"\n#secondary-action {", 1))
        build = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                               env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
        self.original = self.source.read_bytes()
        self.original_catalog = self.catalog.read_bytes()
        return next(entry for entry in self.metadata() if entry["elementId"] == "action")

    def attempt(self, request):
        payload = self.directory / "request.json"
        payload.write_text(json.dumps(request))
        result = subprocess.run([str(self.binary), "source-project", str(self.project), str(payload)],
                                env=self.env, capture_output=True, text=True, timeout=120)
        (self.directory / "operation.log").write_text(result.stdout + result.stderr)
        return json.loads(result.stdout)

    def test_a_dark_mode_rule_is_written_as_the_preview_answers(self):
        dark = b"@media (prefers-color-scheme: dark) { #action { width:60px; } }"
        pristine = self.original
        entry = self.conditional(dark)
        condition = "@media (prefers-color-scheme: dark)"
        self.assertEqual(entry["conditions"]["width"], [condition])
        cases = {json.dumps(case["answers"]): case for case in entry["cases"]["width"]}
        light, darker = cases[json.dumps({condition: False})], cases[json.dumps({condition: True})]
        self.assertEqual((light["value"], light["edit"]), ("120px", ""))
        self.assertEqual((darker["value"], darker["edit"]), ("60px", ""))
        # Offered: a value is stated, so the row is never "no owner".
        self.assertIn("width", entry["values"])
        request = {"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                   "schemaKey": entry["key"], "target": "action", "storyId": entry["storyId"],
                   "property": "width", "value": "150px", "expectedSourceHash": entry["sourceHash"],
                   "viewportWidth": 1440}
        # Without the preview's answer it cannot be told; the reason says why.
        refused = self.attempt({**request, "expectedValue": "120px"})
        self.assertFalse(refused["ok"])
        self.assertIn("prefers-color-scheme: dark", refused["diagnostic"])
        self.assertIn("not known", refused["diagnostic"])
        self.unchanged()
        # A dark preview writes the dark rule.
        written = self.attempt({**request, "expectedValue": "60px", "conditions": {condition: True}})
        self.assertTrue(written["ok"], written)
        self.assertEqual(self.source.read_bytes(), self.original.replace(dark, dark.replace(b"width:60px", b"width:150px")))
        # A light preview, from there, writes the base rule.
        self.original = pristine
        entry = self.conditional(dark)
        written = self.attempt({**request, "expectedSourceHash": entry["sourceHash"],
                                "expectedValue": "120px", "conditions": {condition: False}})
        self.assertTrue(written["ok"], written)
        self.assertEqual(self.source.read_bytes(), self.original.replace(b"#action { width:120px;", b"#action { width:150px;"))

    def test_a_refused_write_states_the_writers_reason(self):
        # A side under an `!important` shorthand in the same rule: the row
        # states the reason, and the act refuses with it, nothing written.
        self.original = self.original.replace(b"#action { width:120px; height:48px; padding:8px;",
                                              b"#action { width:120px; height:48px; padding:8px !important;", 1)
        entry = self.conditional(b"")
        self.assertIn("would still decide it", entry["edits"]["padding-right"])
        self.assertIn("`!important` `padding`", entry["edits"]["padding-right"])
        refused = self.attempt({"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                                "schemaKey": entry["key"], "target": "action", "storyId": entry["storyId"],
                                "property": "padding-right", "value": "9px",
                                "expectedValue": entry["values"]["padding-right"],
                                "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440})
        self.assertFalse(refused["ok"])
        self.assertIn("would still decide it", refused["diagnostic"])
        self.unchanged()
        # A rule under a condition no answer covers: stated, not "no owner".
        self.original = self.original.replace(b"padding:8px !important;", b"padding:8px;").replace(b"\n\n#secondary-action {", b"\n#secondary-action {", 1)
        entry = self.conditional(b"@container (min-width: 1px) { #action { width:60px; } }")
        self.assertIn("width", entry["values"])
        self.assertIn("@container (min-width: 1px)", entry["edits"]["width"])
        refused = self.attempt({"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                                "schemaKey": entry["key"], "target": "action", "storyId": entry["storyId"],
                                "property": "width", "value": "150px", "expectedValue": entry["values"]["width"],
                                "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440})
        self.assertFalse(refused["ok"])
        self.assertIn("@container (min-width: 1px)", refused["diagnostic"])
        self.unchanged()

    # Round 3 (N2): a px width condition is decided from the preview's width,
    # not asked of the preview, so it does not count towards the 6-condition
    # cap; the catalog states its cases per range of widths.
    def test_px_breakpoints_are_cases_by_width_and_never_reach_the_cap(self):
        blocks = b"".join(b"@media (max-width: %dpx) { #action { width:%dpx; } }\n" % (1300 - 100 * i, 61 + i)
                          for i in range(7))
        entry = self.conditional(blocks.rstrip(b"\n"))
        self.assertEqual(entry["conditions"]["width"], [])
        self.assertEqual(entry["edits"]["width"], "")
        rows = entry["cases"]["width"]
        def case(width):
            found = [row for row in rows if row["minWidth"] <= width and (row["maxWidth"] < 0 or width <= row["maxWidth"])]
            self.assertEqual(len(found), 1, (width, rows))
            return found[0]
        self.assertEqual(case(1440)["value"], "120px")
        self.assertEqual(case(1301)["value"], "120px")
        self.assertEqual(case(1300)["value"], "61px")
        self.assertEqual(case(650)["value"], "67px")
        # The ranges are what the width decides: 8 of them, not 2^7 rows.
        self.assertEqual(len(rows), 8)
        # Shown only through a case: the cases disagree, so no value of its own.
        self.assertEqual(entry["values"]["width"], "")
        request = {"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                   "schemaKey": entry["key"], "target": "action", "storyId": entry["storyId"],
                   "property": "width", "value": "150px", "expectedSourceHash": entry["sourceHash"]}
        # An answer for a px width condition is not used (round 4, O1): the
        # width decides it, so this still writes the base rule at 1440px.
        written = self.attempt({**request, "expectedValue": "120px", "viewportWidth": 1440,
                                "conditions": {"@media (max-width: 1300px)": True}})
        self.assertTrue(written["ok"], written)
        self.assertEqual(self.source.read_bytes(), self.original.replace(b"#action { width:120px;", b"#action { width:150px;"))

    def test_more_conditions_than_the_preview_answers_are_stated_with_no_value(self):
        preludes = [b"@media (prefers-color-scheme: dark)", b"@media (prefers-reduced-motion: reduce)",
                    b"@media (hover: none)", b"@media (orientation: portrait)", b"@supports (display: grid)",
                    b"@supports (gap: 1px)", b"@media (max-width: 50em)"]
        entry = self.conditional(b"\n".join(p + b" { #action { width:60px; } }" for p in preludes))
        self.assertEqual(entry["values"]["width"], "")
        self.assertIn("7 conditions", entry["edits"]["width"])
        self.assertIn("only the preview can answer", entry["edits"]["width"])
        self.assertNotIn("width", entry["cases"])

    # Round 3 (N1): the answers are bounded, and refused with the reason.
    def test_condition_answers_are_bounded(self):
        entry = self.metadata()[0]
        entry = next(e for e in self.metadata() if e["elementId"] == "action")
        request = {"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                   "schemaKey": entry["key"], "target": "action", "storyId": entry["storyId"],
                   "property": "width", "value": "150px", "expectedValue": entry["values"]["width"],
                   "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440}
        for conditions, why in [({"@layer base": True}, "@media or @supports"),
                                ({"@media print": "yes"}, "true or false"),
                                ({"@media (min-width: %dpx)" % i: True for i in range(65)}, "at most 64"),
                                ({"@media " + "(min-width: 1px) and " * 30: True}, "512 bytes"),
                                ([], "object")]:
            refused = self.attempt({**request, "conditions": conditions})
            self.assertFalse(refused["ok"])
            self.assertIn("Invalid inspector source conditions", refused["diagnostic"])
            self.assertIn(why, refused["diagnostic"])
            self.unchanged()
        # Within the bounds, answers that name nothing in the sheet are harmless.
        written = self.attempt({**request, "conditions": {"@media (min-width: %dpx)" % i: True for i in range(64)}})
        self.assertTrue(written["ok"], written)

    # Round 3 (N4): an @supports answer is what lets this edit be written.
    def test_an_supports_answer_writes_the_supported_rule(self):
        block = b"@supports (display: grid) { #action { width:60px; } }"
        entry = self.conditional(block)
        condition = "@supports (display: grid)"
        self.assertEqual(entry["conditions"]["width"], [condition])
        request = {"command": "inspector-edit", "commandId": "native-acceptance", "expectedRevision": 0,
                   "schemaKey": entry["key"], "target": "action", "storyId": entry["storyId"],
                   "property": "width", "value": "150px", "expectedValue": "60px",
                   "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440,
                   "conditions": {condition: True}}
        written = self.attempt(request)
        self.assertTrue(written["ok"], written)
        self.assertEqual(self.source.read_bytes(), self.original.replace(block, block.replace(b"width:60px", b"width:150px")))

    def test_stale_declaration_value_is_independently_rejected(self):
        request = self.request()
        request["expectedValue"] = "999px"
        result = self.operate(request, expected=4)
        self.assertEqual(result["diagnostic"], "Authored property changed before this edit.")
        self.unchanged()

    def test_unsupported_schema_target_story_and_property_are_refused(self):
        for key, value in [("schemaKey", "unsupported"), ("target", "secondary-action"),
                            ("storyId", "Alternate / default ready"), ("property", "unknown-property")]:
            with self.subTest(key=key):
                request = self.request()
                request[key] = value
                result = self.operate(request, expected=4)
                self.assertFalse(result["ok"])
                self.unchanged()

    def test_invalid_value_delimiters_and_non_finite_numeric_are_refused(self):
        for value in ["NaNpx", "Infinitypx", "infpx", "1e999px", "20", "NaN", "Infinity", "20px; color:red", "20px}\necho 1", '20px"""']:
            with self.subTest(value=value):
                result = self.operate(self.request(value=value), expected=4)
                self.assertFalse(result["ok"])
                self.unchanged()

    def test_percentage_hue_cannot_publish_source(self):
        result = self.operate(self.request(property="background-color", value="hsl(10%,50%,50%)"), expected=4)
        self.assertFalse(result["ok"])
        self.unchanged()

    def test_finite_color_functions_compile_and_restore_exact_source(self):
        for value in ["rgb(18, 52, 86)", "rgba(18, 52, 86, 0.5)",
                      "rgb(10% 20% 30% / 50%)", "hsl(120deg, 50%, 25%)",
                      "rgba(18,52,86)", "hsla(120,50%,25%)", "hsl(10 50 50)"]:
            self.operate(self.request(property="background-color", value=value))
            self.assertIn("background-color:" + value.lower() + ";", self.source.read_text())
            self.assertIn(value.lower(), self.catalog.read_text())
        self.operate(self.request(property="background-color", value="#112233"))
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_malformed_and_non_finite_color_functions_never_publish_source(self):
        for value in ["rgb(NaN, 2, 3)", "rgba(1, 2, 3, Infinity)", "rgb(1e999, 2, 3)",
                      "rgb(1, 2)", "rgb(1, 2, 3)junk", "hsl(10, junk, 20%)",
                      "rgb(10%,20,30)", "RGB(NaN,2,3)"]:
            with self.subTest(value=value):
                result = self.operate(self.request(property="background-color", value=value), expected=4)
                self.assertFalse(result["ok"])
                self.unchanged()

    def test_unknown_paths_malformed_types_and_missing_fields_are_refused(self):
        for key, value in [("file", "../other.nim"), ("value", True), ("expectedSourceHash", 42),
                            ("viewportWidth", "1440"), ("expectedRevision", None)]:
            with self.subTest(key=key):
                request = self.request()
                request[key] = value
                self.assertFalse(self.operate(request, expected=4)["ok"])
                self.unchanged()
        request = self.request()
        del request["property"]
        self.assertFalse(self.operate(request, expected=4)["ok"])
        self.unchanged()

    def test_manifest_source_path_cannot_escape_or_traverse_a_symlink(self):
        manifest_path = self.project / ".isonim/source-project.json"
        manifest = json.loads(manifest_path.read_text())
        request = self.request()
        outside = self.directory / "outside.nim"
        outside.write_bytes(self.original)
        for path in ["../outside.nim", "alias.nim"]:
            with self.subTest(path=path):
                if path == "alias.nim": (self.project / path).symlink_to(outside)
                manifest["editableStyles"][0]["file"] = path
                manifest_path.write_text(json.dumps(manifest))
                self.assertFalse(self.operate(request, expected=4)["ok"])
                self.unchanged()
                self.assertEqual(outside.read_bytes(), self.original)

    def test_provider_background_effective_owner_real_css_compile_restore_and_refusal(self):
        # Actual source/native/compiler transactions; Chromium computes the CSS
        # from each compiled catalog. setContent isolates CSS ownership from UI
        # selection overlays; mounted source GUI separately exercises the editor.
        manifest_path = self.project / ".isonim/source-project.json"
        manifest = json.loads(manifest_path.read_text())
        manifest.pop("editableStyles")
        manifest["editableStyleSources"] = [{"file":"stories.nim", "const":"cardStyles",
            "properties":["background", "background-color"]}]
        manifest_path.write_text(json.dumps(manifest))
        # The native adapter publishes compact catalog JSON. This project's
        # real producer uses the identical representation so exact-byte undo
        # checks compare a settled publication, not its initial trailing LF.
        producer = self.project / "build_catalog.py"
        producer.write_text(producer.read_text().replace("sys.stdout.write(rendered.stdout)",
            'sys.stdout.write(json.dumps(json.loads(rendered.stdout), separators=(",", ":")))'))
        template = self.source.read_text().replace('doAssert "width:777px" notin cardStyles',
            'doAssert "width:777px" notin cardStyles\n  doAssert "#010203" notin cardStyles')
        computed = []
        def compile_case(css, label):
            source = re.sub(r"#action \{[^}]*\}", "#action { " + css + " }", template, count=1)
            self.source.write_text(source)
            built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                env=self.env, capture_output=True, text=True, timeout=70)
            (self.directory / (label + "-build.log")).write_text(built.stdout + built.stderr)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
            return self.source.read_bytes(), self.catalog.read_bytes()
        def capture(label, expected):
            catalog = json.loads(self.catalog.read_text())
            html = next(story["documentHtml"] for story in catalog["stories"] if story["group"] == "Card")
            computed.append({"label":label,"html":html,"expected":expected})
        for ordinal, (css, owner, expected) in enumerate([
            ("background-color:#112233; background:#445566;", "background", "#445566"),
            ("background:#445566; background-color:#112233;", "background-color", "#112233"),
            ("background:linear-gradient(red,blue); background-color:#112233;", "background-color", "#112233"),
            ("background:#445566;", "background", "#445566"),
            ("background-color:#112233; background:#445566;", "background", "#445566")]):
            with self.subTest(css=css):
                manifest["editableStyleSources"][0]["properties"] = ["background"] if ordinal == 4 else ["background", "background-color"]
                manifest_path.write_text(json.dumps(manifest))
                original, catalog_before = compile_case(css, "positive-" + str(ordinal))
                entry = next(row for row in self.metadata() if row["elementId"] == "action")
                self.assertEqual(entry["values"]["background-color"], expected)
                self.assertEqual(entry["sourceDeclarations"]["background-color"]["property"], owner)
                capture("positive-before-" + str(ordinal), expected)
                request = self.request(property="background-color", value="#abcdef")
                changed = self.operate(request)
                self.assertTrue(changed["ok"])
                self.assertEqual(self.source.read_bytes(), original.replace((owner + ":" + expected).encode(),
                    (owner + ":#abcdef").encode(), 1))
                capture("positive-after-" + str(ordinal), "#abcdef")
                restored = self.operate(self.request(property="background-color", value=expected))
                self.assertTrue(restored["ok"])
                self.assertEqual(self.source.read_bytes(), original)
                self.assertEqual(self.catalog.read_bytes(), catalog_before)
                capture("positive-native-undo-" + str(ordinal), expected)
                failed = self.operate(self.request(property="background-color", value="#010203"), expected=4)
                self.assertFalse(failed["ok"])
                self.assertIn("AssertionDefect", failed["diagnostic"])
                self.assertEqual(self.source.read_bytes(), original)
                self.assertEqual(self.catalog.read_bytes(), catalog_before)
        manifest["editableStyleSources"][0]["properties"] = ["background", "background-color"]
        manifest_path.write_text(json.dumps(manifest))
        compile_case("background-color:#112233;", "admitted-baseline")
        stale_capability = self.request(property="background-color", value="#abcdef")
        for ordinal, (css, expected) in enumerate([
            ("background-color:#112233; background:#445566 !important;", "#445566"),
            ("background-color:#112233; background:#445566; background:#778899;", "#778899"),
            ("background-color:#112233; background:linear-gradient(red,blue);", "transparent"),
            ("background:#445566; background-color:#112233 !important;", "#112233"),
            ("background-color:#112233; background-color:#445566;", "#445566"),
            ("background-color:#112233; } @media(min-width:100px) { #action { background:#445566;", "#445566")]):
            for allowed in [["background-color"], ["background", "background-color"]]:
                with self.subTest(css=css, allowed=allowed):
                    manifest["editableStyleSources"][0]["properties"] = allowed
                    manifest_path.write_text(json.dumps(manifest))
                    original, catalog_before = compile_case(css, "refused-" + str(ordinal))
                    self.assertFalse(any(row["elementId"] == "action" and "background-color" in row["values"]
                        for row in self.metadata()))
                    request = {**stale_capability, "expectedSourceHash":hashlib.sha1(original).hexdigest().upper()}
                    self.assertFalse(self.operate(request, expected=4)["ok"])
                    self.assertEqual(self.source.read_bytes(), original)
                    self.assertEqual(self.catalog.read_bytes(), catalog_before)
                    self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
                    capture("refused-" + str(ordinal) + "-" + str(len(allowed)), expected)
        manifest["editableStyleSources"][0]["properties"] = ["background"]
        manifest_path.write_text(json.dumps(manifest))
        original, catalog_before = compile_case("background:#445566; background-color:#112233;", "projection-only-owner")
        self.assertFalse(any(row["elementId"] == "action" for row in self.metadata()))
        request = {**stale_capability,"expectedSourceHash":hashlib.sha1(original).hexdigest().upper()}
        self.assertFalse(self.operate(request, expected=4)["ok"])
        self.assertEqual(self.source.read_bytes(), original)
        self.assertEqual(self.catalog.read_bytes(), catalog_before)
        capture("projection-only-winning-longhand","#112233")
        # Current-origin attribution is checked on real SSR inline/conditional
        # owners, not only synthetic catalog rows. Explicit bindings retain the
        # separately executed original source-transaction tests above.
        manifest["editableStyleSources"][0]["properties"] = ["width"]
        manifest_path.write_text(json.dumps(manifest))
        for ordinal, (css, inline, expected, allowed) in enumerate([
            ("width:40px;", True, "60px", False),
            ("width:40px; } @media(min-width:100px) { #action { width:60px;", False, "60px", False),
            ("width:40px; } #action:hover { width:60px;", False, "40px", False),
            ("width:40px; } @media(min-width:100px) { #other { width:60px;", False, "40px", True)]):
            base_template = template
            if inline:
                template = template.replace('button(id = target, `data-isonim-element-id` = target)',
                    'button(id = target, `data-isonim-element-id` = target, style = "width:60px")')
            original, catalog_before = compile_case(css,"attribution-" + str(ordinal))
            template = base_template
            capture("attribution-before-" + str(ordinal), expected)
            computed[-1]["property"] = "width"
            entries = [row for row in self.metadata() if row["elementId"] == "action" and "width" in row["values"]]
            self.assertEqual(bool(entries), allowed)
            if allowed:
                self.operate(self.request(property="width",value="64px"))
                capture("attribution-safe-after","64px")
                computed[-1]["property"] = "width"
                self.operate(self.request(property="width",value="40px"))
                capture("attribution-safe-undo","40px")
                computed[-1]["property"] = "width"
            else:
                request = {**stale_capability,"property":"width","value":"64px",
                    "expectedValue":"40px","expectedSourceHash":hashlib.sha1(original).hexdigest().upper()}
                self.assertFalse(self.operate(request, expected=4)["ok"])
            self.assertEqual(self.source.read_bytes(), original)
            self.assertEqual(self.catalog.read_bytes(), catalog_before)
        self.check_compiled_css(computed)
        self.assertEqual(len(json.loads((self.directory / "computed-proof.json").read_text())), 34)

    def check_compiled_css(self, rows, prefix="computed"):
        """Actual Chromium cascade over compiled HTML; no copied CSS evaluator.

        This isolates native capability/compiled style ownership from selection
        overlays. The registered real mounted suites cover editor interactions.
        """
        payload = self.directory / (prefix + "-input.json")
        payload.write_text(json.dumps(rows))
        script = r"""
import {chromium} from './node_modules/playwright/index.mjs';
import {readFileSync,writeFileSync} from 'node:fs';
import assert from 'node:assert/strict';
const env={...process.env};delete env.LD_LIBRARY_PATH;
const server=await chromium.launchServer({headless:true,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE,env});
const browser=await chromium.connect(server.wsEndpoint());
try {const page=await browser.newPage({viewport:{width:1440,height:900}});const proof=[];
for(const row of JSON.parse(readFileSync(process.argv[1],'utf8'))){await page.setContent(row.html);if(row.hover)await page.locator('#action').hover();
if(row.reset){const actual=await page.locator('#action').evaluate(node=>({width:getComputedStyle(node).width,background:getComputedStyle(node).backgroundColor}));assert.notEqual(actual.width,'40px',row.label);assert.equal(actual.background,'rgba(0, 0, 0, 0)',row.label);proof.push({label:row.label,actual});continue;}
if(row.exceptions){const actual=await page.locator('#action').evaluate(node=>({direction:getComputedStyle(node).direction,unicodeBidi:getComputedStyle(node).unicodeBidi}));assert.deepEqual(actual,{direction:'rtl',unicodeBidi:'isolate'},row.label);proof.push({label:row.label,actual});continue;}
const actual=await page.locator('#action').evaluate((node,property)=>getComputedStyle(node)[property],row.property||'backgroundColor');
const expected=await page.evaluate(({color,property})=>{const probe=document.createElement('div');probe.style[property]=color;document.body.appendChild(probe);const value=getComputedStyle(probe)[property];probe.remove();return value;},{color:row.expected,property:row.property||'backgroundColor'});
assert.equal(actual,expected,row.label);proof.push({label:row.label,actual,expected});}
writeFileSync(process.argv[2],JSON.stringify(proof,null,2));console.log('Actual compiled CSS cases:',proof.length);
}finally{await browser.close();await server.close();}
"""
        browser = subprocess.run([os.environ.get("ISONIM_SCENARIO_NODE", "node"), "--input-type=module", "-e", script,
            str(payload), str(self.directory / (prefix + "-proof.json"))], cwd=REPO, env=self.env,
            capture_output=True, text=True, timeout=70)
        (self.directory / (prefix + "-browser.log")).write_text(browser.stdout + browser.stderr)
        self.assertEqual(browser.returncode, 0, browser.stdout + browser.stderr)

    def test_provider_all_reset_refuses_false_origins_with_exact_source_catalog_and_exceptions(self):
        # Real native worker/SSR/compiler; the test adds declarations only to a
        # disposable project, including actual inline/ancestor/state subjects.
        manifest_path = self.project / ".isonim/source-project.json"
        manifest = json.loads(manifest_path.read_text())
        manifest.pop("editableStyles")
        manifest["editableStyleSources"] = [{"file":"stories.nim","const":"cardStyles",
            "properties":["width","background-color","direction","unicode-bidi","--panel"]}]
        manifest_path.write_text(json.dumps(manifest))
        producer = self.project / "build_catalog.py"
        producer.write_text(producer.read_text().replace("sys.stdout.write(rendered.stdout)",
            'sys.stdout.write(json.dumps(json.loads(rendered.stdout), separators=(",", ":")))'))
        template = self.source.read_text().replace('button(id = target, `data-isonim-element-id` = target)',
            'button(id = target, `data-isonim-element-id` = target, class = "panel", `data-kind` = "active")')
        template = template.replace('        main:', '        main(class = "host"):')
        template = template.replace('doAssert "width:777px" notin cardStyles',
            'doAssert "width:777px" notin cardStyles\n  doAssert "#010203" notin cardStyles')
        rows = []
        def setup(css, label, inline=False):
            text = re.sub(r"#action \{[^}]*\}", "#action { " + css + " }", template, count=1)
            if inline:
                text = text.replace('class = "panel", `data-kind` = "active")',
                    'class = "panel", `data-kind` = "active", style = "all:initial")')
            self.source.write_text(text)
            build = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                env=self.env,capture_output=True,text=True,timeout=70)
            (self.directory / (label + "-build.log")).write_text(build.stdout + build.stderr)
            self.assertEqual(build.returncode,0,build.stdout + build.stderr)
            return self.source.read_bytes(),self.catalog.read_bytes()
        def capture(label, **expected):
            html = next(story["documentHtml"] for story in json.loads(self.catalog.read_text())["stories"] if story["group"] == "Card")
            rows.append({"label":label,"html":html,**expected})
        base = "width:40px; background-color:#112233;"
        setup(base,"all-admission-baseline")
        valid = self.request(property="width",value="64px")
        for ordinal,(tail,inline,hover) in enumerate([
            (" all:initial;",False,False),
            ("",True,False),
            (" } @media(min-width:100px) { #action { all:initial;",False,False),
            (" } #action[data-kind=active] { all:initial;",False,False),
            (" } #action:hover { all:initial;",False,True),
            (" } .host #action { all:initial;",False,False)]):
            original,catalog_before = setup(base + tail,"all-refused-" + str(ordinal),inline)
            entries = [entry for entry in self.metadata() if entry["elementId"] == "action"]
            self.assertFalse(any("width" in entry["values"] or "background-color" in entry["values"] for entry in entries))
            request = {**valid,"expectedSourceHash":hashlib.sha1(original).hexdigest().upper()}
            self.assertFalse(self.operate(request,expected=4)["ok"])
            self.assertEqual(self.source.read_bytes(),original)
            self.assertEqual(self.catalog.read_bytes(),catalog_before)
            self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
            capture("all-refused-" + str(ordinal),reset=True,hover=hover)
        original,catalog_before = setup(base + " } .panel .other:hover { all:initial;","all-unrelated")
        self.operate(self.request(property="width",value="64px"))
        self.assertEqual(self.source.read_bytes(),original.replace(b"width:40px",b"width:64px",1))
        capture("all-unrelated-edit",expected="64px",property="width")
        self.operate(self.request(property="width",value="40px"))
        self.assertEqual(self.source.read_bytes(),original)
        self.assertEqual(self.catalog.read_bytes(),catalog_before)
        capture("all-unrelated-undo",expected="40px",property="width")
        original,catalog_before = setup("direction:rtl; unicode-bidi:isolate; all:initial;","all-exceptions")
        entries = [entry for entry in self.metadata() if entry["elementId"] == "action"]
        self.assertEqual(len(entries),1)
        self.assertEqual(entries[0]["values"],{"direction":"rtl","unicode-bidi":"isolate"})
        capture("all-nonreset-exceptions",exceptions=True)
        token_css = "width:40px; background-color:var(--panel); } :root { --panel:#112233; all:initial;"
        original,catalog_before = setup(token_css,"all-root-token")
        token = next(entry for entry in self.metadata() if entry["elementId"] == "action" and entry.get("tokenName") == "--panel")
        self.assertEqual(token["values"]["background-color"],"#112233")
        capture("all-root-token-before",expected="#112233")
        self.operate(self.request(property="background-color",value="#abcdef"))
        self.assertEqual(self.source.read_bytes(),original.replace(b"--panel:#112233",b"--panel:#abcdef",1))
        self.assertIn("background-color:var(--panel)",self.source.read_text())
        capture("all-root-token-edit",expected="#abcdef")
        self.operate(self.request(property="background-color",value="#112233"))
        self.assertEqual(self.source.read_bytes(),original)
        self.assertEqual(self.catalog.read_bytes(),catalog_before)
        capture("all-root-token-undo",expected="#112233")
        rejected = self.operate(self.request(property="background-color",value="#010203"),expected=4)
        self.assertIn("AssertionDefect",rejected["diagnostic"])
        self.assertEqual(self.source.read_bytes(),original)
        self.assertEqual(self.catalog.read_bytes(),catalog_before)
        self.check_compiled_css(rows,prefix="all-reset")
        self.assertEqual(len(json.loads((self.directory / "all-reset-proof.json").read_text())),12)
        print("All reset source transaction proof:",self.directory)

    def test_owned_binding_sidecar_revision_save_reload_and_source_isolation(self):
        sidecar = self.project / ".isonim/bindings.json"
        raw = json.dumps({"version": 1, "variableBindings": [
            {"elementId": "action", "propertyName": "background-color", "variableKey": "color/surface"}],
            "variableBindingHistory": [{"elementId": "action", "propertyName": "background-color",
                                        "variableKeys": ["color/surface"]}]})
        snapshot = subprocess.run([str(self.binary), "source-project", str(self.project), "--snapshot"],
                                  env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual(snapshot.returncode, 0, snapshot.stdout + snapshot.stderr)
        initial = json.loads(snapshot.stdout)
        self.assertEqual(initial["bindingSidecar"], "")
        saved = self.operate({"command": "bindings-save", "commandId": "binding-save",
                              "expectedBindingHash": initial["bindingHash"], "bindingSidecar": raw})
        self.assertTrue(saved["ok"])
        self.assertEqual(json.loads(sidecar.read_text()), json.loads(raw))
        self.assertEqual(saved["bindingHash"], hashlib.sha1(sidecar.read_bytes()).hexdigest().upper())
        self.unchanged()
        # Independent tab still carries the actual initial revision. It must
        # not overwrite the first tab's durable metadata with an empty set.
        before = sidecar.read_bytes()
        rejected = self.operate({"command": "bindings-save", "commandId": "second-tab",
                                  "expectedBindingHash": initial["bindingHash"],
                                  "bindingSidecar": json.dumps({"version": 1, "variableBindings": [],
                                                              "variableBindingHistory": []})}, expected=4)
        self.assertFalse(rejected["ok"])
        self.assertIn("Binding metadata changed", rejected["diagnostic"])
        self.assertEqual(sidecar.read_bytes(), before)
        self.unchanged()
        reloaded = subprocess.run([str(self.binary), "source-project", str(self.project), "--snapshot"],
                                    env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual(reloaded.returncode, 0)
        self.assertEqual(json.loads(json.loads(reloaded.stdout)["bindingSidecar"]), json.loads(raw))

    def test_binding_sidecar_rejects_escape_symlink_and_invalid_metadata(self):
        outside = self.directory / "outside-bindings.json"
        outside.write_text("do not overwrite")
        sidecar = self.project / ".isonim/bindings.json"
        sidecar.symlink_to(outside)
        request = {"command": "bindings-save", "commandId": "unsafe",
                    "expectedBindingHash": hashlib.sha1(b"").hexdigest().upper(),
                    "bindingSidecar": '{"version":1,"variableBindings":[],"variableBindingHistory":[]}'}
        refused = self.operate(request, expected=4)
        self.assertIn("symlinks", refused["diagnostic"])
        self.assertEqual(outside.read_text(), "do not overwrite")
        sidecar.unlink()
        request["bindingSidecar"] = '{"version":1,"variableBindings":"invalid","variableBindingHistory":[]}'
        refused = self.operate(request, expected=4)
        self.assertIn("Invalid binding metadata", refused["diagnostic"])
        self.assertFalse(sidecar.exists())
        self.unchanged()

class NativeDeclarationRemovalTests(InspectorSourceTransactionTests):
    """Reset / Fill Delete through the native writer: remove the one owning
    declaration (editor spec "Universal Patterns": Reset reverts to the
    class, token or inherited value; each source-map entry states whether
    its writer can remove the declaration it owns; undo puts back exactly the
    line it removed. "Saving": a refusal known at the act is made there).

    The same real worker, files and project compiler as the suite above; no
    mock. Inherits its fixture and helpers only (the inherited cases are
    filtered out below so they run once)."""

    ACTION_LINE = (b"#action { width:120px; height:48px; padding:8px; padding-top:1em; "
                   b"padding-right:2px; padding-bottom:3px; padding-left:4px; border-radius:4px; "
                   b"border-top-left-radius:1em; border-top-right-radius:2px; "
                   b"border-bottom-right-radius:3px; border-bottom-left-radius:4px; "
                   b"background-color:#112233; color:#FFFFFF; }\n")

    def file_hash(self, file="stories.nim"):
        return next(row["sourceHash"] for row in self.metadata() if row["file"] == file)

    def undo_removal(self, request, removed, expected=0, receipt=None, source_hash=None):
        undo = dict(request, commandId="native-undo", value=removed["sourceEdit"]["before"],
                    expectedValue="", restoreWrite=receipt or removed["sourceEdit"]["receipt"],
                    expectedSourceHash=source_hash or self.file_hash())
        return self.operate(undo, expected)

    def manifest_path(self):
        return self.project / ".isonim/source-project.json"

    def test_an_important_declaration_is_shown_without_its_priority_and_keeps_it_when_written(self):
        # spec:isonim issue 2026-11-15-a-value-edit-writes-the-declaration-without-
        # its-important-while-the-preview-keeps-it, review residual R1. A
        # declared editableStyles entry is the project's explicit capability
        # for that declaration (editor spec "Native project source
        # capabilities": declarations with `!important` require an
        # appropriate source capability), so it stays editable: its field
        # shows the value without the priority, as the field takes a value
        # (a typed `!important` is refused), and the write keeps the
        # declaration's priority as written ("Saving": an edit changes the
        # one declaration that owns the property).
        declared = self.original.replace(b"#secondary-action { width:160px; height:52px; padding:12px;",
                                         b"#secondary-action { width:160px; height:52px; padding:12px ! IMPORTANT;")
        self.assertNotEqual(declared, self.original)
        self.source.write_bytes(declared)
        row = next(row for row in self.metadata() if row["key"] == "style.secondary-action")
        self.assertEqual(row["values"]["padding"], "12px")
        self.assertEqual(row["edits"]["padding"], "")
        # A stale value is still refused, and nothing moves.
        stale = self.request("secondary-action", "padding", "16px")
        stale["expectedValue"] = "11px"
        self.assertEqual(self.operate(stale, expected=4)["diagnostic"], "Authored property changed before this edit.")
        self.assertEqual(self.source.read_bytes(), declared)
        # The edit writes the value and keeps the priority exactly as written.
        result = self.operate(self.request("secondary-action", "padding", "16px"))
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["sourceEdit"], {"before": "12px", "after": "16px", "priority": "important"})
        edited = declared.replace(b"padding:12px ! IMPORTANT;", b"padding:16px ! IMPORTANT;")
        self.assertEqual(self.source.read_bytes(), edited)
        row = next(row for row in result["editableStyles"] if row["key"] == "style.secondary-action")
        self.assertEqual(row["values"]["padding"], "16px")
        rendered = next(story["documentHtml"] for story in result["catalog"]["stories"]
                        if story["group"] + " / " + story["name"] == row["storyId"])
        self.assertIn("padding:16px ! IMPORTANT;", rendered)
        # The same value again is no change; Reset removes the whole
        # declaration, priority included, and its undo puts it back exactly.
        same = self.operate(self.request("secondary-action", "padding", "16px"))
        self.assertTrue(same["sourceEdit"]["unchanged"])
        self.assertEqual(self.source.read_bytes(), edited)
        reset_request = self.request("secondary-action", "padding", "")
        removed = self.operate(reset_request)
        self.assertTrue(removed["ok"], removed)
        self.assertEqual(removed["sourceEdit"]["before"], "16px")
        self.assertNotIn(b"padding:16px", self.source.read_bytes())
        self.assertNotIn(b"IMPORTANT", self.source.read_bytes())
        restored = self.undo_removal(reset_request, removed)
        self.assertTrue(restored["ok"], restored)
        self.assertEqual(self.source.read_bytes(), edited)

    # spec:isonim issue 2026-12-01-native-writes-and-agent-proposals-do-not-
    # check-a-priority-changed-since-staging; editor spec "Saving": a change
    # someone else made after an edit was staged is refused by the write. The
    # field shows a value without its `!important`, so the worker reports the
    # priority of the declaration each write matched (`sourceEdit.priority`),
    # the editor records it, and an undo or redo of that edit sends it back
    # (`expectedPriority`): a priority that appeared or disappeared since is
    # refused, nothing written. A commit sends none: it names the source hash
    # of the mapping it was made against, and any change since is refused.
    def priority_undo(self, value, expected_priority, restore=None, expected=0):
        # An undo of a value edit exactly as the editor sends one: the value
        # before, the declaration text the edit replaced, and the current
        # mapping's value and source hash.
        undo = dict(self.request(value=value), commandId="native-undo",
                    expectedPriority=expected_priority)
        if restore is not None: undo["sourceValue"] = restore
        return self.operate(undo, expected)

    def test_the_worker_reports_the_priority_it_matched_and_refuses_a_change_since(self):
        written = self.operate(self.request(value="240px"))
        self.assertEqual(written["sourceEdit"], {"before": "120px", "after": "240px", "priority": "normal"})
        edited = self.source.read_bytes()
        # Another author makes it `!important`; the mapping is described
        # again, so the hash is current and only the priority tells.
        gained = edited.replace(b"#action { width:240px;", b"#action { width:240px !important;")
        self.assertNotEqual(gained, edited)
        self.source.write_bytes(gained)
        self.assertEqual(next(row for row in self.metadata() if row["key"] == "style.action")["values"]["width"], "240px")
        refused = self.priority_undo("120px", "normal", restore="120px", expected=4)
        self.assertFalse(refused["ok"])
        self.assertIn("stories.nim declares width: 240px !important, which gained an `!important` "
                      "since this edit was made.", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), gained)
        self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        # The converse: it loses one the edit's write found.
        self.source.write_bytes(edited)
        lost = self.priority_undo("120px", "important", restore="120px", expected=4)
        self.assertIn("which lost its `!important` since this edit was made.", lost["diagnostic"])
        self.assertEqual(self.source.read_bytes(), edited)
        # A removal (a redo of Reset) and an unchanged value are checked alike.
        self.source.write_bytes(gained)
        removal = dict(self.request(value=""), expectedPriority="normal")
        self.assertIn("gained an `!important`", self.operate(removal, expected=4)["diagnostic"])
        self.assertEqual(self.source.read_bytes(), gained)
        same = dict(self.request(value="240px"), expectedPriority="normal")
        self.assertIn("gained an `!important`", self.operate(same, expected=4)["diagnostic"])
        self.assertEqual(self.source.read_bytes(), gained)
        # Unchanged: the undo is written, keeping the priority, and says so.
        undone = self.priority_undo("120px", "important", restore="120px")
        self.assertTrue(undone["ok"], undone)
        self.assertEqual(undone["sourceEdit"]["priority"], "important")
        self.assertEqual(self.source.read_bytes(), gained.replace(b"width:240px !important;", b"width:120px !important;"))
        self.source.write_bytes(edited)
        self.assertTrue(self.priority_undo("120px", "normal", restore="120px")["ok"])
        self.assertEqual(self.source.read_bytes(), self.original)

    # spec:isonim issue 2026-12-02-a-native-undo-overwrites-a-value-another-
    # author-wrote-after-the-edit: an undo expects the value its edit wrote
    # and a redo the value it replaced (source_browser, checked headless in
    # tests/test_editor_native_history_requests.nim); a value another author
    # wrote since -- which a refreshed mapping shows, so the source hash is
    # current -- is then refused, with nothing written.
    def test_an_undo_or_redo_expecting_its_own_value_refuses_another_authors_value(self):
        self.operate(self.request(value="240px"))
        edited = self.source.read_bytes()
        theirs = edited.replace(b"#action { width:240px;", b"#action { width:300px;")
        self.assertNotEqual(theirs, edited)
        self.source.write_bytes(theirs)
        undo = dict(self.request(value="120px"), commandId="native-undo",
                    expectedValue="240px", sourceValue="120px", expectedPriority="normal")
        refused = self.operate(undo, expected=4)
        self.assertEqual(refused["diagnostic"], "Authored property changed before this edit.")
        self.assertEqual(self.source.read_bytes(), theirs)
        # Their value gone again: the undo is written.
        self.source.write_bytes(edited)
        undone = self.operate(dict(undo, expectedSourceHash=self.file_hash()))
        self.assertTrue(undone["ok"], undone)
        self.assertEqual(self.source.read_bytes(), self.original)
        # A redo expects the value the edit replaced, which the undo put back.
        changed = self.original.replace(b"#action { width:120px;", b"#action { width:130px;")
        self.source.write_bytes(changed)
        redo = dict(self.request(value="240px"), commandId="native-redo",
                    expectedValue="120px", sourceValue="240px", expectedPriority="normal")
        self.assertEqual(self.operate(redo, expected=4)["diagnostic"], "Authored property changed before this edit.")
        self.assertEqual(self.source.read_bytes(), changed)

    def test_an_expected_priority_must_be_important_or_normal(self):
        for bad in ["IMPORTANT", "", 1, None]:
            with self.subTest(bad=bad):
                refused = self.operate(dict(self.request(), expectedPriority=bad), expected=4)
                self.assertFalse(refused["ok"])
                self.unchanged()

    def test_each_editable_declaration_states_whether_it_can_be_removed(self):
        self.assertIn(self.ACTION_LINE, self.original)
        # #action declares padding and border-radius together with all four
        # of their longhands: each of those is also set by another
        # declaration in the rule, so removing it would not reset it.
        overlapping = {"padding": "padding-top", "padding-top": "padding",
                       "padding-right": "padding", "padding-bottom": "padding",
                       "padding-left": "padding", "border-radius": "border-top-left-radius",
                       "border-top-left-radius": "border-radius", "border-top-right-radius": "border-radius",
                       "border-bottom-right-radius": "border-radius", "border-bottom-left-radius": "border-radius"}
        for row in self.metadata():
            with self.subTest(key=row["key"]):
                self.assertIn("removals", row)
                self.assertEqual(set(row["removals"]), set(row["values"]))
                for property, reason in row["removals"].items():
                    if row["key"] == "style.action" and property in overlapping:
                        self.assertIn("`" + overlapping[property] + "` also sets `" + property + "` for `#action`", reason)
                    else:
                        self.assertEqual(reason, "", property)
        # A duplicate, a conditional override and an absent declaration are
        # each stated per declaration, not by the project kind.
        manifest = json.loads(self.manifest_path().read_text())
        next(row for row in manifest["editableStyles"] if row["key"] == "style.action")["properties"].append("opacity")
        self.manifest_path().write_text(json.dumps(manifest))
        self.source.write_bytes(self.original
            .replace(b"#secondary-action { width:160px;", b"#secondary-action { width:160px; width:161px;")
            .replace(b'#alternate-action { width:180px; height:56px; padding:10px; border-radius:8px; background-color:#556677; color:#FFFFFF; }\n',
                     b'#alternate-action { width:180px; height:56px; padding:10px; border-radius:8px; background-color:#556677; color:#FFFFFF; }\n'
                     b'@media (max-width: 600px) { #alternate-action { color:#000000; } }\n'))
        rows = {row["key"]: row for row in self.metadata()}
        self.assertTrue(all("removals" in row for row in rows.values()))
        self.assertIn("2 declarations set `width`", rows["style.secondary-action"]["removals"]["width"])
        self.assertEqual(rows["style.secondary-action"]["removals"]["height"], "")
        self.assertIn("2 declarations set `color`", rows["style.alternate-action"]["removals"]["color"])
        self.assertIn("There is no `opacity` declaration", rows["style.action"]["removals"]["opacity"])
        self.assertEqual(rows["style.action"]["removals"]["width"], "")

    def test_removal_deletes_exactly_the_one_owning_declaration_and_undo_restores_its_line(self):
        request = self.request(property="background-color", value="")
        removed = self.operate(request)
        self.assertTrue(removed["ok"])
        expected = self.original.replace(b"border-bottom-left-radius:4px; background-color:#112233; color:#FFFFFF; }",
                                         b"border-bottom-left-radius:4px; color:#FFFFFF; }", 1)
        self.assertNotEqual(expected, self.original)
        self.assertEqual(self.source.read_bytes(), expected)
        self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        self.assertEqual(removed["sourceEdit"]["before"], "#112233")
        self.assertEqual(removed["sourceEdit"]["after"], "")
        self.assertTrue(removed["sourceEdit"]["removed"])
        receipt = removed["sourceEdit"]["receipt"]
        self.assertEqual(receipt["file"], "stories.nim")
        self.assertEqual(receipt["before"].encode(), self.ACTION_LINE)
        self.assertEqual(receipt["after"].encode(), self.ACTION_LINE.replace(b"background-color:#112233; ", b""))
        self.assertTrue(receipt["unique"])
        self.assertEqual(receipt["afterHash"], hashlib.sha1(expected).hexdigest().upper())
        self.assertEqual(json.loads(self.catalog.read_text()), removed["catalog"])
        card = next(story["documentHtml"] for story in removed["catalog"]["stories"] if story["group"] == "Card")
        self.assertNotIn("background-color:#112233", card)
        self.assertIn("background-color:#224466", card)
        action = next(row for row in removed["editableStyles"] if row["key"] == "style.action")
        self.assertEqual(action["values"]["background-color"], "")
        self.assertIn("There is no `background-color` declaration", action["removals"]["background-color"])
        # Undo puts back exactly the removed line, through its receipt.
        restored = self.undo_removal(request, removed)
        self.assertTrue(restored["ok"], restored)
        self.assertEqual(self.source.read_bytes(), self.original)
        self.assertEqual(json.loads(self.catalog.read_text()), json.loads(self.original_catalog))
        self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        # Redo is the same single-match removal again; its undo is exact too.
        again_request = self.request(property="background-color", value="")
        again = self.operate(again_request)
        self.assertEqual(self.source.read_bytes(), expected)
        self.assertEqual(again["sourceEdit"]["receipt"], receipt)
        self.assertTrue(self.undo_removal(again_request, again)["ok"])
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_a_declaration_on_its_own_line_takes_the_line_with_it(self):
        multiline = self.original.replace(b"#reused-card { width:110px; height:40px; background-color:#224466; }\n",
                                          b"#reused-card {\n  width:110px;\n  height:40px;\n  background-color:#224466;\n}\n")
        self.source.write_bytes(multiline)
        request = self.request(target="reused", property="height", value="")
        removed = self.operate(request)
        self.assertEqual(self.source.read_bytes(), multiline.replace(b"  height:40px;\n", b"", 1))
        # Whole lines: the removed line plus the line the change ends on.
        receipt = removed["sourceEdit"]["receipt"]
        self.assertEqual(receipt["before"], "  height:40px;\n  background-color:#224466;\n")
        self.assertEqual(receipt["after"], "  background-color:#224466;\n")
        self.assertTrue(self.undo_removal(request, removed)["ok"])
        self.assertEqual(self.source.read_bytes(), multiline)

    def test_a_property_another_declaration_also_sets_is_refused_on_real_files(self):
        # The fixture's own #action: padding-top after padding, padding before
        # all four longhands (review P1/P2).
        for property, other in [("padding-top", "padding"), ("padding", "padding-top")]:
            with self.subTest(property=property):
                refused = self.operate(self.request(property=property, value=""), expected=4)
                self.assertIn("`" + other + "` also sets `" + property + "` for `#action`", refused["diagnostic"])
                self.unchanged()
        # A background shorthand before background-color (review P3).
        covered = self.original.replace(b"#secondary-action { width:160px; height:52px; padding:12px; border-radius:6px; background-color:#334455;",
                                        b"#secondary-action { width:160px; height:52px; padding:12px; border-radius:6px; background:#000000; background-color:#334455;")
        self.assertNotEqual(covered, self.original)
        self.source.write_bytes(covered)
        row = next(row for row in self.metadata() if row["key"] == "style.secondary-action")
        self.assertIn("`background` also sets `background-color` for `#secondary-action`", row["removals"]["background-color"])
        refused = self.operate(self.request(target="secondary-action", property="background-color", value=""), expected=4)
        self.assertEqual(refused["diagnostic"], row["removals"]["background-color"])
        self.assertEqual(self.source.read_bytes(), covered)
        self.assertEqual(self.catalog.read_bytes(), self.original_catalog)

    def compile_provider(self, properties, replacements):
        manifest = json.loads(self.manifest_path().read_text())
        manifest.pop("editableStyles")
        manifest["editableStyleSources"] = [{"file": "stories.nim", "const": "cardStyles", "properties": properties}]
        self.manifest_path().write_text(json.dumps(manifest))
        source = self.original
        for old, new in replacements:
            self.assertIn(old, source)
            source = source.replace(old, new, 1)
        self.source.write_bytes(source)
        built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                               env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        return source, self.catalog.read_bytes()

    def provider_request(self, entry, target, property):
        return {"command": "inspector-edit", "commandId": "native-provider", "expectedRevision": 0,
                "schemaKey": entry["key"], "target": target, "storyId": entry["storyId"],
                "property": property, "value": "", "expectedValue": entry["values"][property],
                "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440}

    def test_provider_bindings_refuse_overlapping_declarations(self):
        # Review P4: compiled bindings name each explicit declaration as its
        # own owner; another declaration in the rule still sets it.
        source, catalog = self.compile_provider(["padding", "padding-top", "background-color", "width"], [
            (b"#secondary-action { width:160px; height:52px; padding:12px;", b"#secondary-action { width:160px; height:52px; padding:12px; padding-top:3px;"),
            (b"background-color:#334455;", b"background:#000000; background-color:#334455;")])
        entry = next(row for row in self.metadata() if row["elementId"] == "secondary-action")
        self.assertIn("`padding` also sets `padding-top` for `#secondary-action`", entry["removals"]["padding-top"])
        self.assertIn("`padding-top` also sets `padding` for `#secondary-action`", entry["removals"]["padding"])
        self.assertIn("`background` also sets `background-color` for `#secondary-action`", entry["removals"]["background-color"])
        self.assertEqual(entry["removals"]["width"], "")
        for property in ["padding-top", "padding", "background-color"]:
            with self.subTest(property=property):
                refused = self.operate(self.provider_request(entry, "secondary-action", property), expected=4)
                self.assertEqual(refused["diagnostic"], entry["removals"][property])
                self.assertEqual(self.source.read_bytes(), source)
                self.assertEqual(self.catalog.read_bytes(), catalog)

    def test_provider_value_owned_by_a_wider_shorthand_is_refused_not_removed_whole(self):
        # background-color whose current value comes from a later
        # `background` shorthand: removing "it" would remove the whole
        # background declaration (review B2).
        source, catalog = self.compile_provider(["background", "background-color"], [
            (b"#secondary-action { width:160px; height:52px; padding:12px; border-radius:6px; background-color:#334455;",
             b"#secondary-action { width:160px; height:52px; padding:12px; border-radius:6px; background:#445566;")])
        entry = next(row for row in self.metadata() if row["elementId"] == "secondary-action")
        self.assertEqual(entry["sourceDeclarations"]["background-color"]["property"], "background")
        self.assertEqual(entry["removals"]["background-color"],
            "background-color is set by the background declaration; removing it would also remove what it sets for other properties.")
        refused = self.operate(self.provider_request(entry, "secondary-action", "background-color"), expected=4)
        self.assertEqual(refused["diagnostic"], entry["removals"]["background-color"])
        self.assertEqual(self.source.read_bytes(), source)
        self.assertEqual(self.catalog.read_bytes(), catalog)
        self.assertIn(b"background:#445566;", self.source.read_bytes())

    def test_removal_is_refused_at_the_act_unless_exactly_one_declaration_owns_it(self):
        # Stale capability: a human added a second declaration after describe.
        request = self.request(property="width", value="")
        duplicate = self.original.replace(b"#action { width:120px;", b"#action { width:120px; width:121px;")
        self.source.write_bytes(duplicate)
        refused = self.operate(request, expected=4)
        self.assertIn("Source changed", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), duplicate)
        # Current capability: refused with the statement, nothing written or built.
        refused = self.operate(self.request(property="width", value=""), expected=4)
        self.assertIn("2 declarations set `width` for `#action`", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), duplicate)
        self.assertEqual(self.catalog.read_bytes(), self.original_catalog)
        self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        self.source.write_bytes(self.original)
        # Absent declaration.
        manifest = json.loads(self.manifest_path().read_text())
        manifest["editableStyles"][0]["properties"].append("opacity")
        self.manifest_path().write_text(json.dumps(manifest))
        refused = self.operate(self.request(property="opacity", value=""), expected=4)
        self.assertIn("There is no `opacity` declaration", refused["diagnostic"])
        self.unchanged()

    def test_undo_of_a_removal_restores_only_the_removed_declaration(self):
        request = self.request(property="height", value="")
        removed = self.operate(request)
        after, after_catalog = self.source.read_bytes(), self.catalog.read_bytes()
        self.assertEqual(after, self.original.replace(b"#action { width:120px; height:48px; ", b"#action { width:120px; ", 1))
        self.assertIn("receipt", removed["sourceEdit"])
        receipt = removed["sourceEdit"]["receipt"]
        forged = [
            dict(receipt, before=receipt["before"].replace("height:48px;", "height:48px; color:red;")),
            dict(receipt, before=receipt["before"] + "echo 1\n"),
            dict(receipt, before=receipt["before"].replace("height:48px;", "height:49px;")),
            dict(receipt, offset=10 ** 6),
            dict(receipt, after="#nothing { }\n"),
            dict(receipt, file="../outside.nim"),
            dict(receipt, file="build_catalog.py"),
            # Review P5: a comment the removal never removed.
            dict(receipt, before=receipt["before"].replace("height:48px;", "height:48px /* injected */;")),
            dict(receipt, before=receipt["before"].replace("height:48px;", "/* injected */ height:48px;")),
            dict(receipt, before=receipt["before"].replace("height:48px;", "height:48px !important;")),
            dict(receipt, unique=not receipt["unique"]),
            dict(receipt, afterHash=hashlib.sha1(b"other").hexdigest().upper()),
        ]
        for index, shape in enumerate(forged):
            with self.subTest(index=index):
                refused = self.undo_removal(request, removed, expected=4, receipt=shape)
                self.assertFalse(refused["ok"])
                self.assertEqual(self.source.read_bytes(), after)
                self.assertEqual(self.catalog.read_bytes(), after_catalog)
                self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        for key, value in [("offset", "0"), ("unique", "yes"), ("afterHash", 7), ("extra", "x")]:
            with self.subTest(key=key):
                self.undo_removal(request, removed, expected=4, receipt=dict(receipt, **{key: value}))
                self.assertEqual(self.source.read_bytes(), after)
        # The restored value must be the one removed.
        wrong = dict(request, commandId="native-undo", value="49px", expectedValue="",
                     restoreWrite=receipt, expectedSourceHash=self.file_hash())
        self.operate(wrong, expected=4)
        self.assertEqual(self.source.read_bytes(), after)
        # A later edit to the same line: the lines the removal wrote are gone.
        self.operate(self.request(property="width", value="130px"))
        later = self.source.read_bytes()
        refused = self.undo_removal(request, removed, expected=4)
        self.assertIn("Undo refused", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), later)
        # Undoing that edit makes the receipt exact again.
        self.operate(self.request(property="width", value="120px"))
        self.assertEqual(self.source.read_bytes(), after)
        self.assertTrue(self.undo_removal(request, removed)["ok"])
        self.assertEqual(self.source.read_bytes(), self.original)

    def store(self):
        return self.project / ".isonim/removal-receipts.json"

    def test_receipt_store_is_part_of_the_removal_and_its_undo(self):
        request = self.request(property="height", value="")
        removed = self.operate(request)
        records = json.loads(self.store().read_text())
        self.assertEqual([row["receipt"] for row in records], [removed["sourceEdit"]["receipt"]])
        self.assertTrue(self.undo_removal(request, removed)["ok"])
        self.assertEqual(json.loads(self.store().read_text()), [])
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_an_unreadable_receipt_store_refuses_removal_and_undo_before_any_write(self):
        # Review C1: the store is validated before the transaction writes.
        for label, prepare in [("corrupt", lambda: self.store().write_text("{not json")),
                               ("object", lambda: self.store().write_text("{}")),
                               ("directory", lambda: self.store().mkdir())]:
            with self.subTest(store=label):
                prepare()
                refused = self.operate(self.request(property="height", value=""), expected=4)
                self.assertIn("removal receipt store", refused["diagnostic"])
                self.assertIn("Nothing was changed", refused["diagnostic"])
                self.unchanged()
                if self.store().is_dir(): self.store().rmdir()
                else: self.store().unlink()
        # A genuine removal, then the store breaks: its undo is refused too.
        request = self.request(property="height", value="")
        removed = self.operate(request)
        after, after_catalog = self.source.read_bytes(), self.catalog.read_bytes()
        self.store().write_text("{not json")
        refused = self.undo_removal(request, removed, expected=4)
        self.assertIn("removal receipt store", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), after)
        self.assertEqual(self.catalog.read_bytes(), after_catalog)

    def test_a_receipt_store_write_that_fails_rolls_the_removal_back(self):
        # Review C1: the store cannot be written after validation (here the
        # project's own build makes its path a directory, as a full disk or a
        # permission change would make the write fail). The source and catalog
        # the transaction already wrote are restored and the act is refused.
        manifest = json.loads(self.manifest_path().read_text())
        manifest["build"] = ["sh", "-c", "mkdir -p .isonim/removal-receipts.json/blocked && exec python3 build_catalog.py"]
        self.manifest_path().write_text(json.dumps(manifest))
        refused = self.operate(self.request(property="height", value=""), expected=4)
        self.assertIn("could not be written", refused["diagnostic"])
        self.assertIn("source and catalog were restored", refused["diagnostic"])
        self.unchanged()
        # An ordinary edit with the same build is unaffected by the store.
        self.store().joinpath("blocked").rmdir(); self.store().rmdir()
        self.assertTrue(self.operate(self.request(property="width", value="130px"))["ok"])
        self.assertIn(b"width:130px;", self.source.read_bytes())

    def test_undo_cannot_insert_a_declaration_no_removal_removed(self):
        # Review P6: a well-formed receipt the worker never issued, for an
        # allowed property with a valid value, is refused unchanged.
        manifest = json.loads(self.manifest_path().read_text())
        manifest["editableStyles"][0]["properties"].append("opacity")
        self.manifest_path().write_text(json.dumps(manifest))
        current = self.source.read_bytes()
        text = current.decode()
        line = self.ACTION_LINE.decode()
        receipt = {"file": "stories.nim", "offset": text.index(line),
                   "before": line.replace("color:#FFFFFF;", "color:#FFFFFF; opacity:0.5;"), "after": line,
                   "unique": True, "afterHash": hashlib.sha1(current).hexdigest().upper()}
        request = {"command": "inspector-edit", "commandId": "never-removed", "expectedRevision": 0,
                   "schemaKey": "style.action", "target": "action", "storyId": "Card / default ready",
                   "property": "opacity", "value": "0.5", "expectedValue": "", "restoreWrite": receipt,
                   "expectedSourceHash": hashlib.sha1(current).hexdigest().upper(), "viewportWidth": 1440}
        refused = self.operate(request, expected=4)
        self.assertIn("was not issued by a removal", refused["diagnostic"])
        self.unchanged()
        # A genuine receipt is spent by its undo: replaying it is refused too.
        removal = self.request(property="height", value="")
        removed = self.operate(removal)
        self.assertTrue(self.undo_removal(removal, removed)["ok"])
        self.assertEqual(self.source.read_bytes(), self.original)
        replay = self.undo_removal(removal, removed, expected=4)
        self.assertIn("was not issued by a removal", replay["diagnostic"])
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_provider_bindings_state_removal_per_declaration_and_shared_rules_restore_exactly(self):
        manifest = json.loads(self.manifest_path().read_text())
        manifest.pop("editableStyles")
        manifest["editableStyleSources"] = [{"file": "stories.nim", "const": "cardStyles",
            "properties": ["padding", "width", "--brand", "background-color"]}]
        self.manifest_path().write_text(json.dumps(manifest))
        source = self.original.replace(b'const cardStyles* = """\n', b'const cardStyles* = """\n:root { --brand:#224466; }\n', 1) \
            .replace(b"#reused-card { width:110px; height:40px; background-color:#224466; }",
                     b"#reused-card { width:110px; height:40px; background-color:var(--brand); }")
        self.source.write_bytes(source)
        built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                               env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        rows = self.metadata()
        self.assertTrue(rows and all("removals" in row for row in rows))
        shared = next(row for row in rows if row["elementId"] == "reused" and row["scope"] == "shared-class"
                      and row["storyId"] == "Card / default ready")
        token = next(row for row in rows if row["elementId"] == "reused" and row["scope"] == "semantic-token")
        secondary = next(row for row in rows if row["elementId"] == "secondary-action")
        self.assertEqual(shared["properties"], ["width"])
        self.assertEqual(shared["removals"]["width"], "")
        self.assertIn("design token --brand", token["removals"]["background-color"])
        self.assertEqual(secondary["removals"]["padding"], "")
        self.assertIn("padding shorthand", secondary["removals"]["padding-top"])
        catalog_before = self.catalog.read_bytes()
        for target, property, entry in [("secondary-action", "padding-top", secondary),
                                        ("reused", "background-color", token)]:
            with self.subTest(property=property):
                request = {"command": "inspector-edit", "commandId": "native-refused", "expectedRevision": 0,
                           "schemaKey": entry["key"], "target": target, "storyId": entry["storyId"],
                           "property": property, "value": "", "expectedValue": entry["values"][property],
                           "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440}
                refused = self.operate(request, expected=4)
                self.assertEqual(refused["diagnostic"], entry["removals"][property])
                self.assertEqual(self.source.read_bytes(), source)
                self.assertEqual(self.catalog.read_bytes(), catalog_before)
        # The shared rule's only bound declaration: after Reset the binding
        # keeps offering it with no value (nothing left to remove), so it can
        # be set again (spec:isonim issue 2026-10-16-compiled-bindings-cannot-
        # be-re-set-after-reset-removes-their-last-declaration), and undo
        # still restores exactly that line.
        request = {"command": "inspector-edit", "commandId": "native-shared", "expectedRevision": 0,
                   "schemaKey": shared["key"], "target": "reused", "storyId": shared["storyId"],
                   "property": "width", "value": "", "expectedValue": "110px",
                   "expectedSourceHash": shared["sourceHash"], "viewportWidth": 1440}
        removed = self.operate(request)
        self.assertEqual(self.source.read_bytes(), source.replace(b"#reused-card { width:110px; ", b"#reused-card { ", 1))
        kept = [row for row in removed["editableStyles"] if row["key"] == shared["key"]]
        self.assertEqual([row["values"] for row in kept], [{"width": ""}])
        kept = kept[0]
        self.assertIn("There is no `width` declaration", kept["removals"]["width"])
        restored = self.undo_removal(request, removed)
        self.assertTrue(restored["ok"], restored)
        self.assertEqual(self.source.read_bytes(), source)
        self.assertTrue(any(row["key"] == shared["key"] and row["values"]["width"] == "110px"
                            for row in restored["editableStyles"]))

class NativeReSetAndSelectorListTests(InspectorSourceTransactionTests):
    """Re-set after Reset for compiled bindings, and selector-list rules.

    spec:isonim issues 2026-10-16-compiled-bindings-cannot-be-re-set-after-
    reset-removes-their-last-declaration and 2026-10-16-selector-list-rules-
    are-admitted-for-edit-and-removal. Editor spec "Universal Patterns": Reset
    is "written and undoable like any edit", and after it the property can be
    set again (a typed value is inserted into the rule it was removed from);
    "Saving": an edit changes exactly the one owning declaration, so a
    declaration in a rule shared by a selector list is refused with that
    reason. The same real worker, files and project compiler as above; no
    mock. Inherits fixture and helpers only (inherited cases filtered below)."""

    file_hash = NativeDeclarationRemovalTests.file_hash
    undo_removal = NativeDeclarationRemovalTests.undo_removal
    manifest_path = NativeDeclarationRemovalTests.manifest_path
    compile_provider = NativeDeclarationRemovalTests.compile_provider

    def one(self, rows, matches, what):
        found = [row for row in rows if matches(row)]
        self.assertEqual(len(found), 1, what + ": " + json.dumps(rows))
        return found[0]

    def edit(self, entry, target, property, value, expected):
        return {"command": "inspector-edit", "commandId": "native-re-set", "expectedRevision": 0,
                "schemaKey": entry["key"], "target": target, "storyId": entry["storyId"],
                "property": property, "value": value, "expectedValue": expected,
                "expectedSourceHash": entry["sourceHash"], "viewportWidth": 1440}

    def test_a_compiled_binding_is_re_set_after_reset_removes_its_last_declaration(self):
        source, _ = self.compile_provider(["width"], [])
        rows = self.metadata()
        shared = self.one(rows, lambda row: row["elementId"] == "reused" and row["storyId"] == "Card / default ready", "the reused binding")
        self.assertEqual(shared["values"], {"width": "110px"})
        removal = self.edit(shared, "reused", "width", "", "110px")
        removed = self.operate(removal)
        reset = source.replace(b"#reused-card { width:110px; ", b"#reused-card { ", 1)
        self.assertEqual(self.source.read_bytes(), reset)
        # Still offered, with nothing to remove, under the same key.
        offered = self.one(self.metadata(), lambda row: row["key"] == shared["key"], "the binding after Reset")
        self.assertEqual(offered["values"], {"width": ""})
        self.assertEqual(offered["selector"], "#reused-card")
        self.assertIn("There is no `width` declaration", offered["removals"]["width"])
        # Set again: one declaration inserted into the rule it came from.
        set_request = self.edit(offered, "reused", "width", "150px", "")
        written = self.operate(set_request)
        self.assertTrue(written["ok"], written)
        again = reset.replace(b"#reused-card { height:40px; background-color:#224466; }",
                              b"#reused-card { height:40px; background-color:#224466; width:150px; }", 1)
        self.assertNotEqual(again, reset)
        self.assertEqual(self.source.read_bytes(), again)
        card = next(story["documentHtml"] for story in written["catalog"]["stories"] if story["group"] == "Card")
        self.assertIn("width:150px", card)
        now = self.one(written["editableStyles"], lambda row: row["key"] == shared["key"], "the binding after the set")
        self.assertEqual(now["values"], {"width": "150px"})
        # Undo the set (the browser removes what it inserted), then the Reset.
        unset = self.edit(now, "reused", "width", "", "150px")
        self.assertTrue(self.operate(unset)["ok"])
        self.assertEqual(self.source.read_bytes(), reset)
        restored = self.undo_removal(removal, removed)
        self.assertTrue(restored["ok"], restored)
        self.assertEqual(self.source.read_bytes(), source)
        self.assertTrue(any(row["key"] == shared["key"] and row["values"] == {"width": "110px"}
                            for row in restored["editableStyles"]))

    def test_a_compiled_re_set_is_offered_only_where_the_rule_alone_would_own_it(self):
        source, _ = self.compile_provider(["width"], [])
        shared = self.one(self.metadata(), lambda row: row["elementId"] == "reused" and row["storyId"] == "Card / default ready", "the reused binding")
        self.operate(self.edit(shared, "reused", "width", "", "110px"))
        reset = self.source.read_bytes()
        # Another rule that sets width for the element (here a conditional
        # one for the same selector) decides it: not offered, and a set is
        # refused with nothing written.
        conditional = reset.replace(b'#secondary-action {', b'@media (max-width: 600px) { #reused-card { width:90px; } }\n#secondary-action {', 1)
        self.assertNotEqual(conditional, reset)
        # Each variant is built, so the compiled page loads the stylesheet as
        # written (a rule added since the build leaves the page unknown).
        def rebuild(text):
            self.source.write_bytes(text)
            built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                                   env=self.env, capture_output=True, text=True, timeout=70)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        def card_page():
            return next(story["documentHtml"] for story in json.loads(self.catalog.read_text())["stories"] if story["group"] == "Card")
        rebuild(conditional)
        self.assertIn("@media (max-width: 600px) { #reused-card { width:90px; } }", card_page())
        self.assertFalse(any(row["key"] == shared["key"] for row in self.metadata()))
        refused = self.operate(self.edit(dict(shared, sourceHash=self.file_hash()), "reused", "width", "150px", ""), expected=4)
        self.assertIn("Unsupported editable source schema", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), conditional)
        # Another selector's rule that sets width for the element (here a
        # type selector) decides it too: not offered.
        typed = reset.replace(b'#secondary-action {', b'button { width:90px; }\n#secondary-action {', 1)
        self.assertNotEqual(typed, reset)
        rebuild(typed)
        self.assertIn("button { width:90px; }", card_page())
        self.assertFalse(any(row["key"] == shared["key"] for row in self.metadata()))
        # Without another owner it is offered again; once the project no
        # longer opts width in, it is not (height, still opted in, is).
        rebuild(reset)
        rows = [row for row in self.metadata() if row["key"] == shared["key"]]
        self.assertEqual([row["values"] for row in rows], [{"width": ""}])
        manifest = json.loads(self.manifest_path().read_text())
        manifest["editableStyleSources"][0]["properties"] = ["height"]
        self.manifest_path().write_text(json.dumps(manifest))
        rows = [row for row in self.metadata() if row["key"] == shared["key"]]
        self.assertEqual([row["values"] for row in rows], [{"height": "40px"}])

    def test_a_rule_the_project_does_not_opt_in_that_decides_a_property_withholds_the_class_row(self):
        # spec:isonim issue 2026-11-15-an-accepted-edit-of-a-shared-class-changes-
        # nothing-when-another-rule-decides-the-property. A rule in the page's
        # own stylesheet that the project does not opt in -- here a more
        # specific one -- decides the reused button's width. An edit of the
        # opted-in `#reused-card` rule would change nothing that button
        # renders, so the catalog does not offer it there, and a request for
        # it is refused with nothing written (editor spec "Native project
        # source capabilities": a possible override prevents the producer
        # from presenting an earlier shared rule as the origin; "Saving").
        # The page's other elements, which the rule does not match, are still
        # offered.
        source, _ = self.compile_provider(["width"], [])
        shared = self.one(self.metadata(), lambda row: row["elementId"] == "reused" and row["storyId"] == "Card / default ready", "the reused binding")
        self.assertEqual(shared["values"], {"width": "110px"})
        overridden = source.replace(b'"documentHtml":card("Ready card", cardStyles, "action")',
                                    b'"documentHtml":card("Ready card", cardStyles & "\\nmain #reused-card { width:90px; }\\n", "action")', 1)
        self.assertNotEqual(overridden, source)
        self.source.write_bytes(overridden)
        built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                               env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        page = next(story["documentHtml"] for story in json.loads(self.catalog.read_text())["stories"] if story["group"] == "Card")
        self.assertIn("main #reused-card { width:90px; }", page)
        rows = self.metadata()
        self.assertFalse(any(row["elementId"] == "reused" and row["storyId"] == "Card / default ready" and "width" in row["values"] for row in rows))
        self.one(rows, lambda row: row["elementId"] == "action" and row["storyId"] == "Card / default ready" and "width" in row["values"], "the action binding")
        catalog = self.catalog.read_bytes()
        refused = self.operate(self.edit(dict(shared, sourceHash=self.file_hash()), "reused", "width", "150px", "110px"), expected=4)
        self.assertIn("Unsupported editable source schema", refused["diagnostic"])
        self.assertEqual(self.source.read_bytes(), overridden)
        self.assertEqual(self.catalog.read_bytes(), catalog)

    def test_a_compiled_re_offer_outlives_the_receipt_undo_cap(self):
        # Review R1: the re-offer lasts until the removal is undone, not
        # while its receipt is among the last 64. 65 later removals (each
        # set back, none undone) evict the Reset's receipt from the undo
        # history; width is still offered and can be set.
        source, _ = self.compile_provider(["width"], [])
        shared = self.one(self.metadata(), lambda row: row["elementId"] == "reused" and row["storyId"] == "Card / default ready", "the reused binding")
        self.operate(self.edit(shared, "reused", "width", "", "110px"))
        reset = self.source.read_bytes()
        for index in range(65):
            action = self.one(self.metadata(), lambda row: row["elementId"] == "action", "the action binding")
            self.operate(self.edit(action, "action", "width", "", "120px"))
            again = self.one(self.metadata(), lambda row: row["elementId"] == "action", "the action binding after Reset")
            self.assertEqual(again["values"], {"width": ""})
            self.operate(self.edit(again, "action", "width", "120px", ""))
        self.assertEqual(self.source.read_bytes(), reset.replace(b"#action { width:120px; ", b"#action { ", 1)
                         .replace(b"color:#FFFFFF; }\n#reused-card", b"color:#FFFFFF; width:120px; }\n#reused-card", 1))
        store = json.loads((self.project / ".isonim/removal-receipts.json").read_text())
        receipts = [row for row in store if "receipt" in row]
        self.assertEqual(len(receipts), 64)
        self.assertFalse(any(row["schemaKey"] == shared["key"] for row in receipts))
        offered = self.one(self.metadata(), lambda row: row["key"] == shared["key"], "the reused binding after 65 later removals")
        self.assertEqual(offered["values"], {"width": ""})
        self.assertTrue(self.operate(self.edit(offered, "reused", "width", "150px", ""))["ok"])
        self.assertIn(b"#reused-card { height:40px; background-color:#224466; width:150px; }", self.source.read_bytes())

    def test_a_compiled_re_offer_reaches_every_element_its_rule_matches(self):
        # Review: every element the shared single-selector rule matches keeps
        # the offer, each under every condition: the rule matches it, its
        # inline style does not set the property, the project opts it in.
        target = b'button(id = target, `data-isonim-element-id` = target): text "Continue"'
        chip_target = b'button(id = target, `data-isonim-element-id` = target, class = "chip"): text "Continue"'
        secondary = b'button(id = "secondary-action", `data-isonim-element-id` = "secondary-action"): text "Review"'
        chip_secondary = b'button(id = "secondary-action", `data-isonim-element-id` = "secondary-action", class = "chip"): text "Review"'
        source, _ = self.compile_provider(["opacity"], [
            (b'const cardStyles* = """\n', b'const cardStyles* = """\n.chip { opacity:0.5; }\n'),
            (target, chip_target), (secondary, chip_secondary)])
        chips = lambda: {(row["storyId"], row["elementId"]): row for row in self.metadata() if row["selector"] == ".chip"}
        before = chips()
        # The Alternate story's page loads only alternateStyles, so cardStyles'
        # .chip is not offered on its button (issue 2026-10-17-compiled-
        # bindings-match-elements-in-stories-that-do-not-load-their-stylesheet).
        self.assertEqual(sorted(before), [("Card / default ready", "action"), ("Card / default ready", "secondary-action")])
        self.assertTrue(all(row["values"] == {"opacity": "0.5"} for row in before.values()))
        action = before[("Card / default ready", "action")]
        removal = self.edit(action, "action", "opacity", "", "0.5")
        removed = self.operate(removal)
        reset = self.source.read_bytes()
        self.assertIn(b".chip { }", reset)
        after = chips()
        self.assertEqual(sorted(after), sorted(before))
        self.assertTrue(all(row["values"] == {"opacity": ""} for row in after.values()))
        self.assertEqual({key: row["key"] for key, row in after.items()}, {key: row["key"] for key, row in before.items()})
        # Set from another element sharing the rule: inserted into .chip.
        other = after[("Card / default ready", "secondary-action")]
        self.assertTrue(self.operate(self.edit(other, "secondary-action", "opacity", "0.7", ""))["ok"])
        self.assertIn(b".chip { opacity:0.7; }", self.source.read_bytes())
        self.operate(self.edit(chips()[("Card / default ready", "secondary-action")], "secondary-action", "opacity", "", "0.7"))
        self.assertEqual(self.source.read_bytes(), reset)
        def rebuild(text):
            self.source.write_bytes(text)
            built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                                   env=self.env, capture_output=True, text=True, timeout=70)
            self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        # The rule no longer matches an element: that element is not offered.
        rebuild(reset.replace(chip_secondary, secondary, 1))
        self.assertEqual(sorted(chips()), [("Card / default ready", "action")])
        # An inline style that sets the property owns it: not offered.
        rebuild(reset.replace(chip_target, b'button(id = target, `data-isonim-element-id` = target, class = "chip", style = "opacity:1"): text "Continue"', 1))
        self.assertEqual(sorted(chips()), [("Card / default ready", "secondary-action")])
        # The project stops opting the property in: offered nowhere.
        rebuild(reset)
        self.assertEqual(len(chips()), 2)
        manifest = json.loads(self.manifest_path().read_text())
        manifest["editableStyleSources"][0]["properties"] = ["width"]
        self.manifest_path().write_text(json.dumps(manifest))
        self.assertEqual(chips(), {})
        # Undo of the Reset restores the line and ends the re-offer record.
        manifest["editableStyleSources"][0]["properties"] = ["opacity"]
        self.manifest_path().write_text(json.dumps(manifest))
        self.assertTrue(self.undo_removal(removal, removed)["ok"])
        self.assertEqual(self.source.read_bytes(), source)
        store = json.loads((self.project / ".isonim/removal-receipts.json").read_text())
        self.assertFalse(any("offer" in row and "receipt" not in row for row in store), store)

    def test_a_compiled_binding_is_not_offered_where_the_page_does_not_load_its_stylesheet(self):
        # spec:isonim issue 2026-10-17-compiled-bindings-match-elements-in-
        # stories-that-do-not-load-their-stylesheet; editor spec "Saving": an
        # edit changes the one declaration that owns the element's property.
        # Both stories' first button carries .chip, but only the Card story's
        # page loads cardStyles; the Alternate page loads alternateStyles.
        target = b'button(id = target, `data-isonim-element-id` = target): text "Continue"'
        chip_target = b'button(id = target, `data-isonim-element-id` = target, class = "chip"): text "Continue"'
        source, catalog = self.compile_provider(["opacity"], [
            (b'const cardStyles* = """\n', b'const cardStyles* = """\n.chip { opacity:0.5; }\n'), (target, chip_target)])
        alternate_page = next(story["documentHtml"] for story in json.loads(catalog)["stories"] if story["group"] == "Alternate")
        self.assertIn('class="chip"', alternate_page)
        self.assertNotIn(".chip", alternate_page)
        chips = lambda: sorted((row["storyId"], row["elementId"]) for row in self.metadata() if row["selector"] == ".chip")
        self.assertEqual(chips(), [("Card / default ready", "action")])
        # The binding a story-blind match would offer there, by its key:
        # refused at the act, with nothing written.
        key = "classes.native." + hashlib.sha1("\n".join(["Alternate / default ready", "alternate-action",
            "stories.nim", "cardStyles", ".chip", ""]).encode()).hexdigest().upper()
        stray = {"key": key, "storyId": "Alternate / default ready", "sourceHash": self.file_hash()}
        for value, expected in [("0.7", "0.5"), ("", "0.5")]:
            with self.subTest(value=value):
                refused = self.operate(self.edit(stray, "alternate-action", "opacity", value, expected), expected=4)
                self.assertEqual(refused["diagnostic"], "Unsupported editable source schema.")
                self.assertEqual(self.source.read_bytes(), source)
                self.assertEqual(self.catalog.read_bytes(), catalog)
                self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        # Once the Alternate page loads cardStyles too (and its row names it),
        # the same rule is offered there under that key, and an edit from it
        # writes .chip.
        loads = source.replace(b'card("Alternate card", alternateStyles, "alternate-action")',
                               b'card("Alternate card", alternateStyles & cardStyles, "alternate-action")', 1).replace(
            b'"editableStylesheets":[{"file":"stories.nim", "const":"alternateStyles"}]',
            b'"editableStylesheets":[{"file":"stories.nim", "const":"alternateStyles"}, {"file":"stories.nim", "const":"cardStyles"}]', 1)
        self.assertEqual(loads.count(b"cardStyles"), source.count(b"cardStyles") + 2)
        self.source.write_bytes(loads)
        built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                               env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        self.assertEqual(chips(), [("Alternate / default ready", "alternate-action"), ("Card / default ready", "action")])
        offered = self.one(self.metadata(), lambda row: row["key"] == key, "the Alternate .chip binding")
        self.assertEqual(offered["sharedCount"], 2)
        written = self.operate(self.edit(offered, "alternate-action", "opacity", "0.7", "0.5"))
        self.assertTrue(written["ok"], written)
        self.assertEqual(self.source.read_bytes(), loads.replace(b".chip { opacity:0.5; }", b".chip { opacity:0.7; }", 1))
        rendered = next(story["documentHtml"] for story in written["catalog"]["stories"] if story["group"] == "Alternate")
        self.assertIn(".chip { opacity:0.7; }", rendered)

    def test_without_a_declared_record_the_native_build_records_the_embedded_constants(self):
        # The catalog producer may omit "editableStylesheets". Then a page
        # loads a stylesheet only if it holds the constant's exact text, and
        # the worker's build records the constants it compiled into each page,
        # so a removal (which leaves the catalog's bytes behind the source)
        # is still undone exactly.
        target = b'button(id = target, `data-isonim-element-id` = target): text "Continue"'
        chip_target = b'button(id = target, `data-isonim-element-id` = target, class = "chip"): text "Continue"'
        source, catalog = self.compile_provider(["opacity"], [
            (b'const cardStyles* = """\n', b'const cardStyles* = """\n.chip { opacity:0.5; }\n'), (target, chip_target),
            (b',\n  "editableStylesheets":[{"file":"stories.nim", "const":"cardStyles"}]})', b'})'),
            (b',\n  "editableStylesheets":[{"file":"stories.nim", "const":"alternateStyles"}]})', b'})')])
        self.assertNotIn(b'"editableStylesheets":[', source)
        self.assertFalse(any("editableStylesheets" in story for story in json.loads(catalog)["stories"]))
        chips = lambda: sorted((row["storyId"], row["elementId"]) for row in self.metadata() if row["selector"] == ".chip")
        self.assertEqual(chips(), [("Card / default ready", "action")])
        action = self.one(self.metadata(), lambda row: row["selector"] == ".chip", "the .chip binding")
        removal = self.edit(action, "action", "opacity", "", "0.5")
        removed = self.operate(removal)
        self.assertTrue(removed["ok"], removed)
        records = {story["group"]: story.get("editableStylesheets") for story in removed["catalog"]["stories"]}
        self.assertEqual(records, {"Card": [{"file": "stories.nim", "const": "cardStyles"}],
                                   "Alternate": []})
        self.assertEqual(json.loads(self.catalog.read_text()), removed["catalog"])
        self.assertEqual(chips(), [("Card / default ready", "action")])
        restored = self.undo_removal(removal, removed)
        self.assertTrue(restored["ok"], restored)
        self.assertEqual(self.source.read_bytes(), source)

    def test_a_re_offered_shorthand_presents_its_sides_each_set_and_undone_exactly(self):
        # spec:isonim issue 2026-10-17-re-offered-shorthand-after-reset-has-no-
        # per-side-rows; editor spec "Universal Patterns": after Reset the
        # property can be set again, written and undone exactly like any
        # edit, and a re-settable shorthand presents its sides as an authored
        # one does. A side typed there is its own declaration in the rule.
        source, _ = self.compile_provider(["padding", "border-radius"], [])
        authored = self.one(self.metadata(), lambda row: row["elementId"] == "secondary-action", "the secondary binding")
        self.assertEqual(authored["values"]["padding"], "12px")
        self.assertEqual(authored["values"]["border-top-left-radius"], "6px")
        rows = sorted(authored["values"])
        rule = b"#secondary-action { width:160px; height:52px; padding:12px; border-radius:6px; background-color:#334455; color:#FFFFFF; }"
        self.assertIn(rule, source)
        for shorthand, value, side, typed, sides in [
                ("padding", "12px", "padding-top", "5px", ["padding-top", "padding-right", "padding-bottom", "padding-left"]),
                ("border-radius", "6px", "border-top-left-radius", "3px",
                 ["border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius", "border-bottom-left-radius"])]:
            with self.subTest(shorthand=shorthand):
                self.assertEqual(self.source.read_bytes(), source)
                current = self.one(self.metadata(), lambda row: row["key"] == authored["key"], "the binding")
                removal = self.edit(current, "secondary-action", shorthand, "", value)
                removed = self.operate(removal)
                reset = source.replace(b" " + shorthand.encode() + b":" + value.encode() + b";", b"", 1)
                self.assertNotEqual(reset, source)
                self.assertEqual(self.source.read_bytes(), reset)
                offered = self.one(self.metadata(), lambda row: row["key"] == authored["key"], "the binding after Reset")
                self.assertEqual(sorted(offered["values"]), rows, "the same rows as the authored shorthand")
                for name in [shorthand] + sides:
                    self.assertEqual(offered["values"][name], "", name)
                    self.assertIn(name, offered["properties"])
                    self.assertEqual(offered["edits"][name], "", name)
                # Set one side: its declaration is inserted into the rule.
                written = self.operate(self.edit(offered, "secondary-action", side, typed, ""))
                self.assertTrue(written["ok"], written)
                with_side = reset.replace(b"background-color:#334455; color:#FFFFFF; }", b"background-color:#334455; color:#FFFFFF; " + side.encode() + b":" + typed.encode() + b"; }", 1)
                self.assertNotEqual(with_side, reset)
                self.assertEqual(self.source.read_bytes(), with_side)
                card = next(story["documentHtml"] for story in written["catalog"]["stories"] if story["group"] == "Card")
                self.assertIn(side + ":" + typed, card)
                now = self.one(written["editableStyles"], lambda row: row["key"] == authored["key"], "the binding after the set")
                self.assertEqual(now["values"][side], typed)
                self.assertEqual(sorted(now["values"]), rows)
                for name in [shorthand] + [other for other in sides if other != side]:
                    self.assertEqual(now["values"][name], "", name)
                # Undo the set (the browser removes what it inserted), then the Reset.
                self.assertTrue(self.operate(self.edit(now, "secondary-action", side, "", typed))["ok"])
                self.assertEqual(self.source.read_bytes(), reset)
                restored = self.undo_removal(removal, removed)
                self.assertTrue(restored["ok"], restored)
                self.assertEqual(self.source.read_bytes(), source)
                back = self.one(restored["editableStyles"], lambda row: row["key"] == authored["key"], "the binding after undo")
                self.assertEqual(back["values"][shorthand], value)
                self.assertEqual(sorted(back["values"]), rows)

    def test_a_selector_list_rule_is_refused_for_edit_and_removal(self):
        def other_edits():
            return {other["key"]: other.get("edits", {}) for other in self.metadata()
                    if other["key"] != "style.secondary-action"}
        # What the other entries state before the selector list exists: the
        # fixture's own #action declares every padding and radius longhand
        # after its shorthand, so those shorthands are refused there already
        # (5a1384fb). The list must not change any of it.
        before = other_edits()
        listed = self.original.replace(b"#secondary-action { width:160px;", b"#secondary-action, .ghost { width:160px;", 1)
        self.assertNotEqual(listed, self.original)
        self.source.write_bytes(listed)
        built = subprocess.run(["python3", str(REPO / "tools/build_source_catalog.py"), str(self.project)],
                               env=self.env, capture_output=True, text=True, timeout=70)
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        catalog = self.catalog.read_bytes()
        reason = ("`#secondary-action` is styled here by the selector list `#secondary-action, .ghost`; "
                  "changing `width` there would change every selector in the list. Edit the stylesheet directly.")
        row = self.one(self.metadata(), lambda row: row["key"] == "style.secondary-action", "the explicit entry")
        self.assertEqual(row.get("edits", {}).get("width"), reason)
        self.assertEqual(row["removals"]["width"], reason)
        self.assertEqual(set(row.get("edits", {})), set(row["values"]))
        # Every other entry states exactly what it stated without the list,
        # and none of it is the selector-list refusal.
        self.assertEqual(other_edits(), before)
        self.assertFalse(any("selector list" in reason for edits in before.values()
                             for reason in edits.values()))
        for value in ["170px", ""]:
            with self.subTest(value=value):
                refused = self.operate(self.edit(row, "secondary-action", "width", value, "160px"), expected=4)
                self.assertEqual(refused["diagnostic"], reason)
                self.assertEqual(self.source.read_bytes(), listed)
                self.assertEqual(self.catalog.read_bytes(), catalog)
                self.assertFalse((self.project / ".isonim/source-transaction.json").exists())
        # Compiled bindings state the same for the list member's declarations.
        self.compile_provider(["width"], [(b"#secondary-action { width:160px;", b"#secondary-action, .ghost { width:160px;")])
        compiled = self.one(self.metadata(), lambda row: row["elementId"] == "secondary-action", "the compiled binding")
        self.assertEqual(compiled.get("edits", {}).get("width"), reason)
        self.assertEqual(compiled["removals"]["width"], reason)
        before = self.source.read_bytes()
        refused = self.operate(self.edit(compiled, "secondary-action", "width", "170px", "160px"), expected=4)
        self.assertEqual(refused["diagnostic"], reason)
        self.assertEqual(self.source.read_bytes(), before)

for _name in list(vars(InspectorSourceTransactionTests)):
    if _name.startswith("test_") and _name not in vars(NativeReSetAndSelectorListTests):
        setattr(NativeReSetAndSelectorListTests, _name, None)

for _name in list(vars(InspectorSourceTransactionTests)):
    if _name.startswith("test_") and _name not in vars(NativeDeclarationRemovalTests):
        setattr(NativeDeclarationRemovalTests, _name, None)

if __name__ == "__main__":
    unittest.main()
