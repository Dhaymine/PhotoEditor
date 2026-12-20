/// Non-destructive project model.
///
/// The project stores only *parameters*: a reference to the untouched
/// original plus the edit graph. Pixels are never stored here.
/// All classes are immutable so undo/redo is a cheap snapshot stack.
library;

import '../masks/mask_model.dart';

const int kProjectSchemaVersion = 1;

/// Reference to the original image. The file itself is never modified.
class OriginalImageRef {
  const OriginalImageRef({
    required this.relativePath,
    required this.sha256,
    required this.width,
    required this.height,
    required this.orientation,
  });

  /// Path relative to the project bundle directory (sandbox copy).
  final String relativePath;

  /// Content hash, used to detect a changed/corrupted original on reopen.
  final String sha256;

  /// Pixel size as stored in the file (before EXIF orientation is applied).
  final int width;
  final int height;

  /// EXIF orientation 1..8.
  final int orientation;

  Map<String, dynamic> toJson() => {
        'relativePath': relativePath,
        'sha256': sha256,
        'width': width,
        'height': height,
        'orientation': orientation,
      };

  factory OriginalImageRef.fromJson(Map<String, dynamic> j) => OriginalImageRef(
        relativePath: j['relativePath'] as String,
        sha256: j['sha256'] as String,
        width: j['width'] as int,
        height: j['height'] as int,
        orientation: (j['orientation'] as int?) ?? 1,
      );

  @override
  bool operator ==(Object o) =>
      o is OriginalImageRef &&
      o.relativePath == relativePath &&
      o.sha256 == sha256 &&
      o.width == width &&
      o.height == height &&
      o.orientation == orientation;

  @override
  int get hashCode => Object.hash(relativePath, sha256, width, height, orientation);
}

/// The edit graph: everything the renderer needs besides the original.
class EditGraph {
  const EditGraph({this.masks = const []});

  final List<MaskModel> masks;

  EditGraph copyWith({List<MaskModel>? masks}) =>
      EditGraph(masks: masks ?? this.masks);

  Map<String, dynamic> toJson() =>
      {'masks': masks.map((m) => m.toJson()).toList()};

  factory EditGraph.fromJson(Map<String, dynamic> j) => EditGraph(
        masks: ((j['masks'] as List?) ?? const [])
            .map((e) => MaskModel.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false),
      );
}

class EditProject {
  const EditProject({
    required this.id,
    required this.original,
    this.graph = const EditGraph(),
    this.schemaVersion = kProjectSchemaVersion,
  });

  final String id;
  final OriginalImageRef original;
  final EditGraph graph;
  final int schemaVersion;

  EditProject copyWith({EditGraph? graph}) => EditProject(
        id: id,
        original: original,
        graph: graph ?? this.graph,
        schemaVersion: schemaVersion,
      );

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'id': id,
        'original': original.toJson(),
        'graph': graph.toJson(),
      };

  factory EditProject.fromJson(Map<String, dynamic> j) {
    final v = j['schemaVersion'] as int? ?? 0;
    if (v > kProjectSchemaVersion) {
      throw UnsupportedError(
          'Project was saved by a newer app version (schema $v).');
    }
    return EditProject(
      id: j['id'] as String,
      original: OriginalImageRef.fromJson(
          Map<String, dynamic>.from(j['original'] as Map)),
      graph: EditGraph.fromJson(Map<String, dynamic>.from(j['graph'] as Map)),
      schemaVersion: kProjectSchemaVersion,
    );
  }
}
