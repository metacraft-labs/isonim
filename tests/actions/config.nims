## tests/actions/config.nims: path fix for the compile-failure fixtures in
## `tests/actions/compile_fail/`.
##
## `tests/config.nims` addresses paths with `$projectDir` (the compiled main
## file's directory), which only resolves for mains directly under `tests/`.
## The fixture mains live two levels deeper, so `nim check` on them cannot
## see `isonim/*` without this file. `$config` is this file's own directory,
## so these paths are stable. Merged with (not replacing) `tests/config.nims`.
switch("path", "$config/../../src")

# The sibling repos in the fixtures' import closure (`nim_everywhere`).
switch("path", "$config/../../../nim-everywhere/src")
