import 'dart:async';

import 'package:flutter/material.dart';

import '../../projects/long_term_memory_service.dart';
import '../common/brief_notice.dart';
import '../common/m3e_components.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';

/// Viewer, editor, and manual retrospection trigger for Workspace Pilot's on-device
/// global long-term user memory (`LONG_TERM_MEMORY.md`).
class LongTermMemoryPage extends StatefulWidget {
  const LongTermMemoryPage({super.key});

  @override
  State<LongTermMemoryPage> createState() => _LongTermMemoryPageState();
}

class _LongTermMemoryPageState extends State<LongTermMemoryPage> {
  final _service = LongTermMemoryService.shared;
  final _editor = TextEditingController();
  LongTermMemoryState? _state;
  bool _loading = true;
  bool _saving = false;
  bool _retrospecting = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final s = await _service.load();
    if (!mounted) return;
    _editor.text = s.content;
    setState(() {
      _state = s;
      _loading = false;
      _dirty = false;
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _service.saveContent(_editor.text);
      await _load();
      if (mounted) {
        final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
        ScaffoldMessenger.maybeOf(context)?.showBriefNotice(
          isZh ? '长期记忆已安全保存（已自动脱敏）' : 'Long-term memory saved (secrets redacted)',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleAuto(bool value) async {
    await _service.setAutoRetrospect(value);
    final cur = _state;
    if (cur != null && mounted) {
      setState(() {
        _state = LongTermMemoryState(
          content: cur.content,
          autoRetrospectEnabled: value,
          substantiveTurnCount: cur.substantiveTurnCount,
          lastRetrospectionAt: cur.lastRetrospectionAt,
          memoryPath: cur.memoryPath,
        );
      });
    }
  }

  Future<void> _runRetrospection() async {
    setState(() => _retrospecting = true);
    try {
      final updated = await _service.runLocalRetrospection();
      if (!mounted) return;
      _editor.text = updated.content;
      setState(() {
        _state = updated;
        _dirty = false;
      });
      final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
      ScaffoldMessenger.maybeOf(context)?.showBriefNotice(
        isZh ? '已完成本地跨项目复盘并更新长期记忆' : 'Local cross-project review complete',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('复盘失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _retrospecting = false);
    }
  }

  String _formatDate(DateTime? dt, {required bool isZh}) {
    if (dt == null) return isZh ? '尚未执行自动复盘' : 'No review yet';
    final l = dt.toLocal();
    return '${l.year}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')} '
        '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final scheme = Theme.of(context).colorScheme;
    final state = _state;

    return AppPage.list(
      title: isZh ? '长期记忆与定期复盘' : 'Long-Term Memory & Review',
      children: _loading
          ? [
              const Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: M3ExpressiveLoadingIndicator(size: 32, contained: false)),
              ),
            ]
          : [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  color: scheme.surfaceContainerLow,
                  child: Column(
                    children: [
                      SwitchListTile.adaptive(
                        secondary: Icon(Icons.auto_awesome_rounded, color: scheme.primary),
                        title: Text(isZh ? '自动定期复盘（默认开启）' : 'Auto Periodic Review'),
                        subtitle: Text(
                          isZh
                              ? '每 8 次深度对话或每周自动沉淀偏好与项目经验，严禁写入密钥'
                              : 'Summarizes preferences & project lessons every 8 substantive turns',
                        ),
                        value: state?.autoRetrospectEnabled ?? true,
                        onChanged: (v) => unawaited(_toggleAuto(v)),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.history_rounded),
                        title: Text(isZh ? '最近复盘时间' : 'Last review'),
                        subtitle: Text(
                          '${_formatDate(state?.lastRetrospectionAt, isZh: isZh)} · '
                          '${isZh ? '本周期深度对话' : 'Substantive turns'}: ${state?.substantiveTurnCount ?? 0}/8',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _retrospecting ? null : () => unawaited(_runRetrospection()),
                        icon: _retrospecting
                            ? const M3ExpressiveLoadingIndicator(size: 16, contained: false)
                            : const Icon(Icons.summarize_outlined, size: 18),
                        label: Text(isZh ? '立即复盘总结' : 'Review Now'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.tonalIcon(
                      onPressed: (!_dirty || _saving) ? null : () => unawaited(_save()),
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: Text(isZh ? '保存修改' : 'Save'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      isZh ? 'LONG_TERM_MEMORY.md（自动注入所有对话）' : 'LONG_TERM_MEMORY.md (Injected into chats)',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _editor,
                      maxLines: 18,
                      minLines: 10,
                      onChanged: (_) {
                        if (!_dirty) setState(() => _dirty = true);
                      },
                      style: AppType.mono(size: 12.5).copyWith(height: 1.45),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: scheme.surfaceContainerLowest,
                        border: OutlineInputBorder(borderRadius: AppShape.radiusMd),
                        contentPadding: const EdgeInsets.all(14),
                      ),
                    ),
                  ],
                ),
              ),
            ],
    );
  }
}
