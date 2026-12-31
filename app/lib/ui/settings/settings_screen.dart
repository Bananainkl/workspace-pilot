import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../performance/performance_state.dart';
import '../../state/android_features.dart';
import '../../state/appearance_state.dart';
import '../../state/knowledge_state.dart';
import '../../state/openai_relay_setup.dart';
import '../../state/phone_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../../state/system_actions_state.dart';
import '../../state/update_state.dart';
import '../common/m3e_components.dart';
import '../features/permission_page.dart';
import '../features/schedules_page.dart';
import '../phone/phone_control_screen.dart';
import '../phone/system_actions_page.dart';
import '../shell/brand_mark.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'about_page.dart';
import 'appearance/appearance_page.dart';
import 'knowledge_base_page.dart';
import 'language_tile.dart';
import 'long_term_memory_page.dart';
import 'settings_widgets.dart';
import 'voice_settings_page.dart';

/// Hue slots kept for sub-pages referencing [SettingsHues].
abstract final class SettingsHues {
  static const ai = 0;
  static const abilities = 4;
  static const appearance = 1;
  static const general = 5;
  static const hosts = 6;
  static const help = 7;
}

/// Minimalist Codex-inspired Material 3 Expressive Settings hub for Workspace Pilot.
///
/// Out-of-the-box zero-config philosophy: all API relay, provider, remote host,
/// SSH, multi-engine, companion pet, and update-check clutter is removed so the
/// user sees only calm, immediately useful preferences:
/// 1. Appearance & Motion (instant Light/Dark/System M3E button group, palette, text size, spring motion)
/// 2. Language & Interaction (locale, voice, turn folding)
/// 3. Built-in Skills & About Workspace Pilot
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  void _push(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final isZh = Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final appearance = ref.watch(appearanceProvider);
    final wallpaperAccent = ref.watch(wallpaperAccentProvider).value;
    final perfDefaults = ref.watch(performanceDefaultsProvider);
    final versionName = ref.watch(appUpdateProvider.select((u) => u.current.name));
    final android = ref.watch(androidSystemFeaturesProvider);
    final ios = ref.watch(operatingSystemProvider) == 'ios';
    final phone = android || ios ? ref.watch(phoneProvider) : null;
    final phoneValue = phone == null || !phone.loaded || !phone.status.ready
        ? null
        : !phone.status.enabled
        ? l10n.hubValueOff
        : (ios ? phone.status.bridgeListening : phone.status.a11y.ok)
        ? l10n.pluginsTurnedOn
        : l10n.hubValueOneStep;
    final fullPermissionOn =
        settings.autoApproveCommands || (phone?.policies?.confirmMode == PhoneConfirmMode.always);
    final kbEnabled = ref.watch(knowledgeProvider.select((k) => k.enabled));
    final colors = WorkspacePilotColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;

    return AppPage.list(
      title: l10n.commonSettings,
      children: [
        // ── Quick Theme Mode Bar (M3 Expressive Connected Button Group) ──
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
              shape: RoundedSuperellipseBorder(
                borderRadius: AppShape.radiusLg,
                side: BorderSide(color: scheme.outlineVariant.withValues(alpha: dark ? 0.45 : 0.65), width: 0.75),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const BrandMark(size: 38, tile: true),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Workspace Pilot',
                            style: M3ExpressiveTypography.of(context).titleMediumEmphasized,
                          ),
                          Text(
                            hasBundledOpenAiRelay
                                ? (isZh ? '开箱即用 · 5 大创作与办公技能已就绪' : 'Ready out of the box · 5 built-in skills')
                                : (isZh ? '本地 AI 创作与工作台' : 'Local AI Creative Workspace'),
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                M3ExpressiveButtonGroup<ThemeMode>(
                  height: 40,
                  selected: settings.themeMode,
                  onSelected: (mode) => unawaited(
                    ThemeRevealHost.run(context, () => notifier.setThemeMode(mode)),
                  ),
                  items: [
                    M3ExpressiveGroupItem(
                      value: ThemeMode.system,
                      icon: Icons.brightness_auto_rounded,
                      label: isZh ? '跟随系统' : 'System',
                    ),
                    M3ExpressiveGroupItem(
                      value: ThemeMode.light,
                      icon: Icons.light_mode_rounded,
                      label: isZh ? '浅色' : 'Light',
                    ),
                    M3ExpressiveGroupItem(
                      value: ThemeMode.dark,
                      icon: Icons.dark_mode_rounded,
                      label: isZh ? '深色' : 'Dark',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // ── Section 1: Appearance & Motion ──
        SettingsSection(
          title: isZh ? '外观与动效' : 'Appearance & Motion',
          children: [
            const AppearanceEntryTile(tint: SettingsHues.appearance),
            if (wallpaperAccent != null)
              SettingsSwitchTile(
                icon: Icons.wallpaper_rounded,
                tint: SettingsHues.appearance,
                title: isZh ? '壁纸动态取色' : 'Wallpaper dynamic color',
                subtitle: isZh ? 'Android 17 Material You 跟随系统壁纸' : 'Android 17 Material You wallpaper palette',
                value: appearance.source == AccentSource.wallpaper,
                onChanged: (v) {
                  final ctrl = ref.read(appearanceProvider.notifier);
                  unawaited(
                    ThemeRevealHost.run(
                      context,
                      () => v ? ctrl.selectWallpaper() : ctrl.leaveWallpaper(),
                    ),
                  );
                },
              ),
            SettingsSegmentTile<double>(
              icon: AppIcons.textSize,
              tint: SettingsHues.appearance,
              spot: Spots.chatTextSize,
              segments: [for (final (scale, label) in chatTextScales) PillSegment(scale, label)],
              selected: settings.chatTextScale,
              onChanged: (scale) => unawaited(notifier.setChatTextScale(scale)),
            ),
            SettingsSwitchTile(
              icon: Icons.animation_rounded,
              tint: SettingsHues.appearance,
              spot: Spots.fluidMotion,
              value: perfDefaults.fluidMotion,
              onChanged: (v) => unawaited(ref.read(performancePrefsProvider.notifier).setFluid(v)),
            ),
          ],
        ),

        // ── Section 2: Device Control, Language & Interaction ──
        SettingsSection(
          title: isZh ? '操控与交互' : 'Control & Input',
          children: [
            if (android || ios)
              SettingsTile(
                icon: AppIcons.phoneControl,
                tint: SettingsHues.abilities,
                spot: SettingsIndex.entry(SettingsPageId.phone),
                title: isZh ? '手机与平板操控' : 'Phone & Tablet Control',
                subtitle: isZh ? '无障碍屏幕操控 · 后台虚拟屏 · 应用权限' : 'Screen automation · Virtual display · App rules',
                value: phoneValue == null
                    ? null
                    : Text(
                        phoneValue,
                        style: phoneValue == l10n.hubValueOneStep
                            ? TextStyle(color: colors.warning)
                            : phoneValue == l10n.pluginsTurnedOn
                            ? TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)
                            : null,
                      ),
                onTap: () => _push(context, const PhoneControlScreen()),
              )
            else
              SettingsTile(
                icon: AppIcons.phoneControl,
                tint: SettingsHues.abilities,
                spot: SettingsIndex.entry(SettingsPageId.systemActions),
                value: Text(
                  ref.watch(systemActionsProvider.select((s) => s.enabled)) ? l10n.pluginsTurnedOn : l10n.hubValueOff,
                ),
                onTap: () => _push(context, const SystemActionsPage()),
              ),
            SettingsTile(
              icon: AppIcons.permissions,
              tint: SettingsHues.abilities,
              spot: SettingsIndex.entry(SettingsPageId.permission),
              title: isZh ? '权限与免确认' : 'Permissions & Approvals',
              subtitle: isZh ? '对话命令权限 · 手机操控确认策略同步' : 'Command execution & phone confirmation policy',
              value: Text(
                fullPermissionOn ? (isZh ? '完全权限' : 'Full access') : (isZh ? '按需确认' : 'Ask as needed'),
                style: fullPermissionOn ? TextStyle(color: scheme.primary, fontWeight: FontWeight.w600) : null,
              ),
              onTap: () => _push(context, PermissionPage(sessionId: ref.read(currentSessionProvider))),
            ),
            SettingsTile(
              icon: AppIcons.skill,
              tint: SettingsHues.abilities,
              spot: SettingsIndex.entry(SettingsPageId.knowledgeBase),
              subtitle: l10n.kbSettingsSubtitle,
              value: Text(
                kbEnabled ? l10n.pluginsTurnedOn : l10n.hubValueOff,
                style: kbEnabled ? TextStyle(color: scheme.primary, fontWeight: FontWeight.w600) : null,
              ),
              onTap: () => _push(context, const KnowledgeBasePage()),
            ),
            SettingsTile(
              icon: Icons.psychology_outlined,
              tint: SettingsHues.abilities,
              title: isZh ? '长期记忆与定期复盘' : 'Long-Term Memory & Review',
              subtitle: isZh ? '跨对话偏好沉淀 · 每 8 次深度对话与每周自动复盘' : 'Cross-chat preferences & automatic periodic review',
              value: Text(
                isZh ? '默认开启' : 'On',
                style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600),
              ),
              onTap: () => _push(context, const LongTermMemoryPage()),
            ),
            SettingsTile(
              icon: Icons.schedule_rounded,
              tint: SettingsHues.abilities,
              title: isZh ? '定时任务' : 'Scheduled Tasks',
              subtitle: isZh ? '按计划自动执行总结、检查与提醒' : 'Run recurring prompts and checks on schedule',
              onTap: () => _push(context, const SchedulesPage()),
            ),
            const LanguageSettingsTile(tint: SettingsHues.general),
            const VoiceSettingsTile(tint: SettingsHues.general),
            SettingsSwitchTile(
              icon: AppIcons.foldTurns,
              tint: SettingsHues.general,
              spot: Spots.foldTurns,
              value: settings.foldCompletedTurns,
              onChanged: (v) => unawaited(notifier.setFoldCompletedTurns(v)),
            ),
          ],
        ),

        // ── Section 3: Built-in Skills & About ──
        SettingsSection(
          title: isZh ? '内置能力与关于' : 'Built-in Skills & About',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Row(
                children: [
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: scheme.tertiaryContainer,
                      shape: const M3ExpressiveShapeBorder(kind: M3ShapeKind.clover4Leaf),
                    ),
                    child: SizedBox.square(
                      dimension: 34,
                      child: Icon(Icons.bolt_rounded, size: 18, color: scheme.onTertiaryContainer),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isZh ? '5 套创作与办公技能（免配置）' : '5 Creative & Office Skills (Zero-config)',
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          isZh
                              ? '纯代码做视频 · 提示词生图 · Word/Excel/PPT'
                              : 'Pure-code video · AI image gen · Word/Excel/PPT',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: ShapeDecoration(
                      color: scheme.primaryContainer,
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      isZh ? '已就绪' : 'Ready',
                      style: M3ExpressiveTypography.of(context).labelSmallEmphasized.copyWith(
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SettingsTile(
              icon: AppIcons.info,
              tint: SettingsHues.help,
              spot: SettingsIndex.entry(SettingsPageId.about),
              value: Text(versionName, style: AppType.tabular(Theme.of(context).textTheme.bodyMedium!)),
              onTap: () => _push(context, const AboutPage()),
            ),
          ],
        ),

        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 24),
          child: Center(child: BrandMark(size: 18, color: colors.textDisabled)),
        ),
      ],
    );
  }
}

/// Legacy symbol retained for settings tests referencing [SettingsOverview].
class SettingsOverview extends StatelessWidget {
  const SettingsOverview({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
