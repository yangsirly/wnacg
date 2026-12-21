import 'package:event/event.dart';
import 'package:flutter/material.dart';
import 'package:wnacg/backend/mirror_discovery.dart'
    show mirrorDiscoveryService;
import 'package:wnacg/backend/site.dart' show isValidPublicImageHostname;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/methods.dart';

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

Future _updateHost(
  BuildContext context,
  String choose, {
  required bool isCustom,
}) async {
  final ok = await applyHostSelection(choose, isCustom: isCustom);
  if (!ok && context.mounted) {
    defaultToast(context, '请填写有效的公开 HTTPS 域名（仅支持默认 443 端口）');
  }
}

String currentHost() {
  final preset = presetHostMap[host];
  if (preset != null) {
    return preset;
  }
  final parsed = Uri.tryParse(host);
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

Future _showSelectableHostDialog(
  BuildContext context, {
  required List<String> discoveredMirrors,
}) async {
  final options = buildSelectableHostMap(discoveredMirrors: discoveredMirrors);
  final selected = await chooseMapDialog(
    context,
    title: "分流",
    values: options,
  );
  if (selected != null && context.mounted) {
    await _updateHost(
      context,
      selected,
      isCustom: !presetHostMap.containsKey(selected),
    );
  }
}

Future chooseHost(BuildContext context) async {
  var choose = await chooseListDialog(
    context,
    values: ["选择预设", "刷新可用线路", "手动输入"],
    title: '分流',
  );
  if (!context.mounted) return;
  if ("选择预设" == choose) {
    final cached = await mirrorDiscoveryService.loadCachedMirrors();
    if (!context.mounted) return;
    await _showSelectableHostDialog(context, discoveredMirrors: cached);
  } else if ("刷新可用线路" == choose) {
    final result = await mirrorDiscoveryService.discoverMirrors(
      forceRefresh: true,
    );
    if (!context.mounted) return;
    if (result.hasError) {
      defaultToast(
        context,
        result.mirrors.isNotEmpty
            ? '刷新失败，已保留当前线路与缓存'
            : '刷新失败，暂无可用缓存',
      );
    } else if (result.mirrors.isEmpty) {
      defaultToast(context, '未发现新的可用线路');
    }
    await _showSelectableHostDialog(
      context,
      discoveredMirrors: result.mirrors,
    );
  } else if ("手动输入" == choose) {
    choose = await displayTextInputDialog(context, src: host);
    if (choose != null) {
      if (context.mounted) {
        await _updateHost(context, choose, isCustom: true);
      }
    }
  }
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
