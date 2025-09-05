# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is a Dart-based Claude Code statusline generator that creates formatted statuslines for display in shells and terminals. The project outputs rich terminal status information including git status, PR checks, session context, and Claude model information with ANSI color formatting.

## Commands

### Development
- `dart bin/status.dart [--short] [--skip-pr-status]` - Run the status generator directly
- `dart analyze` - Run static analysis using the lints package
- `dart test` - Run tests (if test files exist)

### Building
- `dart compile exe bin/status.dart -o status` - Compile to native executable

## Architecture

### Core Components

**StatusGenerator class (`lib/status.dart`)**: The main engine that processes input from Claude Code and generates formatted statuslines. Key responsibilities:
- Parses JSON input from Claude Code containing workspace, model, and session information
- Executes git commands to gather repository status and PR information
- Implements caching for expensive operations (git commands, PR status checks)
- Generates session summaries using the `claude` CLI tool in background processes
- Formats output with ANSI colors for terminal display

**Data Models**: Several final classes define the data structures:
- `ClaudeInput`: Represents input from Claude Code (workspace, model, session data)
- `GitStatus`: Git repository state with file counts and line deltas
- `TokenUsage`: Context window usage parsed from transcript files
- `PrCheck`: PR status check information with bucket categorization

**Entry Point (`bin/status.dart`)**: Simple CLI wrapper that reads arguments, instantiates StatusGenerator, and outputs the result to stdout.

### Key Features

**Caching System**: Uses `CacheEntry<T>` with TTL-based expiration to avoid expensive git/API calls. Cache keys include git branch names and PR status identifiers.

**Transcript Analysis**: Parses Claude Code transcript files (JSONL format) to extract:
- Token usage and context percentage calculations
- Session duration from first/last timestamps  
- First meaningful user message for summary generation

**Background Processing**: Launches `claude` CLI processes in background to generate session summaries without blocking the main statusline generation.

**Git Integration**: Heavy use of git porcelain commands and GitHub CLI (`gh`) for repository state and PR information.

**Color System**: Uses `AnsiColors` enum for consistent terminal formatting with context-aware color choices (e.g., red for high context usage).

## Configuration

The executable name is configured in `pubspec.yaml` as `status`, making it available system-wide when installed via `dart pub global activate`.

## Dependencies

- Standard Dart libraries only (dart:io, dart:convert, dart:math)
- External tools: `git`, `gh` (GitHub CLI), `claude` CLI
- Linting: `package:lints` for static analysis
- Testing: `package:test` (configured but no tests present)