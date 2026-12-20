import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/core/history/history.dart';

void main() {
  test('undo/redo round trip', () {
    final h = History<int>(0)..commit(1)..commit(2);
    expect(h.undo(), 1);
    expect(h.undo(), 0);
    expect(h.canUndo, isFalse);
    expect(h.redo(), 1);
    expect(h.redo(), 2);
    expect(h.canRedo, isFalse);
  });

  test('commit clears redo; identical commit is a no-op', () {
    final h = History<int>(0)..commit(1);
    h.undo();
    h.commit(5);
    expect(h.canRedo, isFalse);
    h.commit(5);
    expect(h.undo(), 0);
  });

  test('limit drops oldest', () {
    final h = History<int>(0, limit: 2)..commit(1)..commit(2)..commit(3);
    h.undo();
    h.undo();
    expect(h.present, 1);
    expect(h.canUndo, isFalse);
  });
}
