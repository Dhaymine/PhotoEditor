import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/history/history.dart';
import '../../core/project/project.dart';
import '../../core/project/project_store.dart';
import '../../engine/engine_api.dart';
import '../../engine/method_channel_engine.dart';

final engineProvider = Provider<RenderEngine>((_) => MethodChannelEngine());

class EditorState {
  const EditorState({
    this.project,
    this.image,
    this.loading = false,
    this.error,
    this.canUndo = false,
    this.canRedo = false,
    this.showOriginal = false,
  });

  final EditProject? project;
  final EngineImageInfo? image;
  final bool loading;
  final String? error;
  final bool canUndo;
  final bool canRedo;
  final bool showOriginal;

  EditorState copyWith({
    EditProject? project,
    EngineImageInfo? image,
    bool? loading,
    String? error,
    bool clearError = false,
    bool? canUndo,
    bool? canRedo,
    bool? showOriginal,
  }) =>
      EditorState(
        project: project ?? this.project,
        image: image ?? this.image,
        loading: loading ?? this.loading,
        error: clearError ? null : (error ?? this.error),
        canUndo: canUndo ?? this.canUndo,
        canRedo: canRedo ?? this.canRedo,
        showOriginal: showOriginal ?? this.showOriginal,
      );
}

class EditorController extends StateNotifier<EditorState> {
  EditorController(this._engine) : super(const EditorState());
  final RenderEngine _engine;
  History<EditProject>? _history;
  ProjectStore? _store;

  Future<ProjectStore> _getStore() async {
    final docs = await getApplicationDocumentsDirectory();
    return _store ??= ProjectStore(Directory('${docs.path}/projects'));
  }

  /// Import: open in engine first (it owns decoding and reports real
  /// dimensions/orientation), then create the project bundle.
  Future<void> importImage(String sourcePath) async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final info = await _engine.openImage(sourcePath);
      final store = await _getStore();
      final project = await store.create(
        source: File(sourcePath),
        width: info.width,
        height: info.height,
        orientation: info.orientation,
      );
      _history = History<EditProject>(project);
      state = state.copyWith(project: project, image: info, loading: false);
    } catch (e) {
      state = state.copyWith(loading: false, error: e.toString());
    }
  }

  Future<void> openProject(String id) async {
    state = state.copyWith(loading: true, clearError: true);
    try {
      final store = await _getStore();
      final project = await store.load(id);
      final info = await _engine.openImage(store.originalFile(project).path);
      _history = History<EditProject>(project);
      state = state.copyWith(project: project, image: info, loading: false);
    } catch (e) {
      state = state.copyWith(loading: false, error: e.toString());
    }
  }

  void setShowOriginal(bool v) {
    _engine.setShowOriginal(v);
    state = state.copyWith(showOriginal: v);
  }

  Future<void> _applyHistory(EditProject p) async {
    state = state.copyWith(
        project: p, canUndo: _history!.canUndo, canRedo: _history!.canRedo);
    await (await _getStore()).save(p);
  }

  /// Entry point all future edits go through (masks, adjustments).
  Future<void> commit(EditProject next) async {
    _history!.commit(next);
    await _applyHistory(_history!.present);
  }

  Future<void> undo() async => _applyHistory(_history!.undo());
  Future<void> redo() async => _applyHistory(_history!.redo());
}

final editorProvider =
    StateNotifierProvider<EditorController, EditorState>(
        (ref) => EditorController(ref.watch(engineProvider)));
