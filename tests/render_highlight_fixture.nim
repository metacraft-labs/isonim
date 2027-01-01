## The browser gate consumes the real renderer's artifact, without rewriting it.
import std/os
import ./fixtures/highlight_theme_fixture
if paramCount() != 1: raise newException(ValueError, "Expected output HTML path")
writeFile(paramStr(1), fixtureHtml())
