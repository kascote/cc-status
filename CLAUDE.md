# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is a Dart-based Claude Code statusline generator. It reads Claude Code's
session JSON from stdin and prints a single colorized status line containing the
current directory and git branch, context token count, model name with version,
and cost (with total and API durations). The session id is hidden by default
(shown with `--session`). Output is ANSI-colored for terminal display.

A typical line looks like:

```
Own/cc-status.main • 130k • Opus 4.8 • $0.12 • 0:45 • api 0:30
```

## Commands

### Development
- `dart bin/status.dart [--short] [--session] [--capture-sample] [--cleanup] [--timing]` - Run the generator (reads JSON from stdin)
- `dart analyze` (or `make lint`) - Run static analysis using the `lints` package
- `dart format .` (or `make format`) - Format the code
- `dart test` (or `make test`) - Run tests (no test files currently present)

Flags:
- `--short` - Omit the directory segment when the working dir is exactly a mapped project root
- `--session` - Append the session id (hidden by default because it's a long UUID)
- `--capture-sample` - Write the raw stdin payload to `sample_input.json` (only if it doesn't already exist), for debugging input shapes
- `--cleanup` - Delete generated artifacts (`cc_status.log`, `sample_input.json`) and exit
- `--timing` - Append `run`/`parse` timings to the line (total in-function time and transcript parse time), for profiling

### Building
- `dart compile exe bin/status.dart -o status` (or `make build`) - Compile to native executable
- `make clean` - Remove the compiled `status` binary

## Architecture

### Core Components

**StatusGenerator class (`lib/status.dart`)**: The single engine that does all the
work. Key responsibilities:
- Reads JSON from stdin and parses it into a `ClaudeInput` (workspace, model, session id, transcript path, cost)
- Streams the transcript JSONL file to compute the current context token count
- Maps the working directory to a friendly display name (see `_homeProjects`) and appends the current git branch
- Formats the final line with ANSI colors
- Provides maintenance modes (`--capture-sample`, `--cleanup`)
- Writes warnings to a `cc_status.log` file via `package:logging`

The only external processes it runs are two git reads:
`git rev-parse --is-inside-work-tree` (via `_isGitRepo`) and
`git branch --show-current` (via `_getBranch`). There is no PR/`gh`
integration and no background summary generation.

**Data Models** (all `final class`):
- `ClaudeInput`: Parsed stdin payload (`current_dir`, model `display_name`, `session_id`, `transcript_path`, and nested `cost`)
- `Cost`: Cost/duration totals from the input (`total_cost_usd`, `total_duration_ms`, `total_api_duration_ms`, `total_lines_added`, `total_lines_removed`)
- `TokenUsage`: Per-message token counts parsed from the transcript. `totalTokens` sums input + cache-read + cache-creation tokens (output tokens are intentionally excluded — they count toward the next request's input)

**Entry Point (`bin/status.dart`)**: Minimal CLI wrapper that instantiates
`StatusGenerator`, calls `generateStatusLine(arguments)`, and writes the result to
stdout.

### Key Features

**Transcript Analysis**: `_parseTranscript` streams the transcript JSONL line by
line to find the latest assistant `usage` block, summed into a current context
token count (input + cache-read + cache-creation tokens) and rendered in
thousands via `_formatTokens` with one decimal, dropping a trailing `.0` (e.g.
`0.2k`, `1k`, `1.5k`, `149.5k`). Session timing comes from the `cost` object
instead (see below), not from transcript timestamps.

**Directory Mapping**: `_homeProjects` maps path prefixes under `$HOME` to short
labels (`dev/g/` → `Work`, `dev/n/` → `Own`). Unmapped paths fall back to a
`~`-abbreviated home path. Directories outside a git work tree still render, just
without project-name substitution.

**Git Branch**: Inside a work tree, the current branch (`git branch
--show-current`) is appended to the directory — separated by a gray dot and
rendered in green, truncated with an ellipsis past `_maxBranchLen` (24) chars.
Detached HEAD yields an empty branch, so the segment is omitted.

**Model Name**: `_modelLabel` normalizes the `display_name` to `Family Version`
(e.g. `Opus 4.8`), dropping any parenthetical suffix like `(1M context)` and any
`Claude ` prefix. It's rendered gray as its own segment, separate from the
context-colored token count.

**Cost Display**: When the input includes a `cost` object, the line appends the
USD cost (no label — the `$` is enough), the total session duration, and the API
duration (labeled `api`). When the session changed any lines, a green/red
`+added/-removed` diff stat is appended (omitted when both are zero).

**Color System**: `AnsiColors` enum centralizes ANSI codes. The context token
count is color-coded by severity (gray < 80k, yellow ≥ 80k, orange ≥ 120k,
red ≥ 150k). NOTE: these thresholds assume a ~200k window, so they over-warn on
the 1M-context variant.

**Logging**: A root `Logger` at `WARNING` level appends records to
`cc_status.log` in the current directory. Failures (e.g. malformed transcript
lines) are logged rather than thrown so the status line still renders.

## Configuration

The executable name is configured in `pubspec.yaml` as `status`, making it
available system-wide when installed via `dart pub global activate`.

## Dependencies

- Standard Dart libraries: `dart:io`, `dart:convert`, `dart:math`
- `package:logging` (^1.2.0) - file logging
- External tools: `git` (used only for the work-tree check)
- Linting: `package:lints` (^6.0.0) for static analysis
- Testing: `package:test` (^1.25.6) configured but no tests present
