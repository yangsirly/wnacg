import 'package:event/event.dart';
import 'package:flutter/material.dart';
import 'package:wnacg/backend/site.dart' show isValidPublicImageHostname;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/components/mirror_picker_sheet.dart'
    show showMirrorPickerSheet;

const String defaultSiteHost = "https://www.wnacg.buzz";

/// Active mirror presets verified against the official publish page.
const Map<String, String> presetHostMap = {
  "https://www.wnacg.buzz": "ACGBUZZ",
  "https://www.wnacg.site": "ACGSITE",
};

/// Retired legacy presets removed from the selectable preset list.
/// Existing users still sitting on one of these legacy defaults are migrated
/// to [defaultSiteHost] unless they explicitly saved a custom source.
const Set<String> retiredPresetHosts = {
  "https://www.cloudwn.shop",
  "https://www.wnmanga.shop",
  "https://www.wnacg05.cc",
  "https://www.wn01.cfd",
  "https://www.wn01.shop",
  "https://www.wn07.ru",
};

String _extractOfficialMirrorHostname(String? raw) {
  if (raw == null) {
    return '';
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final uri = Uri.tryParse(
    trimmed.contains('://') ? trimmed : 'https://$trimmed',
  );
  if (uri == null || uri.host.isEmpty) {
    return '';
  }
  if (uri.hasPort && uri.port != 443) {
    return '';
  }
  return uri.host.trim().toLowerCase();
}

/// Canonical hostnames for all active and retired official wnacg preset
/// mirrors.
final Set<String> officialWnacgMirrorHostnames = Set<String>.unmodifiable(
  <String>{
    for (final origin in presetHostMap.keys)
      _extractOfficialMirrorHostname(origin),
    for (final origin in retiredPresetHosts)
      _extractOfficialMirrorHostname(origin),
  }..removeWhere((h) => h.isEmpty),
);

/// Returns `true` when [rawHostOrOrigin] (origin URL or bare hostname) belongs
/// to the official active or retired wnacg preset mirror family.
bool isOfficialWnacgMirrorHost(String? rawHostOrOrigin) {
  final hostname = _extractOfficialMirrorHostname(rawHostOrOrigin);
  return hostname.isNotEmpty && officialWnacgMirrorHostnames.contains(hostname);
}

/// Returns `true` when both [a] and [b] belong to the official wnacg preset
/// mirror family (active or retired).
bool areSameWnacgMirrorFamily(String? a, String? b) {
  return isOfficialWnacgMirrorHost(a) && isOfficialWnacgMirrorHost(b);
}

const String _hostSourcePropertyKey = "host_source";
const String _hostSourcePreset = "preset";
const String _hostSourceCustom = "custom";

final RegExp _hostControlOrSpacePattern = RegExp(r'[\x00-\x20\x7F\\]');

late String host;
final hostEvent = Event();

/// Validates and normalizes [raw] into a canonical standard-port HTTPS origin
/// (`https://host`), returning `null` if invalid or unsupported.
///
/// Non-443 ports, IP literals, and non-public/local hostnames are rejected to
/// match the image cache, preview, and AI origin policies (which all enforce
/// standard HTTPS port 443 and public DNS hostnames). Explicit `:443` is
/// normalized to the canonical portless origin.
String? normalizeValidHttpsHost(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || _hostControlOrSpacePattern.hasMatch(trimmed)) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      (uri.hasPort && uri.port != 443)) {
    return null;
  }
  final normalizedHost = uri.host.toLowerCase();
  if (!isValidPublicImageHostname(normalizedHost)) {
    return null;
  }
  return Uri(scheme: 'https', host: normalizedHost).origin;
}

Future initHost() async {
  final fcHost = await methods.loadProperty(k: "fc_host");
  final savedHost = await methods.loadProperty(k: "host");
  final savedSource = await methods.loadProperty(k: _hostSourcePropertyKey);
  final normalizedSaved = normalizeValidHttpsHost(savedHost);
  final hasStoredHost = savedHost.trim().isNotEmpty;

  String resolved;
  String resolvedSource;
  var persistHost = true;
  if (normalizedSaved == null) {
    resolved = defaultSiteHost;
    resolvedSource = _hostSourcePreset;
    // Keep non-empty historic host/source intact when falling back in memory.
    persistHost = !hasStoredHost;
  } else if (retiredPresetHosts.contains(normalizedSaved) &&
      savedSource != _hostSourceCustom) {
    resolved = defaultSiteHost;
    resolvedSource = _hostSourcePreset;
  } else {
    resolved = normalizedSaved;
    resolvedSource = savedSource.isNotEmpty
        ? savedSource
        : (presetHostMap.containsKey(resolved)
              ? _hostSourcePreset
              : _hostSourceCustom);
  }

  if (fcHost != "true") {
    await methods.saveProperty(k: "fc_host", v: "true");
  }
  if (persistHost) {
    if (savedHost != resolved) {
      await methods.saveProperty(k: "host", v: resolved);
    }
    if (savedSource != resolvedSource) {
      await methods.saveProperty(k: _hostSourcePropertyKey, v: resolvedSource);
    }
  }
  host = resolved;
}

/// Validates, persists, and activates a chosen HTTPS origin, broadcasting
/// [hostEvent] so per-origin account sessions remain strictly isolated.
Future<bool> applyHostSelection(
  String rawHost, {
  required bool isCustom,
}) async {
  final normalized = normalizeValidHttpsHost(rawHost);
  if (normalized == null) {
    return false;
  }
  await methods.saveProperty(k: "fc_host", v: "true");
  await methods.saveProperty(k: "host", v: normalized);
  await methods.saveProperty(
    k: _hostSourcePropertyKey,
    v: isCustom ? _hostSourceCustom : _hostSourcePreset,
  );
  host = normalized;
  hostEvent.broadcast();
  return true;
}

/// Returns the current initialized active mirror origin, or `null` if [host]
/// has not yet been initialized (for example in isolated unit tests).
String? activeHostOrNull() {
  try {
    final trimmed = host.trim();
    return trimmed.isEmpty ? null : trimmed;
  } catch (_) {
    return null;
  }
}

/// Formats a mirror origin or host string into a concise display label.
String formatMirrorHostLabel(String rawHost) {
  final trimmed = rawHost.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final preset = presetHostMap[trimmed];
  if (preset != null) {
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.host.isNotEmpty) {
      return '$preset (${parsed.host})';
    }
    return preset;
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed != null && parsed.host.isNotEmpty) {
    return parsed.host;
  }
  return trimmed;
}

String currentHost() {
  final active = activeHostOrNull();
  if (active == null) {
    return "未设置";
  }
  final preset = presetHostMap[active];
  if (preset != null) {
    return preset;
  }
  final parsed = Uri.tryParse(active);
  if (parsed != null && parsed.host.isNotEmpty) {
    return "自定义 (${parsed.host})";
  }
  return "自定义";
}

/// Builds the `label -> origin` map for the host selection dialog, keeping
/// preset hosts intact and appending any valid discovered mirrors not already
/// present in [presets].
Map<String, String> buildSelectableHostMap({
  Map<String, String> presets = presetHostMap,
  Iterable<String> discoveredMirrors = const <String>[],
}) {
  final seenOrigins = <String>{};
  final map = <String, String>{};
  for (final entry in presets.entries) {
    final normalized = normalizeValidHttpsHost(entry.key);
    if (normalized != null && seenOrigins.add(normalized)) {
      map[entry.value] = normalized;
    }
  }
  for (final raw in discoveredMirrors) {
    final normalized = normalizeValidHttpsHost(raw);
    if (normalized == null || !seenOrigins.add(normalized)) {
      continue;
    }
    final parsed = Uri.tryParse(normalized);
    final label = parsed != null && parsed.host.isNotEmpty
        ? '发现 (${parsed.host})'
        : normalized;
    map[label] = normalized;
  }
  return map;
}

Future<bool> chooseHost(BuildContext context) {
  return showMirrorPickerSheet(context);
}

Widget hostSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return ListTile(
        title: const Text("分流"),
        subtitle: Text("${currentHost()} (登录注册不上试试换分流或改变网络)"),
        onTap: () async {
          await chooseHost(context);
          if (context.mounted) setState(() {});
        },
      );
    },
  );
}
