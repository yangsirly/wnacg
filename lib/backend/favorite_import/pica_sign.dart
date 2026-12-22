import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Public app constants used by PicACG clients (picacg-qt `config.py`).
/// The signature key is the app HMAC secret, not a user credential.
const String picaApiBase = 'https://picaapi.picacomic.com/';
const String picaApiKey = 'C69BAF41DA5ABD1FFEDC6D2FEA56B';
const String picaAppChannel = '3';
const String picaAppVersion = '2.2.1.3.3.4';
const String picaBuildVersion = '45';
const String picaPlatform = 'android';
const String picaAccept = 'application/vnd.picacomic.com.v1+json';
const String picaUserAgent = 'okhttp/3.8.1';
const String picaImageQuality = 'original';

/// picacg-qt `ToolUtil.__SigFromNative` live return value.
const String picaSignatureKey =
    r'~d}$Q7$eIni=V)9\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn';

/// Relative path signed by PicACG: no scheme, no leading slash, query kept.
String picaSignPath(String urlOrPath) {
  var path = urlOrPath.trim();
  if (path.startsWith(picaApiBase)) {
    path = path.substring(picaApiBase.length);
  }
  while (path.startsWith('/')) {
    path = path.substring(1);
  }
  return path;
}

/// HMAC-SHA256 hex of `path + time + nonce + method + apiKey`, lowercased.
///
/// Matches picacg-qt `ToolUtil.__ConFromNative` + `HashKey`: version and
/// build number are sent as headers but are not part of the signed string.
String signPicaRequest({
  required String path,
  required String method,
  required String time,
  required String nonce,
}) {
  final raw = '${picaSignPath(path)}$time$nonce$method$picaApiKey'.toLowerCase();
  final hmac = Hmac(sha256, utf8.encode(picaSignatureKey));
  return hmac.convert(utf8.encode(raw)).toString();
}

String newPicaNonce([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

Map<String, String> picaHeaders({
  required String path,
  required String method,
  required String time,
  required String nonce,
  String? token,
  String appUuid = 'defaultUuid',
}) {
  final headers = <String, String>{
    'api-key': picaApiKey,
    'accept': picaAccept,
    'app-channel': picaAppChannel,
    'time': time,
    'app-uuid': appUuid,
    'nonce': nonce,
    'signature': signPicaRequest(
      path: path,
      method: method,
      time: time,
      nonce: nonce,
    ),
    'app-version': picaAppVersion,
    'image-quality': picaImageQuality,
    'app-platform': picaPlatform,
    'app-build-version': picaBuildVersion,
    'user-agent': picaUserAgent,
  };
  final methodUpper = method.toUpperCase();
  if (methodUpper == 'POST' || methodUpper == 'PUT') {
    headers['content-type'] = 'application/json; charset=UTF-8';
  }
  final auth = token?.trim() ?? '';
  if (auth.isNotEmpty) {
    headers['authorization'] = auth;
  }
  return headers;
}
