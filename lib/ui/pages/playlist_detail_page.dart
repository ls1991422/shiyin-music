import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_config.dart';
import '../../controllers/auth_controller.dart';
import '../../controllers/player_controller.dart';
import '../../core/pinyin_utils.dart';
import '../../models/music_models.dart';
import '../../services/cache_service.dart';
import '../../services/music_api.dart';
import '../../services/playlist_export.dart';
import '../../services/playlist_local_overlay.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_search_field.dart';
import '../widgets/app_song_row.dart';
import '../widgets/app_section.dart';
import '../widgets/artwork.dart';
import '../widgets/desktop_song_table_row.dart';
import '../widgets/expandable_intro.dart';
import '../widgets/import_playlist_sheet.dart';
import '../widgets/locate_current_song_button.dart';
import '../widgets/mini_player.dart';
import '../widgets/song_action_sheets.dart';
import '../widgets/toast.dart';
import '../adaptive_layout.dart';
import '../design_tokens.dart';
import '../form_factor.dart';
import '../player/song_tap_handler.dart';
import 'artist_detail_page.dart';

part 'playlist_detail_widgets.dart';

/// 缓存中完整歌单歌曲列表的 key 后缀。
const _fullSongsCacheSuffix = '_full';

enum _PlaylistShareAction { exportTxt, copy }

/// 播放失败文案规范化：剥掉异常类前缀，避免 Toast 出现
/// 「播放失败：Exception: …」「播放失败：ApiException(500): …」这类噪音。
///
/// 行为对齐上游 PR #156（10ac04d）的 `_showPlaybackErrorIfNeeded`：
/// 只去前缀、不改写正文。抽成顶层纯函数便于单独单测。
String formatPlaybackError(String message) {
  // 前缀可能叠多层（如 `Exception: ApiException(500): …`），循环剥到稳定；
  // 上限 3 次只为防异常输入死循环，正常最多两层。
  // - ApiException 的 toString() 是 `ApiException(状态码): 正文`（状态码可为 null）；
  // - DioException 的 toString() 是 `DioException [类型]: 正文`，方括号一并剥掉。
  final prefix = RegExp(
    r'^(Exception|Bad state|ApiException(?:\([^)]*\))?'
    r'|DioException(?: \[[^\]]*\])?):\s*',
  );
  var cleaned = message.trim();
  for (var i = 0; i < 3; i++) {
    final next = cleaned.replaceFirst(prefix, '').trim();
    if (next == cleaned) break;
    cleaned = next;
  }
  // 只有前缀没有正文（控制器抛了空异常）时给通用文案，避免弹出空的
  // 「播放失败：」或用原始前缀污染提示。
  return cleaned.isEmpty ? '播放失败，请稍后重试' : cleaned;
}

class PlaylistDetailPage extends StatefulWidget {
  const PlaylistDetailPage({
    super.key,
    required this.api,
    required this.auth,
    required this.player,
    required this.playlist,
    this.initialSongs,
    this.readOnly = false,
  });

  final MusicApi api;
  final AuthController auth;
  final PlayerController player;
  final PlaylistSummary playlist;

  /// 入口一次性传入的歌曲（推荐歌曲卡/每日推荐预览）。非空时视为静态
  /// 集合：直接展示，不请求分页/缓存/相似歌单，也没有收藏/编辑入口。
  final List<Song>? initialSongs;

  /// 只读集合（服务端推荐卡等一次性歌单）：隐藏收藏/编辑/更多入口。
  final bool readOnly;

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  static const _pageSize = 50;

  /// 参考主流音乐 App 的歌单头：进入时居中大封面（图2），上滑时列表
  /// 圆角面板上移覆盖（图3），置顶后仅留标题+粘性歌曲操作条（图4）。
  /// 桌面端用紧凑横排头（仿 QQ 音乐 PC：封面左、信息右），高度减半。
  static const _heroExpandedHeightMobile = 412.0;
  static const _heroExpandedHeightDesktop = 236.0;
  static const _stickyHeaderHeight = 68.0;

  /// MiniPlayer 悬浮唱片直径（mini_player.dart 的 podSize），定位按钮悬浮其上方。
  static const _miniPlayerExtent = 58.0;

  double get _heroExpandedHeight =>
      isDesktopFormFactor ? _heroExpandedHeightDesktop : _heroExpandedHeightMobile;

  final _scrollController = ScrollController();
  final _searchController = TextEditingController();
  // 可播放曲目（hash 非空）：队列、收藏、下载、多选、定位只消费这一份。
  final _songs = <Song>[];
  // 接口原始顺序的全部曲目（含无 hash 的下架/无版权曲目）。设置开启时
  // 置灰展示；与 _songs 共享同一批 Song 实例，不额外拷贝对象。
  final _orderedSongs = <Song>[];
  final _cache = CacheService();

  PlaylistSummary? _info;
  /// 专辑详情（/album/detail）：仅专辑详情页使用，补封面/发行日期/简介；
  /// 失败不影响曲目列表，因此与歌曲加载解耦、独立请求。
  ArtistAlbum? _albumDetail;
  var _nextPage = 1;
  var _hasMore = true;
  var _isInitialLoading = true;
  var _isLoadingMore = false;
  String? _errorMessage;
  String? _loadMoreError;
  bool _isMutating = false;
  bool _isSearching = false;
  bool _isLoadingAllSongs = false;
  // 已加载曲目中「有原始数据但被过滤掉（无 hash：下架/无版权）」的条数。
  // 元信息 songCount（如 530）含这部分，列表却只展示可播放曲目（如 514），
  // 两处口径不一致会让用户误以为加载不全（issue #6）。这里累计原始条数
  // 与过滤后条数之差，供列表上方提示「N 首不可播放」；设置开启时同一
  // 数字用于「已置灰显示」的提示文案。
  int _unavailableSongCount = 0;
  // 后台静默补全进行中（点歌后扩展队列用，不驱动全屏 loading UI，
  // 避免列表被替换导致滚动位置丢失）。
  bool _isExpandingQueue = false;
  // 「播放全部」起播中（防连点）：从点击到 playSong 返回前忽略重复触发，
  // 同时让播放按钮呈禁用态给出即时反馈（对齐上游 10ac04d 的 _isStartingPlayback）。
  bool _isStartingPlayback = false;
  bool _isExportingPlaylist = false;
  bool _allSongsLoaded = false;
  // 在途的全量歌曲加载 Future：多个调用方（首屏静默补全/导出/播放补队列）
  // 共用同一轮，避免后来者被 guard 直接挡回只拿到半截列表。
  Future<void>? _fullSongsLoadFuture;
  // 全量加载代际：页面退出/重新加载时 +1，使在途的 _loadAllSongs
  // 在下一个 await 后自行放弃（逻辑 CancelToken，MusicApi 的 Rust
  // 通道不支持 dio CancelToken，只能靠代际丢弃结果，避免退出后
  // 仍写缓存/ setState 浪费流量与内存）。
  // Flag 归属规则：guard 标记（_isLoadingAllSongs/_isExpandingQueue）属于
  // 创建时的代际；新代际在 +1 时同步接管并复位（见 _loadInitial），旧代际
  // 的取消路径一律不得再碰 flag，否则会把新一轮的标记清掉或把旧标记泄漏
  // 到新一轮（旧任务取消后新任务被 guard 永久挡住）。
  int _loadGeneration = 0;
  bool _disposed = false;
  // 大歌单分片粒度：toCache/fromCache 的同步循环每 500 条让出一帧，
  // 避免千首大单一次性阻塞 UI（5000 条约 10 片，每片 <8ms）。
  static const int _cacheChunkSize = 500;
  bool _isSelecting = false;
  bool _selectAllMode = false;
  final Set<String> _selectedKeys = {};
  final Set<String> _excludedKeys = {};
  String _searchQuery = '';
  _SongSortMode _sortMode = _SongSortMode.defaultOrder;
  String? _focusedSongKey;
  // 下架/无版权曲目是否置灰展示。镜像 player 设置：桌面分区保活时在设置页
  // 拨动开关，本页仍存活，只读 player 字段不会触发重建，故监听变化后 setState。
  bool _showUnavailableSongs = false;
  // 置灰曲目本地匹配进行中，防重复点。
  bool _resolvingUnavailable = false;
  // 本地附加歌曲（本地叠加层，添加顺序）：合并显示在列表末尾，
  // 文件失效的条目 hash 为空置灰。专辑/静态集合不加载。
  List<Song> _localOverlaySongs = const [];
  Set<String> get _localOverlayPaths =>
      _localOverlaySongs.map((s) => s.id).toSet();

  // _filteredSongs / _visibleSongs 记忆化缓存：行构建器/吸顶代理/滚动监听
  // 每帧会多次调用，全量拷贝 + 拼音排序开销大。影响结果的输入（_songs、
  // _orderedSongs、显示开关、_searchQuery、_sortMode）只在 setState 中变更，
  // 因此重写 setState 统一递增版本号使缓存失效（宽失效：宁可多算一次也不
  // 返回旧结果）。
  int _filteredVersion = 0;
  List<Song>? _filteredCache;
  int? _filteredCacheVersion;
  String? _filteredCacheQuery;
  _SongSortMode? _filteredCacheSort;
  List<Song>? _visibleCache;
  int? _visibleCacheVersion;
  String? _visibleCacheQuery;
  _SongSortMode? _visibleCacheSort;
  bool? _visibleCacheIncludeUnavailable;

  bool get _showDesktopTableHeader =>
      isDesktopFormFactor && _visibleSongs.isNotEmpty;

  double get _stickyHeaderDelegateHeight =>
      _showDesktopTableHeader
          ? _stickyHeaderHeight + 36.0
          : _stickyHeaderHeight;

  /// 相似歌单（增强展示，加载失败静默忽略）。
  List<PlaylistSummary> _similarPlaylists = const [];

  /// 多选批量下载进行中。
  bool _isBatchDownloading = false;

  /// 手动定位当前播放歌曲（右下角定位按钮）相关状态。
  bool _isLocating = false;
  int? _locateTargetIndex;
  final GlobalKey _locateRowKey = GlobalKey();

  String get _sortModeLabel {
    return switch (_sortMode) {
      _SongSortMode.defaultOrder => '默认排序',
      _SongSortMode.byTitle => '按歌名',
      _SongSortMode.byArtist => '按歌手',
      _SongSortMode.byAlbum => '按专辑',
    };
  }

  Future<void> _showSortSheet(BuildContext context) async {
    final selected = await showModalBottomSheet<_SongSortMode>(
      context: context,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (sheetContext) {
        final colorScheme = Theme.of(sheetContext).colorScheme;
        final options = [
          (_SongSortMode.defaultOrder, '默认排序'),
          (_SongSortMode.byTitle, '按歌名'),
          (_SongSortMode.byArtist, '按歌手'),
          (_SongSortMode.byAlbum, '按专辑'),
        ];
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '排序方式',
                  style: Theme.of(
                    sheetContext,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 12),
                Material(
                  color: colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < options.length; i++) ...[
                        _SortOptionTile(
                          label: options[i].$2,
                          selected: _sortMode == options[i].$1,
                          onTap: () =>
                              Navigator.of(sheetContext).pop(options[i].$1),
                        ),
                        if (i < options.length - 1)
                          Divider(
                            height: 1,
                            indent: 16,
                            color: colorScheme.outlineVariant.withValues(
                              alpha: .3,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    if (selected != null && selected != _sortMode) {
      setState(() => _sortMode = selected);
    }
  }

  /// 静态集合：歌曲由入口一次性传入（推荐歌曲卡/每日推荐预览），不走
  /// 歌单分页/缓存/相似歌单等网络流程。
  bool get _isStaticCollection => widget.initialSongs?.isNotEmpty == true;

  bool get _isAlbum =>
      !_isStaticCollection && widget.playlist.isCollectedAlbum;
  bool get _isDailyRecommend => widget.playlist.id == 'daily_recommend';

  @override
  void initState() {
    super.initState();
    _showUnavailableSongs = widget.player.showUnavailableSongs;
    _scrollController.addListener(_maybeLoadMore);
    widget.player.addListener(_onPlayerChanged);
    if (widget.playlist.isLikedPlaylist) {
      widget.auth.addListener(_onLikedChanged);
    }
    _loadInitial();
    _loadLocalOverlay();
  }

  Future<void> _loadLocalOverlay() async {
    if (_isAlbum || _isStaticCollection || _isDailyRecommend) return;
    final songs = await PlaylistLocalOverlay.songsFor(
      PlaylistLocalOverlay.keyFor(widget.playlist),
    );
    if (!mounted || songs.isEmpty) return;
    setState(() => _localOverlaySongs = songs);
  }

  /// 长按本地附加歌曲：移出附加层（不删本地文件）。
  Future<void> _removeLocalOverlaySong(Song song) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移出歌单'),
        content: Text('将《${song.title}》移出该歌单？本地文件不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await PlaylistLocalOverlay.remove(
      PlaylistLocalOverlay.keyFor(widget.playlist),
      song.id,
    );
    if (!mounted) return;
    setState(
      () => _localOverlaySongs = _localOverlaySongs
          .where((s) => s.id != song.id)
          .toList(),
    );
    Toast.success('已移出歌单');
  }

  /// 播放器设置变化时只关心「显示已下架歌曲」：其余通知（进度/播放态）
  /// 由行内 AnimatedBuilder 各自处理，不整页重建。
  void _onPlayerChanged() {
    if (!mounted) return;
    final show = widget.player.showUnavailableSongs;
    if (show == _showUnavailableSongs) return;
    setState(() => _showUnavailableSongs = show);
    // 页面已打开时再打开开关：已加载的下架曲可能还是「未知歌曲」占位，
    // 立即补一次名称（cloudlist 按 fileid 取原文件名），避免用户先看到占位。
    if (show) {
      unawaited(_ensureShieldedMeta());
    }
  }

  /// 补全已加载下架曲的名称/歌手（只对自家歌单有效，失败静默）。
  Future<void> _ensureShieldedMeta() async {
    if (_isStaticCollection || _isDailyRecommend) return;
    final needsMeta = _orderedSongs.any(
      (song) =>
          song.hash.isEmpty &&
          (song.title == '未知歌曲' || song.artist == '未知艺人'),
    );
    if (!needsMeta) return;
    try {
      final meta = await widget.api.playlistUnavailableMeta(
        widget.playlist.id,
        listId: widget.playlist.listId,
      );
      if (!mounted || meta.isEmpty) return;
      setState(() {
        for (var i = 0; i < _orderedSongs.length; i++) {
          final song = _orderedSongs[i];
          if (song.hash.isEmpty) {
            final enriched = meta[song.id];
            if (enriched != null) _orderedSongs[i] = enriched;
          }
        }
      });
    } catch (_) {
      // 名称补全失败保持占位，不影响播放/加载。
    }
  }

  /// 见 _filteredSongs 的记忆化说明：任何 setState 都可能改了过滤/排序
  /// 输入，统一递增版本号让缓存失效。
  @override
  void setState(VoidCallback fn) {
    _filteredVersion++;
    super.setState(fn);
  }

  @override
  void dispose() {
    _disposed = true;
    // 代际 +1：在途全量加载在下一个 await 后自行放弃，不再 setState/写缓存
    _loadGeneration++;
    if (widget.playlist.isLikedPlaylist) {
      widget.auth.removeListener(_onLikedChanged);
    }
    widget.player.removeListener(_onPlayerChanged);
    _scrollController
      ..removeListener(_maybeLoadMore)
      ..dispose();
    _searchController.dispose();
    _songs.clear();
    _orderedSongs.clear();
    _info = null;
    super.dispose();
  }

  void _onLikedChanged() {
    if (!mounted) return;
    final before = _songs.length;
    final removedKeys = <String>{
      for (final song in _songs)
        if (!widget.auth.isLiked(song)) _entryKey(song),
    };
    _songs.removeWhere((song) => removedKeys.contains(_entryKey(song)));
    _orderedSongs.removeWhere((song) => removedKeys.contains(_entryKey(song)));
    if (_songs.length != before) {
      setState(() {});
    }
  }

  /// 展示层去重/合并键：优先用歌单内的 fileid（id），缺失时退回 hash。
  ///
  /// 不能直接用 hash：下架/无版权曲目 hash 为空，多首会被误判为同一条；
  /// 且名称补全后同一首下架曲的 fileid 不变、标题会变，必须按 fileid 合并。
  String _entryKey(Song song) => song.id.isNotEmpty
      ? 'f:${song.id}'
      : song.hash.isNotEmpty
      ? 'h:${song.hash}'
      : 'u:${song.title}|${song.artist}';

  bool _orderedEquals(List<Song> a, List<Song> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      // 除身份外也比标题/歌手：名称补全后同一 fileid 的展示文案会变，
      // 只看 id 会误判相等，导致缓存里的「未知歌曲」不刷新。
      if (_entryKey(a[i]) != _entryKey(b[i]) ||
          a[i].title != b[i].title ||
          a[i].artist != b[i].artist) {
        return false;
      }
    }
    return true;
  }

  /// 用一份「原始顺序」列表重置可播放/全量两份状态（去重）。
  void _resetSongsFrom(Iterable<Song> ordered) {
    _songs.clear();
    _orderedSongs.clear();
    final seen = <String>{};
    for (final song in ordered) {
      if (!seen.add(_entryKey(song))) continue;
      _orderedSongs.add(song);
      if (song.hash.isNotEmpty) _songs.add(song);
    }
  }

  /// 按原始顺序增量追加（供分页/全量补全），不重置已有顺序。
  void _appendSongsFrom(Iterable<Song> ordered) {
    final seen = _orderedSongs.map(_entryKey).toSet();
    for (final song in ordered) {
      if (!seen.add(_entryKey(song))) continue;
      _orderedSongs.add(song);
      if (song.hash.isNotEmpty) _songs.add(song);
    }
  }

  /// 按 fileid 原位合并（用于全量补全/名称补全）：同一条目替换而不是追加，
  /// 并据合并后的顺序重建可播放列表。
  void _mergeSongsFrom(Iterable<Song> incoming) {
    final indexByIdentity = <String, int>{};
    for (var i = 0; i < _orderedSongs.length; i++) {
      indexByIdentity[_entryKey(_orderedSongs[i])] = i;
    }
    for (final song in incoming) {
      final key = _entryKey(song);
      final index = indexByIdentity[key];
      if (index != null) {
        _orderedSongs[index] = song;
      } else {
        indexByIdentity[key] = _orderedSongs.length;
        _orderedSongs.add(song);
      }
    }
    _songs
      ..clear()
      ..addAll(_orderedSongs.where((song) => song.hash.isNotEmpty));
  }

  /// 对给定来源做搜索过滤 + 排序（不修改来源列表）。
  List<Song> _computeDisplayList(List<Song> source) {
    List<Song> list;
    if (_searchQuery.isEmpty) {
      list = List<Song>.of(source);
    } else {
      final q = _searchQuery.toLowerCase();
      list = source.where((song) {
        return song.title.toLowerCase().contains(q) ||
            song.artist.toLowerCase().contains(q) ||
            (song.albumName?.toLowerCase().contains(q) ?? false);
      }).toList();
    }

    switch (_sortMode) {
      case _SongSortMode.byTitle:
        list.sort((a, b) => PinyinUtils.comparePinyin(a.title, b.title));
        break;
      case _SongSortMode.byArtist:
        list.sort((a, b) => PinyinUtils.comparePinyin(a.artist, b.artist));
        break;
      case _SongSortMode.byAlbum:
        list.sort(
          (a, b) =>
              PinyinUtils.comparePinyin(a.albumName ?? '', b.albumName ?? ''),
        );
        break;
      case _SongSortMode.defaultOrder:
        break;
    }
    return list;
  }

  /// 可播放曲目的过滤/排序结果（队列、多选、定位、搜索点歌用）。
  List<Song> get _filteredSongs {
    final cached = _filteredCache;
    if (cached != null &&
        _filteredCacheVersion == _filteredVersion &&
        _filteredCacheQuery == _searchQuery &&
        _filteredCacheSort == _sortMode) {
      return cached;
    }
    final list = _computeDisplayList(_songs);
    _filteredCache = list;
    _filteredCacheVersion = _filteredVersion;
    _filteredCacheQuery = _searchQuery;
    _filteredCacheSort = _sortMode;
    return list;
  }

  /// 列表实际展示的曲目。
  ///
  /// 设置关闭（默认）：只展示可播放曲目，等同于 [_filteredSongs]；
  /// 设置开启：按原始顺序展示全部曲目，无 hash 的下架/无版权曲目置灰且
  /// 不可播放（issue #6 用户诉求：能看出哪些歌下架了，方便找其他版本）。
  List<Song> get _visibleSongs {
    final base = _visibleBaseSongs;
    if (_localOverlaySongs.isEmpty) return base;
    final q = _searchQuery.trim().toLowerCase();
    final overlay = q.isEmpty
        ? _localOverlaySongs
        : _localOverlaySongs
              .where(
                (song) =>
                    song.title.toLowerCase().contains(q) ||
                    song.artist.toLowerCase().contains(q),
              )
              .toList();
    if (overlay.isEmpty) return base;
    return [...base, ...overlay];
  }

  List<Song> get _visibleBaseSongs {
    final includeUnavailable = _showUnavailableSongs;
    if (!includeUnavailable) return _filteredSongs;
    final cached = _visibleCache;
    if (cached != null &&
        _visibleCacheVersion == _filteredVersion &&
        _visibleCacheQuery == _searchQuery &&
        _visibleCacheSort == _sortMode &&
        _visibleCacheIncludeUnavailable == includeUnavailable) {
      return cached;
    }
    final list = _computeDisplayList(_orderedSongs);
    _visibleCache = list;
    _visibleCacheVersion = _filteredVersion;
    _visibleCacheQuery = _searchQuery;
    _visibleCacheSort = _sortMode;
    _visibleCacheIncludeUnavailable = includeUnavailable;
    return list;
  }

  void _toggleSearch() {
    setState(() {
      _isSearching = !_isSearching;
      if (!_isSearching) {
        _searchQuery = '';
        _searchController.clear();
      }
    });
    if (_isSearching && !_allSongsLoaded) {
      _loadAllSongs();
    }
  }

  /// 释放全量加载的 guard 标记（仅拥有者可调）。
  ///
  /// 调用方传入创建任务时捕获的代际 [gen]：与当前 [_loadGeneration]
  /// 一致时才复位，否则说明新一轮已接管 flag，旧任务不得触碰。
  void _releaseAllSongsFlags(int gen, {bool silent = false}) {
    if (gen != _loadGeneration) return;
    _isExpandingQueue = false;
    _isLoadingAllSongs = false;
    if (!silent && mounted) setState(() {});
  }

  /// [silent] 为 true 时为点歌后的后台静默补全：不置位
  /// [_isLoadingAllSongs]，不把列表替换成全屏 loading，
  /// 从而保留滚动位置；仅在结束时增量追加。
  ///
  /// 取消语义：调用时捕获 [_loadGeneration]，每个 await 后检查代际；
  /// 页面退出/重新加载导致代际变化时直接放弃，不 setState、不写缓存、
  /// 不碰 guard flag（flag 已由新代际接管，见 [_releaseAllSongsFlags]）。
  /// 不改变触发时机与队列扩展逻辑（上滑仍分页，计数口径不变）。
  /// 全量歌曲加载入口。
  ///
  /// 已有加载在途（首屏静默补全/播放补队列/导出）时返回同一轮的 Future，
  /// 让第二个调用方等待收尾后按 [_allSongsLoaded] 判断结果，而不是因
  /// guard 直接返回、拿到半截列表（导出会因此漏歌）。
  Future<void> _loadAllSongs({bool silent = false}) {
    if (_isStaticCollection || _allSongsLoaded) return Future<void>.value();
    if (_isLoadingAllSongs || _isExpandingQueue) {
      return _fullSongsLoadFuture ?? Future<void>.value();
    }
    if (_disposed) return Future<void>.value();
    final future = _loadAllSongsBody(silent: silent);
    _fullSongsLoadFuture = future;
    return future.whenComplete(() {
      if (identical(_fullSongsLoadFuture, future)) _fullSongsLoadFuture = null;
    });
  }

  Future<void> _loadAllSongsBody({bool silent = false}) async {
    final gen = _loadGeneration;
    if (silent) {
      _isExpandingQueue = true;
    } else {
      setState(() => _isLoadingAllSongs = true);
    }
    try {
      final id = _isAlbum
          ? (widget.playlist.albumId ?? widget.playlist.id)
          : widget.playlist.id;

      // 优先尝试从完整歌单缓存读取（命中则跳过网络请求）
      final fullCacheKey = _isAlbum
          ? 'cache_album_${widget.playlist.albumId ?? widget.playlist.id}$_fullSongsCacheSuffix'
          : 'cache_playlist_${widget.playlist.id}$_fullSongsCacheSuffix';

      CacheResult<Map<String, dynamic>>? fullCached;
      try {
        fullCached = await _cache.read<Map<String, dynamic>>(
          fullCacheKey,
          decode: (json) => json,
          ttl: AppConfig.playlistDetailTtl,
        );
      } catch (_) {}
      if (_disposed || gen != _loadGeneration) return;

      List<Song> allSongs;
      // 被过滤掉的无 hash（下架/无版权）条数：缓存命中时读缓存值，
      // 网络拉取时由「原始条数 - 可播放条数」得出。
      var unavailableCount = 0;
      // 过期视为未命中，走网络重新拉全量，避免全量缓存永不失效。
      // 旧版本缓存只存可播放曲目（没有 ordered 标记），设置开启时无法还原
      // 下架曲的原始顺序，直接视为未命中重新拉取（仅一次，之后写新格式）。
      // 设置开启时还要求 shieldedMeta 标记：旧缓存/关闭设置时写下的
      // 「未知歌曲」占位需要联网用 cloudlist 补全名称后再展示。
      final cacheHasOrdered = fullCached?.data['ordered'] == true;
      final cacheHasShieldedMeta = fullCached?.data['shieldedMeta'] == true;
      final cacheUsable =
          fullCached != null &&
          !fullCached.isStale &&
          cacheHasOrdered &&
          (!_showUnavailableSongs || _isAlbum || cacheHasShieldedMeta);
      if (cacheUsable) {
        // 分片解析：大单 fromCache 同步循环每片让出一帧，避免卡顿；
        // 中途代际变化直接放弃。
        final raw =
            (fullCached.data['songs'] as List? ?? const [])
                .whereType<Map<String, dynamic>>()
                .toList();
        unavailableCount = fullCached.data['unavailableCount'] as int? ?? 0;
        allSongs = [];
        for (var i = 0; i < raw.length; i += _cacheChunkSize) {
          if (_disposed || gen != _loadGeneration) return;
          final end = (i + _cacheChunkSize).clamp(0, raw.length);
          for (var j = i; j < end; j++) {
            // 缓存里的无 hash 曲目也要保留：设置开启时按原始顺序置灰展示。
            allSongs.add(Song.fromCache(raw[j]));
          }
          // 非末片让出一帧，保持列表可滚动
          if (end < raw.length) {
            await Future<void>.delayed(Duration.zero);
          }
        }
      } else {
        final songPage = _isAlbum
            ? await widget.api.albumSongsPageAll(id)
            : await widget.api.playlistSongsPageAll(
                id,
                // 设置关闭时也补全名称并写入缓存：用户随后打开开关即可直接看到
                // 真实名称，避免再等一次网络；仅含下架曲的歌单才多这一次请求。
                includeShieldedMeta: true,
                listId: widget.playlist.listId,
              );
        if (_disposed || gen != _loadGeneration) return;
        allSongs = songPage.orderedSongs;
        unavailableCount = songPage.unavailableCount;
        // 分片写缓存：toCache 同步映射同样分片让帧；取消后不写，
        // 避免退出后仍做大 JSON 编码浪费电量。
        final cacheList = <Map<String, dynamic>>[];
        for (var i = 0; i < allSongs.length; i += _cacheChunkSize) {
          if (_disposed || gen != _loadGeneration) return;
          final end = (i + _cacheChunkSize).clamp(0, allSongs.length);
          for (var j = i; j < end; j++) {
            cacheList.add(allSongs[j].toCache());
          }
          if (end < allSongs.length) {
            await Future<void>.delayed(Duration.zero);
          }
        }
        // 写入完整歌单缓存（含不可播放条数、ordered/shieldedMeta 标记），
        // 后续播放与「显示已下架歌曲」可直接复用，不必重新补名称。
        await _cache.write(fullCacheKey, {
          'songs': cacheList,
          'unavailableCount': unavailableCount,
          'ordered': true,
          'shieldedMeta': !_isAlbum,
        });
        if (_disposed || gen != _loadGeneration) return;
      }

      if (!mounted || _disposed || gen != _loadGeneration) {
        // 拥有者才复位：代际过期说明新一轮已接管 flag，旧任务直接放弃，
        // 不得清掉新任务的标记（亦不得把 _isLoadingAllSongs 漏掉，之前
        // 这里只复位了 _isExpandingQueue）。
        _releaseAllSongsFlags(gen, silent: silent);
        return;
      }
      setState(() {
        // 原位合并：保留已有顺序，同一 fileid 用补全后的名称替换占位，
        // 避免先清空再重建列表导致滚动位置被强制重置。
        _mergeSongsFrom(allSongs);
        _allSongsLoaded = true;
        _hasMore = false;
        _isLoadingAllSongs = false;
        _isExpandingQueue = false;
        // 全量结果权威：以本次「原始条数 - 可播放条数」覆盖分页阶段的累计值。
        _unavailableSongCount = unavailableCount;
      });
    } catch (error) {
      debugPrint('[时音][playlist] 全量歌曲加载失败: $error');
      // 异常复位同样只允许拥有者：新代际在途时旧任务的异常不得清新标记。
      _releaseAllSongsFlags(gen, silent: silent);
    }
  }

  /// 当前可播放队列：已加载列表（搜索时为过滤结果）。
  /// 不阻塞等待未分页内容，避免因 count 含无版权曲而误提示「加载完整歌单」。
  List<Song> _playbackQueueNow() {
    // 缓存列表只读复用：出队列前拷贝，避免调用方原地修改污染缓存。
    final overlayPlayable = _localOverlaySongs
        .where((s) => s.hash.isNotEmpty)
        .toList();
    if (_searchQuery.isNotEmpty) {
      return [..._filteredSongs, ...overlayPlayable];
    }
    return [
      ..._songs.where((s) => s.hash.isNotEmpty),
      ...overlayPlayable,
    ];
  }

  /// 拉取专辑详情（封面 / 发行日期 / 简介）。
  ///
  /// 与曲目列表解耦：接口慢或失败只影响简介卡，不影响歌曲展示（上游 ada2bd2
  /// 的「专辑介绍独立加载」）。成功后顺带用更完整的封面补 header。
  Future<void> _loadAlbumDetail() async {
    if (!_isAlbum) return;
    final albumId = widget.playlist.albumId ?? widget.playlist.id;
    if (albumId.isEmpty) return;
    try {
      final detail = await widget.api.albumDetail(albumId);
      if (!mounted || detail == null) return;
      setState(() {
        _albumDetail = detail;
        final info = _info ?? widget.playlist;
        final cover = detail.coverUrl ?? '';
        final currentCover = info.coverUrl ?? '';
        // 入口没带封面时用详情补全；已有封面不覆盖（避免首屏闪图）。
        if (currentCover.isEmpty && cover.isNotEmpty) {
          _info = info.copyWith(coverUrl: cover);
        }
      });
    } catch (error) {
      // 简介/封面属于增强信息，失败静默（不影响曲目与播放）。
      debugPrint('[playlist] 专辑详情加载失败（忽略）: $error');
    }
  }

  /// 队列身份序列：hash 优先、退歌曲 id（与 player 定位 currentIndex 的
  /// 身份兜底一致）。用于判断「后台补全期间队列是否被动过」——只比长度会漏
  /// 掉净长度不变的改动（见 [_expandQueueInBackgroundIfNeeded]）。
  static List<String> _queueKeys(List<Song> songs) => [
    for (final song in songs) song.hash.isNotEmpty ? song.hash : song.id,
  ];

  static bool _sameQueueKeys(List<Song> songs, List<String> expected) {
    final keys = _queueKeys(songs);
    if (keys.length != expected.length) return false;
    for (var i = 0; i < expected.length; i++) {
      if (keys[i] != expected[i]) return false;
    }
    return true;
  }

  /// 后台静默补全剩余分页，并在仍播放本列表时扩展队列（无 Toast）。
  void _expandQueueInBackgroundIfNeeded({required Song startedWith}) {
    if (_searchQuery.isNotEmpty) return;
    if (_allSongsLoaded || !_hasMore) return;
    final startedKey = startedWith.hash.isNotEmpty
        ? startedWith.hash
        : startedWith.id;
    // 基线取「本页此刻应作为播放队列的曲目」而不是 player.queue 的实时值：
    // 起播是异步的，补全常在 playSong 完成前就发起，等它完成时队列会从旧值
    // 变成页面列表，用实时值会被误判成「用户插入」。
    final expectedQueue = _playbackQueueNow();
    final expectedQueueLength = expectedQueue.length;
    final expectedQueueKeys = _queueKeys(expectedQueue);
    unawaited(() async {
      // 补全可能耗时数秒，期间用户会用「下一首播放」插入歌曲 / 在队列面板里
      // 增删排序：完成时队列与页面预期不一致即放弃整队替换——replaceQueue 会
      // 吞掉用户的改动，宁可这次不扩队（下次播放全部会直接用全量列表，与榜单
      // 页守卫一致）。静默补全：不弹全屏 loading、不重置滚动位置。
      await _loadAllSongs(silent: true);
      if (!mounted || _disposed || startedKey.isEmpty) return;
      final current = widget.player.currentSong;
      if (current == null) return;
      final currentKey = current.hash.isNotEmpty ? current.hash : current.id;
      final queueStillOurs = widget.player.queue.any((s) {
        final k = s.hash.isNotEmpty ? s.hash : s.id;
        return k == startedKey;
      });
      // 用户已切到其它来源则不改队列
      if (currentKey != startedKey && !queueStillOurs) return;
      // 用户补全期间动过队列：先看长度（廉价），再逐项比身份。
      // 只比长度会漏掉两种情况：①「下一首播放」的目标歌本来就在队列里——
      // addSongsToQueue 是「先 removeAt 再 insert」，净长度不变；②用户插一首
      // 同时删掉一首，净长度同样不变。这两种都会被 replaceQueue 静默复原/吞掉。
      if (widget.player.queue.length != expectedQueueLength) return;
      if (!_sameQueueKeys(widget.player.queue, expectedQueueKeys)) return;
      // 判据等价性（对齐上游 10ac04d replaceQueueIfMatches 的保护意图）：
      // 该检查与 replaceQueue 之间没有 await——expanded 是同步快照，而
      // replaceQueue 在首个 await 前就已完成 queue 赋值。因此不存在
      // 「判据通过后用户又切源、补全结果仍覆盖新队列」的窗口，保持现状。
      final expanded = _playbackQueueNow();
      if (expanded.length <= widget.player.queue.length) return;
      await widget.player.replaceQueue(expanded);
    }());
  }

  Future<void> _loadInitial() async {
    // 新一轮初始加载使在途全量补全失效（代际取消），避免旧单结果
    // 追加到新单列表里。新代际同步接管 guard flag 并复位：在途旧任务
    // 按代际丢弃且不再碰 flag（见 _releaseAllSongsFlags），复位后新一轮
    // 的 _loadAllSongs 才不会被旧标记挡在 guard 外。
    _loadGeneration++;
    _isLoadingAllSongs = false;
    _isExpandingQueue = false;
    setState(() {
      _isInitialLoading = true;
      _isLoadingMore = false;
      _errorMessage = null;
      _loadMoreError = null;
      _nextPage = 1;
      _hasMore = true;
      _info = null;
      _albumDetail = null;
      _unavailableSongCount = 0;
      _resetSongsFrom(const <Song>[]);
    });

    // 静态集合（推荐歌曲卡/携带预览的每日推荐）：直接用入口传入的歌曲
    // 填充，不请求全量歌曲/相似歌单/收藏状态，也不进入分页/缓存流程。
    if (_isStaticCollection) {
      final songs = List<Song>.of(widget.initialSongs!);
      setState(() {
        _info = widget.playlist;
        _resetSongsFrom(songs);
        _isInitialLoading = false;
        _allSongsLoaded = true;
        _hasMore = false;
      });
      return;
    }

    if (_isDailyRecommend) {
      try {
        final daily = await widget.api.dailyRecommend();
        if (!mounted) return;
        setState(() {
          _info = widget.playlist.copyWith(
            songCount: daily.songs.length,
            coverUrl: daily.coverUrl ??
                (daily.songs.isNotEmpty ? daily.songs.first.coverUrl : null),
          );
          _resetSongsFrom(daily.songs);
          _isInitialLoading = false;
          _allSongsLoaded = true;
          _hasMore = false;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _errorMessage = '加载失败: $e';
          _isInitialLoading = false;
        });
      }
      return;
    }

    final cacheKey = _isAlbum
        ? 'cache_album_${widget.playlist.albumId ?? widget.playlist.id}'
        : 'cache_playlist_${widget.playlist.id}';

    // 先读缓存，命中则立即显示
    CacheResult<Map<String, dynamic>>? cached;
    try {
      cached = await _cache.read<Map<String, dynamic>>(
        cacheKey,
        decode: (json) => json,
        ttl: AppConfig.playlistDetailTtl,
      );
    } catch (_) {}
    if (cached != null && mounted) {
      final cacheData = cached.data;
      final infoJson = cacheData['info'];
      setState(() {
        if (infoJson is Map<String, dynamic>) {
          final library =
              widget.auth.findUserPlaylist(widget.playlist) ?? widget.playlist;
          _info = library.mergeWithDetail(PlaylistSummary.fromCache(infoJson));
        }
        _songs.clear();
        _orderedSongs.clear();
        for (final song in (cacheData['songs'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(Song.fromCache)) {
          _orderedSongs.add(song);
          if (song.hash.isNotEmpty) _songs.add(song);
        }
        _isInitialLoading = false;
        // 基础缓存只存第 1 页（pageSize 50）：网络降级失败时，滚动
        // 加载才能从第 2 页续传，否则会重复拉第 1 页造成列表重复。
        _nextPage = 2;
      });
    }

    try {
      if (_isAlbum) {
        // 简介/封面走独立请求，失败只丢这块，不阻塞曲目列表（上游 ada2bd2）。
        unawaited(_loadAlbumDetail());
        final songPage = await widget.api.albumSongPage(
          widget.playlist.albumId ?? widget.playlist.id,
          page: 1,
          pageSize: _pageSize,
        );
        if (!mounted) return;

        setState(() {
          final orderedSongs = songPage.orderedSongs;
          // 增量替换：仅当网络数据与当前列表不同时才更新，
          // 避免缓存已显示后网络刷新触发 clear+addAll 导致滚动位置重置。
          // 比较原始顺序（含无 hash 曲目），下架曲的位置/增减同样会触发刷新。
          final changed = !_orderedEquals(_orderedSongs, orderedSongs);
          if (changed) {
            _resetSongsFrom(orderedSongs);
          }
          _nextPage = 2;
          _hasMore =
              _songs.length < (widget.playlist.songCount ?? 1 << 31) &&
              songPage.rawItemCount == _pageSize;
          if (!_hasMore) {
            _allSongsLoaded = true;
          }
          _unavailableSongCount = songPage.unavailableCount;
          _isInitialLoading = false;
        });
        await _cache.write(cacheKey, {
          'songs': songPage.orderedSongs.map((s) => s.toCache()).toList(),
        });
      } else {
        final results = await Future.wait([
          widget.api.playlistInfo(widget.playlist.id),
          widget.api.playlistSongPage(
            widget.playlist.id,
            page: 1,
            pageSize: _pageSize,
            includeShieldedMeta: _showUnavailableSongs,
            listId: widget.playlist.listId,
          ),
        ]);
        if (!mounted) return;

        final info = results[0] as PlaylistSummary;
        final songPage = results[1] as SongPage;
        setState(() {
          // 详情接口可能缺 type/listId；与入口/库内元数据合并，保证 canEdit 正确
          final library =
              widget.auth.findUserPlaylist(widget.playlist) ?? widget.playlist;
          _info = library.mergeWithDetail(info);
          // 增量替换：仅当网络数据与当前列表不同时才更新，
          // 避免缓存已显示后网络刷新触发 clear+addAll 导致滚动位置重置。
          final orderedSongs = songPage.orderedSongs;
          final changed = !_orderedEquals(_orderedSongs, orderedSongs);
          if (changed) {
            _resetSongsFrom(orderedSongs);
          }
          _nextPage = 2;
          _hasMore =
              _songs.length < (info.songCount ?? 1 << 31) &&
              songPage.rawItemCount == _pageSize;
          if (!_hasMore) {
            _allSongsLoaded = true;
          }
          _unavailableSongCount = songPage.unavailableCount;
          _isInitialLoading = false;
        });
        await _cache.write(cacheKey, {
          'info': info.toCache(),
          'songs': songPage.orderedSongs.map((s) => s.toCache()).toList(),
        });
      }

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hasMore && !_allSongsLoaded) {
          _loadAllSongs(silent: true);
        }
      });
    } catch (error) {
      if (!mounted) return;
      if (cached == null) {
        setState(() {
          _errorMessage = error.toString();
          _isInitialLoading = false;
        });
        return;
      }
      // 有缓存数据，保持不报错（降级），继续走相似歌单加载。
    }
    unawaited(_loadSimilarPlaylists());
  }

  /// 加载相似歌单（增强展示，失败静默忽略）。
  Future<void> _loadSimilarPlaylists() async {
    // 静态集合是一次性推荐内容，没有服务端歌单 id，不请求相似歌单。
    if (_isStaticCollection) return;
    try {
      final similar = await widget.api.similarPlaylists(widget.playlist.id);
      if (!mounted || similar.isEmpty) return;
      setState(() => _similarPlaylists = similar);
    } catch (_) {}
  }

  /// 路由防重入：桌面端双击会连续触发两次 onTap，600ms 内同一目标只
  /// push 一次，避免叠两层相同页面。
  final _navThrottleTimes = <String, DateTime>{};

  bool _isNavThrottled(String key) {
    final now = DateTime.now();
    final last = _navThrottleTimes[key];
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 600)) {
      return true;
    }
    _navThrottleTimes[key] = now;
    return false;
  }

  /// 打开相似歌单详情。
  void _openSimilarPlaylist(PlaylistSummary playlist) {
    if (_isNavThrottled('similar_${playlist.id}')) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlaylistDetailPage(
          api: widget.api,
          auth: widget.auth,
          player: widget.player,
          playlist: playlist,
        ),
      ),
    );
  }

  void _maybeLoadMore() {
    // 初始加载/后台全量补全期间禁止加载更多，避免并发拉页导致列表重复。
    if (!_scrollController.hasClients ||
        !_hasMore ||
        _isLoadingMore ||
        _isInitialLoading ||
        _isLoadingAllSongs ||
        _isExpandingQueue) {
      return;
    }

    final position = _scrollController.position;
    if (position.extentAfter < 520) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;

    setState(() {
      _isLoadingMore = true;
      _loadMoreError = null;
    });

    try {
      final songPage = _isAlbum
          ? await widget.api.albumSongPage(
              widget.playlist.albumId ?? widget.playlist.id,
              page: _nextPage,
              pageSize: _pageSize,
            )
          : await widget.api.playlistSongPage(
              widget.playlist.id,
              page: _nextPage,
              pageSize: _pageSize,
              includeShieldedMeta: _showUnavailableSongs,
              listId: widget.playlist.listId,
            );
      if (!mounted) return;

      setState(() {
        // 按原始顺序追加：下架/无版权曲目保留在 _orderedSongs 中，
        // 可播放的那部分同时进入 _songs（队列/多选只认后者）。
        _appendSongsFrom(songPage.orderedSongs);
        _nextPage++;
        _hasMore =
            songPage.rawItemCount == _pageSize &&
            _songs.length < (_currentPlaylist.songCount ?? 1 << 31);
        if (!_hasMore) {
          _allSongsLoaded = true;
        }
        _unavailableSongCount += songPage.unavailableCount;
        _isLoadingMore = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadMoreError = error.toString();
        _isLoadingMore = false;
      });
    }
  }

  /// 手动定位到当前播放的歌曲（右下角定位按钮触发，滚动到其所在行）。
  ///
  /// 当前歌曲尚未加载（分页懒加载）时：若当前歌可能属于本歌单/专辑
  /// （见 [_shouldSearchForCurrentSong]），逐页加载直到找到；否则不再
  /// 额外请求，避免点一次按钮就触发全量加载。
  Future<void> _locateCurrentSong() async {
    if (_isLocating) return;
    final current = widget.player.currentSong;
    if (current == null) return;
    _isLocating = true;
    try {
      // 滚动索引必须按「实际展示列表」计算：设置开启时列表含置灰的下架曲，
      // 用可播放列表的下标会滚到错误位置。匹配仍按 hash（当前歌必可播放）。
      var index = _visibleSongs.indexWhere((s) => s.hash == current.hash);
      if (index < 0 && _shouldSearchForCurrentSong(current)) {
        // 逐页加载直到找到（上限 24 页，异常情况不再继续）
        var pages = 0;
        while (index < 0 &&
            pages++ < 24 &&
            _hasMore &&
            _loadMoreError == null) {
          await _loadMore();
          if (!mounted) return;
          index = _visibleSongs.indexWhere((s) => s.hash == current.hash);
        }
      }
      if (index >= 0 && mounted) {
        await _scrollToSong(index);
      }
    } finally {
      _isLocating = false;
    }
  }

  /// 判断当前播放歌曲是否属于本歌单/专辑，值得向下翻页查找。
  ///
  /// 宽松匹配：专辑页比对专辑 ID/专辑名；歌单页只要队列包含当前歌且
  /// 与已加载歌单有交集、或歌单总数与队列长度接近即可。不能用「已加载
  /// 歌曲全部属于队列」的强条件——队列被追加过歌、或从别处播起同一首
  /// 歌时会误判，导致定位按钮消失、深翻页查找被拒绝。
  bool _shouldSearchForCurrentSong(Song current) {
    if (_songs.isEmpty) return false;
    // 专辑详情页：比对专辑 ID 或专辑名
    if (_isAlbum) {
      final targetAlbumId = widget.playlist.albumId ?? widget.playlist.id;
      if (current.albumId != null && current.albumId == targetAlbumId) {
        return true;
      }
      if (current.albumName != null &&
          current.albumName!.isNotEmpty &&
          current.albumName == widget.playlist.title) {
        return true;
      }
    }
    // 歌单详情页：队列含当前歌，且与已加载歌单有交集，或总数接近
    final queueHashes = widget.player.queue.map((s) => s.hash).toSet();
    if (queueHashes.contains(current.hash)) {
      if (_songs.any((s) => queueHashes.contains(s.hash))) {
        return true;
      }
      final total = _currentPlaylist.songCount;
      if (total != null && (total - widget.player.queue.length).abs() <= 10) {
        return true;
      }
    }
    return false;
  }

  /// 定位按钮可见性：当前有播放歌曲，且该歌曲已在已加载歌曲列表中；
  /// 尚未加载到时用「当前歌可能属于本歌单」做代理（深页场景，点击后
  /// 限量加载再定位）。搜索过滤把当前歌滤掉时列表滚不到它，直接隐藏。
  bool get _canShowLocateButton {
    final current = widget.player.currentSong;
    if (current == null) return false;
    if (_filteredSongs.any((s) => s.hash == current.hash)) return true;
    if (_searchQuery.isNotEmpty) return false;
    return _shouldSearchForCurrentSong(current);
  }

  /// 滚动到展示列表中 [displayIndex] 所在行：先按固定行高估算偏移跳转，
  /// 再用目标行 key 精确校正（兼容字体缩放等导致的估算误差）。
  Future<void> _scrollToSong(int displayIndex) async {
    if (displayIndex < 0 || displayIndex >= _visibleSongs.length) return;
    if (!_scrollController.hasClients) {
      // 等待首帧布局完成（内容刚加载完时 ScrollView 可能尚未 attach）
      for (var i = 0; i < 20 && !_scrollController.hasClients && mounted; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }
      if (!mounted || !_scrollController.hasClients) return;
    }

    final topInset = MediaQuery.paddingOf(context).top;
    // 折叠后 SliverAppBar 工具栏高度 + 粘性歌曲条（含 padding）+
    // 列表顶部 padding；移动端行高 72（50 封面 + 上下 10 padding + 2 边框）
    // + 分隔 8 = 80，桌面端行高 48（DesktopSongTableRow.rowHeight）。
    final actionsHeight = _showDesktopTableHeader ? 104.0 : 68.0;
    const listTopPadding = 4.0;
    final rowExtent = isDesktopFormFactor
        ? _DesktopSongTableRow.rowHeight
        : 80.0;
    final targetOffset =
        kToolbarHeight +
        topInset +
        actionsHeight +
        listTopPadding +
        displayIndex * rowExtent;

    setState(() => _locateTargetIndex = displayIndex);

    final position = _scrollController.position;
    _scrollController.jumpTo(targetOffset.clamp(0.0, position.maxScrollExtent));

    // 精确校正：定位行 key 一旦构建，用 ensureVisible 对齐到视口上 1/4 处。
    // 估算偏移与真实偏移存在误差（字体缩放等）时，向后/向前各探测一屏。
    var probe = 0; // 0=未探测 1=已向后探测 2=已双向探测
    for (var attempt = 0; attempt < 10; attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final rowContext = _locateRowKey.currentContext;
      if (rowContext != null && rowContext.mounted) {
        await Scrollable.ensureVisible(
          rowContext,
          alignment: 0.25,
          duration: const Duration(milliseconds: 220),
        );
        if (mounted) setState(() => _locateTargetIndex = null);
        return;
      }
      final currentPosition = _scrollController.position;
      final remaining = targetOffset - currentPosition.pixels;
      if (remaining.abs() > 4) {
        // 尚未到达估算位置：直接跳到估算偏移
        _scrollController.jumpTo(
          (currentPosition.pixels + remaining).clamp(
            0.0,
            currentPosition.maxScrollExtent,
          ),
        );
        continue;
      }
      if (probe == 0) {
        probe = 1;
        _scrollController.jumpTo(
          (currentPosition.pixels - currentPosition.viewportDimension * 0.9)
              .clamp(0.0, currentPosition.maxScrollExtent),
        );
      } else if (probe == 1) {
        probe = 2;
        _scrollController.jumpTo(
          (currentPosition.pixels + currentPosition.viewportDimension * 0.9)
              .clamp(0.0, currentPosition.maxScrollExtent),
        );
      } else {
        break;
      }
    }
    if (mounted) setState(() => _locateTargetIndex = null);
  }

  PlaylistSummary get _currentPlaylist => _info ?? widget.playlist;

  PlaylistSummary get _libraryPlaylist {
    return widget.auth.findUserPlaylist(_currentPlaylist) ?? _currentPlaylist;
  }

  bool get _isInLibrary =>
      !widget.readOnly && widget.auth.isPlaylistInLibrary(_currentPlaylist);

  /// 优先用库列表里的歌单元数据判断，避免详情接口字段不全导致无法删歌。
  bool get _canEdit =>
      !widget.readOnly && widget.auth.canEditPlaylist(_libraryPlaylist);

  String _songKey(Song song) => song.hash.isNotEmpty ? song.hash : song.id;

  bool _isSongSelected(Song song) {
    final key = _songKey(song);
    if (key.isEmpty) return false;
    if (_selectAllMode) {
      return !_excludedKeys.contains(key);
    }
    return _selectedKeys.contains(key);
  }

  int get _selectedCount {
    if (!_isSelecting) return 0;
    if (_selectAllMode) {
      // 未全部加载时用歌单总数估算，避免全选后显示偏小
      if (_searchQuery.isEmpty &&
          !_allSongsLoaded &&
          _currentPlaylist.songCount != null) {
        return (_currentPlaylist.songCount! - _excludedKeys.length).clamp(
          0,
          _currentPlaylist.songCount!,
        );
      }
      final pool = _selectPool;
      return pool.where((s) => !_excludedKeys.contains(_songKey(s))).length;
    }
    return _selectedKeys.length;
  }

  /// 当前可选池：搜索时为过滤结果，否则为已加载列表。
  List<Song> get _selectPool => _filteredSongs;

  bool get _isAllSelected {
    final pool = _selectPool;
    if (pool.isEmpty) return false;
    if (_selectAllMode) {
      return pool.every((s) => !_excludedKeys.contains(_songKey(s)));
    }
    return pool.every((s) => _selectedKeys.contains(_songKey(s)));
  }

  void _enterSelectMode() {
    setState(() {
      _focusedSongKey = null;
      _isSelecting = true;
      _selectAllMode = false;
      _selectedKeys.clear();
      _excludedKeys.clear();
      if (_isSearching) {
        _isSearching = false;
        _searchQuery = '';
        _searchController.clear();
      }
    });
  }

  void _exitSelectMode() {
    setState(() {
      _focusedSongKey = null;
      _isSelecting = false;
      _selectAllMode = false;
      _selectedKeys.clear();
      _excludedKeys.clear();
    });
  }

  void _toggleSongSelection(Song song) {
    final key = _songKey(song);
    if (key.isEmpty) return;
    setState(() {
      if (_selectAllMode) {
        if (_excludedKeys.contains(key)) {
          _excludedKeys.remove(key);
        } else {
          _excludedKeys.add(key);
        }
      } else {
        if (_selectedKeys.contains(key)) {
          _selectedKeys.remove(key);
        } else {
          _selectedKeys.add(key);
        }
      }
    });
  }

  void _toggleSelectAll() {
    setState(() {
      if (_isAllSelected) {
        _selectAllMode = false;
        _selectedKeys.clear();
        _excludedKeys.clear();
      } else {
        // 逻辑全选：只标记模式，不把所有 id 塞进 Set
        _selectAllMode = true;
        _selectedKeys.clear();
        _excludedKeys.clear();
      }
    });
  }

  Future<List<Song>> _resolveSelectedSongs() async {
    // 仅当真有未加载分页时才补全；count 含无版权曲时不再误触发
    if (_selectAllMode &&
        _searchQuery.isEmpty &&
        !_allSongsLoaded &&
        _hasMore) {
      Toast.info('正在加载完整列表…');
      await _loadAllSongs();
      if (!_allSongsLoaded) {
        Toast.error('完整歌单加载失败，仅对已加载的歌曲生效');
      }
    }
    final pool = _selectPool;
    if (_selectAllMode) {
      return pool.where((s) => !_excludedKeys.contains(_songKey(s))).toList();
    }
    return pool.where((s) => _selectedKeys.contains(_songKey(s))).toList();
  }

  Future<void> _batchPlayNext() async {
    final songs = await _resolveSelectedSongs();
    if (songs.isEmpty || !mounted) return;
    try {
      final n = await widget.player.addSongsToQueue(songs);
      Toast.success(n > 0 ? '已添加 $n 首到下一首播放' : '所选歌曲已在播放中');
      _exitSelectMode();
    } catch (e) {
      Toast.error('添加失败：$e');
    }
  }

  Future<void> _batchAddToPlaylist() async {
    final songs = await _resolveSelectedSongs();
    if (songs.isEmpty || !mounted) return;
    final ok = await showAddSongsToPlaylistSheet(
      context: context,
      auth: widget.auth,
      songs: songs,
    );
    if (ok && mounted) _exitSelectMode();
  }

  Future<void> _batchDelete() async {
    if (!_canEdit) return;
    final songs = await _resolveSelectedSongs();
    if (songs.isEmpty || !mounted) return;
    final isLiked = _libraryPlaylist.isLikedPlaylist;
    final confirmed = await _confirm(
      title: '删除歌曲',
      message: isLiked
          ? '确定将选中的 ${songs.length} 首歌曲从“我喜欢”中移除？'
          : '确定从当前歌单中移除选中的 ${songs.length} 首歌曲？',
      confirmText: '删除',
    );
    if (confirmed != true) return;
    await _runMutation(() async {
      await widget.auth.removeSongsFromPlaylist(_libraryPlaylist, songs);
      // AuthController 失败只写 errorMessage 不抛出：此时不做本地乐观删除。
      if (widget.auth.errorMessage != null) return;
      if (!mounted) return;
      final keys = songs.map(_songKey).toSet();
      setState(() {
        _songs.removeWhere((s) => keys.contains(_songKey(s)));
        _orderedSongs.removeWhere((s) => keys.contains(_songKey(s)));
      });
      _exitSelectMode();
    });
  }

  /// 把选中的歌曲批量加入下载队列。
  Future<void> _batchDownload() async {
    final downloads = widget.player.downloadController;
    if (downloads == null) {
      Toast.error('下载功能不可用');
      return;
    }
    if (_isBatchDownloading) return;
    // 先置位再解析歌曲，避免加载完整列表期间重复点击并发入队。
    setState(() => _isBatchDownloading = true);
    final songs = await _resolveSelectedSongs();
    if (songs.isEmpty || !mounted) {
      if (mounted) setState(() => _isBatchDownloading = false);
      return;
    }

    try {
      final result = await downloads.enqueueBatch(
        songs,
        widget.player.audioQuality,
      );
      final parts = <String>['已加入下载队列 ${result.enqueued} 首'];
      if (result.skipped > 0) {
        parts.add('已跳过 ${result.skipped} 首（已下载/下载中）');
      }
      if (result.failed > 0) {
        parts.add('失败 ${result.failed} 首');
      }
      Toast.success(parts.join('，'));
    } catch (_) {
      Toast.error('加入下载队列失败');
    } finally {
      if (mounted) {
        setState(() => _isBatchDownloading = false);
        _exitSelectMode();
      }
    }
  }

  Future<void> _collectPlaylist() async {
    if (_isAlbum) {
      // 专辑收藏（issue #47）：上游 /playlist/add 的 source=2 分支。
      final albumId = _currentPlaylist.albumId;
      if (albumId == null || albumId.isEmpty) {
        Toast.error('无法收藏：缺少专辑 id');
        return;
      }
      var singerId = _resolveAlbumSingerId();
      if (singerId == null) {
        // 详情/曲目都还没回来时现拉一次：漏传歌手 id 会被上游 30252 拒。
        try {
          final detail = await widget.api.albumDetail(albumId);
          singerId = detail?.authorId;
        } catch (_) {
          // 拉不到就不带该字段，交给上游判定。
        }
      }
      await _runMutation(
        () => widget.auth.collectAlbum(
          name: _currentPlaylist.title,
          albumId: albumId,
          singerId: singerId,
        ),
      );
      return;
    }
    await _runMutation(() => widget.auth.collectPlaylist(_currentPlaylist));
  }

  /// 收藏专辑要上报「歌手 id」（上游会校验，传登录用户会 30252）：
  /// 优先专辑详情的作者，其次当前曲目里的第一位歌手。
  String? _resolveAlbumSingerId() {
    final detailId = _albumDetail?.authorId;
    if (detailId != null && detailId.isNotEmpty) return detailId;
    for (final song in _songs) {
      if (song.artists.isEmpty) continue;
      final id = song.artists.first.id;
      if (id.isNotEmpty) return id;
    }
    return null;
  }

  Future<void> _deleteOrUncollectPlaylist() async {
    final target = _libraryPlaylist;
    final title = target.isCollectedAlbum
        ? '取消收藏专辑'
        : target.isCreatedPlaylist
        ? '删除歌单'
        : '取消收藏';
    final message = target.isCollectedAlbum
        ? '确定取消收藏这个专辑吗？'
        : target.isCreatedPlaylist
        ? '确定删除「${target.title}」吗？'
        : '确定取消收藏「${target.title}」吗？';
    final confirmText = target.isCollectedAlbum || !target.isCreatedPlaylist
        ? '取消收藏'
        : '删除歌单';
    final confirmed = await _confirm(
      title: title,
      message: message,
      confirmText: confirmText,
    );
    if (confirmed != true) return;

    // 仅在删除/取消收藏成功后才退出页面，失败留在本页并提示。
    final ok = await _runMutation(
      () => widget.auth.deleteOrUncollectPlaylist(target),
    );
    if (ok && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _removeSong(Song song) async {
    final isLiked = _libraryPlaylist.isLikedPlaylist;
    final confirmed = await _confirm(
      title: '删除歌曲',
      message: isLiked ? '确定将该歌曲从“我喜欢”中移除？' : '确定从当前歌单中移除该歌曲？',
      confirmText: '删除',
    );
    if (confirmed != true) return;
    await _runMutation(() async {
      await widget.auth.removeSongFromPlaylist(_libraryPlaylist, song);
      // AuthController 失败只写 errorMessage 不抛出：此时不做本地乐观删除。
      if (widget.auth.errorMessage != null) return;
      if (mounted) {
        setState(() {
          _songs.removeWhere((item) => item.id == song.id);
          _orderedSongs.removeWhere((item) => item.id == song.id);
          if (song.hash.isEmpty && _unavailableSongCount > 0) {
            _unavailableSongCount--;
          }
        });
      }
    });
  }

  Future<void> _addSongToPlaylist(Song song) async {
    await showAddToPlaylistSheet(
      context: context,
      auth: widget.auth,
      song: song,
    );
  }

  void _openArtist(Song song) {
    final artist = song.artists.firstWhere(
      (a) => a.name.isNotEmpty,
      orElse: () => const ArtistRef(id: '', name: ''),
    );
    if (artist.name.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArtistDetailPage(
          api: widget.api,
          auth: widget.auth,
          artist: artist,
          player: widget.player,
        ),
      ),
    );
  }

  void _showSongMenu(Song song, {Offset? anchor}) {
    showSongActionSheet(
      context: context,
      song: song,
      anchor: anchor,
      actions: [
        SongSheetAction(
          icon: Icons.queue_music_rounded,
          title: '下一首播放',
          onTap: () => addSongToQueueWithFeedback(
            context: context,
            player: widget.player,
            song: song,
          ),
        ),
        SongSheetAction(
          icon: Icons.playlist_add_rounded,
          title: '添加到歌单',
          onTap: () => _addSongToPlaylist(song),
        ),
        SongSheetAction(
          icon: Icons.person_rounded,
          title: '查看歌手',
          onTap: () => _openArtist(song),
        ),
        if (_canEdit)
          SongSheetAction(
            icon: Icons.delete_outline_rounded,
            title: '从歌单删除',
            danger: true,
            onTap: () => _removeSong(song),
          ),
        if (widget.player.downloadController != null)
          SongSheetAction(
            icon: widget.player.downloadController!.isDownloaded(song)
                ? Icons.download_done_rounded
                : Icons.download_rounded,
            title: widget.player.downloadController!.isDownloaded(song)
                ? '已下载'
                : '下载',
            onTap: () => widget.player.downloadController!
                .download(song, widget.player.audioQuality),
          ),
      ],
    );
  }

  /// 分享与导出歌单：导出完整 TXT 或复制到剪贴板。
  Future<void> _sharePlaylist() async {
    if (_isExportingPlaylist) return;
    final action = await showModalBottomSheet<_PlaylistShareAction>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.save_alt_rounded),
              title: const Text('导出完整歌单为 TXT'),
              subtitle: const Text('按原顺序保存歌名、歌手和时长'),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_PlaylistShareAction.exportTxt),
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('复制歌单到剪贴板'),
              onTap: () =>
                  Navigator.of(sheetContext).pop(_PlaylistShareAction.copy),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _PlaylistShareAction.exportTxt:
        await _exportPlaylist();
      case _PlaylistShareAction.copy:
        await _copyPlaylist();
    }
  }

  Future<void> _exportPlaylist() async {
    if (_isExportingPlaylist) return;
    setState(() => _isExportingPlaylist = true);
    final info = _currentPlaylist;
    try {
      Toast.info('正在准备完整歌单…');
      // 大歌单首屏只加载一页：导出前补齐全量（走缓存/后台任务去重），
      // 再按原始顺序输出 _orderedSongs（含下架曲目），与展示顺序一致。
      if (!_isStaticCollection && !_allSongsLoaded) {
        await _loadAllSongs();
      }
      if (!mounted) return;
      if (!_isStaticCollection && !_allSongsLoaded) {
        // 全量拉取失败/被新一轮加载取消：不能用半截列表冒充「完整歌单」。
        Toast.error('完整歌单加载失败，请稍后重试');
        return;
      }
      final songs = _orderedSongs.isNotEmpty
          ? List<Song>.of(_orderedSongs)
          : List<Song>.of(_songs);
      if (songs.isEmpty) {
        Toast.info('歌单暂无可导出的歌曲');
        return;
      }
      final savedPath = await savePlaylistExport(
        fileName: playlistExportFileName(info.title),
        bytes: encodePlaylistExport(songs),
      );
      if (!mounted) return;
      if (savedPath != null) {
        Toast.success('已导出 ${songs.length} 首歌曲');
      }
    } catch (error) {
      debugPrint('[playlist-export] 歌单导出失败: $error');
      if (mounted) Toast.error('歌单导出失败，请重试');
    } finally {
      if (mounted) setState(() => _isExportingPlaylist = false);
    }
  }

  Future<void> _copyPlaylist() async {
    final info = _currentPlaylist;
    final songs = _songs;
    final buffer = StringBuffer();
    buffer.writeln('🎵 ${info.title}');
    if (info.subtitle != null && info.subtitle!.trim().isNotEmpty) {
      buffer.writeln('by ${info.subtitle}');
    }
    buffer.writeln('共 ${songs.length} 首');
    buffer.writeln('---');
    for (var i = 0; i < songs.length; i++) {
      final song = songs[i];
      buffer.writeln('${i + 1}. ${song.title} - ${song.artist}');
    }
    try {
      await Clipboard.setData(ClipboardData(text: buffer.toString()));
      if (mounted) Toast.success('歌单信息已复制到剪贴板');
    } catch (_) {
      if (mounted) Toast.error('复制歌单失败，可尝试导出 TXT');
    }
  }

  /// 播放全部/播放结果：与粘性歌曲条共用，避免两处逻辑分叉。
  ///
  /// 防连点：起播期间忽略重复触发（播放按钮同时置灰禁用），
  /// 避免快速连击建两次队列 / 触发两次网络解析。
  Future<void> _playAll() async {
    if (_isStartingPlayback) return;
    // 空队列无需进入起播态：先判空再置位，避免空列表也短暂显示转圈。
    final queue = _playbackQueueNow();
    if (queue.isEmpty) return;
    setState(() => _isStartingPlayback = true);
    try {
      await _playFromVisibleQueue(queue.first, queue);
    } finally {
      // 页面已退出时不再 setState（dispose 后 mounted 为 false）。
      if (mounted) setState(() => _isStartingPlayback = false);
    }
  }

  /// 统一播放入口：后台补全队列 → 起播 → 失败提示。
  ///
  /// 单曲行点击与「播放全部」都收敛到这里，保证播放失败反馈与补队列
  /// 行为一致；队列参数一律传入快照拷贝，避免 player 持有调用方的
  /// 可变列表引用（与旧实现的 `List<Song>.of(queue)` 语义一致）。
  Future<void> _playFromVisibleQueue(Song song, List<Song> queue) async {
    // 补队列在起播前触发（恢复 fork 早于 P2 的立即补全语义）：弱网下
    // playSong 可能挂起数十秒（地址解析/音质降级/起播确认），等它返回
    // 再补会让队列在这段时间里一直只有首屏的快照。
    _expandQueueInBackgroundIfNeeded(startedWith: song);
    await widget.player.playSong(song, queue: List<Song>.of(queue));
    // 起播期间页面已退出：不再弹失败 Toast。
    if (!mounted || _disposed) return;
    _showPlaybackErrorIfNeeded();
  }

  /// 下架/无版权行点击反馈：置灰行不可播放，但给出可行动的提示。
  void _showUnavailableSongTip() {
    Toast.info('该歌曲已下架或暂无版权，本地音乐库中未找到，可导入本地文件后播放');
  }

  /// 点按置灰曲目：在本地音乐库匹配同名文件直接播放，找不到才弹提示。
  /// 队列用当前歌单可播列表，可播版本插入置灰曲目原位置附近。
  Future<void> _playUnavailableVersion(Song song) async {
    if (_resolvingUnavailable) return;
    _resolvingUnavailable = true;
    Toast.info('正在本地音乐库中查找…', duration: const Duration(seconds: 3));
    try {
      final match = await findLocalVersion(
        widget.player.localMusic,
        song,
        priorityCandidates: _localOverlaySongs,
      );
      if (!mounted || _disposed) return;
      if (match == null) {
        _showUnavailableSongTip();
        return;
      }
      if (openPlayerIfSameSong(
        context,
        player: widget.player,
        auth: widget.auth,
        song: match,
      )) {
        return;
      }
      final queue = _playbackQueueNow()
        ..removeWhere((s) => s.hash == match.hash);
      // 插入位置：可见列表中该置灰曲目之前的可播曲目数。
      var insertAt = 0;
      for (final visible in _visibleSongs) {
        if (identical(visible, song)) break;
        if (visible.hash.isNotEmpty) insertAt++;
      }
      queue.insert(insertAt.clamp(0, queue.length), match);
      await _playFromVisibleQueue(match, queue);
    } finally {
      _resolvingUnavailable = false;
    }
  }

  /// 起播失败时把 player 的最新错误转成用户可读 Toast；成功则静默。
  ///
  /// 去重依据是 [PlayerController.lastPlaybackFailureToast]：控制器失败收尾
  /// 已弹过友好 Toast 时该字段非空，页面不得再用原始异常把它盖掉。该字段与
  /// [PlayerController.errorMessage] 都由 playSong 每轮开始清空，因此不会把
  /// 上一首的旧提示重复弹给用户。
  void _showPlaybackErrorIfNeeded() {
    // 控制器 _registerPlaybackFailure 已弹过友好 Toast（《歌名》暂无可播放
    // 音源 / 连续多首歌曲播放失败…），页面再弹一次会把它盖掉，这里直接跳过。
    final friendly = widget.player.lastPlaybackFailureToast;
    if (friendly != null && friendly.isNotEmpty) return;
    final error = widget.player.errorMessage;
    if (error == null || error.isEmpty) return;
    final message = formatPlaybackError(error);
    // 空正文兜底文案自带「播放失败」，避免拼成「播放失败：播放失败…」。
    Toast.error(message.startsWith('播放失败') ? message : '播放失败：$message');
  }

  /// Hero 区「下载」：补全全量后整单入队，复用批量下载的并发 guard。
  Future<void> _downloadAll() async {
    final downloads = widget.player.downloadController;
    if (downloads == null) {
      Toast.error('下载功能不可用');
      return;
    }
    if (_isBatchDownloading) return;
    setState(() => _isBatchDownloading = true);
    try {
      if (!_allSongsLoaded && _hasMore) {
        Toast.info('正在加载完整列表…');
        await _loadAllSongs();
      }
      if (!mounted) return;
      final songs = _playbackQueueNow();
      if (songs.isEmpty) {
        Toast.error('暂无可下载歌曲');
        return;
      }
      final result = await downloads.enqueueBatch(
        songs,
        widget.player.audioQuality,
      );
      final parts = <String>['已加入下载队列 ${result.enqueued} 首'];
      if (result.skipped > 0) {
        parts.add('已跳过 ${result.skipped} 首（已下载/下载中）');
      }
      if (result.failed > 0) {
        parts.add('失败 ${result.failed} 首');
      }
      Toast.success(parts.join('，'));
    } catch (_) {
      Toast.error('加入下载队列失败');
    } finally {
      if (mounted) setState(() => _isBatchDownloading = false);
    }
  }

  /// 显示歌单操作 BottomSheet（收藏/删除/取消收藏/导入）。
  /// 顶栏瘦身后仅保留这一个溢出入口，原顶栏的导入/收藏统一收敛到这里。
  void _showPlaylistActionSheet() {
    final options = <_ActionOption>[];
    options.add(
      _ActionOption(
        icon: Icons.playlist_add_rounded,
        title: '通过 ID 导入歌单',
        onTap: () => showImportPlaylistSheet(
          context: context,
          api: widget.api,
          auth: widget.auth,
        ),
      ),
    );
    if (!_isInLibrary &&
        (_isAlbum
            ? (_currentPlaylist.albumId?.isNotEmpty ?? false)
            : _currentPlaylist.id.isNotEmpty)) {
      options.add(
        _ActionOption(
          icon: Icons.bookmark_add_outlined,
          title: _isAlbum ? '收藏专辑' : '收藏歌单',
          onTap: _collectPlaylist,
        ),
      );
    }
    if (_isInLibrary &&
        !_libraryPlaylist.isLikedPlaylist &&
        !_libraryPlaylist.isSystemDefaultCollect) {
      final isAlbum = _libraryPlaylist.isCollectedAlbum;
      final isCreated = _libraryPlaylist.isCreatedPlaylist;
      options.add(
        _ActionOption(
          icon: isCreated
              ? Icons.delete_outline_rounded
              : Icons.bookmark_remove_outlined,
          title: isAlbum
              ? '取消收藏专辑'
              : isCreated
              ? '删除歌单'
              : '取消收藏',
          danger: isCreated,
          onTap: _deleteOrUncollectPlaylist,
        ),
      );
    }
    if (options.isEmpty) return;

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (sheetContext) {
        final colorScheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '歌单操作',
                  style: Theme.of(
                    sheetContext,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 12),
                Material(
                  color: colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (var i = 0; i < options.length; i++) ...[
                        _ActionOptionTile(option: options[i]),
                        if (i < options.length - 1)
                          Divider(
                            height: 1,
                            indent: 58,
                            color: colorScheme.outlineVariant.withValues(
                              alpha: .3,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 通过歌单 ID 导入并打开歌单详情。
  /// 公开静态 API，供外部调用。
  // ignore: unused_element
  static Future<void> importPlaylistById({
    required BuildContext context,
    required MusicApi api,
    required AuthController auth,
    required PlayerController player,
    required String playlistId,
  }) async {
    Toast.info('正在导入歌单...');
    try {
      final info = await api.playlistInfo(playlistId);
      if (!context.mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlaylistDetailPage(
            api: api,
            auth: auth,
            player: player,
            playlist: info,
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) Toast.error('导入失败：$e');
    }
  }

  /// 执行写操作：返回 true 表示成功（AuthController 失败只写 errorMessage
  /// 不抛出，这里统一转成布尔，调用方据此决定是否继续本地收尾动作）。
  Future<bool> _runMutation(Future<void> Function() action) async {
    if (_isMutating) return false;
    setState(() => _isMutating = true);
    try {
      await action();
      if (widget.auth.errorMessage != null) {
        throw Exception(widget.auth.errorMessage);
      }
      Toast.success('操作完成');
      return true;
    } catch (error) {
      Toast.error('操作失败：$error');
      return false;
    } finally {
      if (mounted) {
        setState(() => _isMutating = false);
      }
    }
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    String confirmText = '删除',
  }) {
    // 统一确认弹窗（AppDialogShell + 双药丸，内置连点守卫）。
    return showAppConfirmDialog(
      context,
      title: title,
      message: message,
      confirmText: confirmText,
      barrierDismissible: true,
    );
  }

  /// 供 part 文件 extension 内的回调使用（setState 为 protected）。
  void _setState(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) => _buildPage(context);
}

