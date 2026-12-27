import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' show closeAccountHttpClient;
import 'package:wnacg/backend/cache.dart' show closeImageCacheHttpClients;
import 'package:wnacg/backend/doh.dart'
    show DohProvider, activeDohProvider, defaultDohResolver, parseDohProvider;
import 'package:wnacg/backend/jm_host_discovery.dart' show closeJmHttpClient;
import 'package:wnacg/backend/site.dart' show closeSiteHttpClient;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/components/doh_picker_sheet.dart'
    show showDohPickerSheet;

const String dohProviderPropertyKey = 'doh_provider';
const Key settingsDohTileKey = Key('SETTINGS_DOH_TILE');

final ValueNotifier<int> dohEvent = ValueNotifier<int>(0);

/// Returns the currently active [DohProvider]. Defaults to [DohProvider.off].
DohProvider get currentDohProvider => activeDohProvider;

/// Loads the persisted DoH provider setting from SQLite `properties` without
/// making any network or DNS requests.
Future<void> initDoh() async {
  final saved = await methods.loadProperty(k: dohProviderPropertyKey);
  activeDohProvider = parseDohProvider(saved);
  defaultDohResolver.clearCache();
  defaultDohResolver.close();
}

/// Persists [provider] to SQLite `properties`, clears the in-memory DNS cache,
/// recycles pooled HTTP clients so subsequent requests honor the new transport,
/// and broadcasts [dohEvent].
///
/// Returns `true` when the active provider changed.
Future<bool> applyDohProvider(DohProvider provider) async {
  final previous = activeDohProvider;
  await methods.saveProperty(
    k: dohProviderPropertyKey,
    v: provider.storageValue,
  );
  activeDohProvider = provider;
  defaultDohResolver.clearCache();
  defaultDohResolver.close();
  closeSiteHttpClient();
  closeAccountHttpClient();
  closeImageCacheHttpClients();
  closeJmHttpClient();
  dohEvent.value++;
  return previous != provider;
}

/// Opens the single-level DoH provider picker bottom sheet.
Future<bool> chooseDohProvider(BuildContext context) {
  return showDohPickerSheet(context);
}

/// Settings list tile for configuring encrypted DNS (DoH).
Widget dohSetting() {
  return const _DohSettingTile();
}

class _DohSettingTile extends StatefulWidget {
  const _DohSettingTile();

  @override
  State<_DohSettingTile> createState() => _DohSettingTileState();
}

class _DohSettingTileState extends State<_DohSettingTile> {
  @override
  void initState() {
    super.initState();
    dohEvent.addListener(_onDohChanged);
  }

  @override
  void dispose() {
    dohEvent.removeListener(_onDohChanged);
    super.dispose();
  }

  void _onDohChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = currentDohProvider;
    return ListTile(
      key: settingsDohTileKey,
      title: const Text('加密 DNS (DoH)'),
      subtitle: Text(provider.label),
      onTap: () async {
        await chooseDohProvider(context);
        if (mounted) {
          setState(() {});
        }
      },
    );
  }
}
