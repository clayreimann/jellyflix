import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/components/download_actions.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:material_ui/material_ui.dart';

/// What an [EpisodeDownloadButton] shows and does when tapped.
enum EpisodeDownloadState {
  /// Not downloaded: tap to download.
  none,

  /// Waiting in the download queue: tap to take it off the queue.
  queued,

  /// Downloading: shows progress, tap to cancel.
  downloading,

  /// Partly downloaded and stopped: shows progress, tap to resume.
  paused,

  /// Downloaded: tap to remove (after confirming).
  complete;

  static EpisodeDownloadState from(
      {required int? progress,
      required bool isDownloading,
      required bool isQueued}) {
    if (progress != null && progress >= 100) return complete;
    if (isDownloading) return downloading;
    if (progress != null) return paused;
    if (isQueued) return queued;
    return none;
  }
}

/// A download button for one episode row: a download icon, a progress ring
/// while downloading, a clock while queued and a check when done.
class EpisodeDownloadButton extends HookConsumerWidget {
  final String itemId;

  const EpisodeDownloadButton({super.key, required this.itemId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final service = ref.read(downloadProvider(itemId));
    final queue = ref.watch(downloadQueueProvider);

    // Checked once, and again when this item's download changes, instead of
    // polling every row of the season every second.
    final refresh = useState(0);
    useEffect(() {
      final sub = DownloadService.changes
          // "" is announced when every download is removed
          .where((id) => id == itemId || id == "")
          .listen((_) => refresh.value++);
      return sub.cancel;
    }, [itemId]);
    final checked = useFuture(
        useMemoized(() => service.calculateProgress().catchError((_) => null),
            [itemId, refresh.value]),
        preserveState: true);

    int? progress = checked.data;
    final transferring =
        service.isDownloading || (progress != null && progress < 100);
    if (transferring) {
      // polls until the download completes
      progress = ref.watch(downloadProgressProvider(itemId)).value ?? progress;
    }

    final state = EpisodeDownloadState.from(
        progress: progress,
        isDownloading: service.isDownloading,
        isQueued: queue.isWaiting(itemId));

    void done() => refresh.value++;

    return switch (state) {
      EpisodeDownloadState.none => IconButton(
          tooltip: l10n.download,
          icon: const Icon(Icons.file_download_outlined),
          onPressed: () async {
            if (await startDownload(context, ref, itemId)) done();
          },
        ),
      EpisodeDownloadState.queued => IconButton(
          tooltip: l10n.cancelDownload,
          icon: const Icon(Icons.schedule_rounded),
          onPressed: () async {
            await queue.remove(itemId);
            done();
          },
        ),
      EpisodeDownloadState.downloading => IconButton(
          tooltip: l10n.cancelDownload,
          icon: _ProgressRing(
              progress: progress, child: const Icon(Icons.stop_rounded)),
          onPressed: () async {
            await service.cancelDownload();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(l10n.canceledDownload),
                duration: const Duration(seconds: 1),
              ));
            }
            done();
          },
        ),
      EpisodeDownloadState.paused => IconButton(
          tooltip: l10n.resumeDownload,
          icon: _ProgressRing(
              progress: progress,
              child: const Icon(Icons.file_download_outlined)),
          onPressed: () async {
            await service.resumeDownload();
            done();
          },
        ),
      EpisodeDownloadState.complete => IconButton(
          tooltip: l10n.deleteDownload,
          icon: Icon(Icons.download_done_rounded,
              color: Theme.of(context).colorScheme.primary),
          onPressed: () async {
            final remove = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(l10n.deleteDownload),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(l10n.cancel),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(l10n.deleteDownload),
                  ),
                ],
              ),
            );
            if (remove != true) return;
            await service.removeDownload();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(l10n.removedDownload),
                duration: const Duration(seconds: 1),
              ));
            }
            done();
          },
        ),
    };
  }
}

class _ProgressRing extends StatelessWidget {
  final int? progress;
  final Widget child;

  const _ProgressRing({required this.progress, required this.child});

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 28,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(
            // spins while the download is being set up
            value: progress == null ? null : progress! / 100,
            strokeWidth: 2.5,
          ),
          IconTheme.merge(data: const IconThemeData(size: 16), child: child),
        ],
      ),
    );
  }
}
