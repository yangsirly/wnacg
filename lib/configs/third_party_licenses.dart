import 'package:flutter/foundation.dart'
    show
        LicenseEntry,
        LicenseEntryWithLineBreaks,
        LicenseRegistry,
        debugPrint,
        visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;

typedef LicenseAssetLoader = Future<String> Function(String assetPath);

const String openCcLicensePackage = 'OpenCC';
const String openCcLicenseAsset = 'lib/assets/OpenCC-LICENSE.txt';

const String flutterSearchBarLicensePackage = 'flutter_search_bar';
const String flutterSearchBarLicenseAsset =
    'third_party/flutter_search_bar/LICENSE';

const String _flutterSearchBarAttributionHeader =
    'Package : flutter_search_bar\n'
    'Version : 3.0.0\n'
    'Source  : https://github.com/ArcticZeroo/flutter-search-bar\n'
    'Bundled : third_party/flutter_search_bar/\n\n';

class _BundledLicenseSpec {
  const _BundledLicenseSpec({
    required this.packageName,
    required this.assetPath,
    this.attributionHeader = '',
  });

  final String packageName;
  final String assetPath;
  final String attributionHeader;
}

const List<_BundledLicenseSpec> _bundledSpecs = <_BundledLicenseSpec>[
  _BundledLicenseSpec(
    packageName: openCcLicensePackage,
    assetPath: openCcLicenseAsset,
  ),
  _BundledLicenseSpec(
    packageName: flutterSearchBarLicensePackage,
    assetPath: flutterSearchBarLicenseAsset,
    attributionHeader: _flutterSearchBarAttributionHeader,
  ),
];

bool _registered = false;
LicenseAssetLoader _assetLoader = _defaultAssetLoader;

Future<String> _defaultAssetLoader(String assetPath) {
  return rootBundle.loadString(assetPath, cache: false);
}

String _normalizeLineEndings(String text) {
  return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

Stream<LicenseEntry> _collectBundledThirdPartyLicenses() async* {
  for (final spec in _bundledSpecs) {
    try {
      final raw = await _assetLoader(spec.assetPath);
      final normalized = _normalizeLineEndings(raw).trim();
      if (normalized.isEmpty) {
        continue;
      }
      final body = spec.attributionHeader.isEmpty
          ? normalized
          : '${spec.attributionHeader}$normalized';
      yield LicenseEntryWithLineBreaks(<String>[spec.packageName], body);
    } catch (error) {
      debugPrint(
        'Failed to load bundled license ${spec.assetPath}: ${error.runtimeType}',
      );
    }
  }
}

/// Registers local bundled third-party license notices lazily and at most once.
///
/// No asset I/O runs during registration; license files are read only when
/// Flutter's license viewer subscribes to [LicenseRegistry.licenses].
void registerBundledThirdPartyLicenses() {
  if (_registered) {
    return;
  }
  _registered = true;
  LicenseRegistry.addLicense(_collectBundledThirdPartyLicenses);
}

@visibleForTesting
bool get areBundledThirdPartyLicensesRegistered => _registered;

@visibleForTesting
void resetBundledThirdPartyLicensesForTest({LicenseAssetLoader? assetLoader}) {
  _registered = false;
  _assetLoader = assetLoader ?? _defaultAssetLoader;
}
