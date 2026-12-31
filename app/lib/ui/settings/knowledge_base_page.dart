import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../knowledge/kb_asset.dart';
import '../../knowledge/kb_corpus_config.dart';
import '../../knowledge/kb_corpus_manager.dart';
import '../../knowledge/kb_models.dart';
import '../../l10n/l10n.dart';
import '../../state/knowledge_state.dart';
import '../common/m3e_components.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'settings_widgets.dart';

/// Settings › Knowledge Base: built-in full FTS5 Project KB toggle, extraction
/// & index status, and interactive test search.
class KnowledgeBasePage extends ConsumerStatefulWidget {
  const KnowledgeBasePage({super.key});

  @override
  ConsumerState<KnowledgeBasePage> createState() => _KnowledgeBasePageState();
}

class _KnowledgeBasePageState extends ConsumerState<KnowledgeBasePage> {
  final TextEditingController _searchController = TextEditingController();
  final KbCorpusManager _corpus = KbCorpusManager.shared;
  bool _searching = false;
  bool _searchedOnce = false;
  String? _searchError;
  List<KbHit> _hits = const [];

  @override
  void initState() {
    super.initState();
    _corpus.addListener(_onCorpusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(ref.read(knowledgeProvider.notifier).ensureBuiltInReady());
        unawaited(_corpus.refreshLocalState());
      }
    });
  }

  void _onCorpusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _corpus.removeListener(_onCorpusChanged);
    _searchController.dispose();
    super.dispose();
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit >= 2 ? 1 : 0)} ${units[unit]}';
  }

  String _extractStageText(L10n l10n, KbExtractStage stage) => switch (stage) {
        KbExtractStage.checking => l10n.kbExtractChecking,
        KbExtractStage.loadingAsset => l10n.kbExtractLoading,
        KbExtractStage.decompressing => l10n.kbExtractDecompressing,
        KbExtractStage.verifying => l10n.kbExtractVerifying,
        KbExtractStage.ready => l10n.kbStatusReady,
        KbExtractStage.missingAsset => l10n.kbStatusMissingAsset,
        KbExtractStage.error => l10n.kbValidationFailed,
        KbExtractStage.idle => l10n.kbStatusNotReady,
      };

  Future<void> _runTestSearch() async {
    final query = _searchController.text.trim();
    if (query.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _searchedOnce = true;
      _searchError = null;
    });
    try {
      final hits = await ref.read(knowledgeProvider.notifier).testSearch(query);
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _searching = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _searchError = error.toString();
        _hits = const [];
        _searching = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final kb = ref.watch(knowledgeProvider);
    final notifier = ref.read(knowledgeProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final colors = WorkspacePilotColors.of(context);

    final extracting = kb.extractStage == KbExtractStage.checking ||
        kb.extractStage == KbExtractStage.loadingAsset ||
        kb.extractStage == KbExtractStage.decompressing ||
        kb.extractStage == KbExtractStage.verifying;

    final validation = kb.validation;
    String formatCount(int value) {
      final raw = value.toString();
      return raw.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
    }
    final statsSummary = validation == null
        ? null
        : validation.isFull
            ? l10n.kbStatsLine(
                l10n.kbFormatFull,
                formatCount(validation.docCount),
                formatCount(validation.chunkCount),
                _formatBytes(validation.fileBytes),
              )
            : l10n.kbStatsCompactLine(
                l10n.kbFormatCompact,
                formatCount(validation.docCount),
                _formatBytes(validation.fileBytes),
              );

    return AppPage.list(
      title: l10n.kbSettingsTitle,
      children: [
        SettingsSection(
          children: [
            SettingsSwitchTile(
              icon: AppIcons.skill,
              tinted: false,
              title: l10n.kbProjectMode,
              subtitle: l10n.kbProjectModeDesc,
              value: kb.enabled,
              onChanged: (next) => unawaited(notifier.setEnabled(next)),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.kbSourceSection,
          children: [
            SettingsTile(
              icon: AppIcons.skill,
              tinted: false,
              title: l10n.kbSourceBuiltin,
              subtitle: l10n.kbSourceBuiltinDesc,
              trailing: Icon(AppIcons.verified, size: 20, color: scheme.primary),
            ),
            SettingsTile(
              icon: extracting
                  ? null
                  : kb.extractStage == KbExtractStage.missingAsset || kb.extractStage == KbExtractStage.error
                      ? AppIcons.warning
                      : AppIcons.verified,
              tinted: false,
              danger: kb.extractStage == KbExtractStage.missingAsset || kb.extractStage == KbExtractStage.error,
              title: _extractStageText(l10n, kb.extractStage),
              subtitle: kb.extractError ?? statsSummary,
              trailing: extracting
                  ? const M3ExpressiveLoadingIndicator(size: 26, contained: false)
                  : kb.extractStage == KbExtractStage.idle || kb.extractStage == KbExtractStage.error
                      ? TextButton(
                          onPressed: () => unawaited(notifier.ensureBuiltInReady()),
                          child: Text(
                            kb.extractStage == KbExtractStage.error ? l10n.kbExtractRetry : l10n.kbExtractNow,
                          ),
                        )
                      : null,
            ),
          ],
        ),
        SettingsSection(
          title: l10n.kbCorpusSection,
          children: [
            Builder(builder: (context) {
              final cs = _corpus.state;
              final active = cs.phase == KbCorpusPhase.downloading ||
                  cs.phase == KbCorpusPhase.fetchingMeta ||
                  cs.phase == KbCorpusPhase.verifying;
              final statusLabel = switch (cs.phase) {
                KbCorpusPhase.idle => KbCorpusConfig.isConfigured ? l10n.kbCorpusIdle : l10n.kbCorpusUnconfigured,
                KbCorpusPhase.fetchingMeta => l10n.kbCorpusFetching,
                KbCorpusPhase.downloading => l10n.kbCorpusDownloading,
                KbCorpusPhase.paused => l10n.kbCorpusPaused,
                KbCorpusPhase.verifying => l10n.kbCorpusVerifying,
                KbCorpusPhase.ready => cs.message ?? l10n.kbCorpusReady,
                KbCorpusPhase.error => l10n.kbCorpusError,
              };
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l10n.kbCorpusTitle, style: Theme.of(context).textTheme.titleSmall),
                              const SizedBox(height: 2),
                              Text(
                                cs.error ?? cs.message ?? statusLabel,
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: cs.phase == KbCorpusPhase.error
                                          ? colors.danger
                                          : scheme.onSurfaceVariant,
                                    ),
                              ),
                            ],
                          ),
                        ),
                        if (active)
                          TextButton(
                            onPressed: _corpus.pause,
                            child: Text(l10n.kbCorpusPause),
                          )
                        else if (cs.phase == KbCorpusPhase.ready)
                          TextButton(
                            onPressed: () => unawaited(_corpus.deleteOffline()),
                            child: Text(l10n.kbCorpusDelete),
                          )
                        else
                          FilledButton.tonal(
                            onPressed: KbCorpusConfig.isConfigured ? () => unawaited(_corpus.startOrResume()) : null,
                            child: Text(cs.phase == KbCorpusPhase.paused ? l10n.kbCorpusResume : l10n.kbCorpusDownload),
                          ),
                      ],
                    ),
                    if (cs.totalBytes > 0) ...[
                      const SizedBox(height: 8),
                      LinearProgressIndicator(value: cs.fraction),
                      const SizedBox(height: 4),
                      Text(
                        '${_formatBytes(cs.downloadedBytes)} / ${_formatBytes(cs.totalBytes)}'
                        '${cs.phase == KbCorpusPhase.downloading && cs.speedBytesPerSec > 0 ? ' · ${(_formatBytes(cs.speedBytesPerSec.round()))}/s' : ''}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      l10n.kbCorpusDesc,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              );
            }),
          ],
        ),
        SettingsSection(
          title: l10n.kbTestSection,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => unawaited(_runTestSearch()),
                          decoration: InputDecoration(
                            hintText: l10n.kbTestHint,
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _searching ? null : _runTestSearch,
                        child: _searching
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: M3ExpressiveLoadingIndicator(size: 16, contained: false),
                              )
                            : Text(l10n.kbTestRun),
                      ),
                    ],
                  ),
                  if (_searchError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _searchError!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.danger),
                    ),
                  ] else if (_searchedOnce && !_searching && _hits.isEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      l10n.kbTestEmpty,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                  for (final hit in _hits) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.45)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  hit.title,
                                  style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                ),
                              ),
                              if (hit.locator.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                  decoration: ShapeDecoration(
                                    color: scheme.primaryContainer,
                                    shape: const StadiumBorder(),
                                  ),
                                  child: Text(
                                    hit.locator,
                                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                          color: scheme.onPrimaryContainer,
                                          fontWeight: FontWeight.w600,
                                        ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            hit.path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            hit.snippet,
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
  }
}
