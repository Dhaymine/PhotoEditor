/// Generic snapshot-based undo/redo over immutable state.
///
/// Because project state is parameters only, a snapshot is a pointer to an
/// immutable object, not a pixel copy.
class History<T> {
  History(T initial, {this.limit = 200}) : _present = initial;

  final int limit;
  final List<T> _undo = [];
  final List<T> _redo = [];
  T _present;

  T get present => _present;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Commit a new state. Clears the redo stack. No-op if identical.
  void commit(T next) {
    if (identical(next, _present) || next == _present) return;
    _undo.add(_present);
    if (_undo.length > limit) _undo.removeAt(0);
    _present = next;
    _redo.clear();
  }

  T undo() {
    if (!canUndo) return _present;
    _redo.add(_present);
    _present = _undo.removeLast();
    return _present;
  }

  T redo() {
    if (!canRedo) return _present;
    _undo.add(_present);
    _present = _redo.removeLast();
    return _present;
  }
}
