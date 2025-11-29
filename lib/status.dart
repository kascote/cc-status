import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:logging/logging.dart';

/// Max context window tokens for percentage calculation.
/// Current Claude models support 200k, but we use a conservative estimate
/// accounting for system prompt overhead and safety margin.
const _maxContextTokens = 156000;

final _homeProjects = {
  '${Platform.environment['HOME']}/dev/g/': 'Work',
  '${Platform.environment['HOME']}/dev/n/': 'Own',
};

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

String? _getWorkspaceCurrentDir(Map<String, dynamic> json) => switch (json) {
      {'workspace': {'current_dir': final String dir}} => dir,
      _ => null,
    };

String? _getModelDisplayName(Map<String, dynamic> json) => switch (json) {
      {'model': {'display_name': final String name}} => name,
      _ => null,
    };

/// Represents input data from Claude Code
final class ClaudeInput {
  const ClaudeInput({
    this.currentDir,
    this.modelDisplayName,
    this.sessionId,
    this.transcriptPath,
    this.cost,
  });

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
  const TokenUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cacheReadInputTokens = 0,
    this.cacheCreationInputTokens = 0,
  });

  factory TokenUsage.fromJson(Map<String, dynamic> json) => TokenUsage(
        inputTokens: json['input_tokens'] as int? ?? 0,
        outputTokens: json['output_tokens'] as int? ?? 0,
        cacheReadInputTokens: json['cache_read_input_tokens'] as int? ?? 0,
        cacheCreationInputTokens: json['cache_creation_input_tokens'] as int? ?? 0,
      );

  final int inputTokens;
  final int outputTokens;
  final int cacheReadInputTokens;
  final int cacheCreationInputTokens;

  // NOTE: outputTokens are not included in totalTokens because they do not consume context "now".
  // They will be counted in the next request's inputTokens instead.
  int get totalTokens => inputTokens + cacheReadInputTokens + cacheCreationInputTokens;
}

/// Gets the directory where logs should be stored
String _getLogDirectory() {
  // Get the directory where the executable is running
  // This can be modified later if we want to change the log location
  return Directory.current.path;
}

/// Formats milliseconds duration as h:mm format
String _formatDuration(int milliseconds) {
  final duration = Duration(milliseconds: milliseconds);
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);

  return '$hours:${minutes.toString().padLeft(2, '0')}';
}

/// Main status generator class
final class StatusGenerator {
  StatusGenerator() : _logger = Logger('StatusGenerator') {
    _setupLogging();
  }

  final Logger _logger;

  /// Sets up logging configuration
  void _setupLogging() {
    Logger.root.level = Level.WARNING; // Only log warnings and errors
    Logger.root.onRecord.listen((record) {
      final logDir = _getLogDirectory();
      final logFile = File('$logDir/cc_status.log');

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

  /// Captures a sample of stdin input for debugging purposes
  void _captureSample(String stdinContent) {
    try {
      final logDir = _getLogDirectory();
      final sampleFile = File('$logDir/sample_input.json');

      // Only create sample if it doesn't already exist
      if (!sampleFile.existsSync()) {
        final timestamp = DateTime.now().toIso8601String();
        final sampleData = {
          'timestamp': timestamp,
          'raw_stdin': stdinContent,
        };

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
      final logDir = _getLogDirectory();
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

      // Remove statusbar session files from git directory
      final currentDir = Directory.current.path;
      final revParseOutput = await _exec('git rev-parse --git-dir', workingDirectory: currentDir);
      if (revParseOutput.isNotEmpty) {
        final gitDir = revParseOutput.trim();
        final statusbarDir = Directory('$gitDir/statusbar');

        if (statusbarDir.existsSync()) {
          final sessionFiles =
              statusbarDir.listSync().where((file) => file is File && file.path.contains('session')).cast<File>();

          for (final file in sessionFiles) {
            file.deleteSync();
            filesDeleted++;
            stderr.writeln('Removed: ${file.path}');
          }
        }
      }

      stderr.writeln('Cleanup completed. $filesDeleted files removed.');
    } catch (e) {
      _logger.warning('Error during cleanup: $e');
      stderr.writeln('Cleanup failed: $e');
    }
  }

  /// Executes a command and returns the trimmed output, or empty string on failure
  Future<String> _exec(String command, {String? workingDirectory}) async {
    try {
      final result = await Process.run(
        'sh',
        ['-c', command],
        workingDirectory: workingDirectory,
        runInShell: false,
      );

      return result.exitCode == 0 ? (result.stdout as String).trim() : '';
    } catch (e) {
      return '';
    }
  }

  /// Parses timestamp from various formats
  // ignore: avoid_annotating_with_dynamic
  int _parseTimestamp(dynamic timestamp) {
    if (timestamp is int) return timestamp;
    if (timestamp is String) {
      return DateTime.tryParse(timestamp)?.millisecondsSinceEpoch ?? -1;
    }
    return -1;
  }

  /// Parses transcript file once to extract context % and session duration
  ({double contextPct, String? duration}) _parseTranscript(String? transcriptPath) {
    if (transcriptPath == null) return (contextPct: 0, duration: null);

    try {
      final file = File(transcriptPath);
      if (!file.existsSync()) return (contextPct: 0, duration: null);

      final lines = file.readAsLinesSync();
      if (lines.isEmpty) return (contextPct: 0, duration: null);

      int? firstTimestamp;
      int? lastTimestamp;
      Map<String, dynamic>? latestUsage;
      int latestUsageTimestamp = -1;

      // Single pass: find first timestamp, track latest usage
      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;

        try {
          final json = jsonDecode(trimmed) as Map<String, dynamic>;
          final timestamp = _parseTimestamp(json['timestamp']);

          // Track first/last valid timestamps
          if (timestamp >= 0) {
            firstTimestamp ??= timestamp;
            lastTimestamp = timestamp;
          }

          // Track latest usage from assistant messages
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

      // Calculate context percentage
      double contextPct = 0;
      if (latestUsage != null) {
        final usage = TokenUsage.fromJson(latestUsage);
        final pct = math.min(100.0, (usage.totalTokens * 100) / _maxContextTokens);
        contextPct = pct >= 90 ? double.parse(pct.toStringAsFixed(1)) : pct.roundToDouble();
      }

      // Calculate duration
      String? duration;
      if (firstTimestamp != null && lastTimestamp != null) {
        final durationMs = lastTimestamp - firstTimestamp;
        duration = durationMs < 60000 ? '<1m' : _formatDuration(durationMs);
      }

      return (contextPct: contextPct, duration: duration);
    } catch (e) {
      _logger.warning('Error parsing transcript: $e');
    }

    return (contextPct: 0, duration: null);
  }

  /// Main status line generation function
  Future<String> generateStatusLine(List<String> args) async {
    final shortMode = args.contains('--short');
    final captureSample = args.contains('--capture-sample');
    final cleanup = args.contains('--cleanup');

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

    // Build model display
    String modelDisplay = '';
    if (input.modelDisplayName != null) {
      final abbrev = switch (input.modelDisplayName!) {
        final name when name.contains('Opus') => 'Opus',
        final name when name.contains('Sonnet') => 'Sonnet',
        final name when name.contains('Haiku') => 'Haiku',
        _ => '?',
      };

      final (:contextPct, :duration) = _parseTranscript(input.transcriptPath);
      final pctColor = switch (contextPct) {
        >= 90 => AnsiColors.red,
        >= 70 => AnsiColors.orange,
        >= 50 => AnsiColors.yellow,
        _ => AnsiColors.gray,
      };

      final durationInfo = duration != null ? ' • ${AnsiColors.lightGray}$duration${AnsiColors.reset}' : '';

      // Add cost information if available
      String costInfo = '';
      if (input.cost != null) {
        final cost = input.cost!;
        final costUsd = cost.totalCostUsd.toStringAsFixed(2);
        final totalDuration = _formatDuration(cost.totalDurationMs);
        final apiDuration = _formatDuration(cost.totalApiDurationMs);
        costInfo = ' • ${AnsiColors.lightGray}Cost: \$$costUsd | $totalDuration | $apiDuration${AnsiColors.reset}';
      }

      modelDisplay = ' ${AnsiColors.gray}• $pctColor$contextPct% ${AnsiColors.gray}$abbrev$durationInfo$costInfo';
    }

    // Handle non-directory cases
    final currentDir = input.currentDir;
    if (currentDir == null) {
      return '${AnsiColors.cyan}~${AnsiColors.reset}$modelDisplay';
    }

    // Check if git repository and get git directory
    final revParseOutput = await _exec('git rev-parse --is-inside-work-tree --git-dir', workingDirectory: currentDir);
    final revParseLines = revParseOutput.split('\n');
    final isGitRepo = revParseLines.isNotEmpty ? revParseLines[0] : '';
    if (isGitRepo != 'true') {
      final displayPath = currentDir.replaceFirst(Platform.environment['HOME'] ?? '', '~');
      return '${AnsiColors.cyan}$displayPath${AnsiColors.reset}$modelDisplay';
    }
    final repoUrl = await _exec('git remote get-url origin', workingDirectory: currentDir);
    final repoName = repoUrl.isNotEmpty ? repoUrl.split('/').last.replaceAll('.git', '') : '';

    // Determine display directory using _homeProjects map
    String displayDir = '';
    String? matchedPrefix;
    String? projectName;

    // Check if currentDir matches any of the _homeProjects patterns
    for (final entry in _homeProjects.entries) {
      if (currentDir.startsWith(entry.key)) {
        matchedPrefix = entry.key;
        projectName = entry.value;
        break;
      }
    }

    if (matchedPrefix != null && projectName != null) {
      // Replace the matched prefix with the project name
      final relativePath = currentDir.substring(matchedPrefix.length);
      displayDir = shortMode && relativePath.isEmpty ? '' : '$projectName/$relativePath ';
    } else {
      // Fallback to original logic with ~ replacement
      final homeProjects = '${Platform.environment['HOME']}/Projects/$repoName';
      if (shortMode) {
        if (currentDir != homeProjects) {
          displayDir = '${currentDir.replaceFirst(Platform.environment['HOME'] ?? '', '~')} ';
        }
      } else {
        displayDir = '${currentDir.replaceFirst(Platform.environment['HOME'] ?? '', '~')} ';
      }
    }

    // Get session summary and PR info
    final sessionIdDisplay =
        input.sessionId != null ? ' ${AnsiColors.gray}• ${input.sessionId}${AnsiColors.reset}' : '';

    if (displayDir.isEmpty) {
      return '$modelDisplay$sessionIdDisplay';
    } else {
      return '${AnsiColors.cyan}$displayDir${AnsiColors.reset}'
          '$modelDisplay$sessionIdDisplay';
    }
  }
}
