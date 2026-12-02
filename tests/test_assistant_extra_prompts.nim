## Unit tests for the generic AI Assistant extra-prompt extensibility hook.
##
## Verifies:
##   1. TOML `[agent].extra_prompt_files` and `[agent].extra_prompt_dir` load cleanly.
##   2. Env overrides `ISONIM_EXTRA_AI_PROMPT_FILE` (single & `:`-delimited)
##      and `ISONIM_EXTRA_AI_PROMPT_DIR` append/override cleanly.
##   3. `resolveExtraPromptPaths` orders explicit files first, then sorted `*.md`
##      entries from `extraPromptDir` (ignoring non-`.md` files and duplicates).
##   4. `loadAssistantInstructions` appends addenda to the base prompt cleanly.
##   5. Missing explicit file, empty extra file, or missing explicit directory
##      fail closed with actionable errors.

import std/[os, strutils, tempfiles, unittest]

import tools/isonim_review/config
import isonim/editor/design_review/agent_routes

proc clearExtraPromptEnv() =
  delEnv("ISONIM_ASSISTANT_PROMPT_PATH")
  delEnv("ISONIM_EXTRA_AI_PROMPT_FILE")
  delEnv("ISONIM_EXTRA_AI_PROMPT_DIR")
  delEnv("ISONIM_ASSISTANT_PRIMER_ENABLED")

suite "AI Assistant extra prompt extensibility hook":

  test "TOML extra_prompt_files and extra_prompt_dir load cleanly":
    clearExtraPromptEnv()
    let tmp = createTempDir("isonim_extra_prompt_toml_", "")
    defer: removeDir(tmp)
    let tomlPath = tmp / "review.toml"
    writeFile(tomlPath, """
[agent]
extra_prompt_files = ["/tmp/a.md", "/tmp/b.md", "/tmp/a.md"]
extra_prompt_dir = "/tmp/prompts.d"
""")
    let cfg = loadConfig(tomlPath)
    check cfg.agent.extraPromptFiles == @["/tmp/a.md", "/tmp/b.md"]
    check cfg.agent.extraPromptDir == "/tmp/prompts.d"

  test "Env ISONIM_EXTRA_AI_PROMPT_FILE and ISONIM_EXTRA_AI_PROMPT_DIR":
    clearExtraPromptEnv()
    defer: clearExtraPromptEnv()
    let tmp = createTempDir("isonim_extra_prompt_env_", "")
    defer: removeDir(tmp)
    let tomlPath = tmp / "review.toml"
    writeFile(tomlPath, """
[agent]
extra_prompt_files = ["/tmp/from_toml.md"]
extra_prompt_dir = "/tmp/from_toml_dir"
""")
    putEnv("ISONIM_EXTRA_AI_PROMPT_FILE", "/tmp/env1.md" & $PathSep & "/tmp/env2.md")
    putEnv("ISONIM_EXTRA_AI_PROMPT_DIR", "/tmp/env_dir")
    let cfg = loadConfig(tomlPath)
    check cfg.agent.extraPromptFiles == @[
      "/tmp/from_toml.md", "/tmp/env1.md", "/tmp/env2.md"
    ]
    check cfg.agent.extraPromptDir == "/tmp/env_dir"

  test "resolveExtraPromptPaths and loadAssistantInstructions deterministic order":
    let tmp = createTempDir("isonim_extra_prompt_load_", "")
    defer: removeDir(tmp)
    let basePath = tmp / "base.md"
    let explicitPath = tmp / "explicit.md"
    let dropinDir = tmp / "prompts.d"
    createDir(dropinDir)
    writeFile(basePath, "# Base Prompt\nCore instructions.")
    writeFile(explicitPath, "## Explicit Addendum\nHost capability A.")
    writeFile(dropinDir / "20-second.md", "## Second Drop-in\nCapability C.")
    writeFile(dropinDir / "10-first.md", "## First Drop-in\nCapability B.")
    writeFile(dropinDir / "README.txt", "Ignored non-markdown file.")

    let resolved = resolveExtraPromptPaths(@[explicitPath], dropinDir)
    check resolved == @[
      explicitPath,
      dropinDir / "10-first.md",
      dropinDir / "20-second.md",
    ]

    let combined = loadAssistantInstructions(basePath, @[explicitPath], dropinDir)
    let idxBase = combined.find("Core instructions.")
    let idxExplicit = combined.find("Host capability A.")
    let idxFirst = combined.find("Capability B.")
    let idxSecond = combined.find("Capability C.")
    check idxBase >= 0
    check idxExplicit > idxBase
    check idxFirst > idxExplicit
    check idxSecond > idxFirst
    check "Ignored non-markdown" notin combined

  test "empty extraPromptDir is allowed and appends nothing":
    let tmp = createTempDir("isonim_extra_prompt_empty_dir_", "")
    defer: removeDir(tmp)
    let basePath = tmp / "base.md"
    let emptyDir = tmp / "empty.d"
    createDir(emptyDir)
    writeFile(basePath, "# Base Prompt\nOnly base.")
    check resolveExtraPromptPaths(@[], emptyDir).len == 0
    check loadAssistantInstructions(basePath, @[], emptyDir) == "# Base Prompt\nOnly base."

  test "fail-closed on missing or empty extra prompt files and missing dir":
    let tmp = createTempDir("isonim_extra_prompt_fail_", "")
    defer: removeDir(tmp)
    let basePath = tmp / "base.md"
    let emptyExtra = tmp / "empty.md"
    writeFile(basePath, "# Base Prompt")
    writeFile(emptyExtra, "   \n\t  ")

    expect AgentBackendUnavailableError:
      discard loadAssistantInstructions(basePath, @[tmp / "missing.md"])
    expect AgentBackendUnavailableError:
      discard loadAssistantInstructions(basePath, @[emptyExtra])
    expect AgentBackendUnavailableError:
      discard loadAssistantInstructions(basePath, @[], tmp / "missing.d")
