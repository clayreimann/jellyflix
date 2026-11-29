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
        AsyncValue(:final value?) when value.isNotEmpty => ListView.builder(
            itemCount: value.length,
            itemBuilder: (context, index) {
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
