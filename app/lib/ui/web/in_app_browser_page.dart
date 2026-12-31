import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../common/m3e_components.dart';
import 'in_app_browser_router.dart';

/// Full-featured Android 17 Material 3 Expressive in-app browser.
///
/// Keeps all HTTP/HTTPS browsing inside Workspace Pilot (including `target="_blank"`
/// popups) with progress indication, history navigation, text zoom, dark-mode
/// synchronization, Share/Copy, and one-tap "Ask Workspace Pilot" page extraction.
class InAppBrowserPage extends StatefulWidget {
  const InAppBrowserPage({
    super.key,
    required this.initialUrl,
    this.initialTitle,
    this.onAskWorkspacePilot,
  });

  final Uri initialUrl;
  final String? initialTitle;
  final void Function(String prompt)? onAskWorkspacePilot;

  @override
  State<InAppBrowserPage> createState() => _InAppBrowserPageState();
}

class _InAppBrowserPageState extends State<InAppBrowserPage> {
  late final WebViewController _controller;
  late String _currentUrl;
  late String _title;
  int _progress = 0;
  bool _loading = true;
  bool _canGoBack = false;
  bool _canGoForward = false;
  int _textZoom = 100;
  String? _loadError;

  static const _zoomSteps = <int>[100, 115, 130];

  /// Rewrites `_blank` links and `window.open` so secondary pages remain inside
  /// Workspace Pilot's in-app browser rather than escaping to an external browser.
  static const _keepInAppJs = r'''
(function() {
  if (window.__workspacePilotInAppPatched) return;
  window.__workspacePilotInAppPatched = true;
  try {
    window.open = function(url) {
      if (typeof url === 'string' && url.length > 0) {
        window.location.href = url;
      }
      return window;
    };
    document.addEventListener('click', function(e) {
      var el = e.target;
      while (el && el.tagName !== 'A') el = el.parentElement;
      if (el && el.href && el.target === '_blank') {
        el.target = '_self';
      }
    }, true);
  } catch (_) {}
})();
''';

  @override
  void initState() {
    super.initState();
    _currentUrl = widget.initialUrl.toString();
    _title = (widget.initialTitle?.trim().isNotEmpty ?? false)
        ? widget.initialTitle!.trim()
        : (widget.initialUrl.host.isNotEmpty ? widget.initialUrl.host : _currentUrl);

    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              _progress = p.clamp(0, 100);
              _loading = p < 100;
            });
          },
          onPageStarted: (url) {
            if (!mounted) return;
            setState(() {
              _currentUrl = url;
              _loading = true;
              _loadError = null;
            });
            unawaited(_refreshNavState());
          },
          onPageFinished: (url) {
            if (!mounted) return;
            setState(() {
              _currentUrl = url;
              _loading = false;
              _progress = 100;
            });
            unawaited(_controller.runJavaScript(_keepInAppJs).catchError((_) {}));
            unawaited(_refreshTitleAndNav());
          },
          onWebResourceError: (err) {
            if (!mounted || err.isForMainFrame != true) return;
            setState(() {
              _loading = false;
              final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
              _loadError = err.description.isNotEmpty
                  ? err.description
                  : (isZh ? '网页加载失败' : 'Failed to load page');
            });
          },
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri == null) return NavigationDecision.prevent;
            if (InAppBrowserRouter.shouldOpenInApp(uri)) {
              return NavigationDecision.navigate;
            }
            final scheme = uri.scheme.toLowerCase();
            final isBenignInternal =
                scheme == 'about' || scheme == 'data' || scheme == 'blob';
            if (isBenignInternal) {
              return request.isMainFrame
                  ? NavigationDecision.prevent
                  : NavigationDecision.navigate;
            }
            if (request.isMainFrame && scheme != 'javascript') {
              // Non-web schemes (tel:, mailto:, app deep links) stay explicitly controlled.
              unawaited(launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false));
            }
            return NavigationDecision.prevent;
          },
        ),
      );

    if (Platform.isAndroid && controller.platform is AndroidWebViewController) {
      final android = controller.platform as AndroidWebViewController;
      unawaited(android.setMediaPlaybackRequiresUserGesture(false));
      unawaited(android.setTextZoom(_textZoom));
    }

    _controller = controller;
    unawaited(_controller.loadRequest(widget.initialUrl));
  }

  Future<void> _refreshNavState() async {
    try {
      final back = await _controller.canGoBack();
      final forward = await _controller.canGoForward();
      if (!mounted) return;
      setState(() {
        _canGoBack = back;
        _canGoForward = forward;
      });
    } catch (_) {}
  }

  Future<void> _refreshTitleAndNav() async {
    await _refreshNavState();
    try {
      final t = await _controller.getTitle();
      if (!mounted) return;
      if (t != null && t.trim().isNotEmpty) {
        setState(() => _title = t.trim());
      }
    } catch (_) {}
  }

  Future<void> _cycleZoom() async {
    final idx = _zoomSteps.indexOf(_textZoom);
    final next = _zoomSteps[(idx + 1) % _zoomSteps.length];
    setState(() => _textZoom = next);
    if (Platform.isAndroid && _controller.platform is AndroidWebViewController) {
      await (_controller.platform as AndroidWebViewController).setTextZoom(next);
    } else {
      await _controller.runJavaScript("document.documentElement.style.webkitTextSizeAdjust='$next%'").catchError((_) {});
    }
    if (!mounted) return;
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(isZh ? '文字缩放：$next%' : 'Text zoom: $next%'),
        duration: const Duration(milliseconds: 900),
      ),
    );
  }

  Future<void> _askWorkspacePilotAboutPage() async {
    String excerpt = '';
    try {
      final raw = await _controller.runJavaScriptReturningResult(
        '(document.body && document.body.innerText ? document.body.innerText : "").slice(0, 2000)',
      );
      excerpt = raw.toString().replaceAll(r'\n', '\n').replaceAll('"', '').trim();
    } catch (_) {}

    final isZh = mounted && Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final prompt = excerpt.isEmpty
        ? (isZh
              ? '请帮我总结这个网页的核心内容：\n标题：$_title\n链接：$_currentUrl'
              : 'Summarize the core content of this page:\nTitle: $_title\nURL: $_currentUrl')
        : (isZh
              ? '请帮我总结以下网页的核心要点：\n标题：$_title\n链接：$_currentUrl\n\n页面摘录：\n$excerpt'
              : 'Summarize the key points of this page:\nTitle: $_title\nURL: $_currentUrl\n\nExcerpt:\n$excerpt');

    final cb = widget.onAskWorkspacePilot ?? InAppBrowserRouter.onAskWorkspacePilot;
    if (cb != null) {
      cb(prompt);
      if (mounted) Navigator.of(context).pop();
      return;
    }
    await Clipboard.setData(ClipboardData(text: prompt));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isZh
              ? '已复制网页摘要提示词，可直接粘贴到对话发送'
              : 'Copied page summary prompt — paste into chat to send',
        ),
      ),
    );
  }

  String get _hostLabel {
    final uri = Uri.tryParse(_currentUrl);
    if (uri == null || uri.host.isEmpty) return _currentUrl;
    return uri.host;
  }

  bool get _isHttps => Uri.tryParse(_currentUrl)?.scheme.toLowerCase() == 'https';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final topPad = MediaQuery.paddingOf(context).top;
    final bottomPad = MediaQuery.paddingOf(context).bottom;

    return PopScope(
      canPop: !_canGoBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canGoBack) {
          unawaited(_controller.goBack());
        }
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Column(
          children: [
            // Top Android 17 M3E Address Bar
            Container(
              padding: EdgeInsets.fromLTRB(8, topPad + 6, 8, 8),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4), width: 0.5)),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                        ? '关闭内置浏览器'
                        : 'Close browser',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _isHttps ? Icons.lock_rounded : Icons.public_rounded,
                            size: 14,
                            color: _isHttps ? scheme.primary : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: scheme.onSurface,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  _hostLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: _loading
                        ? (Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh') ? '停止加载' : 'Stop loading')
                        : (Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh') ? '刷新网页' : 'Reload page'),
                    onPressed: () {
                      if (_loading) {
                        unawaited(_controller.runJavaScript('window.stop()').catchError((_) {}));
                        setState(() => _loading = false);
                      } else {
                        setState(() => _loadError = null);
                        unawaited(_controller.reload());
                      }
                    },
                    icon: Icon(_loading ? Icons.stop_rounded : Icons.refresh_rounded),
                  ),
                ],
              ),
            ),

            // Progress bar
            if (_loading)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  M3ExpressiveWavyProgress(
                    height: 3,
                    color: scheme.primary,
                  ),
                  LinearProgressIndicator(
                    value: _progress > 0 ? _progress / 100.0 : null,
                    minHeight: 1.5,
                    backgroundColor: Colors.transparent,
                    valueColor: AlwaysStoppedAnimation<Color>(scheme.primary.withValues(alpha: 0.55)),
                  ),
                ],
              )
            else
              const SizedBox(height: 0),

            // WebView Content
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  WebViewWidget(controller: _controller),
                  if (_loadError != null)
                    Container(
                      color: scheme.surface,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.wifi_off_rounded, size: 40, color: scheme.onSurfaceVariant),
                          const SizedBox(height: 12),
                          Text(
                            Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                                ? '内置浏览器暂时无法加载此页面'
                                : 'Unable to load this page in the built-in browser',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _loadError!,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.tonalIcon(
                            onPressed: () {
                              setState(() => _loadError = null);
                              unawaited(_controller.reload());
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(
                              Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                                  ? '重试加载'
                                  : 'Retry',
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),

            // Bottom Android 17 M3E Action Dock
            Container(
              padding: EdgeInsets.fromLTRB(12, 8, 12, bottomPad + 8),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4), width: 0.5)),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh') ? '后退' : 'Back',
                    onPressed: _canGoBack ? () => unawaited(_controller.goBack()) : null,
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
                  ),
                  IconButton(
                    tooltip: Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh') ? '前进' : 'Forward',
                    onPressed: _canGoForward ? () => unawaited(_controller.goForward()) : null,
                    icon: const Icon(Icons.arrow_forward_ios_rounded, size: 19),
                  ),
                  const Spacer(),
                  FilledButton.tonalIcon(
                    onPressed: _askWorkspacePilotAboutPage,
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: Text(
                      Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                          ? '问 Workspace Pilot'
                          : 'Ask Workspace Pilot',
                    ),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                        ? '文字缩放'
                        : 'Text zoom',
                    onPressed: _cycleZoom,
                    icon: const Icon(Icons.text_fields_rounded, size: 20),
                  ),
                  PopupMenuButton<String>(
                    tooltip: Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                        ? '更多操作'
                        : 'More actions',
                    onSelected: (action) async {
                      switch (action) {
                        case 'copy':
                          await Clipboard.setData(ClipboardData(text: _currentUrl));
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
                                    ? '已复制网页链接'
                                    : 'Copied page link',
                              ),
                            ),
                          );
                        case 'share':
                          await SharePlus.instance.share(ShareParams(text: '$_title\n$_currentUrl'));
                        case 'external':
                          final uri = Uri.tryParse(_currentUrl);
                          if (uri != null) {
                            await InAppBrowserRouter.open(uri, forceExternal: true);
                          }
                      }
                    },
                    itemBuilder: (ctx) {
                      final zh = Localizations.localeOf(ctx).languageCode.toLowerCase().startsWith('zh');
                      return [
                        PopupMenuItem(value: 'copy', child: Text(zh ? '复制链接' : 'Copy link')),
                        PopupMenuItem(value: 'share', child: Text(zh ? '分享网页' : 'Share page')),
                        PopupMenuItem(value: 'external', child: Text(zh ? '在系统浏览器打开' : 'Open in browser')),
                      ];
                    },
                    icon: const Icon(Icons.more_horiz_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
