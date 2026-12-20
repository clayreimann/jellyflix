import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';

class JfxLogger {
  static const _maxFileBytes = 2 * 1024 * 1024;
  static Directory? _logDir;

  late Logger _logger;

  /// Resolves the log directory; call once before creating the logger.
  static Future<void> initialize() async {
    final support = await getApplicationSupportDirectory();
    _logDir = Directory('${support.path}/logs')..createSync(recursive: true);
  }

  static File? get logFile =>
      _logDir == null ? null : File('${_logDir!.path}/jellyflix.log');

  static File? get _previousLogFile =>
      _logDir == null ? null : File('${_logDir!.path}/jellyflix.1.log');

  /// Existing log files, oldest first.
  static List<File> get logFiles => [_previousLogFile, logFile]
      .whereType<File>()
      .where((f) => f.existsSync() && f.lengthSync() > 0)
      .toList();

  JfxLogger({bool enabled = false}) {
    buildLogger(alwaysLog: enabled);
  }

  void buildLogger({bool alwaysLog = false}) {
    final printer = _TimestampPrinter(LogfmtPrinter());
    if (alwaysLog && _logDir != null) {
      _logger = Logger(
        printer: printer,
        filter: ProductionFilter(),
        output: MultiOutput([
          if (kDebugMode) ConsoleOutput(),
          _RotatingFileOutput(),
        ]),
      );
    } else {
      _logger = Logger(printer: printer);
    }
  }

  void alwaysLog() {
    buildLogger(alwaysLog: true);
  }

  void resetLogger() {
    buildLogger();
  }

  void info(String message) {
    _logger.i(message);
  }

  void error(String message, {dynamic error}) {
    _logger.e(message, error: error);
  }

  void warning(String message) {
    _logger.w(message);
  }

  void debug(String message) {
    _logger.d(message);
  }

  void verbose(String message) {
    _logger.t(message);
  }

  void critical(String message, {dynamic error, StackTrace? stackTrace}) {
    _logger.f(message, error: error, stackTrace: stackTrace);
  }
}

class _TimestampPrinter extends LogPrinter {
  final LogPrinter _inner;

  _TimestampPrinter(this._inner);

  @override
  List<String> log(LogEvent event) {
    final stamp = event.time.toIso8601String();
    return _inner.log(event).map((line) => '$stamp $line').toList();
  }
}

class _RotatingFileOutput extends LogOutput {
  @override
  void output(OutputEvent event) {
    final file = JfxLogger.logFile;
    if (file == null) return;
    try {
      if (file.existsSync() && file.lengthSync() > JfxLogger._maxFileBytes) {
        file.renameSync(JfxLogger._previousLogFile!.path);
      }
      file.writeAsStringSync('${event.lines.join('\n')}\n',
          mode: FileMode.append, flush: true);
    } catch (_) {}
  }
}
