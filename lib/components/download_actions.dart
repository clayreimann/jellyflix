import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/components/download_settings_dialog.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/models/bitrates.dart';
import 'package:jellyflix/providers/connectivity_provider.dart';
import 'package:jellyflix/providers/database_provider.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tentacle/tentacle.dart';
import 'package:universal_io/io.dart';

/// Starts downloading [itemId] at the download bitrate from settings. When
/// the item has a choice of audio tracks or external subtitles, asks which
/// to download first. Returns whether a download was started.
Future<bool> startDownload(
    BuildContext context, WidgetRef ref, String itemId) async {
  if ((Platform.isAndroid || Platform.isIOS) &&
      !(ref.read(connectivityProvider).isConnected)) {
    return false;
  }

  int downloadBitrate =
      await ref.read(databaseProvider("settings")).get("downloadBitrate") ??
          BitRates.defaultBitrate();

  PlaybackInfoResponse downloadInfo = await ref
      .read(downloadProvider(itemId))
      .getDownloadInfo(downloadBitrate: downloadBitrate);

  int audioCount = downloadInfo.mediaSources![0].mediaStreams!
      .where((element) =>
          element.type == MediaStreamType.audio &&
          downloadInfo.mediaSources!.first.transcodingUrl != null)
      .length;
  int subtitleCount = downloadInfo.mediaSources![0].mediaStreams!
      .where((element) =>
          element.type == MediaStreamType.subtitle &&
          element.deliveryMethod == SubtitleDeliveryMethod.external_)
      .length;

  if (!context.mounted) return false;
  if (audioCount > 1 || subtitleCount > 0) {
    var selectedSettings = await showDialog(
      context: context,
      builder: (context) {
        return DownloadSettingsDialog(
          downloadInfo: downloadInfo,
        );
      },
    );

    if (selectedSettings == null ||
        selectedSettings?.$1 == null && selectedSettings?.$2 == null) {
      return false;
    }

    ref.read(downloadProvider(itemId)).downloadItem(
        audioStreamIndex: selectedSettings.$1,
        subtitleStreamIndex: selectedSettings.$2,
        downloadBitrate: downloadBitrate);
  } else {
    ref
        .read(downloadProvider(itemId))
        .downloadItem(downloadBitrate: downloadBitrate);
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(AppLocalizations.of(context)!.startedDownload),
      duration: const Duration(seconds: 1),
    ));
  }
  return true;
}
