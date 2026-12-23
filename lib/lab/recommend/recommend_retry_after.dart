import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;

/// Extracts a safe server-provided `Retry-After` duration when available.
Duration? folderAnalysisRetryAfter(Object error) {
  if (error is site.SiteHttpException) {
    return error.retryAfter;
  }
  if (error is account.AccountException) {
    return error.retryAfter;
  }
  return null;
}
