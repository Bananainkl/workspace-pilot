import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'in_app_browser_page.dart';

/// Unified router that keeps all HTTP/HTTPS web browsing inside Workspace Pilot's
/// embedded Chromium/WKWebView browser instead of escaping to external Chrome
/// or Safari.
///
/// Only non-HTTP schemes (`tel:`, `mailto:`, `workspacepilot:`, app deep links) or
/// explicit user taps on "Open in External Browser" leave the app.
abstract final class InAppBrowserRouter {
  /// Attached to `MaterialApp.navigatorKey` so even state-layer link triggers
  /// without a `BuildContext` route through the in-app browser.
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>(debugLabel: 'workspace_pilot_root_navigator');

  /// Test hook allowing widget/unit tests to assert in-app interception without
  /// spinning up platform WebView channels.
  @visibleForTesting
  static Future<bool> Function(Uri uri, {String? title, bool forceExternal})? testHandler;

  /// Optional callback registered by the active chat screen so the browser's
  /// "Ask Workspace Pilot" button can insert the page URL/excerpt directly into the
  /// composer.
  static void Function(String prompt)? onAskWorkspacePilot;

  /// Returns true when [uri] should stay inside the embedded in-app browser.
  static bool shouldOpenInApp(Uri uri, {bool forceExternal = false}) {
    if (forceExternal) return false;
    final scheme = uri.scheme.toLowerCase();
    return scheme == 'http' || scheme == 'https';
  }

  /// Opens [uri] inside Workspace Pilot's built-in browser for HTTP/HTTPS URLs, or
  /// delegates non-web schemes / explicit external requests to the OS.
  static Future<bool> open(
    Uri uri, {
    BuildContext? context,
    String? title,
    bool forceExternal = false,
  }) async {
    final hook = testHandler;
    if (hook != null) {
      return hook(uri, title: title, forceExternal: forceExternal);
    }
    if (!shouldOpenInApp(uri, forceExternal: forceExternal)) {
      return launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false);
    }

    final navigator = (context != null && context.mounted ? Navigator.maybeOf(context) : null) ??
        navigatorKey.currentState;
    if (navigator == null) {
      return false;
    }

    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => InAppBrowserPage(
            initialUrl: uri,
            initialTitle: title,
            onAskWorkspacePilot: onAskWorkspacePilot,
          ),
        ),
      ),
    );
    return true;
  }
}
