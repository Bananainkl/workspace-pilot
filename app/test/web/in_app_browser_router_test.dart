import 'package:workspace_pilot/ui/web/in_app_browser_router.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() {
    InAppBrowserRouter.testHandler = null;
  });

  group('InAppBrowserRouter policy', () {
    test('keeps http and https URLs inside the in-app browser by default', () {
      expect(InAppBrowserRouter.shouldOpenInApp(Uri.parse('https://www.project.com.hk')), isTrue);
      expect(InAppBrowserRouter.shouldOpenInApp(Uri.parse('http://example.com/docs')), isTrue);
      expect(InAppBrowserRouter.shouldOpenInApp(Uri.parse('HTTPS://example.com/workspace-pilot')), isTrue);
    });

    test('delegates non-web schemes and explicit external overrides', () {
      expect(InAppBrowserRouter.shouldOpenInApp(Uri.parse('tel:+85212345678')), isFalse);
      expect(InAppBrowserRouter.shouldOpenInApp(Uri.parse('mailto:hi@example.com')), isFalse);
      expect(InAppBrowserRouter.shouldOpenInApp(Uri.parse('workspacepilot://open/settings')), isFalse);
      expect(
        InAppBrowserRouter.shouldOpenInApp(Uri.parse('https://example.com'), forceExternal: true),
        isFalse,
      );
    });

    test('routes open() calls through interceptor with title preserved', () async {
      Uri? captured;
      String? capturedTitle;
      bool? capturedForce;
      InAppBrowserRouter.testHandler = (uri, {title, forceExternal = false}) async {
        captured = uri;
        capturedTitle = title;
        capturedForce = forceExternal;
        return true;
      };

      final ok = await InAppBrowserRouter.open(
        Uri.parse('https://www.project.com.hk/zh-hk/individual/products.html'),
        title: 'Project HK',
      );
      expect(ok, isTrue);
      expect(captured?.host, 'www.project.com.hk');
      expect(capturedTitle, 'Project HK');
      expect(capturedForce, isFalse);
    });
  });
}
