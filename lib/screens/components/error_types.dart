const errorTypeNetwork = "NETWORK_ERROR";
const errorTypeDoh = "DOH_ERROR";
const errorTypePermission = "PERMISSION_ERROR";
const errorTypeTime = "TIME_ERROR";
const errorTypeUnderReview = "UNDER_VIEW_ERROR";
const errorTypeChallenge = "CHALLENGE_ERROR";
const errorTypeRateLimit = "RATE_LIMIT_ERROR";
const errorTypeServer = "SERVER_ERROR";

// 错误的类型, 方便照展示和谐的提示
String errorType(String error) {
  final lower = error.toLowerCase();
  if (lower.contains("sitechallengeexception") ||
      lower.contains("sitehttpexception(403") ||
      lower.contains("sitehttpexception(503")) {
    return errorTypeChallenge;
  }
  if (lower.contains("sitehttpexception(429")) {
    return errorTypeRateLimit;
  }
  if (lower.contains("sitehttpexception(500") ||
      lower.contains("sitehttpexception(502") ||
      lower.contains("sitehttpexception(504")) {
    return errorTypeServer;
  }
  if (lower.contains("dohexception") ||
      lower.contains("doh error:") ||
      lower.contains("doh resolution failed") ||
      lower.contains("doh returned no valid") ||
      lower.contains("doh http status") ||
      lower.contains("doh response exceeds") ||
      lower.contains("doh provider is disabled") ||
      lower.contains("doh endpoint must use https") ||
      lower.contains("non-https doh") ||
      lower.contains("bootstrap ips configured for doh") ||
      lower.contains("host for doh resolution")) {
    return errorTypeDoh;
  }
  if (lower.contains("socketexception") ||
      lower.contains("clientexception") ||
      lower.contains("handshakeexception") ||
      lower.contains("tlsexception") ||
      lower.contains("failed host lookup") ||
      lower.contains("no address associated with hostname") ||
      lower.contains("temporary failure in name resolution") ||
      lower.contains("nodename nor servname") ||
      lower.contains("no such host is known") ||
      lower.contains("network is unreachable") ||
      lower.contains("unreachable network") ||
      lower.contains("no route to host") ||
      lower.contains("unreachable host") ||
      lower.contains("host is down") ||
      lower.contains("timeout") ||
      lower.contains("timed out") ||
      lower.contains("deadline") ||
      lower.contains("connection refused") ||
      lower.contains("refused the network connection") ||
      lower.contains("connection reset") ||
      lower.contains("connection abort") ||
      lower.contains("connection closed") ||
      lower.contains("broken pipe") ||
      lower.contains("tls handshake") ||
      lower.contains("handshake error") ||
      lower.contains("failed to fetch") ||
      lower.contains("accountexception(network)")) {
    return errorTypeNetwork;
  }
  if (lower.contains("permission denied")) {
    return errorTypePermission;
  }
  if (lower.contains("time is not synchronize")) {
    return errorTypeTime;
  }
  if (lower.contains("under review")) {
    return errorTypeUnderReview;
  }
  return "";
}
