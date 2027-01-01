import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../models/music_models.dart';
import '../../controllers/local_music_controller.dart';
import '../form_factor.dart';
import 'player_route.dart';

/// 移动端歌曲列表行点击统一入口（对齐 QQ/网易云/酷狗移动端行为）。
///
/// - 点到**当前正在播的那首**：绝不重头播放；暂停中则原位继续，
///   并打开播放页（无 auth 时退化为“恢复播放/无反应”，同样不重启）。
/// - 点到其他歌曲：返回 false，调用方继续走 `playSong` 切歌。
/// - 桌面端保持原行为（返回 false），单击选中/双击重播等 PC 交互不受影响。
bool openPlayerIfSameSong(
  BuildContext context, {
  required PlayerController player,
  AuthController? auth,
  required Song song,
}) {
  if (isDesktopFormFactor) return false;
  if (!isSameSong(player.currentSong, song)) return false;
  if (!player.isPlaying) {
    // 暂停中点回当前：原位继续。idle 冷启动恢复场景下 togglePlay 内部
    // 会走完整加载流程，无需调用方额外处理。
    unawaited(player.togglePlay());
  }
  final a = auth;
  if (a != null && context.mounted) {
    PlayerPageRoute.open(context, player: player, auth: a);
  }
  return true;
}

/// 当前歌曲同一性判断（hash 为空时退化用 id，避免空 hash 全等误伤）。
bool isSameSong(Song? current, Song song) {
  if (current == null) return false;
  if (song.hash.isNotEmpty && current.hash.isNotEmpty) {
    return current.hash == song.hash;
  }
  return song.id.isNotEmpty && current.id == song.id;
}

/// 已下架/无版权曲目（hash 为空）点按时，在本地音乐库找同名文件。
///
/// 用户本地有这些歌：按标题+歌手规范化匹配（去空格/大小写/标点、
/// 剥括号后缀如「(Live)」「（旧版）」），歌手包含/重叠加分打破平局。
/// 本地库未扫描（列表为空）或扫描中时先等扫描完成再匹配。
/// 找不到返回 null，调用方提示导入本地文件。不调在线搜索。
Future<Song?> findLocalVersion(
  LocalMusicController? localMusic,
  Song unavailable, {
  /// 优先匹配候选（如当前歌单的本地附加歌曲），命中直接返回。
  List<Song> priorityCandidates = const [],
}) async {
  final priority = _bestVersionMatch(unavailable, priorityCandidates);
  if (priority != null) return priority;
  if (localMusic == null) return null;
  if (localMusic.songs.isEmpty && !localMusic.isScanning) {
    await localMusic.scanLocalMusic();
  }
  // 扫描进行中（启动自动扫描/手动刷新）：等它结束再匹配，最多约 15 秒。
  var waited = Duration.zero;
  while (localMusic.isScanning && waited < const Duration(seconds: 15)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    waited += const Duration(milliseconds: 200);
  }
  return _bestVersionMatch(unavailable, localMusic.songs);
}

Song? _bestVersionMatch(Song target, List<Song> candidates) {
  final targetTitle = _normalizeTitle(target.title);
  if (targetTitle.isEmpty) return null;
  final targetArtists = _artistTokens(target);
  Song? best;
  var bestScore = 0;
  for (final candidate in candidates) {
    if (candidate.hash.isEmpty) continue;
    final candidateTitle = _normalizeTitle(candidate.title);
    if (candidateTitle.isEmpty) continue;
    final candidateArtists = _artistTokens(candidate);
    var score = 0;
    if (candidateTitle == targetTitle) {
      score += 100;
    } else if (candidateTitle.contains(targetTitle) ||
        targetTitle.contains(candidateTitle)) {
      score += 55;
      // 本地文件名常带「歌手-歌名」前缀且标签歌手缺失：
      // 标题恰为歌手名+歌名（或反之）按强匹配算。
      final artistNames = {...targetArtists, ...candidateArtists};
      if (artistNames.any(
        (a) =>
            candidateTitle == '$a$targetTitle' ||
            candidateTitle == '$targetTitle$a',
      )) {
        score += 35;
      }
    } else {
      continue;
    }
    if (targetArtists.isNotEmpty && candidateArtists.isNotEmpty) {
      final overlap = targetArtists.intersection(candidateArtists).length;
      if (overlap > 0) {
        score += 40;
      } else if (targetArtists.any(
        (a) => candidateArtists.any((b) => a.contains(b) || b.contains(a)),
      )) {
        score += 25;
      }
    }
    if (score > bestScore) {
      bestScore = score;
      best = candidate;
    }
  }
  // 标题相等（100）直接接受；标题仅包含（55）必须有歌手加分才接受。
  return bestScore >= 80 ? best : null;
}

/// 标题规范化：小写、剥尾部括号组（版本后缀）、去空格与标点。
String _normalizeTitle(String raw) {
  var text = raw.trim().toLowerCase();
  // 反复剥尾部括号组：「歌名 (Live)（旧版）」→「歌名」。
  final trailingBracket = RegExp(r'[\(\（\[【][^\)\）\]】]*[\)\）\]】]\s*$');
  while (trailingBracket.hasMatch(text)) {
    text = text.replaceAll(trailingBracket, '').trim();
  }
  // 去掉 feat./ft. 之后的部分。
  text = text.split(RegExp(r'\b(feat\.?|ft\.?)\b')).first;
  return text.replaceAll(RegExp(r'[\s\-_·・,，.。!！?？:：;；/\\|"\x27“”‘’~～]+'), '');
}

/// 歌手分词：优先 artists 列表，回退 artist 字符串按分隔符拆。
Set<String> _artistTokens(Song song) {
  final names = song.artists.isNotEmpty
      ? song.artists.map((a) => a.name)
      : song.artist.split(RegExp(r'[/、,&，]'));
  return names
      .map((name) => name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ''))
      .where((name) => name.isNotEmpty && name != '未知艺人')
      .toSet();
}
