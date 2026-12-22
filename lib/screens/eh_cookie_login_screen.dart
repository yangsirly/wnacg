import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/backend/favorite_import/eh_favorites.dart';

const Key ehCookieLoginDoneKey = Key('EH_COOKIE_LOGIN_DONE');
const Key ehCookieLoginSwitchManualKey = Key('EH_COOKIE_LOGIN_SWITCH_MANUAL');
const Key ehManualCookiePasteKey = Key('EH_MANUAL_COOKIE_PASTE');
const Key ehManualCookieParseTextKey = Key('EH_MANUAL_COOKIE_PARSE_TEXT');
const Key ehManualCookieParseClipboardKey = Key(
  'EH_MANUAL_COOKIE_PARSE_CLIPBOARD',
);
const Key ehManualMemberIdKey = Key('EH_MANUAL_MEMBER_ID');
const Key ehManualPassHashKey = Key('EH_MANUAL_PASS_HASH');
const Key ehManualIgneousKey = Key('EH_MANUAL_IGNEOUS');
const Key ehManualCookieSaveKey = Key('EH_MANUAL_COOKIE_SAVE');

/// Modern mobile Chrome UA without the Android WebView `; wv)` token that
/// frequently triggers Cloudflare challenges.
const String ehAndroidWebViewUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

const String ehIosWebViewUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) '
    'Version/18.1 Mobile/15E148 Safari/604.1';

const Map<String, String> ehWebViewRequestHeaders = <String, String>{
  'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7',
};

String buildEhWebViewUserAgent({TargetPlatform? platform}) {
  final target = platform ?? defaultTargetPlatform;
  if (target == TargetPlatform.iOS) {
    return ehIosWebViewUserAgent;
  }
  return ehAndroidWebViewUserAgent;
}

/// Checks whether a main-frame URL is allowed inside the E-Hentai login
/// WebView (E-Hentai domains plus Cloudflare challenge endpoints).
bool isAllowedEhLoginUrl(Uri? url) {
  if (url == null || url.scheme != 'https') {
    return false;
  }
  final host = url.host.toLowerCase();
  return host == 'e-hentai.org' ||
      host == 'forums.e-hentai.org' ||
      host == 'forums.e-hentai.org.' ||
      host == 'challenges.cloudflare.com' ||
      host.endsWith('.cloudflare.com');
}

/// Opens the phone-friendly manual E-Hentai Cookie import dialog.
/// Returns validated [EhCredentials] when saved, or `null` when cancelled.
Future<EhCredentials?> showEhManualCookieDialog(
  BuildContext context, {
  EhCredentials? initial,
}) {
  return showDialog<EhCredentials>(
    context: context,
    builder: (_) => EhManualCookieDialog(initial: initial),
  );
}

/// Phone login for E-Hentai. Only `e-hentai.org`, the forum host, and
/// Cloudflare challenge endpoints are allowed. The returned header contains
/// `ipb_member_id`, `ipb_pass_hash`, and optional `igneous`.
class EhCookieLoginScreen extends StatefulWidget {
  const EhCookieLoginScreen({super.key});

  @override
  State<EhCookieLoginScreen> createState() => _EhCookieLoginScreenState();
}

class _EhCookieLoginScreenState extends State<EhCookieLoginScreen> {
  InAppWebViewController? _controller;
  var _saving = false;
  String? _error;

  Future<void> _switchToManualImport() async {
    if (_saving) {
      return;
    }
    final credentials = await showEhManualCookieDialog(context);
    if (!mounted || credentials == null) {
      return;
    }
    final header = credentials.toCookieHeader();
    final sanitized = header.isEmpty ? '' : sanitizeCookieHeader(header);
    final ready = selectEhSessionCookie(sanitized);
    if (ready.isEmpty) {
      setState(() => _error = '手动填写的 Cookie 不完整，请确认必填项');
      return;
    }
    Navigator.of(context).pop(ready);
  }

  Future<void> _finish() async {
    if (_saving) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final manager = CookieManager.instance();
      final batches = <Cookie>[];
      for (final raw in const <String>[
        'https://e-hentai.org/',
        'https://forums.e-hentai.org/',
      ]) {
        batches.addAll(
          await manager.getCookies(
            url: WebUri(raw),
            webViewController: _controller,
          ),
        );
      }
      final header = batches
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
      final selected = selectEhSessionCookie(header);
      final sanitized = selected.isEmpty ? '' : sanitizeCookieHeader(selected);
      final ready = selectEhSessionCookie(sanitized);
      if (!mounted) {
        return;
      }
      if (ready.isEmpty) {
        setState(() => _error = '还没有登录成功，请完成论坛登录后再点完成');
        return;
      }
      Navigator.of(context).pop(ready);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '读取登录状态失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final userAgent = buildEhWebViewUserAgent();
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录 E-Hentai'),
        actions: [
          TextButton(
            key: ehCookieLoginDoneKey,
            onPressed: _saving ? null : _finish,
            child: Text(_saving ? '读取中' : '完成'),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              actions: [
                TextButton(
                  onPressed: () => setState(() => _error = null),
                  child: const Text('知道了'),
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '在页面里登录论坛账号，完成后点右上角『完成』。若卡在 Cloudflare 验证，可一键改用手动导入 Cookie。',
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: ehCookieLoginSwitchManualKey,
                    onPressed: _saving ? null : _switchToManualImport,
                    icon: const Icon(Icons.paste, size: 18),
                    label: const Text('改用手动导入 Cookie'),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(
                url: WebUri(
                  'https://forums.e-hentai.org/index.php?act=Login&CODE=00',
                ),
                headers: ehWebViewRequestHeaders,
              ),
              initialSettings: InAppWebViewSettings(
                userAgent: userAgent,
                javaScriptEnabled: true,
                domStorageEnabled: true,
                thirdPartyCookiesEnabled: true,
                sharedCookiesEnabled: true,
                javaScriptCanOpenWindowsAutomatically: true,
                supportMultipleWindows: false,
                mixedContentMode:
                    MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
                preferredContentMode: UserPreferredContentMode.MOBILE,
              ),
              onWebViewCreated: (controller) => _controller = controller,
              shouldOverrideUrlLoading: (controller, action) async {
                if (!action.isForMainFrame) {
                  return NavigationActionPolicy.ALLOW;
                }
                if (isAllowedEhLoginUrl(action.request.url)) {
                  return NavigationActionPolicy.ALLOW;
                }
                return NavigationActionPolicy.CANCEL;
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Dialog allowing users to paste a full Cookie snippet or fill the three
/// E-Hentai fields (`ipb_member_id`, `ipb_pass_hash`, optional `igneous`).
class EhManualCookieDialog extends StatefulWidget {
  const EhManualCookieDialog({super.key, this.initial});

  final EhCredentials? initial;

  @override
  State<EhManualCookieDialog> createState() => _EhManualCookieDialogState();
}

class _EhManualCookieDialogState extends State<EhManualCookieDialog> {
  final TextEditingController _paste = TextEditingController();
  late final TextEditingController _memberId = TextEditingController(
    text: widget.initial?.ipbMemberId ?? '',
  );
  late final TextEditingController _passHash = TextEditingController(
    text: widget.initial?.ipbPassHash ?? '',
  );
  late final TextEditingController _igneous = TextEditingController(
    text: widget.initial?.igneous ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _paste.dispose();
    _memberId.dispose();
    _passHash.dispose();
    _igneous.dispose();
    super.dispose();
  }

  void _applyParsedText(String raw) {
    final parsed = parseEhCookieMap(raw);
    if (parsed.isEmpty) {
      setState(() => _error = '未能识别有效字段，请检查是否包含 ipb_member_id 和 ipb_pass_hash');
      return;
    }
    setState(() {
      if (parsed.containsKey('ipb_member_id')) {
        _memberId.text = parsed['ipb_member_id']!;
      }
      if (parsed.containsKey('ipb_pass_hash')) {
        _passHash.text = parsed['ipb_pass_hash']!;
      }
      if (parsed.containsKey('igneous')) {
        _igneous.text = parsed['igneous']!;
      }
      final missingId = _memberId.text.trim().isEmpty;
      final missingHash = _passHash.text.trim().isEmpty;
      if (missingId || missingHash) {
        _error = '已填入识别到的字段，仍缺少必填项：'
            '${[if (missingId) 'ipb_member_id', if (missingHash) 'ipb_pass_hash'].join('、')}';
      } else {
        _error = null;
      }
    });
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (!mounted) {
        return;
      }
      if (text.trim().isEmpty) {
        setState(() => _error = '剪贴板为空，请先复制 Cookie 内容');
        return;
      }
      _paste.text = text;
      _applyParsedText(text);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '读取剪贴板失败，请直接粘贴到文本框');
      }
    }
  }

  void _submit() {
    final creds = EhCredentials.tryFromFields(
      ipbMemberId: _memberId.text,
      ipbPassHash: _passHash.text,
      igneous: _igneous.text,
    );
    if (creds == null) {
      setState(() => _error = '请填写必填项：ipb_member_id 和 ipb_pass_hash');
      return;
    }
    Navigator.of(context).pop(creds);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('手动导入 E-Hentai Cookie'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '可一键粘贴整段文本自动识别（支持换行 key: value 或分号 key=value;），也可直接填写下方字段。凭据仅保存在本机安全存储中。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ehManualCookiePasteKey,
              controller: _paste,
              maxLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: '粘贴整段 Cookie（可选）',
                hintText:
                    'ipb_member_id: xxx\nipb_pass_hash: yyy\nigneous: zzz',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  key: ehManualCookieParseClipboardKey,
                  onPressed: _pasteFromClipboard,
                  icon: const Icon(Icons.content_paste, size: 16),
                  label: const Text('从剪贴板粘贴解析'),
                ),
                TextButton(
                  key: ehManualCookieParseTextKey,
                  onPressed: () => _applyParsedText(_paste.text),
                  child: const Text('解析填入'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: ehManualMemberIdKey,
              controller: _memberId,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'ipb_member_id（必填）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ehManualPassHashKey,
              controller: _passHash,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'ipb_pass_hash（必填）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ehManualIgneousKey,
              controller: _igneous,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'igneous（选填）',
                border: OutlineInputBorder(),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: ehManualCookieSaveKey,
          onPressed: _submit,
          child: const Text('保存 Cookie'),
        ),
      ],
    );
  }
}
