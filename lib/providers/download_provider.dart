import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/models/download_metadata.dart';
import 'package:jellyflix/models/downloaded_library.dart';
import 'package:jellyflix/providers/api_provider.dart';
import 'package:jellyflix/providers/connectivity_provider.dart';
import 'package:jellyflix/providers/logger_provider.dart';
import 'package:jellyflix/services/download_service.dart';

final downloadProvider = Provider.family<DownloadService, String>(
    (ref, itemId) => DownloadService(ref.read(apiProvider),
        itemId: itemId,
        connectivityService: ref.read(connectivityProvider),
        logger: ref.read(loggerProvider)));

/// Ids of the downloaded (and downloading) items. Rebuilds whenever a
/// download is added or removed anywhere in the app, so the Downloads tab,
/// which stays mounted, doesn't need an app restart to show new downloads.
final getDownloadsProvider =
    FutureProvider.autoDispose<List<String>>((ref) async {
  Timer? debounce;
  final sub = DownloadService.changes.listen((_) {
    // several changes arrive together (metadata, then artwork)
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 300), ref.invalidateSelf);
  });
  ref.onDispose(() {
    debounce?.cancel();
    sub.cancel();
  });
  return DownloadService.getDownloadedItems();
});

/// The downloads, sorted and grouped for the Downloads tab. Follows
/// [getDownloadsProvider], so it updates when a download is added or removed.
final downloadedLibraryProvider =
    FutureProvider.autoDispose<DownloadedLibrary>((ref) async {
  final ids = await ref.watch(getDownloadsProvider.future);
  final items = <DownloadMetadata>[];
  final pending = <String>[];
  for (var id in ids) {
    try {
      items.add(await ref.read(downloadProvider(id)).getMetadata());
    } catch (_) {
      // no metadata yet: the download is still being set up
      pending.add(id);
    }
  }
  return DownloadedLibrary.from(items, pending: pending);
});

/// Cancels and removes every download. A function rather than the future
/// itself: the provider is created once, so reading a future here ran the
/// removal only the first time per app launch.
final cancelAndDeleteDownloadProvider = Provider<Future<void> Function()>(
  (ref) => DownloadService.cancelAndDeleteAllDownloads,
);

final downloadProgressProvider = StreamProvider.autoDispose
    .family<int?, String>((ref, itemId) =>
        ref.read(downloadProvider(itemId)).downloadProgress(1));
