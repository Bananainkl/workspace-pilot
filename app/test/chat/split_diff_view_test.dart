import 'package:workspace_pilot/ui/chat/render/diff_view.dart';
import 'package:workspace_pilot/ui/chat/render/split_diff_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const sampleDiff = '''
--- a/lib/ui/shell/adaptive/adaptive_layout.dart
+++ b/lib/ui/shell/adaptive/adaptive_layout.dart
@@ -91,4 +91,6 @@
   static const panelMin = 320.0;
-  static const panelMax = 420.0;
+  static const panelMax = 420.0;
+  static const panelResizableCap = 860.0;
   static const chatMin = 400.0;
''';

  test('buildSplitDiffHunks pairs deletions with additions and tracks line numbers', () {
    final lines = parseUnifiedDiff(sampleDiff);
    final hunks = buildSplitDiffHunks(lines);
    expect(hunks, hasLength(1));
    final hunk = hunks.single;
    expect(hunk.removedCount, 1);
    expect(hunk.addedCount, 2);
    expect(hunk.rows.first.leftLineNumber, 91);
    expect(hunk.rows.first.rightLineNumber, 91);
    expect(hunk.rows[1].leftKind, DiffLineKind.del);
    expect(hunk.rows[1].rightKind, DiffLineKind.add);
    expect(hunk.rows[2].leftLineNumber, isNull);
    expect(hunk.rows[2].rightKind, DiffLineKind.add);
  });

  test('computeIntraLineDiffRange isolates exact changed substring', () {
    final range = computeIntraLineDiffRange(
      'static const panelMax = 420.0;',
      'static const panelMax = 860.0;',
    );
    expect('static const panelMax = 420.0;'.substring(range.start, range.endOld), '42');
    expect('static const panelMax = 860.0;'.substring(range.start, range.endNew), '86');
  });
}
