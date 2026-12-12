import 'package:material_ui/material_ui.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/components/download_item_tile.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/models/screen_paths.dart';
import 'package:jellyflix/providers/download_provider.dart';

class DownloadScreen extends HookConsumerWidget {
  const DownloadScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    // downloads queued (e.g. by Download Season) that haven't started yet
    final waiting = ref.watch(downloadQueueWaitingProvider).value ?? 0;
    final waitingRow = ListTile(
      leading: const Icon(Icons.schedule_rounded),
      title: Text(l10n.downloadsWaiting(waiting)),
      trailing: TextButton(
        onPressed: () async {
          final queue = ref.read(downloadQueueProvider);
          for (var itemId in queue.waitingIds) {
            await queue.remove(itemId);
          }
        },
        child: Text(l10n.cancelWaitingDownloads),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Text(AppLocalizations.of(context)!.downloads),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).buttonTheme.colorScheme!.onSecondary,
                borderRadius: BorderRadius.circular(5),
              ),
              child: const Text(
                'Beta',
                style: TextStyle(
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
      body: switch (ref.watch(getDownloadsProvider)) {
        AsyncValue(:final value?) when value.isNotEmpty || waiting > 0 =>
          ListView.builder(
            itemCount: value.length + (waiting > 0 ? 1 : 0),
            itemBuilder: (context, index) {
              if (waiting > 0) {
                if (index == 0) return waitingRow;
                index--;
              }
              return DownloadItemTile(
                  // keyed, so a row's state stays with its item when the
                  // list changes
                  key: ValueKey(value[index]),
                  itemId: value[index],
                  parentBranch: ScreenPaths.downloads);
            },
          ),
        AsyncValue(isLoading: true, hasValue: false) =>
          const Center(child: CircularProgressIndicator()),
        _ => Center(
            child: Text(AppLocalizations.of(context)!.noDownloads),
          ),
      },
    );
  }
}
