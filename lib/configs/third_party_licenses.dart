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

const String jmComicApiLicenseAsset =
    'third_party/jm_metadata/JMComic-Api-Java-LICENSE.txt';
const String jsoupLicenseAsset = 'third_party/jm_metadata/jsoup-LICENSE.txt';
const String slf4jLicenseAsset = 'third_party/jm_metadata/slf4j-LICENSE.txt';
const String commonsLangNoticeAsset =
    'third_party/jm_metadata/commons-lang3-NOTICE.txt';
const String apacheLicenseAsset = 'third_party/jm_metadata/Apache-2.0-LICENSE.txt';

const String _flutterSearchBarAttributionHeader =
    'Package : flutter_search_bar\n'
    'Version : 3.0.0\n'
    'Source  : https://github.com/ArcticZeroo/flutter-search-bar\n'
    'Bundled : third_party/flutter_search_bar/\n\n';

const String _jmComicAttributionHeader =
    'JMComic-Api-Java v1.1.15\n'
    'Source: https://github.com/JUKOMU/JMComic-Api-Java\n\n';

class _BundledLicenseSpec {
  const _BundledLicenseSpec({
    required this.packageNames,
    required this.assetPath,
    this.attributionHeader = '',
  });

  final List<String> packageNames;
  final String assetPath;
  final String attributionHeader;
}

const List<_BundledLicenseSpec> _bundledSpecs = <_BundledLicenseSpec>[
  _BundledLicenseSpec(
    packageNames: <String>[openCcLicensePackage],
    assetPath: openCcLicenseAsset,
  ),
  _BundledLicenseSpec(
    packageNames: <String>[flutterSearchBarLicensePackage],
    assetPath: flutterSearchBarLicenseAsset,
    attributionHeader: _flutterSearchBarAttributionHeader,
  ),
  _BundledLicenseSpec(
    packageNames: <String>[
      'jmcomic-api',
      'jmcomic-core',
      'jmcomic-android-support',
    ],
    assetPath: jmComicApiLicenseAsset,
    attributionHeader: _jmComicAttributionHeader,
  ),
  _BundledLicenseSpec(
    packageNames: <String>['jsoup'],
    assetPath: jsoupLicenseAsset,
  ),
  _BundledLicenseSpec(
    packageNames: <String>['slf4j-api', 'slf4j-nop'],
    assetPath: slf4jLicenseAsset,
  ),
  _BundledLicenseSpec(
    packageNames: <String>['commons-lang3'],
    assetPath: commonsLangNoticeAsset,
    attributionHeader: 'Apache Commons Lang NOTICE\n\n',
  ),
  _BundledLicenseSpec(
    packageNames: <String>[
      'commons-lang3',
      'okhttp',
      'okhttp-urlconnection',
      'okio',
      'okio-jvm',
      'gson',
      'error_prone_annotations',
      'kotlin-stdlib',
      'kotlin-stdlib-common',
      'kotlin-stdlib-jdk7',
      'kotlin-stdlib-jdk8',
      'annotations',
      'desugar_jdk_libs_nio',
    ],
    assetPath: apacheLicenseAsset,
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
      yield LicenseEntryWithLineBreaks(spec.packageNames, body);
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
