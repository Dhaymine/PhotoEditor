import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/core/project/project.dart';
import 'package:masking_editor/core/project/project_store.dart';

void main() {
  test('json round trip', () {
    const p = EditProject(
      id: 'a',
      original: OriginalImageRef(
          relativePath: 'original/x.jpg',
          sha256: 'h',
          width: 4000,
          height: 3000,
          orientation: 6),
    );
    final back = EditProject.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>);
    expect(back.original, p.original);
    expect(back.id, 'a');
  });

  test('rejects newer schema', () {
    expect(
        () => EditProject.fromJson({
              'schemaVersion': 999,
              'id': 'a',
              'original': {
                'relativePath': 'o',
                'sha256': 'h',
                'width': 1,
                'height': 1
              },
              'graph': {}
            }),
        throwsUnsupportedError);
  });

  test('store copies original, never modifies it, detects tampering', () async {
    final tmp = Directory.systemTemp.createTempSync('me_');
    final src = File('${tmp.path}/src.jpg')..writeAsBytesSync([1, 2, 3, 4]);
    final store = ProjectStore(Directory('${tmp.path}/projects'));
    final p = await store.create(source: src, width: 2, height: 2);

    expect(src.readAsBytesSync(), [1, 2, 3, 4]);
    expect(store.originalFile(p).readAsBytesSync(), [1, 2, 3, 4]);
    expect((await store.load(p.id)).original, p.original);

    store.originalFile(p).writeAsBytesSync([9]);
    // Await, so the temp folder is not deleted while load() is still running.
    await expectLater(store.load(p.id), throwsStateError);
    tmp.deleteSync(recursive: true);
  });
}
