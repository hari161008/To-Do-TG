import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_tg_todo_list/main.dart';

void main() {
  test('isSameOrSubdirectory detects same and nested paths', () {
    expect(isSameOrSubdirectory('/tmp/a', '/tmp/a/'), isTrue);
    expect(isSameOrSubdirectory('/tmp/a', '/tmp/a/sub'), isTrue);
    expect(isSameOrSubdirectory('/tmp/a', '/tmp/ab'), isFalse);
  });

  test('moveDataDirectory copies, rewrites media paths, runs onBeforeDelete, and deletes old dir', () async {
    final sandbox = await Directory.systemTemp.createTemp('tg_move_test_');
    addTearDown(() async {
      if (await sandbox.exists()) {
        await sandbox.delete(recursive: true);
      }
    });

    final oldDir = Directory('${sandbox.path}/old_data');
    final newDir = Directory('${sandbox.path}/new_data');
    await Directory('${oldDir.path}/media/photos').create(recursive: true);
    await File('${oldDir.path}/media/photos/tg_1.jpg').writeAsBytes([1, 2, 3, 4, 5]);
    await File('${oldDir.path}/local_meta.json').writeAsString('{"1": {"pinned": true}}');

    await File('${oldDir.path}/messages.json').writeAsString(jsonEncode({
      'title': 'Test',
      'messages': [
        {
          'id': 1,
          'media': [
            {
              'kind': 'photo',
              'path': '${oldDir.path}/media/photos/tg_1.jpg',
              'thumb': '${oldDir.path}/media/photos/tg_1.jpg',
            }
          ],
          'forwarded': {
            'media': [
              {
                'kind': 'photo',
                'path': '${oldDir.path}/media/photos/tg_1.jpg',
              }
            ]
          }
        }
      ],
    }));

    await File('${oldDir.path}/archived.json').writeAsString(jsonEncode([
      {
        'id': 2,
        'media': [
          {'kind': 'photo', 'path': '${oldDir.path}/media/photos/tg_1.jpg'}
        ]
      }
    ]));

    bool beforeDeleteCalledWhileOldStillExists = false;
    final res = await moveDataDirectory(
      oldDir.path,
      newDir.path,
      onBeforeDelete: () async {
        beforeDeleteCalledWhileOldStillExists = await oldDir.exists();
      },
    );

    expect(res.deleteError, isNull);
    expect(res.filesCopied, 4);
    expect(beforeDeleteCalledWhileOldStillExists, isTrue);
    expect(await oldDir.exists(), isFalse);
    expect(await File('${newDir.path}/media/photos/tg_1.jpg').readAsBytes(), [1, 2, 3, 4, 5]);
    expect(await File('${newDir.path}/local_meta.json').exists(), isTrue);

    final movedMsgs = jsonDecode(await File('${newDir.path}/messages.json').readAsString()) as Map<String, dynamic>;
    final msg = (movedMsgs['messages'] as List).first as Map<String, dynamic>;
    expect((msg['media'] as List).first['path'], '${newDir.path}/media/photos/tg_1.jpg');
    expect(((msg['forwarded'] as Map)['media'] as List).first['path'], '${newDir.path}/media/photos/tg_1.jpg');

    final movedArch = jsonDecode(await File('${newDir.path}/archived.json').readAsString()) as List;
    expect((movedArch.first['media'] as List).first['path'], '${newDir.path}/media/photos/tg_1.jpg');
  });

  test('moveDataDirectory rejects moving into subfolder of source', () async {
    final sandbox = await Directory.systemTemp.createTemp('tg_move_sub_test_');
    addTearDown(() async {
      if (await sandbox.exists()) {
        await sandbox.delete(recursive: true);
      }
    });

    final oldDir = Directory('${sandbox.path}/data');
    await oldDir.create(recursive: true);

    expect(
      () => moveDataDirectory(oldDir.path, '${oldDir.path}/nested'),
      throwsArgumentError,
    );
  });
}
