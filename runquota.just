# The RunQuota bridge variable for this repository's Justfile
# (`import 'runquota.just'`).
#
# `{{rq}}` in front of a heavy command makes the command take a lease from the
# host's RunQuota budget first and run at the width it was granted: `nim c`
# gets `--parallelBuild:N`, `playwright test` gets `--workers=N` unless the
# command names its own. Several checkouts, agent sessions or CI jobs on one
# host then share one budget instead of each assuming it owns every core.
# Where RunQuota is not available the variable is empty and the recipe runs
# the command as before; where it is installed but no daemon answers,
# `runquota run` runs the command unchanged.
#
# `just build` and `just test` do not need it: they are `repro build` and
# `repro test`, and Reprobuild leases each action of its graph itself.
#
#   RQ unset   auto: `runquota run --` when a `runquota` that has the `run`
#              verb is on PATH, otherwise empty.
#   RQ=        an empty value turns the bridge off.
#   RQ="runquota run --width 4 --"
#              any other value is used as the prefix (a fixed width, say).
#
# THE PROBE LOOKS FOR THE `run` VERB, NOT JUST FOR THE BINARY. A `runquota`
# that predates `run` does not reject it: it prints its usage and exits 0, so a
# bridged recipe would pass without running a single command. `run --adapter
# list` answers with the adapter table (first line `adapters`) only on a build
# that has the verb.
#
# `tests/test_runquota_bridge.sh` (`just test-runquota-bridge`) checks that
# every bridged recipe really takes a lease, and fails when `{{rq}}` is
# removed from them.
rq := env_var_or_default("RQ", if `command -v runquota >/dev/null 2>&1 && runquota run --adapter list 2>/dev/null | grep -q '^adapters' && echo yes || true` == "yes" { "runquota run --" } else { "" })
