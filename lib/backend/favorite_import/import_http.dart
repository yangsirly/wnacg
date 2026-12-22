import 'package:http/http.dart' as http;

const Duration defaultImportRequestTimeout = Duration(seconds: 20);

/// Parses a case-insensitive `Retry-After` header with non-negative integer
/// seconds. HTTP-date values are ignored and return `null`.
Duration? parseImportRetryAfter(Map<String, String> headers) {
  String? raw;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == 'retry-after') {
      raw = entry.value;
      break;
    }
  }
  final seconds = int.tryParse(raw?.trim() ?? '');
  if (seconds == null || seconds < 0) {
    return null;
  }
  return Duration(seconds: seconds);
}

/// Executes [action] with a bounded total timeout (including response body).
/// Self-created clients are always closed in `finally`; injected clients remain
/// owned by the caller.
Future<T> runWithImportClient<T>({
  http.Client? client,
  Duration timeout = defaultImportRequestTimeout,
  required Future<T> Function(http.Client client) action,
}) async {
  final ownsClient = client == null;
  final activeClient = client ?? http.Client();
  try {
    return await action(activeClient).timeout(timeout);
  } finally {
    if (ownsClient) {
      activeClient.close();
    }
  }
}
