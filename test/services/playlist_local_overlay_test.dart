import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/playlist_local_overlay.dart';

/// 本地歌单叠加层路径存储：Documents 内只存相对路径，读取时重拼；
/// 旧版绝对路径在覆盖安装换容器后 rebase 到当前 Documents。
void main() {
  const docs =
      '/var/mobile/Containers/Data/Application/NEW-UUID/Documents';
  const oldAbsolute =
      '/var/mobile/Containers/Data/Application/OLD-UUID/Documents/LocalMusic/歌.mp3';

  group('toStoredPath', () {
    test('Documents 内转相对路径', () {
      expect(
        PlaylistLocalOverlay.toStoredPath('$docs/LocalMusic/歌.mp3', docs),
        'LocalMusic/歌.mp3',
      );
    });

    test('Documents 外原样保留', () {
      expect(
        PlaylistLocalOverlay.toStoredPath('/storage/emulated/0/Music/a.mp3', docs),
        '/storage/emulated/0/Music/a.mp3',
      );
    });

    test('docsPath 为 null 原样保留', () {
      expect(
        PlaylistLocalOverlay.toStoredPath('$docs/LocalMusic/歌.mp3', null),
        '$docs/LocalMusic/歌.mp3',
      );
    });
  });

  group('resolveStoredPath', () {
    test('相对路径用当前 Documents 重拼', () {
      expect(
        PlaylistLocalOverlay.resolveStoredPath('LocalMusic/歌.mp3', docs),
        '$docs/LocalMusic/歌.mp3',
      );
    });

    test('旧容器绝对路径 rebase 到当前容器', () {
      expect(
        PlaylistLocalOverlay.resolveStoredPath(oldAbsolute, docs),
        '$docs/LocalMusic/歌.mp3',
      );
    });

    test('原样路径文件存在时不 rebase', () {
      expect(
        PlaylistLocalOverlay.resolveStoredPath(
          oldAbsolute,
          docs,
          storedExists: true,
        ),
        oldAbsolute,
      );
    });

    test('当前容器内绝对路径原样保留', () {
      expect(
        PlaylistLocalOverlay.resolveStoredPath(
          '$docs/LocalMusic/歌.mp3',
          docs,
        ),
        '$docs/LocalMusic/歌.mp3',
      );
    });

    test('无 Documents 段的外部绝对路径原样保留', () {
      expect(
        PlaylistLocalOverlay.resolveStoredPath(
          '/storage/emulated/0/Music/a.mp3',
          docs,
        ),
        '/storage/emulated/0/Music/a.mp3',
      );
    });
  });
}
