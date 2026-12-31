import 'dart:async';

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/local_only_mode.dart';
import '../../state/multi_engine_state.dart';
import '../../state/openai_relay_setup.dart';
import '../../tablet/tablet_capabilities.dart';
import '../common/m3e_components.dart';
import '../providers/openai_relay_setup_page.dart';
import '../theme/theme.dart';

/// Multi-Engine & Hermes Ops Cockpit (modeled after `Hy4ri/hermes-mobile`,
/// `rusty4444/ares`, and OpenAI Codex Desktop) tailored for Xiaomi Pad 8 Pro 3:2
/// and iPadOS split workbenches, while degrading cleanly to a full page on phones.
class OpsCockpitView extends ConsumerStatefulWidget {
  const OpsCockpitView({super.key});

  @override
  ConsumerState<OpsCockpitView> createState() => _OpsCockpitViewState();
}

class _OpsCockpitViewState extends ConsumerState<OpsCockpitView> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 5, vsync: this);
  late final TextEditingController _codexUrlCtrl;
  final TextEditingController _codexTokenCtrl = TextEditingController();
  late final TextEditingController _hermesUrlCtrl;
  final TextEditingController _hermesTokenCtrl = TextEditingController();
  String _logLevelFilter = 'all';

  @override
  void initState() {
    super.initState();
    final initial = ref.read(multiEngineProvider);
    _codexUrlCtrl = TextEditingController(text: initial.codexEndpoint);
    _hermesUrlCtrl = TextEditingController(text: initial.hermesEndpoint);
  }

  @override
  void dispose() {
    _tabs.dispose();
    _codexUrlCtrl.dispose();
    _codexTokenCtrl.dispose();
    _hermesUrlCtrl.dispose();
    _hermesTokenCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final state = ref.watch(multiEngineProvider);
    final caps = ref.watch(tabletCapabilitiesProvider);
    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Active engine + Pad 8 Pro memory concurrency bar.
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.splitterRest, width: 0.5)),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              M3ExpressiveButtonGroup<EngineKind>(
                expand: false,
                compact: true,
                height: 30,
                selected: state.activeEngine,
                onSelected: (engine) => ref.read(multiEngineProvider.notifier).selectActiveEngine(engine),
                items: [
                  const M3ExpressiveGroupItem(value: EngineKind.dsh, label: 'DSH'),
                  M3ExpressiveGroupItem(
                    value: EngineKind.codex,
                    label: 'Codex · ${_statusLabel(state.codexStatus, isZh)}',
                  ),
                  M3ExpressiveGroupItem(
                    value: EngineKind.hermes,
                    label: 'Hermes · ${_statusLabel(state.hermesStatus, isZh)}',
                  ),
                ],
              ),
              Text(
                isZh
                    ? '${caps.totalRamGb}GB RAM · 并发建议 ≤ ${caps.recommendedLocalEngineConcurrency}'
                    : '${caps.totalRamGb}GB RAM · Recommended concurrency ≤ ${caps.recommendedLocalEngineConcurrency}',
                style: AppType.mono(size: 10).copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (state.pendingApprovals.isNotEmpty)
          _PendingApprovalsBanner(approvals: state.pendingApprovals),
        TabBar(
          controller: _tabs,
          isScrollable: false,
          labelPadding: const EdgeInsets.symmetric(horizontal: 4),
          labelStyle: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
          unselectedLabelStyle: Theme.of(context).textTheme.labelMedium,
          tabs: [
            Tab(text: isZh ? '引擎' : 'Engines'),
            const Tab(text: 'Memory'),
            const Tab(text: 'Skills'),
            const Tab(text: 'Cron'),
            Tab(text: isZh ? '回滚' : 'Rollback'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              _buildEnginesTab(context, state),
              _buildMemoryTab(context, state),
              _buildSkillsTab(context, state),
              _buildCronTab(context, state),
              _buildCheckpointsAndLogsTab(context, state),
            ],
          ),
        ),
      ],
    );
  }

  EdgeInsets _listPadding(BuildContext context) =>
      EdgeInsets.fromLTRB(12, 12, 12, 24 + MediaQuery.paddingOf(context).bottom);

  Widget _buildEnginesTab(BuildContext context, MultiEngineState state) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final notifier = ref.read(multiEngineProvider.notifier);
    final relay = ref.watch(openAiRelaySetupProvider);
    final localOnly = ref.watch(localOnlyModeProvider);
    final tokens = WorkbenchTokens.of(context);
    final scheme = Theme.of(context).colorScheme;
    final codexPack = state.inventory.statusOf(EngineKind.codex);
    final hermesPack = state.inventory.statusOf(EngineKind.hermes);

    return ListView(
      padding: _listPadding(context),
      children: [
        // ── Route A Primary: Pure-Local OpenAI Relay (ChatGPT + Image Gen) ──
        _OpsCard(
          title: isZh ? 'ChatGPT · 路线 A' : 'ChatGPT · Route A',
          badge: relay.syncedToLocalEngine
              ? (isZh ? '已同步本地引擎' : 'Synced')
              : relay.hasSavedKey
              ? (isZh ? '已存密钥待同步' : 'Key saved')
              : (isZh ? '未配置' : 'Not configured'),
          accent: tokens.engineWorkspacePilot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isZh
                    ? '端点：${relay.normalizedBaseUrl}\n主力对话：${relay.primaryChatModel}  ·  图像生成：${relay.primaryImageModel}'
                    : 'Endpoint: ${relay.normalizedBaseUrl}\nChat: ${relay.primaryChatModel}  ·  Image: ${relay.primaryImageModel}',
                style: AppType.mono(size: 11).copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const OpenAiRelaySetupPage()),
                    ),
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: Text(isZh ? '一键配置 / 更换中转站' : 'Configure / Change relay'),
                  ),
                  if (relay.hasSavedKey)
                    OutlinedButton.icon(
                      onPressed: () => unawaited(ref.read(openAiRelaySetupProvider.notifier).syncSavedProfileToLocalEngine()),
                      icon: const Icon(Icons.sync_rounded, size: 16),
                      label: Text(isZh ? '重新同步到本地引擎' : 'Re-sync to local engine'),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: localOnly,
                onChanged: (v) => unawaited(ref.read(localOnlyModeProvider.notifier).setEnabled(v)),
                title: Text(
                  isZh
                      ? '纯本地纯净模式（阻断更新/论坛/远程中继/CDN 外联）'
                      : 'Local-only mode (blocks updates, forums, relays & CDNs)',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // ── OpenAI Codex App-Server Card ──
        _OpsCard(
          title: 'OpenAI Codex (codex app-server JSON-RPC 2.0)',
          badge: _statusLabel(state.codexStatus, isZh),
          accent: tokens.engineCodex,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _codexUrlCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: isZh ? 'Codex WebSocket 地址' : 'Codex WebSocket URL',
                  helperText: isZh ? '支持本机 PRoot 或远端 SSH / WSS' : 'Supports local PRoot or remote SSH / WSS',
                  hintText: 'ws://127.0.0.1:4500',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _codexTokenCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: isZh ? 'Bearer Token（可选）' : 'Bearer Token (optional)',
                  helperText: isZh ? '仅存本地安全密钥库，不入日志' : 'Stored in local keystore only; never logged',
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: state.codexStatus == EngineLinkStatus.connecting
                        ? null
                        : () => unawaited(
                            notifier.connectCodex(
                              endpoint: _codexUrlCtrl.text,
                              bearerToken: _codexTokenCtrl.text.isEmpty ? null : _codexTokenCtrl.text,
                            ),
                          ),
                    icon: const Icon(Icons.link_rounded, size: 16),
                    label: Text(
                      state.codexStatus == EngineLinkStatus.connected
                          ? (isZh ? '重连 Codex' : 'Reconnect Codex')
                          : (isZh ? '连接 Codex' : 'Connect Codex'),
                    ),
                  ),
                  if (state.codexStatus == EngineLinkStatus.connected)
                    OutlinedButton(
                      onPressed: () => unawaited(notifier.disconnectCodex()),
                      child: Text(isZh ? '断开' : 'Disconnect'),
                    ),
                  OutlinedButton.icon(
                    onPressed: codexPack?.installed == true ? () => unawaited(notifier.startLocalCodexPack()) : null,
                    icon: const Icon(Icons.memory_rounded, size: 16),
                    label: Text(
                      codexPack?.installed == true
                          ? (isZh ? '启动本机 PRoot Codex' : 'Start local PRoot Codex')
                          : (isZh ? '本机 Codex 包未安装' : 'Local Codex pack not installed'),
                    ),
                  ),
                ],
              ),
              if (state.codexError != null) ...[
                const SizedBox(height: 8),
                Text(state.codexError!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.error)),
              ],
              const SizedBox(height: 12),
              Text(
                isZh ? 'Sandbox 权限档位（配合 ExecPolicy 双向审批）' : 'Sandbox profile (paired with ExecPolicy)',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  for (final profile in SandboxProfile.values)
                    ChoiceChip(
                      selected: state.codexSandbox == profile,
                      label: Text(profile.wireValue),
                      onSelected: (_) => unawaited(notifier.setCodexSandbox(profile)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Git Worktrees (${state.codexWorktrees.length})',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _promptNewWorktree(context),
                    icon: const Icon(Icons.account_tree_outlined, size: 16),
                    label: Text(isZh ? '新建本地 Worktree' : 'New Worktree'),
                  ),
                ],
              ),
              for (final wt in state.codexWorktrees)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(wt.isMain ? Icons.star_outline_rounded : Icons.fork_right_rounded, size: 18),
                  title: Text(wt.branch, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(wt.path, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // ── Hermes Agent Gateway Card ──
        _OpsCard(
          title: isZh ? 'Hermes Agent Gateway（REST + WS · 记忆/技能/定时/回滚）' : 'Hermes Agent Gateway (REST + WS)',
          badge: _statusLabel(state.hermesStatus, isZh),
          accent: tokens.engineHermes,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _hermesUrlCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: isZh ? 'Hermes Gateway 地址' : 'Hermes Gateway URL',
                  helperText: isZh ? '支持本机 PRoot / Tailscale / 局域网' : 'Supports local PRoot / Tailscale / LAN',
                  hintText: 'http://127.0.0.1:18789',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _hermesTokenCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: isZh ? 'Bearer Token（可选）' : 'Bearer Token (optional)',
                  helperText: isZh ? '仅存本地安全密钥库，不入日志' : 'Stored in local keystore only; never logged',
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: state.hermesStatus == EngineLinkStatus.connecting
                        ? null
                        : () => unawaited(
                            notifier.connectHermes(
                              endpoint: _hermesUrlCtrl.text,
                              bearerToken: _hermesTokenCtrl.text.isEmpty ? null : _hermesTokenCtrl.text,
                            ),
                          ),
                    icon: const Icon(Icons.hub_outlined, size: 16),
                    label: Text(
                      state.hermesStatus == EngineLinkStatus.connected
                          ? (isZh ? '重连 Hermes' : 'Reconnect Hermes')
                          : (isZh ? '连接 Hermes' : 'Connect Hermes'),
                    ),
                  ),
                  if (state.hermesStatus == EngineLinkStatus.connected)
                    OutlinedButton(
                      onPressed: () => unawaited(notifier.refreshHermesOps()),
                      child: Text(isZh ? '刷新状态' : 'Refresh'),
                    ),
                  OutlinedButton.icon(
                    onPressed: hermesPack?.installed == true ? () => unawaited(notifier.startLocalHermesPack()) : null,
                    icon: const Icon(Icons.bolt_rounded, size: 16),
                    label: Text(
                      hermesPack?.installed == true
                          ? (isZh ? '启动本机 PRoot Hermes' : 'Start local PRoot Hermes')
                          : (isZh ? '本机 Hermes 包未安装' : 'Local Hermes pack not installed'),
                    ),
                  ),
                ],
              ),
              if (state.hermesError != null) ...[
                const SizedBox(height: 8),
                Text(state.hermesError!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.error)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        // ── Security Gate Card ──
        SwitchListTile(
          value: state.requireBiometricForHighRisk,
          onChanged: (v) => unawaited(notifier.setRequireBiometricForHighRisk(v)),
          title: Text(isZh ? '高危命令生物识别二次确认' : 'Biometric gate for high-risk commands'),
          subtitle: Text(
            isZh
                ? '当 Codex ExecPolicy / Hermes 触发 High / Critical 风险审批时要求指纹或锁屏验证'
                : 'Require fingerprint or device unlock on High / Critical approvals',
          ),
        ),
      ],
    );
  }

  Widget _buildMemoryTab(BuildContext context, MultiEngineState state) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    if (state.memoryDocs.isEmpty) {
      return _EmptyOpsHint(
        icon: Icons.psychology_outlined,
        title: isZh ? '尚未载入 Hermes 记忆文件' : 'No Hermes memory loaded',
        subtitle: isZh
            ? '连接 Hermes Gateway 后可在此直接审阅、编辑和保存 MEMORY.md 与 USER.md 跨会话进化记忆。'
            : 'Connect Hermes Gateway to review, edit, and save MEMORY.md and USER.md.',
      );
    }
    return ListView.separated(
      padding: _listPadding(context),
      itemCount: state.memoryDocs.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) {
        final doc = state.memoryDocs[i];
        return _MemoryDocCard(
          doc: doc,
          onSave: (updated) => unawaited(ref.read(multiEngineProvider.notifier).saveMemoryDocument(doc.name, updated)),
        );
      },
    );
  }

  Widget _buildSkillsTab(BuildContext context, MultiEngineState state) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  isZh ? '本地 / 引擎技能（${state.skills.length}）' : 'Local / Engine Skills (${state.skills.length})',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: () => _promptNewLocalSkill(context),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: Text(isZh ? '新建本地 Skill' : 'New Skill'),
              ),
            ],
          ),
        ),
        Expanded(
          child: state.skills.isEmpty
              ? _EmptyOpsHint(
                  icon: Icons.extension_outlined,
                  title: isZh ? '暂无 agentskills.io 技能' : 'No agentskills.io skills yet',
                  subtitle: isZh
                      ? '点击右上角即可在本地工作区 `.workspace-pilot/skills/` 沉淀新的可复用 Skill，无需连接任何远端服务。'
                      : 'Tap New Skill to save a reusable skill locally under `.workspace-pilot/skills/`.',
                )
              : ListView.builder(
                  padding: _listPadding(context),
                  itemCount: state.skills.length,
                  itemBuilder: (ctx, i) {
                    final skill = state.skills[i];
                    return SwitchListTile(
                      value: skill.enabled,
                      onChanged: (v) => unawaited(ref.read(multiEngineProvider.notifier).toggleSkill(skill.id, v)),
                      title: Text(skill.name),
                      subtitle: Text(
                        isZh ? '${skill.description}\n来源：${skill.source}' : '${skill.description}\nSource: ${skill.source}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildCronTab(BuildContext context, MultiEngineState state) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  isZh ? '定时任务（${state.cronJobs.length}）' : 'Scheduled Jobs (${state.cronJobs.length})',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: state.hermesStatus == EngineLinkStatus.connected ? () => _promptNewCron(context) : null,
                icon: const Icon(Icons.add_alarm_rounded, size: 16),
                label: Text(isZh ? '新建定时任务' : 'New Job'),
              ),
            ],
          ),
        ),
        Expanded(
          child: state.cronJobs.isEmpty
              ? _EmptyOpsHint(
                  icon: Icons.schedule_rounded,
                  title: isZh ? '暂无定时任务' : 'No scheduled jobs',
                  subtitle: isZh
                      ? '支持标准 Cron 表达式或自然语言周期（如每天 09:00 汇总 PR 与运行结果推送到消息网关）。'
                      : 'Supports standard cron schedules and recurring summaries.',
                )
              : ListView.builder(
                  padding: _listPadding(context),
                  itemCount: state.cronJobs.length,
                  itemBuilder: (ctx, i) {
                    final job = state.cronJobs[i];
                    return Card(
                      child: ListTile(
                        title: Text(job.name),
                        subtitle: Text('${job.schedule} · ${job.prompt}', maxLines: 2, overflow: TextOverflow.ellipsis),
                        trailing: IconButton(
                          tooltip: isZh ? '删除任务' : 'Delete job',
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => unawaited(ref.read(multiEngineProvider.notifier).deleteCronJob(job.id)),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildCheckpointsAndLogsTab(BuildContext context, MultiEngineState state) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final filteredLogs = [
      for (final log in state.logs.reversed)
        if (_logLevelFilter == 'all' || log.level == _logLevelFilter) log,
    ];
    return ListView(
      padding: _listPadding(context),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                isZh
                    ? '文件快照回滚（/rollback · ${state.checkpoints.length}）'
                    : 'Checkpoints (/rollback · ${state.checkpoints.length})',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: () => unawaited(
                ref.read(multiEngineProvider.notifier).createLocalCheckpoint(
                  summary: isZh ? '手动工作区快照' : 'Manual workspace snapshot',
                ),
              ),
              icon: const Icon(Icons.bookmark_add_outlined, size: 16),
              label: Text(isZh ? '创建本地快照' : 'Snapshot'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (state.checkpoints.isEmpty)
          Text(
            isZh
                ? '点击右上角「创建本地快照」即可在平板本地备份当前改动文件，随时一键 /rollback 恢复。'
                : 'Tap Snapshot to back up modified workspace files locally for quick /rollback.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          )
        else
          for (final cp in state.checkpoints)
            Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.history_rounded),
                title: Text(cp.summary.isEmpty ? cp.id : cp.summary, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  isZh
                      ? '${cp.changedFiles.length} 个文件 · ${cp.createdAt.toLocal()}'
                      : '${cp.changedFiles.length} files · ${cp.createdAt.toLocal()}',
                ),
                trailing: OutlinedButton(
                  onPressed: () => unawaited(ref.read(multiEngineProvider.notifier).rollbackCheckpoint(cp.id)),
                  child: Text(isZh ? '回滚' : 'Rollback'),
                ),
              ),
            ),
        const SizedBox(height: 14),
        if (state.gatewayChannels.isNotEmpty) ...[
          Text(isZh ? '消息网关通道' : 'Gateway Channels', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final ch in state.gatewayChannels)
                Chip(
                  avatar: Icon(
                    ch.connected ? Icons.check_circle_outline : Icons.error_outline,
                    size: 16,
                  ),
                  label: Text('${ch.platform}${ch.accountLabel != null ? ' (${ch.accountLabel})' : ''}'),
                ),
            ],
          ),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                isZh ? '实时引擎日志（${filteredLogs.length}）' : 'Live Logs (${filteredLogs.length})',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            for (final lvl in const ['all', 'info', 'warn', 'error'])
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  selected: _logLevelFilter == lvl,
                  label: Text(lvl),
                  onSelected: (_) => setState(() => _logLevelFilter = lvl),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (final entry in filteredLogs.take(60))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '[${entry.level.toUpperCase()}][${entry.source}] ${entry.message}',
              style: AppType.mono(size: 11),
            ),
          ),
      ],
    );
  }

  Future<void> _promptNewLocalSkill(BuildContext context) async {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isZh ? '新建本地 Skill（agentskills.io）' : 'New Local Skill (agentskills.io)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: InputDecoration(labelText: isZh ? '技能名称' : 'Skill name')),
            const SizedBox(height: 8),
            TextField(controller: descCtrl, decoration: InputDecoration(labelText: isZh ? '触发描述' : 'Description')),
            const SizedBox(height: 8),
            TextField(controller: bodyCtrl, maxLines: 4, decoration: InputDecoration(labelText: isZh ? '技能指令正文' : 'Instructions')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(isZh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isZh ? '保存到本地' : 'Save locally')),
        ],
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      unawaited(
        ref.read(multiEngineProvider.notifier).createLocalSkill(
          name: nameCtrl.text.trim(),
          description: descCtrl.text.trim().isEmpty ? (isZh ? '本地自定义技能' : 'Local custom skill') : descCtrl.text.trim(),
          instructions: bodyCtrl.text.trim(),
        ),
      );
    }
    nameCtrl.dispose();
    descCtrl.dispose();
    bodyCtrl.dispose();
  }

  Future<void> _promptNewWorktree(BuildContext context) async {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final branchCtrl = TextEditingController(text: 'feat/pad8pro-agent');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isZh ? '新建 Codex Git Worktree' : 'New Codex Git Worktree'),
        content: TextField(
          controller: branchCtrl,
          decoration: InputDecoration(labelText: isZh ? '分支名' : 'Branch name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(isZh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isZh ? '创建' : 'Create')),
        ],
      ),
    );
    if (ok == true && branchCtrl.text.trim().isNotEmpty) {
      unawaited(ref.read(multiEngineProvider.notifier).createCodexWorktree(branch: branchCtrl.text.trim()));
    }
    branchCtrl.dispose();
  }

  Future<void> _promptNewCron(BuildContext context) async {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final nameCtrl = TextEditingController();
    final schedCtrl = TextEditingController(text: '0 9 * * *');
    final promptCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isZh ? '新建 Hermes 定时任务' : 'New Hermes Job'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: InputDecoration(labelText: isZh ? '任务名称' : 'Job name')),
            const SizedBox(height: 8),
            TextField(controller: schedCtrl, decoration: InputDecoration(labelText: isZh ? 'Cron 表达式 / 周期' : 'Cron schedule')),
            const SizedBox(height: 8),
            TextField(controller: promptCtrl, maxLines: 3, decoration: InputDecoration(labelText: isZh ? '执行指令' : 'Prompt')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(isZh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(isZh ? '创建' : 'Create')),
        ],
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty && promptCtrl.text.trim().isNotEmpty) {
      unawaited(
        ref.read(multiEngineProvider.notifier).createCronJob(
          name: nameCtrl.text.trim(),
          schedule: schedCtrl.text.trim(),
          prompt: promptCtrl.text.trim(),
        ),
      );
    }
    nameCtrl.dispose();
    schedCtrl.dispose();
    promptCtrl.dispose();
  }

  static String _statusLabel(EngineLinkStatus status, bool isZh) => switch (status) {
    EngineLinkStatus.disconnected => isZh ? '未连接' : 'Offline',
    EngineLinkStatus.connecting => isZh ? '连接中' : 'Connecting',
    EngineLinkStatus.connected => isZh ? '已连接' : 'Online',
    EngineLinkStatus.error => isZh ? '异常' : 'Error',
  };
}

class _PendingApprovalsBanner extends ConsumerWidget {
  const _PendingApprovalsBanner({required this.approvals});

  final List<ApprovalRequest> approvals;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final dsh = WorkspacePilotColors.of(context);
    final req = approvals.first;
    return Container(
      margin: const EdgeInsets.all(10),
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: dsh.warningContainer,
        shape: RoundedSuperellipseBorder(borderRadius: AppShape.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isZh
                ? '待审批操作（${req.engine.displayName} · 风险 ${req.risk.name.toUpperCase()}）'
                : 'Pending Approval (${req.engine.displayName} · ${req.risk.name.toUpperCase()})',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: dsh.onWarningContainer,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            req.command ?? req.summary,
            style: AppType.mono(size: 12).copyWith(color: dsh.onWarningContainer),
          ),
          if (req.reason != null) ...[
            const SizedBox(height: 2),
            Text(req.reason!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: dsh.onWarningContainer)),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              FilledButton(
                onPressed: () =>
                    unawaited(ref.read(multiEngineProvider.notifier).respondApproval(req, ApprovalDecision.allowOnce)),
                child: Text(isZh ? '仅本次允许' : 'Allow once'),
              ),
              OutlinedButton(
                onPressed: () => unawaited(
                  ref.read(multiEngineProvider.notifier).respondApproval(req, ApprovalDecision.allowAndRememberRule),
                ),
                child: Text(isZh ? '允许并记住规则' : 'Allow & remember'),
              ),
              TextButton(
                onPressed: () =>
                    unawaited(ref.read(multiEngineProvider.notifier).respondApproval(req, ApprovalDecision.deny)),
                child: Text(isZh ? '拒绝' : 'Deny'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MemoryDocCard extends StatefulWidget {
  const _MemoryDocCard({required this.doc, required this.onSave});

  final MemoryDocument doc;
  final ValueChanged<String> onSave;

  @override
  State<_MemoryDocCard> createState() => _MemoryDocCardState();
}

class _MemoryDocCardState extends State<_MemoryDocCard> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.doc.content);
  bool _dirty = false;

  @override
  void didUpdateWidget(covariant _MemoryDocCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.doc.content != widget.doc.content && !_dirty) {
      _ctrl.text = widget.doc.content;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = WorkbenchTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: tokens.surfaceElevated,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppShape.radiusMd,
          side: BorderSide(color: tokens.borderStrong, width: 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(widget.doc.name, style: AppType.mono(size: 13, weight: FontWeight.w600))),
              FilledButton.tonal(
                onPressed: _dirty
                    ? () {
                        widget.onSave(_ctrl.text);
                        setState(() => _dirty = false);
                      }
                    : null,
                child: Text(Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh') ? '保存记忆' : 'Save memory'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _ctrl,
            maxLines: 8,
            style: AppType.mono(size: 12),
            onChanged: (_) {
              if (!_dirty) setState(() => _dirty = true);
            },
          ),
        ],
      ),
    );
  }
}

class _OpsCard extends StatelessWidget {
  const _OpsCard({
    required this.title,
    required this.badge,
    required this.accent,
    required this.child,
  });

  final String title;
  final String badge;
  final Color accent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = WorkbenchTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: tokens.surfaceElevated,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppShape.radiusMd,
          side: BorderSide(color: tokens.borderStrong, width: tokens.highContrast ? 1.5 : 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: accent, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 10),
              Text(badge, style: AppType.mono(size: 11).copyWith(color: accent)),
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _EmptyOpsHint extends StatelessWidget {
  const _EmptyOpsHint({required this.icon, required this.title, required this.subtitle});

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 38, color: scheme.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// Full-screen wrapper so phones & portrait windows can open the Ops Cockpit as a route too.
class OpsCockpitPage extends StatelessWidget {
  const OpsCockpitPage({super.key});

  @override
  Widget build(BuildContext context) {
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    return Scaffold(
      appBar: AppBar(title: Text(isZh ? 'Workspace Pilot Ops 驾驶舱' : 'Workspace Pilot Ops Cockpit')),
      body: const SafeArea(top: false, child: OpsCockpitView()),
    );
  }
}
