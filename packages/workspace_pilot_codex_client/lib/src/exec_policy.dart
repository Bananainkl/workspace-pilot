import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';

/// Verdict returned by [ExecPolicyEvaluator] before showing or auto-answering an approval prompt.
enum ExecPolicyVerdict { allow, prompt, deny }

/// Prefix-based rule analogous to Codex `execpolicy` rules.
class ExecPolicyRule {
  const ExecPolicyRule({
    required this.prefix,
    required this.verdict,
    this.note,
  });

  final String prefix;
  final ExecPolicyVerdict verdict;
  final String? note;
}

class ExecPolicyAssessment {
  const ExecPolicyAssessment({
    required this.verdict,
    required this.risk,
    required this.reason,
  });

  final ExecPolicyVerdict verdict;
  final ApprovalRiskLevel risk;
  final String reason;
}

/// Client-side approval policy for requests received from the Codex app server.
///
/// This is not an operating-system sandbox. Commands that bypass app-server approval
/// requests are outside this evaluator's control.
class ExecPolicyEvaluator {
  ExecPolicyEvaluator({List<ExecPolicyRule>? rules})
    : _rules = List<ExecPolicyRule>.of(rules ?? defaultRules);

  final List<ExecPolicyRule> _rules;

  static final List<ExecPolicyRule> defaultRules = [
    const ExecPolicyRule(
      prefix: 'git status',
      verdict: ExecPolicyVerdict.allow,
      note: 'Read-only git inspection',
    ),
    const ExecPolicyRule(
      prefix: 'git diff',
      verdict: ExecPolicyVerdict.allow,
      note: 'Read-only git diff',
    ),
    const ExecPolicyRule(
      prefix: 'git log',
      verdict: ExecPolicyVerdict.allow,
      note: 'Read-only git log',
    ),
    const ExecPolicyRule(
      prefix: 'ls ',
      verdict: ExecPolicyVerdict.allow,
      note: 'Directory listing',
    ),
    const ExecPolicyRule(
      prefix: 'cat ',
      verdict: ExecPolicyVerdict.allow,
      note: 'Read file',
    ),
    const ExecPolicyRule(
      prefix: 'rm -rf /',
      verdict: ExecPolicyVerdict.deny,
      note: 'Destructive root deletion',
    ),
    const ExecPolicyRule(
      prefix: 'mkfs',
      verdict: ExecPolicyVerdict.deny,
      note: 'Disk formatting forbidden',
    ),
    const ExecPolicyRule(
      prefix: 'dd if=',
      verdict: ExecPolicyVerdict.deny,
      note: 'Raw block write forbidden',
    ),
  ];

  static final List<RegExp> _criticalPatterns = [
    RegExp(r'\brm\s+-[a-zA-Z]*r[a-zA-Z]*f\b'),
    RegExp(r'\bgit\s+push\s+.*(-f|--force)\b'),
    RegExp(r'\bgit\s+reset\s+--hard\b'),
    RegExp(r'\b(curl|wget)\b.*\|\s*(sh|bash|zsh)\b'),
    RegExp(r'\b(chmod|chown)\s+-R\s+777\b'),
    RegExp(r'\bsudo\b'),
  ];

  List<ExecPolicyRule> get rules => List.unmodifiable(_rules);

  void rememberAllowPrefix(String command) {
    final normalized = _normalizePrefix(command);
    if (normalized.isEmpty) return;
    _rules.removeWhere((r) => r.prefix == normalized);
    _rules.add(
      ExecPolicyRule(
        prefix: normalized,
        verdict: ExecPolicyVerdict.allow,
        note: 'User remembered rule',
      ),
    );
  }

  ExecPolicyAssessment evaluate({
    required String? command,
    required SandboxProfile sandbox,
    String actionKind = 'command',
  }) {
    final trimmed = (command ?? '').trim();
    if (trimmed.isEmpty) {
      final verdict = sandbox == SandboxProfile.readOnly
          ? ExecPolicyVerdict.prompt
          : ExecPolicyVerdict.prompt;
      return ExecPolicyAssessment(
        verdict: verdict,
        risk: actionKind == 'file_write'
            ? ApprovalRiskLevel.medium
            : ApprovalRiskLevel.low,
        reason: 'Requires explicit user confirmation for $actionKind',
      );
    }

    if (_hasShellControlOperator(trimmed)) {
      return const ExecPolicyAssessment(
        verdict: ExecPolicyVerdict.prompt,
        risk: ApprovalRiskLevel.high,
        reason:
            'Shell operators and multiple commands require explicit confirmation',
      );
    }

    // 1. Explicit DENY rules always take highest precedence (never downgraded to prompt).
    for (final rule in _rules) {
      if (rule.verdict == ExecPolicyVerdict.deny &&
          _matchesRule(trimmed, rule.prefix, allowPrefix: false)) {
        return ExecPolicyAssessment(
          verdict: ExecPolicyVerdict.deny,
          risk: ApprovalRiskLevel.critical,
          reason: rule.note ?? 'Blocked by deny rule "${rule.prefix}"',
        );
      }
    }

    // 2. High-risk patterns force interactive confirmation even if a broader allow prefix matched.
    for (final pattern in _criticalPatterns) {
      if (pattern.hasMatch(trimmed)) {
        return ExecPolicyAssessment(
          verdict: ExecPolicyVerdict.prompt,
          risk: ApprovalRiskLevel.critical,
          reason: 'High-risk command pattern matched (${pattern.pattern})',
        );
      }
    }

    // 3. Explicit allow / prompt rules.
    for (final rule in _rules) {
      if (_matchesRule(trimmed, rule.prefix, allowPrefix: true)) {
        return ExecPolicyAssessment(
          verdict: rule.verdict,
          risk: switch (rule.verdict) {
            ExecPolicyVerdict.allow => ApprovalRiskLevel.low,
            ExecPolicyVerdict.prompt => ApprovalRiskLevel.medium,
            ExecPolicyVerdict.deny => ApprovalRiskLevel.critical,
          },
          reason: rule.note ?? 'Matched rule "${rule.prefix}"',
        );
      }
    }

    if (sandbox == SandboxProfile.readOnly && actionKind == 'file_write') {
      return const ExecPolicyAssessment(
        verdict: ExecPolicyVerdict.deny,
        risk: ApprovalRiskLevel.high,
        reason: 'Write blocked under read-only sandbox profile',
      );
    }

    return const ExecPolicyAssessment(
      verdict: ExecPolicyVerdict.prompt,
      risk: ApprovalRiskLevel.medium,
      reason: 'Command not covered by allow-list; prompting user',
    );
  }

  static bool _matchesRule(
    String command,
    String prefix, {
    required bool allowPrefix,
  }) {
    final normalized = prefix.trim();
    if (command == normalized) return true;
    return allowPrefix && command.startsWith('$normalized ');
  }

  static bool _hasShellControlOperator(String command) =>
      RegExp(r'[;&|<>`\n\r]|\$\(').hasMatch(command);

  static String _normalizePrefix(String command) {
    final parts = command
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    if (parts.length == 1) return parts.first;
    return '${parts[0]} ${parts[1]}';
  }
}
