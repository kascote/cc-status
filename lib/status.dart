import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';

// ═══════════════════════════════════════════════════════════════════════════════
// Constants & Config
// ═══════════════════════════════════════════════════════════════════════════════

final _homeProjects = {
  '${Platform.environment['HOME']}/dev/g/': 'Work',
  '${Platform.environment['HOME']}/dev/n/': 'Own',
};

/// Context-token thresholds (red / orange / yellow) for the status color.
const _tokensCritical = 150000;
const _tokensHigh = 120000;
const _tokensWarn = 80000;

/// Max displayed branch length before truncating with an ellipsis.
const _maxBranchLen = 24;

/// ANSI color codes for terminal output
enum AnsiColors {
  cyan('\x1b[36m'),
  green('\x1b[32m'),
  magenta('\x1b[35m'),
  gray('\x1b[90m'),
  red('\x1b[31m'),
  orange('\x1b[38;5;208m'),
  yellow('\x1b[33m'),
  steelBlue('\x1b[38;5;75m'),
  lightGray('\x1b[38;5;245m'),
  reset('\x1b[0m');

  const AnsiColors(this.value);
  final String value;

  @override
  String toString() => value;
}

// ═══════════════════════════════════════════════════════════════════════════════
// Data Models
// ═══════════════════════════════════════════════════════════════════════════════

/// Represents input data from Claude Code
final class ClaudeInput {
  const ClaudeInput({this.currentDir, this.modelDisplayName, this.sessionId, this.transcriptPath, this.cost});

  factory ClaudeInput.fromJson(Map<String, dynamic> json) => ClaudeInput(
    currentDir: _getWorkspaceCurrentDir(json),
    modelDisplayName: _getModelDisplayName(json),
    sessionId: json['session_id'] as String?,
    transcriptPath: json['transcript_path'] as String?,
    cost: json['cost'] != null ? Cost.fromJson(json['cost'] as Map<String, dynamic>) : null,
  );

  final String? currentDir;
  final String? modelDisplayName;
  final String? sessionId;
  final String? transcriptPath;
  final Cost? cost;
}

/// Represents cost and duration information
final class Cost {
  const Cost({
    this.totalCostUsd = 0.0,
    this.totalDurationMs = 0,
    this.totalApiDurationMs = 0,
    this.totalLinesAdded = 0,
    this.totalLinesRemoved = 0,
  });

  factory Cost.fromJson(Map<String, dynamic> json) => Cost(
    totalCostUsd: (json['total_cost_usd'] as num?)?.toDouble() ?? 0.0,
    totalDurationMs: json['total_duration_ms'] as int? ?? 0,
    totalApiDurationMs: json['total_api_duration_ms'] as int? ?? 0,
    totalLinesAdded: json['total_lines_added'] as int? ?? 0,
    totalLinesRemoved: json['total_lines_removed'] as int? ?? 0,
  );

  final double totalCostUsd;
  final int totalDurationMs;
  final int totalApiDurationMs;
  final int totalLinesAdded;
  final int totalLinesRemoved;
}

/// Represents a transcript message usage data
final class TokenUsage {
  const TokenUsage({this.inputTokens = 0, this.cacheReadInputTokens = 0, this.cacheCreationInputTokens = 0});

  factory TokenUsage.fromJson(Map<String, dynamic> json) => TokenUsage(
    inputTokens: json['input_tokens'] as int? ?? 0,
    cacheReadInputTokens: json['cache_read_input_tokens'] as int? ?? 0,
    cacheCreationInputTokens: json['cache_creation_input_tokens'] as int? ?? 0,
  );

  final int inputTokens;
  final int cacheReadInputTokens;
  final int cacheCreationInputTokens;

  // NOTE: output tokens are intentionally excluded — they do not consume context "now".
  // They will be counted in the next request's inputTokens instead.
  int get totalTokens => inputTokens + cacheReadInputTokens + cacheCreationInputTokens;
}

// ═══════════════════════════════════════════════════════════════════════════════
// Utilities
// ═══════════════════════════════════════════════════════════════════════════════

String? _getWorkspaceCurrentDir(Map<String, dynamic> json) => switch (json) {
  {'workspace': {'current_dir': final String dir}} => dir,
  _ => null,
};

String? _getModelDisplayName(Map<String, dynamic> json) => switch (json) {
  {'model': {'display_name': final String name}} => name,
  _ => null,
};

/// Formats milliseconds duration as h:mm format
String _formatDuration(int milliseconds) {
  final duration = Duration(milliseconds: milliseconds);
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);

  return '$hours:${minutes.toString().padLeft(2, '0')}';
}

/// Formats a token count in thousands with one decimal, dropping a trailing ".0",
/// e.g. 200 -> "0.2k", 1000 -> "1k", 1500 -> "1.5k", 149500 -> "149.5k"
String _formatTokens(int tokens) {
  final formatted = (tokens / 1000).toStringAsFixed(1);
  final trimmed = formatted.endsWith('.0') ? formatted.substring(0, formatted.length - 2) : formatted;
  return '${trimmed}k';
}

/// Normalizes a model display name to "Family Version", e.g. "Claude Opus 4.8"
/// or "Opus 4.8 (1M context)" -> "Opus 4.8", "Sonnet 4" -> "Sonnet 4". A
/// parenthetical suffix is dropped, the family is detected by keyword (robust to
/// any prefix), and whatever follows it is kept as the version. Unrecognized
/// families fall back to the trimmed raw name.
String _modelLabel(String displayName) {
  final name = displayName.split('(').first.trim();
  final family = switch (name) {
    final n when n.contains('Opus') => 'Opus',
    final n when n.contains('Sonnet') => 'Sonnet',
    final n when n.contains('Haiku') => 'Haiku',
    _ => null,
  };
  if (family == null) return name;
  final version = name.substring(name.indexOf(family) + family.length).trim();
  return version.isEmpty ? family : '$family $version';
}

/// Wraps [text] in [color] and resets afterward, so the color cannot bleed into
/// later segments of the status line.
String _paint(AnsiColors color, String text) => '$color$text${AnsiColors.reset}';

/// The standard " • " separator: a gray bullet that resets after itself.
String _sep() => ' ${_paint(AnsiColors.gray, '•')} ';

/// Runs `git` with [args] in [dir], returning trimmed stdout or empty string on failure.
Future<String> _git(List<String> args, String dir) async {
  try {
    final result = await Process.run('git', args, workingDirectory: dir);
    return result.exitCode == 0 ? (result.stdout as String).trim() : '';
  } catch (_) {
    return '';
  }
}

/// Parses timestamp from int or ISO string, returns -1 on failure
int _parseTimestamp(Object? timestamp) {
  if (timestamp is int) return timestamp;
  if (timestamp is String) {
    return DateTime.tryParse(timestamp)?.millisecondsSinceEpoch ?? -1;
  }
  return -1;
}

/// Checks if directory is inside a git work tree
Future<bool> _isGitRepo(String dir) async {
  final output = await _git(['rev-parse', '--is-inside-work-tree'], dir);
  return output == 'true';
}

/// Returns the current git branch name, or empty string if unavailable (e.g. detached HEAD)
Future<String> _getBranch(String dir) async => _git(['branch', '--show-current'], dir);

// ═══════════════════════════════════════════════════════════════════════════════
// StatusGenerator
// ═══════════════════════════════════════════════════════════════════════════════

/// Main status generator class
final class StatusGenerator {
  StatusGenerator() : _logger = Logger('StatusGenerator') {
    _initLogging();
  }

  static bool _loggingInitialized = false;
  final Logger _logger;

  /// Time spent in [_parseTranscript], surfaced by the `--timing` flag.
  Duration _parseElapsed = Duration.zero;

  static void _initLogging() {
    if (_loggingInitialized) return;
    _loggingInitialized = true;

    Logger.root.level = Level.WARNING;
    Logger.root.onRecord.listen((record) {
      final logFile = File('${Directory.current.path}/cc_status.log');

      try {
        final timestamp = record.time.toIso8601String();
        final level = record.level.name;
        final message = record.message;
        final logEntry = '[$timestamp] $level: $message\n';

        logFile.writeAsStringSync(logEntry, mode: FileMode.append);
      } catch (_) {
        stderr.writeln('Failed to create log file: ${record.message}');
      }
    });
  }

  /// Streams the transcript to extract the current context token count from the
  /// latest assistant message's usage block.
  Future<int> _parseTranscript(String? transcriptPath) async {
    if (transcriptPath == null) return 0;

    try {
      final file = File(transcriptPath);
      if (!file.existsSync()) return 0;

      Map<String, dynamic>? latestUsage;
      int latestUsageTimestamp = -1;

      await for (final line in file.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.isEmpty) continue;

        try {
          final json = jsonDecode(line) as Map<String, dynamic>;
          final timestamp = _parseTimestamp(json['timestamp']);

          // Track the latest assistant usage block.
          final message = json['message'] as Map<String, dynamic>?;
          if (timestamp > latestUsageTimestamp &&
              message != null &&
              message['role'] == 'assistant' &&
              message.containsKey('usage')) {
            latestUsageTimestamp = timestamp;
            latestUsage = message['usage'] as Map<String, dynamic>;
          }
        } catch (e) {
          _logger.warning('Error parsing transcript line: $e');
          continue;
        }
      }

      return latestUsage != null ? TokenUsage.fromJson(latestUsage).totalTokens : 0;
    } catch (e) {
      _logger.warning('Error parsing transcript: $e');
    }

    return 0;
  }

  /// Builds the model display portion of the status line
  Future<String> _buildModelDisplay(ClaudeInput input) async {
    if (input.modelDisplayName == null) return '';

    final label = _modelLabel(input.modelDisplayName!);

    final parseSw = Stopwatch()..start();
    final tokens = await _parseTranscript(input.transcriptPath);
    _parseElapsed = parseSw.elapsed;

    final tokenColor = switch (tokens) {
      >= _tokensCritical => AnsiColors.red,
      >= _tokensHigh => AnsiColors.orange,
      >= _tokensWarn => AnsiColors.yellow,
      _ => AnsiColors.gray,
    };

    // Build from self-contained (colored + reset) segments joined by one
    // separator, so no color can bleed across them.
    final parts = <String>[_paint(tokenColor, _formatTokens(tokens)), _paint(AnsiColors.gray, label)];

    final cost = input.cost;
    if (cost != null) {
      final costUsd = cost.totalCostUsd.toStringAsFixed(2);
      final apiDuration = _formatDuration(cost.totalApiDurationMs);
      parts.add(_paint(AnsiColors.lightGray, '\$$costUsd'));
      parts.add(_paint(AnsiColors.lightGray, _formatDuration(cost.totalDurationMs)));
      parts.add('${_paint(AnsiColors.gray, 'api')} ${_paint(AnsiColors.lightGray, apiDuration)}');

      // Session diff (lines added/removed), only when there is a change.
      if (cost.totalLinesAdded > 0 || cost.totalLinesRemoved > 0) {
        parts.add(
          '${_paint(AnsiColors.green, '+${cost.totalLinesAdded}')}'
          '${_paint(AnsiColors.gray, '/')}'
          '${_paint(AnsiColors.red, '-${cost.totalLinesRemoved}')}',
        );
      }
    }

    return '${_sep()}${parts.join(_sep())}';
  }

  /// Main status line generation function
  Future<String> generateStatusLine(List<String> args) async {
    final total = Stopwatch()..start();
    final shortMode = args.contains('--short');
    final captureSample = args.contains('--capture-sample');
    final cleanup = args.contains('--cleanup');
    final timing = args.contains('--timing');
    final showSession = args.contains('--session');

    // Handle cleanup mode
    if (cleanup) {
      await _performCleanup();
      return '';
    }

    // Read input from stdin
    ClaudeInput input;
    String stdinContent = '';
    try {
      stdinContent = await stdin.transform(utf8.decoder).join();
      input = ClaudeInput.fromJson(jsonDecode(stdinContent) as Map<String, dynamic>);
    } catch (_) {
      input = const ClaudeInput();
    }

    // Capture sample if requested
    if (captureSample) {
      _captureSample(stdinContent);
    }

    final modelDisplay = await _buildModelDisplay(input);

    final String line;
    final currentDir = input.currentDir;
    if (currentDir == null) {
      // No workspace directory: just show a home marker.
      line = '${_paint(AnsiColors.cyan, '~')}$modelDisplay';
    } else if (!await _isGitRepo(currentDir)) {
      // Outside a git work tree: show the plain (home-abbreviated) path.
      final displayPath = currentDir.replaceFirst(Platform.environment['HOME'] ?? '', '~');
      line = '${_paint(AnsiColors.cyan, displayPath)}$modelDisplay';
    } else {
      final location = await _buildLocation(currentDir, shortMode: shortMode);
      final sessionIdDisplay = showSession && input.sessionId != null
          ? '${_sep()}${_paint(AnsiColors.gray, input.sessionId!)}'
          : '';
      line = '$location$modelDisplay$sessionIdDisplay';
    }

    return timing ? '$line${_buildTimingInfo(total)}' : line;
  }

  /// Builds the optional `--timing` segment: total in-function run time and the
  /// transcript parse time (both in milliseconds, sub-ms precision).
  String _buildTimingInfo(Stopwatch total) {
    String ms(int micros) => '${(micros / 1000).toStringAsFixed(1)}ms';
    return '${_sep()}${_paint(AnsiColors.gray, 'run')} ${_paint(AnsiColors.lightGray, ms(total.elapsedMicroseconds))}'
        '${_sep()}${_paint(AnsiColors.gray, 'parse')} ${_paint(AnsiColors.lightGray, ms(_parseElapsed.inMicroseconds))}';
  }

  /// Builds the directory + git-branch portion of the status line for a repo.
  /// The directory is mapped to a friendly project name where possible, and the
  /// current branch is appended after a dot. Returns without a trailing space;
  /// the model/session segments supply their own leading separator.
  Future<String> _buildLocation(String currentDir, {required bool shortMode}) async {
    String displayDir = '';
    String? matchedPrefix;
    String? projectName;

    // Map currentDir to a project name if it matches a known prefix.
    for (final entry in _homeProjects.entries) {
      if (currentDir.startsWith(entry.key)) {
        matchedPrefix = entry.key;
        projectName = entry.value;
        break;
      }
    }

    if (matchedPrefix != null && projectName != null) {
      final relativePath = currentDir.substring(matchedPrefix.length);
      displayDir = shortMode && relativePath.isEmpty ? '' : '$projectName/$relativePath';
    } else {
      displayDir = currentDir.replaceFirst(Platform.environment['HOME'] ?? '', '~');
    }

    // Self-contained segments: cyan directory, a gray dot, then the green branch
    // (truncated with an ellipsis when overly long).
    final branch = await _getBranch(currentDir);
    final shownBranch = branch.length > _maxBranchLen ? '${branch.substring(0, _maxBranchLen - 1)}…' : branch;
    final dirPart = displayDir.isEmpty ? '' : _paint(AnsiColors.cyan, displayDir);
    final dotPart = displayDir.isEmpty || branch.isEmpty ? '' : _paint(AnsiColors.gray, '.');
    final branchPart = branch.isEmpty ? '' : _paint(AnsiColors.green, shownBranch);

    return '$dirPart$dotPart$branchPart';
  }

  // ═══════════════════════════════════════════════════════════════════════════════
  // Debug & Maintenance Utilities
  // ═══════════════════════════════════════════════════════════════════════════════

  /// Captures a sample of stdin input for debugging purposes
  void _captureSample(String stdinContent) {
    try {
      final sampleFile = File('${Directory.current.path}/sample_input.json');

      // Only create sample if it doesn't already exist
      if (!sampleFile.existsSync()) {
        final timestamp = DateTime.now().toIso8601String();
        final sampleData = {'timestamp': timestamp, 'raw_stdin': stdinContent};

        sampleFile.writeAsStringSync(jsonEncode(sampleData));
        stderr.writeln('Sample input captured to: ${sampleFile.path}');
      }
    } catch (e) {
      _logger.warning('Failed to capture sample input: $e');
    }
  }

  /// Performs cleanup of log files and cache files
  Future<void> _performCleanup() async {
    try {
      final logDir = Directory.current.path;
      int filesDeleted = 0;

      // Remove cc_status.log
      final logFile = File('$logDir/cc_status.log');
      if (logFile.existsSync()) {
        logFile.deleteSync();
        filesDeleted++;
        stderr.writeln('Removed: ${logFile.path}');
      }

      // Remove sample_input.json
      final sampleFile = File('$logDir/sample_input.json');
      if (sampleFile.existsSync()) {
        sampleFile.deleteSync();
        filesDeleted++;
        stderr.writeln('Removed: ${sampleFile.path}');
      }

      stderr.writeln('Cleanup completed. $filesDeleted files removed.');
    } catch (e) {
      _logger.warning('Error during cleanup: $e');
      stderr.writeln('Cleanup failed: $e');
    }
  }
}
