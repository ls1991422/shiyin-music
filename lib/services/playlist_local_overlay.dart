import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_models.dart';
import 'local_artwork_service.dart';

/// 歌单「本地附加」叠加层：本地文件加进酷狗歌单时不走云端接口，
/// 只在本机记录 playlistKey → 本地歌曲列表，歌单详情页合并显示。
///
/// 持久化：SharedPreferences JSON，key [_prefsKey]，
/// 结构 `{ playlistKey: [{path,title,artist,durationMs}, ...] }`，
/// 按添加顺序保存。文件被删/路径失效时条目保留、hash 置空置灰，
/// 不崩、不自动删记录（用户长按移除）。
///
/// 路径存储：Documents 内的文件只存相对路径（如 `LocalMusic/歌.mp3`），
/// 读取时用当前 Documents 目录重拼。iOS 覆盖安装会给数据容器分配新
/// UUID、文件随容器迁移，存绝对路径的条目会在下一次覆盖安装后静默
/// 失效（删除重装测不出）。旧版已存的绝对路径在读取时按 `/Documents/`
/// 之后的相对部分 rebase 到当前容器，存量条目自动恢复。Documents
/// 之外（桌面/Android 外部目录）仍存绝对路径。
class PlaylistLocalOverlay {
  PlaylistLocalOverlay._();

  static const _prefsKey = 'playlist_local_overlay.v1';

  /// 歌单稳定键：优先 listId（加删曲用的原始 id），回退 id。
  static String keyFor(PlaylistSummary playlist) {
    final listId = playlist.listId;
    return (listId != null && listId.isNotEmpty) ? listId : playlist.id;
  }

  static Future<Map<String, List<Map<String, dynamic>>>> _readAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return decoded.map(
        (key, value) => MapEntry(
          key.toString(),
          value is List
              ? value
                    .whereType<Map>()
                    .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
                    .toList()
              : <Map<String, dynamic>>[],
        ),
      );
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeAll(
    Map<String, List<Map<String, dynamic>>> all,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(all));
  }

  /// 当前 Documents 目录路径；取不到（平台不支持等）返回 null，
  /// 此时路径按原样存取，不做相对化/rebase。
  static Future<String?> _docsPath() async {
    try {
      return (await getApplicationDocumentsDirectory()).path;
    } catch (_) {
      return null;
    }
  }

  /// 写入形态：Documents 内的绝对路径转相对路径，其余原样。
  static String toStoredPath(String path, String? docsPath) {
    if (docsPath != null &&
        docsPath.isNotEmpty &&
        path.startsWith('$docsPath/')) {
      return path.substring(docsPath.length + 1);
    }
    return path;
  }

  /// 读取形态：相对路径用当前 Documents 重拼；旧版存的绝对路径若
  /// 不在当前容器内，按 `/Documents/` 之后的相对部分 rebase。
  /// [storedExists] 为原样路径文件是否存在，存在则不 rebase
  /// （桌面端真实路径里恰好含 Documents 目录时不误伤）。
  static String resolveStoredPath(
    String stored,
    String? docsPath, {
    bool storedExists = false,
  }) {
    if (stored.isEmpty || docsPath == null || docsPath.isEmpty) return stored;
    if (!stored.startsWith('/')) return '$docsPath/$stored';
    if (storedExists || stored.startsWith('$docsPath/')) return stored;
    const marker = '/Documents/';
    final index = stored.indexOf(marker);
    if (index < 0) return stored;
    return '$docsPath/${stored.substring(index + marker.length)}';
  }

  /// 某歌单的本地附加歌曲（添加顺序）。文件不存在的条目 hash 置空，
  /// 列表里置灰显示；id 始终是文件路径，供移除/匹配识别。
  static Future<List<Song>> songsFor(String playlistKey) async {
    final entries = (await _readAll())[playlistKey] ?? const [];
    final docsPath = await _docsPath();
    final songs = <Song>[];
    for (final entry in entries) {
      final stored = entry['path']?.toString() ?? '';
      if (stored.isEmpty) continue;
      var storedExists = false;
      try {
        storedExists = await File(stored).exists();
      } catch (_) {
        storedExists = false;
      }
      final path = resolveStoredPath(
        stored,
        docsPath,
        storedExists: storedExists,
      );
      var exists = storedExists && path == stored;
      if (!exists) {
        try {
          exists = await File(path).exists();
        } catch (_) {
          exists = false;
        }
      }
      final durationMs = (entry['durationMs'] as num?)?.toInt();
      songs.add(
        Song(
          id: path,
          title: entry['title']?.toString() ?? '未知歌曲',
          artist: entry['artist']?.toString() ?? '未知艺人',
          hash: exists ? path : '',
          coverUrl: exists ? LocalArtworkService.artworkUrlFor(path) : null,
          duration: durationMs == null
              ? null
              : Duration(milliseconds: durationMs),
          source: SongSource.local,
        ),
      );
    }
    return songs;
  }

  /// 把本地歌曲加入歌单附加层。已存在同路径返回 false（不重复添加）。
  static Future<bool> add(PlaylistSummary playlist, Song song) async {
    if (song.id.isEmpty) return false;
    final docsPath = await _docsPath();
    final path = toStoredPath(song.id, docsPath);
    final all = await _readAll();
    final key = keyFor(playlist);
    final entries = all.putIfAbsent(key, () => []);
    // 同一首歌可能以相对/旧绝对两种形态存在，按解析后的绝对路径判重。
    final resolvedNew = resolveStoredPath(path, docsPath, storedExists: true);
    if (entries.any((e) {
      final stored = e['path']?.toString() ?? '';
      return stored == path ||
          resolveStoredPath(stored, docsPath) == resolvedNew;
    })) {
      return false;
    }
    entries.add({
      'path': path,
      'title': song.title,
      'artist': song.artist,
      'durationMs': song.duration?.inMilliseconds,
    });
    await _writeAll(all);
    return true;
  }

  /// 从附加层移除（只移记录，不删本地文件）。
  static Future<void> remove(String playlistKey, String path) async {
    final all = await _readAll();
    final entries = all[playlistKey];
    if (entries == null) return;
    final docsPath = await _docsPath();
    final target = resolveStoredPath(path, docsPath, storedExists: true);
    entries.removeWhere((e) {
      final stored = e['path']?.toString() ?? '';
      return stored == path ||
          resolveStoredPath(stored, docsPath) == target;
    });
    if (entries.isEmpty) all.remove(playlistKey);
    await _writeAll(all);
  }
}
