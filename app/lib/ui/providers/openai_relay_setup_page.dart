import 'dart:async';

import 'package:workspace_pilot_client/workspace_pilot_client.dart' show ProviderApi;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/onboarding_state.dart';
import '../../state/openai_relay_setup.dart';
import '../theme/theme.dart';

/// Apple HIG one-stop OpenAI Relay configurator for Workspace Pilot v2.0 Pure Local edition.
///
/// One Base URL + one API Key automatically configures:
/// 1. Primary ChatGPT conversation route (`llm-pi-ai` Responses / Chat Completions)
/// 2. Default model for all new chats
/// 3. ChatGPT image generation service (`dsh-media` `openai-gpt-image`)
class OpenAiRelaySetupPage extends ConsumerStatefulWidget {
  const OpenAiRelaySetupPage({
    super.key,
    this.onboarding = false,
    this.onDone,
  });

  final bool onboarding;
  final VoidCallback? onDone;

  @override
  ConsumerState<OpenAiRelaySetupPage> createState() => _OpenAiRelaySetupPageState();
}

class _OpenAiRelaySetupPageState extends ConsumerState<OpenAiRelaySetupPage> {
  late final TextEditingController _urlCtrl;
  final TextEditingController _keyCtrl = TextEditingController();

  late ProviderApi _protocol;
  late List<String> _chatModels;
  late List<String> _imageModels;
  late String _primaryChat;
  late String _primaryImage;

  bool _obscureKey = true;
  bool _probing = false;
  bool _saving = false;
  String? _feedback;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    final profile = ref.read(openAiRelaySetupProvider);
    _urlCtrl = TextEditingController(text: profile.baseUrl);
    _protocol = profile.protocol;
    _chatModels = [...profile.chatModels];
    _imageModels = [...profile.imageModels];
    _primaryChat = profile.primaryChatModel;
    _primaryImage = profile.primaryImageModel;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  Future<void> _probe() async {
    if (_probing) return;
    final key = _keyCtrl.text.trim();
    if (key.isEmpty) {
      setState(() {
        _isError = true;
        _feedback = '请先输入中转站 API Key 再探测模型列表';
      });
      return;
    }
    setState(() {
      _probing = true;
      _isError = false;
      _feedback = '正在探测中转站 /v1/models…';
    });
    try {
      final result = await ref
          .read(openAiRelaySetupProvider.notifier)
          .probeModels(baseUrl: _urlCtrl.text, apiKey: key);
      if (!mounted) return;
      setState(() {
        if (result.chatModels.isNotEmpty) {
          _chatModels = [...result.chatModels];
          _primaryChat = result.recommendedChatModel!;
        }
        if (result.imageModels.isNotEmpty) {
          _imageModels = [...result.imageModels];
          _primaryImage = result.recommendedImageModel!;
        }
        _isError = false;
        _feedback = '探测成功：发现 ${result.chatModels.length} 个对话模型、${result.imageModels.length} 个生图模型';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isError = true;
        _feedback = '探测失败：$e';
      });
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _isError = false;
      _feedback = '正在保存密钥并同步对话模型与 ChatGPT 生图服务…';
    });
    try {
      final outcome = await ref.read(openAiRelaySetupProvider.notifier).saveAndApply(
        baseUrl: _urlCtrl.text,
        apiKey: _keyCtrl.text,
        protocol: _protocol,
        chatModels: _chatModels,
        primaryChatModel: _primaryChat,
        imageModels: _imageModels,
        primaryImageModel: _primaryImage,
      );
      if (!mounted) return;
      setState(() {
        _isError = !outcome.savedLocally;
        _feedback = outcome.message;
      });
      if (outcome.savedLocally) {
        if (widget.onboarding) {
          await ref.read(onboardingPrefsProvider.notifier).setKeySkipped(true);
          if (!mounted) return;
          widget.onDone?.call();
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(outcome.message ?? '中转站配置已保存')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isError = true;
          _feedback = '保存配置失败：$e';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _skipOnboarding() async {
    await ref.read(onboardingPrefsProvider.notifier).setKeySkipped(true);
    if (!mounted) return;
    widget.onDone?.call();
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(openAiRelaySetupProvider);
    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.onboarding,
        title: const Text('ChatGPT一键配置（纯本地版）'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: ShapeDecoration(
                  color: tokens.surfaceElevated,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: AppShape.radiusLg,
                    side: BorderSide(color: tokens.borderStrong, width: tokens.highContrast ? 1.5 : 0.75),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_awesome_rounded, color: scheme.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '单 Key 同步打通 ChatGPT 对话 + 图像生成',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '纯本地运行模式：所有逻辑、记忆、技能与平板操控均在小米 Pad 8 Pro 本机执行，仅向你填写的标准 OpenAI 中转站发送模型推理与生图请求；API Key 仅存入系统安全密钥库。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _urlCtrl,
                      decoration: const InputDecoration(
                        labelText: '中转站端点（自动补全 /v1）',
                        hintText: 'https://api.openai.com',
                        prefixIcon: Icon(Icons.link_rounded),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _keyCtrl,
                      obscureText: _obscureKey,
                      decoration: InputDecoration(
                        labelText: profile.hasSavedKey ? '中转站 API Key（已保存，留空则沿用已存密钥）' : '中转站 API Key',
                        hintText: 'sk-...',
                        prefixIcon: const Icon(Icons.vpn_key_outlined),
                        suffixIcon: IconButton(
                          tooltip: _obscureKey ? '显示' : '隐藏',
                          onPressed: () => setState(() => _obscureKey = !_obscureKey),
                          icon: Icon(_obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            children: [
                              ChoiceChip(
                                selected: _protocol == ProviderApi.openaiResponses,
                                label: const Text('OpenAI Responses（推荐）'),
                                onSelected: (_) => setState(() => _protocol = ProviderApi.openaiResponses),
                              ),
                              ChoiceChip(
                                selected: _protocol == ProviderApi.openaiCompletions,
                                label: const Text('Chat Completions'),
                                onSelected: (_) => setState(() => _protocol = ProviderApi.openaiCompletions),
                              ),
                            ],
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _probing ? null : _probe,
                          icon: _probing
                              ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.radar_rounded, size: 16),
                          label: const Text('探测模型'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text('主力对话模型（默认新对话）', style: Theme.of(context).textTheme.labelMedium),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in _chatModels.take(12))
                          ChoiceChip(
                            selected: _primaryChat == m,
                            label: Text(m, style: AppType.mono(size: 11)),
                            onSelected: (_) => setState(() => _primaryChat = m),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text('ChatGPT 图像生成模型（/v1/images/generations）', style: Theme.of(context).textTheme.labelMedium),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in _imageModels)
                          ChoiceChip(
                            selected: _primaryImage == m,
                            label: Text(m, style: AppType.mono(size: 11)),
                            onSelected: (_) => setState(() => _primaryImage = m),
                          ),
                      ],
                    ),
                    if (_feedback != null || profile.lastStatus != null) ...[
                      const SizedBox(height: 14),
                      Text(
                        _feedback ?? profile.lastStatus!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: _isError ? scheme.error : scheme.primary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.check_circle_outline_rounded),
                      label: const Text('一键保存并启用（ChatGPT 对话 + 生图）'),
                    ),
                    if (widget.onboarding) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _skipOnboarding,
                        child: const Text('稍后配置，先进入本地工作台'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
