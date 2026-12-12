import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/models/download_metadata.dart';
import 'package:jellyflix/models/downloaded_library.dart';
import 'package:jellyflix/providers/api_provider.dart';
import 'package:jellyflix/providers/connectivity_provider.dart';
import 'package:jellyflix/providers/logger_provider.dart';
import 'package:jellyflix/services/download_queue.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:universal_io/io.dart';

final downloadProvider = Provider.family<DownloadService, String>(
    (ref, itemId) => DownloadService(ref.read(apiProvider),
        itemId: itemId,
        connectivityService: ref.read(connectivityProvider),
        logger: ref.read(loggerProvider)));

/// How many downloads are set up and transferred at once. Downloading a
/// whole season otherwise starts a transcode on the server for every
/// episode together.
const maxConcurrentDownloads = 3;

/// The app-wide download queue. Downloads added here start a few at a time,
/// in order; the rest wait (saved, so they survive an app restart).
final downloadQueueProvider = Provider<DownloadQueue>((ref) {
  final queue = DownloadQueue(
    start: (download) async {
      if (!ref.read(connectivityProvider).isConnected ||
          ref.read(apiProvider).currentUser == null) {
        // stays at the front of the queue and is tried again later
        throw StateError("offline: download stays queued");
      }
      final service = ref.read(downloadProvider(download.itemId));
      // started some other way (the item's own Download button) while it
      // was waiting: nothing to do
      if (await service.isTransferring() ||
          await service.calculateProgress() != null) {
        return;
      }
      service.downloadItem(
          downloadBitrate: download.downloadBitrate,
          audioStreamIndex: download.audioStreamIndex,
          subtitleStreamIndex: download.subtitleStreamIndex);
    },
    isDone: (itemId) async =>
        !await ref.read(downloadProvider(itemId)).isTransferring(),
    maxConcurrent: () => maxConcurrentDownloads,
    storage: () async => File(
        "${await DownloadService.getDownloadDirectory()}${Platform.pathSeparator}_queue.json"),
    onChanged: DownloadService.notifyChanged,
    // transfers still running from before an app restart take their slots
    restoreActive: () async => [
      for (var itemId in await DownloadService.getDownloadedItems())
        if (await ref.read(downloadProvider(itemId)).isTransferring()) itemId
    ],
  );
  ref.onDispose(queue.dispose);
  // picks up downloads left waiting when the app was closed. The queue is
  // first read by the Downloads tab and show pages, so after login.
  queue.pump();
  return queue;
});

/// How many queued downloads are waiting for a free slot. Updates live.
final downloadQueueWaitingProvider = StreamProvider.autoDispose<int>((ref) {
  final queue = ref.watch(downloadQueueProvider);
  final controller = StreamController<int>();
  controller.add(queue.waitingCount);
  final sub = DownloadService.changes
      .listen((_) => controller.add(queue.waitingCount));
  ref.onDispose(() {
    sub.cancel();
    controller.close();
  });
  return controller.stream.distinct();
});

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

/// Cancels and removes every download, and empties the download queue.
/// A function rather than the future
/// itself: the provider is created once, so reading a future here ran the
/// removal only the first time per app launch.
final cancelAndDeleteDownloadProvider =
    Provider<Future<void> Function()>((ref) => () async {
          // first, so no waiting download starts while the rest are removed
          await ref.read(downloadQueueProvider).clear();
          await DownloadService.cancelAndDeleteAllDownloads();
        });

final downloadProgressProvider = StreamProvider.autoDispose
    .family<int?, String>((ref, itemId) =>
        ref.read(downloadProvider(itemId)).downloadProgress(1));
