import 'dart:isolate';

/// Payload byte threshold at or above which HTML parsing is offloaded to a
/// background isolate via [Isolate.run].
const int defaultSiteHtmlIsolateOffloadBytes = 32 * 1024; // 32 KiB

/// Executes a pure-Dart HTML parse task, offloading to a background isolate
/// when [offload] is true.
typedef SiteHtmlParseRunner =
    Future<R> Function<Q, R>(
      R Function(Q request) task,
      Q request, {
      required bool offload,
    });

SiteHtmlParseRunner? _htmlParseRunner;

/// Sets a test override for how HTML parse tasks are dispatched (inline vs
/// background isolate). Passing `null` restores the default [Isolate.run]
/// runner.
void setSiteHtmlParseRunnerForTest(SiteHtmlParseRunner? runner) {
  _htmlParseRunner = runner;
}

Future<R> _defaultSiteHtmlParseRunner<Q, R>(
  R Function(Q request) task,
  Q request, {
  required bool offload,
}) async {
  if (offload) {
    return Isolate.run(() => task(request));
  }
  return task(request);
}

/// Returns `true` when the UTF-8 encoded size of [html] is at least
/// [thresholdBytes], without allocating an encoded byte buffer.
bool shouldOffloadHtmlParse(
  String html, [
  int thresholdBytes = defaultSiteHtmlIsolateOffloadBytes,
]) {
  if (thresholdBytes <= 0) {
    return true;
  }
  if (html.length >= thresholdBytes) {
    return true;
  }
  if (html.length * 3 < thresholdBytes) {
    return false;
  }
  var bytes = 0;
  for (var i = 0; i < html.length; i++) {
    final codeUnit = html.codeUnitAt(i);
    if (codeUnit <= 0x7F) {
      bytes += 1;
    } else if (codeUnit <= 0x7FF) {
      bytes += 2;
    } else if (codeUnit >= 0xD800 &&
        codeUnit <= 0xDBFF &&
        i + 1 < html.length &&
        html.codeUnitAt(i + 1) >= 0xDC00 &&
        html.codeUnitAt(i + 1) <= 0xDFFF) {
      bytes += 4;
      i++;
    } else {
      bytes += 3;
    }
    if (bytes >= thresholdBytes) {
      return true;
    }
  }
  return false;
}

/// Runs a pure-Dart top-level/static [task] on [request], offloading it to a
/// background isolate via [Isolate.run] when the UTF-8 byte length of [html]
/// meets or exceeds [thresholdBytes].
Future<R> runSiteHtmlParse<Q, R>(
  R Function(Q request) task,
  Q request, {
  required String html,
  int thresholdBytes = defaultSiteHtmlIsolateOffloadBytes,
}) {
  final offload = shouldOffloadHtmlParse(html, thresholdBytes);
  final runner = _htmlParseRunner ?? _defaultSiteHtmlParseRunner;
  return runner(task, request, offload: offload);
}
