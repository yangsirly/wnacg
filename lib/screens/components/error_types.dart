const ERROR_TYPE_NETWORK = "NETWORK_ERROR";
const ERROR_TYPE_PERMISSION = "PERMISSION_ERROR";
const ERROR_TYPE_TIME = "TIME_ERROR";
const ERROR_TYPE_UNDER_REVIEW = "UNDER_VIEW_ERROR";
const ERROR_TYPE_CHALLENGE = "CHALLENGE_ERROR";

// 错误的类型, 方便照展示和谐的提示
String errorType(String error) {
  final lower = error.toLowerCase();
  if (lower.contains("sitechallengeexception") ||
      lower.contains("sitehttpexception(403") ||
      lower.contains("sitehttpexception(503")) {
    return ERROR_TYPE_CHALLENGE;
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
    return ERROR_TYPE_NETWORK;
  }
  if (lower.contains("permission denied")) {
    return ERROR_TYPE_PERMISSION;
  }
  if (lower.contains("time is not synchronize")) {
    return ERROR_TYPE_TIME;
  }
  if (lower.contains("under review")) {
    return ERROR_TYPE_UNDER_REVIEW;
  }
  return "";
}
