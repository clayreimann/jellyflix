import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/providers/database_provider.dart';
import 'package:jellyflix/services/jfx_logger.dart';

final loggerProvider = Provider<JfxLogger>((ref) {
  final enabled =
      ref.read(databaseProvider("settings")).get("loggingEnabled") ?? false;
  return JfxLogger(enabled: enabled);
});
