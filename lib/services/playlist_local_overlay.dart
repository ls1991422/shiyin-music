import 'dart:convert';
import 'dart:io';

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

  /// 某歌单的本地附加歌曲（添加顺序）。文件不存在的条目 hash 置空，
  /// 列表里置灰显示；id 始终是文件路径，供移除/匹配识别。
  static Future<List<Song>> songsFor(String playlistKey) async {
    final entries = (await _readAll())[playlistKey] ?? const [];
    final songs = <Song>[];
    for (final entry in entries) {
      final path = entry['path']?.toString() ?? '';
      if (path.isEmpty) continue;
      var exists = false;
      try {
        exists = await File(path).exists();
      } catch (_) {
        exists = false;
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
    final path = song.id;
    if (path.isEmpty) return false;
    final all = await _readAll();
    final key = keyFor(playlist);
    final entries = all.putIfAbsent(key, () => []);
    if (entries.any((e) => e['path']?.toString() == path)) return false;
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
    entries.removeWhere((e) => e['path']?.toString() == path);
    if (entries.isEmpty) all.remove(playlistKey);
    await _writeAll(all);
  }
}
