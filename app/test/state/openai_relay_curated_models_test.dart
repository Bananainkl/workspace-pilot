import 'package:workspace_pilot/state/openai_relay_setup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('curated relay chat models keep exactly 6.3 Astra and 6.2 Sol alongside DeepSeek Flash', () {
    expect(kDefaultRelayChatModels, const ['gpt-6.3-astra', 'gpt-6.2-sol']);
    expect(kCuratedRelayChatModelSet, const {'gpt-6.3-astra', 'gpt-6.2-sol'});
    expect(kDeepSeekFlashModelId, 'deepseek-flash');
    expect(kDeepSeekRouteId, 'custom-deepseek-api');
  });

  test('curateRelayChatModels filters out removed models including gpt-6.2-astra and preserves order', () {
    final curated = curateRelayChatModels(const [
      'gpt-5.6-terra',
      'gpt-6.2-astra',
      'gpt-6.1-sol',
      'codex-auto-review',
      'gpt-6.3-astra',
      'gpt-6.2-sol',
      'gpt-5.3-codex-spark',
    ]);
    expect(curated, const ['gpt-6.3-astra', 'gpt-6.2-sol']);
  });

  test('curateRelayChatModels falls back to curated defaults when input has no matches', () {
    final curated = curateRelayChatModels(const ['unknown-model', 'gpt-6.2-astra', 'gpt-4o']);
    expect(curated, const ['gpt-6.3-astra', 'gpt-6.2-sol']);
  });
}
