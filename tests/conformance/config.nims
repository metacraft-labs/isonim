# tests/conformance: the conformance suites run against this repository's
# renderers.  tests/config.nims is read here too, but its `$projectDir`-
# relative paths assume tests/ as the project directory, so the paths these
# tests need are given again relative to tests/conformance.
switch("path", "$projectDir/../../src")
switch("path", "$projectDir/..")
switch("path", "$projectDir/../../../nim-everywhere/src")
