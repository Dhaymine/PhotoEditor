import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'project.dart';

/// Reads/writes project bundles:
///
///   <root>/<projectId>/
///       project.json        versioned edit graph
///       original/<name>     untouched copy of the source file
///
/// The original is copied once and never written to again.
class ProjectStore {
  ProjectStore(this.root);
  final Directory root;

  Directory _dir(String id) => Directory(p.join(root.path, id));

  /// Create a project from a source file. Dimensions come from the engine
  /// (it owns decoding), so they are passed in.
  Future<EditProject> create({
    required File source,
    required int width,
    required int height,
    int orientation = 1,
  }) async {
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final dir = _dir(id);
    final originalDir = Directory(p.join(dir.path, 'original'))
      ..createSync(recursive: true);
    final dest = File(p.join(originalDir.path, p.basename(source.path)));
    await source.copy(dest.path);
    final hash = await sha256.bind(dest.openRead()).first;
    final project = EditProject(
      id: id,
      original: OriginalImageRef(
        relativePath: p.join('original', p.basename(source.path)),
        sha256: hash.toString(),
        width: width,
        height: height,
        orientation: orientation,
      ),
    );
    await save(project);
    return project;
  }

  /// Atomic save: write to a temp file, then rename.
  Future<void> save(EditProject project) async {
    final dir = _dir(project.id)..createSync(recursive: true);
    final tmp = File(p.join(dir.path, 'project.json.tmp'));
    await tmp.writeAsString(jsonEncode(project.toJson()), flush: true);
    await tmp.rename(p.join(dir.path, 'project.json'));
  }

  Future<EditProject> load(String id) async {
    final f = File(p.join(_dir(id).path, 'project.json'));
    final project = EditProject.fromJson(
        jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    final orig = originalFile(project);
    if (!orig.existsSync()) {
      throw FileSystemException('Original image missing', orig.path);
    }
    final hash = await sha256.bind(orig.openRead()).first;
    if (hash.toString() != project.original.sha256) {
      throw StateError('Original image changed since project creation.');
    }
    return project;
  }

  File originalFile(EditProject project) =>
      File(p.join(_dir(project.id).path, project.original.relativePath));

  List<String> listProjectIds() => root.existsSync()
      ? root
          .listSync()
          .whereType<Directory>()
          .where((d) => File(p.join(d.path, 'project.json')).existsSync())
          .map((d) => p.basename(d.path))
          .toList()
      : [];
}
