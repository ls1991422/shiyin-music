part of 'playlist_detail_page.dart';

/// 歌单详情页 build 与尾部组件（自 playlist_detail_page.dart 机械拆分，
/// 避免单文件过大；同库 part，私有成员可见性不变）。
extension _PlaylistDetailPageBuild on _PlaylistDetailPageState {
  Widget _buildPage(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    // 粘性歌曲条的两行文案：标题放总数、副标题放加载/排序状态，
    // 窄屏下各自省略，不再像之前单行那样把「已加载 xx」挤没。
    final totalCount = (!_hasMore || _allSongsLoaded)
        ? _songs.length
        : (_info?.songCount ?? _songs.length);
    final stickyTitle = _searchQuery.isNotEmpty
        ? '搜索结果 · ${_visibleSongs.length} 首'
        : _allSongsLoaded || !_hasMore
            ? '${_songs.length} 首歌曲'
            : '共 $totalCount 首 · 已加载 ${_songs.length} 首';
    final stickySubtitle = _isLoadingAllSongs
        ? '正在加载全部歌曲…'
        : _searchQuery.isNotEmpty
            ? _sortModeLabel
            : _allSongsLoaded || !_hasMore
                ? _sortModeLabel
                : '$_sortModeLabel · 继续下滑加载更多';

    return PopScope(
      canPop: !_isSelecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isSelecting) {
          _exitSelectMode();
        }
      },
      child: Scaffold(
        extendBody: true,
        body: AdaptiveContentPadding(
          child: Stack(
            children: [
              // Windows 平台滚动时 sliver item 回收重建会产生大量语义节点更新，
              // 触发 Flutter Windows 引擎 AXTree 更新 bug（console 提示
              // "Failed to update ui::AXTree"）。仅桌面平台排除语义树，
              // 移动端保留无障碍功能。
              // 上游 flutter/flutter#190357 / #192180 未修复，详见 main.dart。
              ExcludeSemantics(
                excluding: isDesktopPlatform,
                child: CustomScrollView(
                  controller: _scrollController,
                  slivers: [
                    SliverAppBar(
                      pinned: true,
                      stretch: !_isSearching,
                      centerTitle: true,
                      expandedHeight: _isSearching ? 0 : _heroExpandedHeight,
                      surfaceTintColor: Colors.transparent,
                      elevation: 0,
                      scrolledUnderElevation: 1,
                      shadowColor: Colors.black.withValues(alpha: .08),
                      // 修复穿透：收起时用不透明 surface 遮挡滚动内容，展开时被 _HeroHeader 覆盖
                      backgroundColor: Theme.of(context).colorScheme.surface,
                      // 选择模式也保留默认返回箭头（参考主流 App）：
                      // PopScope 会把返回拦截为退出选择，不需要 X。
                      title: _isSearching
                          // 与首页/搜索页同款胶囊：同高 36、同圆角、同底色、
                          // 同搜索图标与同提示样式，顶栏搜索不再是裸 TextField。
                          ? AppSearchField(
                              controller: _searchController,
                              autofocus: true,
                              hintText: _isLoadingAllSongs
                                  ? '正在加载全部歌曲…'
                                  : '搜索歌曲名或歌手名',
                              onChanged: (value) =>
                                  _setState(() => _searchQuery = value),
                              onSubmitted: (_) =>
                                  FocusScope.of(context).unfocus(),
                            )
                          // 参考图4：标题仅在收起后淡入，展开时由 Hero 居中展示，
                          // 顶栏不再与一排按钮抢宽度，窄屏也能完整显示。
                          : AnimatedBuilder(
                              animation: _scrollController,
                              builder: (context, _) {
                                var collapsed = false;
                                if (_scrollController.hasClients) {
                                  final delta =
                                      _heroExpandedHeight - kToolbarHeight;
                                  collapsed = delta <= 0 ||
                                      _scrollController.offset > delta - 48;
                                }
                                return AnimatedOpacity(
                                  opacity: collapsed ? 1 : 0,
                                  duration:
                                      const Duration(milliseconds: 180),
                                  child: Text(
                                    (_info ?? widget.playlist).title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                );
                              },
                            ),
                      // 顶栏瘦身：选择/搜索/分享/导入下沉到 Hero 与粘性条，
                      // 选择模式下顶栏只剩返回+标题（参考图2），全选/完成在粘性条。
                      // 这里最多只剩一个溢出入口，标题不再被挤成几个字。
                      actions: [
                        if (_isSelecting)
                          const SizedBox.shrink()
                        else if (!_isSearching) ...[
                          if (_isMutating)
                            const Padding(
                              padding: EdgeInsets.only(right: 16),
                              child: Center(
                                child: SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                ),
                              ),
                            )
                          // 只读集合（推荐歌曲卡等）不提供歌单操作入口。
                          else if (!widget.readOnly)
                            IconButton(
                              tooltip: '更多',
                              onPressed: _showPlaylistActionSheet,
                              icon: const Icon(Icons.more_vert_rounded),
                            ),
                        ] else
                          IconButton(
                            tooltip: '关闭搜索',
                            onPressed: _toggleSearch,
                            icon: const Icon(Icons.close_rounded),
                          ),
                      ],
                      flexibleSpace: _isSearching
                          ? null
                          : FlexibleSpaceBar(
                              stretchModes: const [StretchMode.zoomBackground],
                              background: _HeroHeader(
                                info: _info ?? widget.playlist,
                                isInLibrary: _isInLibrary,
                                showCollect: !widget.readOnly &&
                                    !_isDailyRecommend,
                                mutating: _isMutating,
                                downloading: _isBatchDownloading,
                                downloadAvailable: widget
                                        .player.downloadController !=
                                    null,
                                onShare: _sharePlaylist,
                                onCollect: _collectPlaylist,
                                onMore: _showPlaylistActionSheet,
                                onDownloadAll: _downloadAll,
                              ),
                            ),
                    ),
                    if (_isInitialLoading)
                      const _PlaylistDetailSkeleton()
                    else if (_errorMessage case final message?)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _DetailError(
                          title: _isAlbum ? '专辑加载失败' : '歌单加载失败',
                          message: message,
                          onRetry: _loadInitial,
                        ),
                      )
                    else ...[
                      // 专辑简介：独立请求，失败或无简介时不占位（不影响曲目）。
                      // 搜索态隐藏，避免占掉结果区首屏。
                      if (!_isSearching &&
                          _isAlbum &&
                          (_albumDetail?.intro?.trim().isNotEmpty ?? false))
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                            child: ExpandableIntro(
                              title: '专辑简介',
                              text: _albumDetail!.intro!.trim(),
                            ),
                          ),
                        ),
                      // 参考图4：圆角列表面板的粘性头，置顶后依然可播/可搜/可排。
                      SliverPersistentHeader(
                        pinned: true,
                        delegate: _StickyHeaderDelegate(
                          height: _stickyHeaderDelegateHeight,
                          scrollController: _scrollController,
                          heroExpandedHeight:
                              _isSearching ? 0.0 : _heroExpandedHeight,
                          builder: (context, _) {
                            if (isDesktopFormFactor) {
                              return Container(
                                color: Theme.of(context).colorScheme.surface,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      height: _PlaylistDetailPageState._stickyHeaderHeight,
                                      child: ListStickyBar(
                                        flatTop: true,
                                        topRadiusOverride: 0.0,
                                        selecting: _isSelecting,
                                        selectedCount: _selectedCount,
                                        allSelected: _isAllSelected,
                                        onToggleSelectAll: _selectPool.isEmpty
                                            ? null
                                            : _toggleSelectAll,
                                        onDone: _exitSelectMode,
                                        title: stickyTitle,
                                        subtitle: stickySubtitle,
                                        canPlay: _playbackQueueNow().isNotEmpty &&
                                            !_isStartingPlayback,
                                        starting: _isStartingPlayback,
                                        onPlay: _playAll,
                                        onSearch: _toggleSearch,
                                        onSort: () => _showSortSheet(context),
                                        selectEnabled:
                                            _songs.isNotEmpty || _hasMore,
                                        onSelect: _enterSelectMode,
                                        showSelect: !widget.readOnly,
                                      ),
                                    ),
                                    if (_showDesktopTableHeader)
                                      SizedBox(
                                        height: 36.0,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          child: _DesktopSongTableHeader(
                                            selecting: _isSelecting,
                                            allSelected: _isAllSelected,
                                            onToggleSelectAll:
                                                _selectPool.isEmpty
                                                    ? null
                                                    : _toggleSelectAll,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            }
                            return ListStickyBar(
                              flatTop: true,
                              topRadiusOverride: 0.0,
                              selecting: _isSelecting,
                              selectedCount: _selectedCount,
                              allSelected: _isAllSelected,
                              onToggleSelectAll: _selectPool.isEmpty
                                  ? null
                                  : _toggleSelectAll,
                              onDone: _exitSelectMode,
                              title: stickyTitle,
                              subtitle: stickySubtitle,
                              canPlay: _playbackQueueNow().isNotEmpty &&
                                  !_isStartingPlayback,
                              starting: _isStartingPlayback,
                              onPlay: _playAll,
                              onSearch: _toggleSearch,
                              onSort: () => _showSortSheet(context),
                              selectEnabled: _songs.isNotEmpty || _hasMore,
                              onSelect: _enterSelectMode,
                              showSelect: !widget.readOnly,
                            );
                          },
                        ),
                      ),
                      // 只有空列表时才用全屏 loading 占位；已有歌曲时保留列表、
                      // 仅在列表上方叠加一条小提示，避免 CustomScrollView 内容
                      // 高度塌陷导致滚动位置被钳制回顶部。
                      if (_isLoadingAllSongs && _visibleSongs.isEmpty)
                        const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Column(
                                children: [
                                  CircularProgressIndicator(strokeWidth: 2.4),
                                  SizedBox(height: 12),
                                  Text('正在加载全部歌曲…'),
                                ],
                              ),
                            ),
                          ),
                        )
                      else if (_searchQuery.isNotEmpty &&
                          _visibleSongs.isEmpty &&
                          !_isLoadingAllSongs)
                        const SliverToBoxAdapter(child: _SearchEmpty())
                      else ...[
                        // 元信息 count（如 530）含下架/无版权曲，列表只展示
                        // 可播放曲目（如 514）。把「被隐藏的条数」显式告知，
                        // 避免用户把两处计数差误判为「歌曲没加载全」(issue #6)。
                        // 设置开启时这些曲目会置灰出现，文案改为「已置灰显示」。
                        if (_allSongsLoaded &&
                            _unavailableSongCount > 0 &&
                            _searchQuery.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(18, 4, 18, 2),
                              child: Text(
                                widget.player.showUnavailableSongs
                                    ? '$_unavailableSongCount 首歌曲已下架或暂无版权，已置灰显示'
                                    : '$_unavailableSongCount 首歌曲已下架或暂无版权，未在列表中显示',                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                      fontWeight: FontWeight.w500,
                                    ),
                              ),
                            ),
                          ),
                        if (_isLoadingAllSongs)
                          const SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
                              child: Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox.square(
                                      dimension: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                    SizedBox(width: 8),
                                    Text('正在加载全部歌曲…'),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (isDesktopFormFactor)
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              4,
                              16,
                              _isSelecting ? 110 : 16,
                            ),
                            sliver: SliverFixedExtentList(
                              itemExtent: _DesktopSongTableRow.rowHeight,
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final song = _visibleSongs[index];
                                  final unavailable = song.hash.isEmpty;
                                  return _DesktopSongTableRow(
                                    key: _locateTargetIndex == index
                                        ? _locateRowKey
                                        : null,
                                    song: song,
                                    index: index + 1,
                                    player: widget.player,
                                    auth: widget.auth,
                                    unavailable: unavailable,
                                    canDelete: _canEdit &&
                                        !_localOverlayPaths.contains(song.id),
                                    selecting: _isSelecting,
                                    selected:
                                        !unavailable && _isSongSelected(song),
                                    isFocused: !unavailable &&
                                        _focusedSongKey == _songKey(song),
                                    onTap: () {
                                      if (unavailable) {
                                        _showUnavailableSongTip();
                                        return;
                                      }
                                      if (_isSelecting) {
                                        _toggleSongSelection(song);
                                        return;
                                      }
                                      _setState(
                                        () => _focusedSongKey = _songKey(song),
                                      );
                                    },
                                    onDoubleTap: () async {
                                      if (unavailable) {
                                        await _playUnavailableVersion(song);
                                        return;
                                      }
                                      if (_isSelecting) return;
                                      final queue = _playbackQueueNow();
                                      if (queue.isEmpty) return;
                                      await _playFromVisibleQueue(song, queue);
                                    },
                                    onPlay: () async {
                                      if (unavailable) {
                                        await _playUnavailableVersion(song);
                                        return;
                                      }
                                      final queue = _playbackQueueNow();
                                      if (queue.isEmpty) return;
                                      await _playFromVisibleQueue(song, queue);
                                    },
                                    onAddToPlaylist: () => unavailable
                                        ? _showUnavailableSongTip()
                                        : _addSongToPlaylist(song),
                                    onDelete: () => _removeSong(song),
                                    onViewArtist: () => unavailable
                                        ? _showUnavailableSongTip()
                                        : _openArtist(song),
                                    onMore: () => unavailable
                                        ? _showUnavailableSongTip()
                                        : _showSongMenu(song),
                                    onSecondaryMore: (position) => unavailable
                                        ? _showUnavailableSongTip()
                                        : _showSongMenu(song, anchor: position),
                                  );
                                },
                                childCount: _visibleSongs.length,
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              4,
                              16,
                              _isSelecting ? 110 : 16,
                            ),
                            sliver: SliverList.separated(
                              itemCount: _visibleSongs.length,
                              // 扁平行只靠呼吸间距分隔，不再用卡片式大间隙。
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 2),
                              itemBuilder: (context, index) {
                                final song = _visibleSongs[index];
                                final unavailable = song.hash.isEmpty;
                                return _SongRow(
                                  key: _locateTargetIndex == index
                                      ? _locateRowKey
                                      : null,
                                  song: song,
                                  unavailable: unavailable,
                                  player: widget.player,
                                  canDelete: _canEdit &&
                                      !_localOverlayPaths.contains(song.id),
                                  selecting: _isSelecting,
                                  selected:
                                      !unavailable && _isSongSelected(song),
                                  onTap: () async {
                                    if (unavailable) {
                                      await _playUnavailableVersion(song);
                                      return;
                                    }
                                    if (_isSelecting) {
                                      _toggleSongSelection(song);
                                      return;
                                    }
                                    // 点到当前歌：打开播放页，绝不重头播放。
                                    if (openPlayerIfSameSong(
                                      context,
                                      player: widget.player,
                                      auth: widget.auth,
                                      song: song,
                                    )) {
                                      return;
                                    }
                                    final queue = _playbackQueueNow();
                                    if (queue.isEmpty) return;
                                    await _playFromVisibleQueue(song, queue);
                                  },
                                  onAddToPlaylist: () => unavailable
                                      ? _showUnavailableSongTip()
                                      : _addSongToPlaylist(song),
                                  onDelete: () => _removeSong(song),
                                  onViewArtist: () => unavailable
                                      ? _showUnavailableSongTip()
                                      : _openArtist(song),
                                  onLongPress:
                                      _localOverlayPaths.contains(song.id)
                                      ? () => _removeLocalOverlaySong(song)
                                      : null,
                                );
                              },
                            ),
                          ),
                        if (_searchQuery.isEmpty)
                          SliverToBoxAdapter(
                            child: _LoadMoreFooter(
                              hasMore: _hasMore,
                              isLoading: _isLoadingMore,
                              errorMessage: _loadMoreError,
                              onRetry: _loadMore,
                            ),
                          ),
                        if (_searchQuery.isEmpty &&
                            _similarPlaylists.isNotEmpty)
                          SliverToBoxAdapter(
                            child: _SimilarPlaylistsSection(
                              playlists: _similarPlaylists,
                              onTap: _openSimilarPlaylist,
                            ),
                          ),
                      ],
                    ],
                  ],
                ),
              ),
              if (_isSelecting)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: bottomInset > 0 ? bottomInset + 10 : 16,
                  child: _SelectionBottomBar(
                    canDelete: _canEdit,
                    downloading: _isBatchDownloading,
                    onPlayNext: _selectedCount > 0 ? _batchPlayNext : null,
                    onAddToPlaylist: _selectedCount > 0
                        ? _batchAddToPlaylist
                        : null,
                    onDownload: _selectedCount > 0 && !_isBatchDownloading
                        ? _batchDownload
                        : null,
                    onDelete: _canEdit && _selectedCount > 0
                        ? _batchDelete
                        : null,
                  ),
                )
              else
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottomInset + 10,
                  child: MiniPlayerSlot(player: widget.player, auth: widget.auth),
                ),
              // 右下角手动定位按钮：进入页面不再自动滚动，由用户点击定位。
              // 多选模式下隐藏（给多选底栏让位）；显隐用 AnimatedBuilder 只
              // 重建按钮子树，响应切歌，不 setState 整页。
              // bottom 在 MiniPlayer 顶边之上再留 8px 间隙，避免按钮阴影
              // 贴住迷你播放条；桌面形态没有迷你播放条（内容区底部已有
              // DesktopPlayerBar），贴底留常规边距即可。
              if (!_isSelecting)
                Positioned(
                  right: isDesktopFormFactor ? 24.0 : 16.0,
                  bottom: isDesktopFormFactor
                      ? bottomInset + 16
                      : bottomInset + _PlaylistDetailPageState._miniPlayerExtent + 10 + 8,
                  child: AnimatedBuilder(
                    animation: widget.player,
                    builder: (context, _) {
                      if (!_canShowLocateButton) {
                        return const SizedBox.shrink();
                      }
                      return LocateCurrentSongButton(
                        onPressed: _locateCurrentSong,
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 相似歌单横向区块。
class _SimilarPlaylistsSection extends StatelessWidget {
  const _SimilarPlaylistsSection({
    required this.playlists,
    required this.onTap,
  });

  final List<PlaylistSummary> playlists;
  final ValueChanged<PlaylistSummary> onTap;

  @override
  Widget build(BuildContext context) {
    return AppHorizontalRail<PlaylistSummary>(
      title: '相似歌单',
      items: playlists,
      height: 170,
      itemWidth: 120,
      topPadding: 20,
      itemBuilder: (context, playlist) => _SimilarPlaylistCard(
        playlist: playlist,
        onTap: () => onTap(playlist),
      ),
    );
  }
}

class _SimilarPlaylistCard extends StatelessWidget {
  const _SimilarPlaylistCard({required this.playlist, required this.onTap});

  final PlaylistSummary playlist;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isDesktop = isDesktopFormFactor;
    final cardRadius = isDesktop ? 8.0 : 14.0;
    final hoverRadius = isDesktop ? 10.0 : cardRadius;
    const desktopInset = 6.0;
    final imageSize = isDesktop ? (120.0 - desktopInset * 2) : 120.0;

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(cardRadius),
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: .08)
                  : Colors.black.withValues(alpha: isDesktop ? .06 : .08),
              width: 1,
            ),
            boxShadow: isDesktop
                ? null
                : [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? .14 : .06),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(cardRadius),
            child: Artwork(url: playlist.coverUrl, size: imageSize, borderRadius: cardRadius),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          playlist.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        Text(
          playlist.creatorName ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );

    final padded = isDesktop
        ? Padding(
            padding: const EdgeInsets.all(desktopInset),
            child: column,
          )
        : column;

    final inkCard = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(hoverRadius),
      child: SizedBox(
        width: 120,
        child: padded,
      ),
    );

    if (isDesktop) {
      return Align(
        alignment: Alignment.topCenter,
        child: inkCard,
      );
    }
    return inkCard;
  }
}

class _SelectionBottomBar extends StatelessWidget {
  const _SelectionBottomBar({
    required this.canDelete,
    required this.downloading,
    required this.onPlayNext,
    required this.onAddToPlaylist,
    required this.onDownload,
    required this.onDelete,
  });

  final bool canDelete;
  final bool downloading;
  final VoidCallback? onPlayNext;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onDownload;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: .12)
              : colorScheme.outlineVariant.withValues(alpha: .5),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? .28 : .12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: isDark ? const Color(0xFF1E2433) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.queue_music_rounded,
                  label: '下一首',
                  onTap: onPlayNext,
                ),
              ),
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.playlist_add_rounded,
                  label: '加歌单',
                  onTap: onAddToPlaylist,
                ),
              ),
              Expanded(
                child: _SelectionActionButton(
                  icon: Icons.download_rounded,
                  label: downloading ? '加入中…' : '下载',
                  busy: downloading,
                  onTap: onDownload,
                ),
              ),
              if (canDelete)
                Expanded(
                  child: _SelectionActionButton(
                    icon: Icons.delete_outline_rounded,
                    label: '删除',
                    danger: true,
                    onTap: onDelete,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectionActionButton extends StatelessWidget {
  const _SelectionActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isEnabled = onTap != null && !busy;

    final color = !isEnabled
        ? colorScheme.onSurface.withValues(alpha: isDark ? .28 : .32)
        : danger
            ? colorScheme.error
            : colorScheme.onSurface;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        mouseCursor: isEnabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        borderRadius: BorderRadius.circular(14),
        splashColor: (danger ? colorScheme.error : colorScheme.primary)
            .withValues(alpha: .12),
        highlightColor: (danger ? colorScheme.error : colorScheme.primary)
            .withValues(alpha: .06),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: color,
                  ),
                )
              else
                Icon(icon, color: color, size: 22),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                      color: color,
                      fontWeight: isEnabled ? FontWeight.w700 : FontWeight.w500,
                      fontSize: 12,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 歌单操作选项数据。
class _ActionOption {
  const _ActionOption({
    required this.icon,
    required this.title,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final bool danger;
}

/// 歌单操作选项条目。
class _ActionOptionTile extends StatelessWidget {
  const _ActionOptionTile({required this.option});

  final _ActionOption option;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final color = option.danger ? colorScheme.error : colorScheme.onSurface;
    return InkWell(
      onTap: () {
        Navigator.of(context).pop();
        option.onTap();
      },
      mouseCursor: SystemMouseCursors.click,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(option.icon, size: 22, color: color),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                option.title,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 参考图2的居中大封面头：封面 + 居中标题/副标题/meta + 圆形操作行。
/// 原来的左右白卡在窄屏下挤压标题，这里标题独占整行居中，最多两行。
class _HeroHeader extends StatelessWidget {
  const _HeroHeader({
    required this.info,
    required this.isInLibrary,
    required this.showCollect,
    required this.mutating,
    required this.downloading,
    required this.downloadAvailable,
    required this.onShare,
    required this.onCollect,
    required this.onMore,
    required this.onDownloadAll,
  });

  final PlaylistSummary info;
  final bool isInLibrary;
  final bool showCollect;
  final bool mutating;
  final bool downloading;
  final bool downloadAvailable;
  final VoidCallback onShare;
  final VoidCallback onCollect;
  final VoidCallback onMore;
  final VoidCallback onDownloadAll;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // 桌面端紧凑横排头（仿 QQ 音乐 PC）：封面 120 左置，
    // 标题/副标题/meta/操作右置，高度收敛在 236 内。
    // 移动端居中大封面 412 在 PC 上过于空旷（分享/下载占满首屏）。
    if (isDesktopFormFactor) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: isDark
                ? const [Color(0xFF1B2E49), Color(0xFF0D121E), Color(0xFF06070A)]
                : const [Color(0xFFD3E8FF), Color(0xFFEDF4FF), Color(0xFFFFFFFF)],
            stops: isDark ? const [0, 0.55, 1] : const [0, 0.62, 1],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, kToolbarHeight + 8, 24, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color:
                            Colors.black.withValues(alpha: isDark ? .35 : .18),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Artwork(
                    url: info.coverUrl,
                    size: 120,
                    borderRadius: 18,
                  ),
                ),
                const SizedBox(width: 22),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        info.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                              height: 1.2,
                              letterSpacing: -0.3,
                            ),
                      ),
                      if (info.subtitle?.trim().isNotEmpty == true)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            info.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12.5,
                                ),
                          ),
                        ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withValues(
                            alpha: isDark ? .20 : .10,
                          ),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _detailMeta(info),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                                fontSize: 11.5,
                              ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _HeroPillAction(
                            icon: Icons.share_rounded,
                            label: '分享',
                            onTap: onShare,
                          ),
                          if (showCollect) ...[
                            const SizedBox(width: 10),
                            _HeroPillAction(
                              icon: isInLibrary
                                  ? Icons.bookmark_added_rounded
                                  : Icons.bookmark_add_outlined,
                              label: mutating
                                  ? '请稍候'
                                  : (isInLibrary ? '已收藏' : '收藏'),
                              onTap: isInLibrary ? onMore : onCollect,
                            ),
                          ],
                          const SizedBox(width: 10),
                          _HeroPillAction(
                            icon: downloading
                                ? Icons.downloading_rounded
                                : Icons.download_rounded,
                            label: downloading ? '下载中' : '下载',
                            onTap: downloadAvailable && !downloading
                                ? onDownloadAll
                                : null,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const [Color(0xFF1B2E49), Color(0xFF0D121E), Color(0xFF06070A)]
              : const [Color(0xFFD3E8FF), Color(0xFFEDF4FF), Color(0xFFFFFFFF)],
          stops: isDark ? const [0, 0.55, 1] : const [0, 0.62, 1],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          // 顶部避开 pinned AppBar 的 toolbar（状态栏已由 SafeArea 处理）；
          // 内容总高需收敛在 expandedHeight 内，避免小屏溢出裁剪操作行。
          padding: const EdgeInsets.fromLTRB(24, kToolbarHeight + 2, 24, 14),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? .35 : .18),
                      blurRadius: 22,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Artwork(
                  url: info.coverUrl,
                  size: 132,
                  borderRadius: 26,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                info.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      height: 1.2,
                      letterSpacing: -0.3,
                    ),
              ),
              const SizedBox(height: 4),
              if (info.subtitle?.trim().isNotEmpty == true)
                Text(
                  info.subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                ),
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: colorScheme.primary.withValues(
                    alpha: isDark ? .20 : .10,
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _detailMeta(info),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 11.5,
                      ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _HeroCircleAction(
                    icon: Icons.share_rounded,
                    label: '分享',
                    onTap: onShare,
                  ),
                  if (showCollect) ...[
                    const SizedBox(width: 24),
                    _HeroCircleAction(
                      icon: isInLibrary
                          ? Icons.bookmark_added_rounded
                          : Icons.bookmark_add_outlined,
                      label: mutating
                          ? '请稍候'
                          : (isInLibrary ? '已收藏' : '收藏'),
                      onTap: isInLibrary ? onMore : onCollect,
                    ),
                  ],
                  const SizedBox(width: 24),
                  _HeroCircleAction(
                    icon: downloading
                        ? Icons.downloading_rounded
                        : Icons.download_rounded,
                    label: downloading ? '下载中' : '下载',
                    onTap: downloadAvailable && !downloading
                        ? onDownloadAll
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Hero 区圆形幽灵按钮：图标圆底 + 下方文字，与参考图的分享/下载一致，
/// 不再用顶栏小图标挤占标题空间。
class _HeroCircleAction extends StatelessWidget {
  const _HeroCircleAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final enabled = onTap != null;
    final fg = enabled
        ? colorScheme.onSurface
        : colorScheme.onSurface.withValues(alpha: .38);

    return Opacity(
      opacity: enabled ? 1 : .55,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: isDark
                ? Colors.white.withValues(alpha: .10)
                : Colors.white.withValues(alpha: .78),
            shape: const CircleBorder(),
            elevation: 0,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              mouseCursor: enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              child: Padding(
                padding: const EdgeInsets.all(11),
                child: Icon(icon, size: 22, color: fg),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: enabled
                      ? colorScheme.onSurfaceVariant
                      : colorScheme.onSurfaceVariant.withValues(alpha: .5),
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
          ),
        ],
      ),
    );
  }
}

/// Hero 区胶囊操作按钮（桌面紧凑头专用）：图标 + 文字横排一颗胶囊，
/// 比圆形双行按钮更省纵向空间。
class _HeroPillAction extends StatelessWidget {
  const _HeroPillAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final enabled = onTap != null;
    final fg = enabled
        ? colorScheme.onSurface
        : colorScheme.onSurface.withValues(alpha: .38);

    return Opacity(
      opacity: enabled ? 1 : .55,
      child: Material(
        color: isDark
            ? Colors.white.withValues(alpha: .10)
            : Colors.white.withValues(alpha: .78),
        borderRadius: BorderRadius.circular(20),
        elevation: 0,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          mouseCursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: fg),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaylistDetailSkeleton extends StatelessWidget {
  const _PlaylistDetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 118),
      sliver: SliverList.list(
        children: [
          Row(
            children: [
              const _SkeletonBox(width: 108, height: 18, radius: 7),
              const Spacer(),
              _SkeletonBox(width: 104, height: 40, radius: 20),
            ],
          ),
          const SizedBox(height: 20),
          for (var index = 0; index < 10; index++) ...[
            const _PlaylistSkeletonSongRow(),
            const SizedBox(height: 18),
          ],
        ],
      ),
    );
  }
}

class _PlaylistSkeletonSongRow extends StatelessWidget {
  const _PlaylistSkeletonSongRow();

  @override
  Widget build(BuildContext context) {
    return const Row(
      children: [
        _SkeletonBox(width: 50, height: 50, radius: 9),
        SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SkeletonBox(width: double.infinity, height: 16, radius: 6),
              SizedBox(height: 8),
              _SkeletonBox(width: 142, height: 14, radius: 6),
            ],
          ),
        ),
        SizedBox(width: 12),
        _SkeletonBox(width: 38, height: 14, radius: 6),
        SizedBox(width: 18),
        _SkeletonBox(width: 24, height: 24, radius: 12),
      ],
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({
    required this.width,
    required this.height,
    required this.radius,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: SizedBox(width: width, height: height),
    );
  }
}

/// 粘性头的 sliver 代理：固定高度，置顶后依然可播/可搜/可排（参考图4）。
@visibleForTesting
class StickyHeaderDelegate extends SliverPersistentHeaderDelegate {
  StickyHeaderDelegate({
    required this.height,
    this.child,
    this.builder,
    this.scrollController,
    this.heroExpandedHeight,
  }) : assert(
          child != null || builder != null,
          'Either child or builder must be provided',
        );

  final double height;
  final Widget? child;
  final Widget Function(BuildContext context, double topRadius)? builder;
  final ScrollController? scrollController;
  final double? heroExpandedHeight;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  double _computeTopRadius() {
    // 圆角已取消（移动端默认展开态的顶部左右圆弧不好看）：粘性条恒为直角无阴影，
    // 与桌面端扁平表头一致，不再随滚动插值。
    return 0.0;
  }

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    if (builder != null) {
      if (scrollController != null) {
        return AnimatedBuilder(
          animation: scrollController!,
          builder: (context, _) {
            final radius = _computeTopRadius();
            return SizedBox.expand(child: builder!(context, radius));
          },
        );
      }
      final radius = _computeTopRadius();
      return SizedBox.expand(child: builder!(context, radius));
    }
    return SizedBox.expand(child: child!);
  }

  @override
  bool shouldRebuild(covariant StickyHeaderDelegate oldDelegate) {
    return oldDelegate.height != height ||
        oldDelegate.child != child ||
        oldDelegate.builder != builder ||
        oldDelegate.scrollController != scrollController ||
        oldDelegate.heroExpandedHeight != heroExpandedHeight;
  }
}

typedef _StickyHeaderDelegate = StickyHeaderDelegate;

/// 参考图4的粘性歌曲条：左侧蓝色播放 pill，
/// 中间两行计数（标题+副标题各自省略，窄屏不再挤没「已加载」），
/// 右侧搜索/排序/多选三个幽灵图标。多选模式下切换为已选计数+全选。
///
/// 圆角契约：粘性条恒为顶部直角、无上浮阴影（移动端默认展开态的左右圆弧
/// 已取消，与桌面端 QQ 音乐 PC 式扁平表头一致，置顶时与 AppBar 无缝）。
/// [flatTop]/[topRadiusOverride] 参数保留兼容（widget 仍支持圆角），
/// 页面层统一传入直角。
@visibleForTesting
class ListStickyBar extends StatelessWidget {
  const ListStickyBar({
    super.key,
    required this.selecting,
    required this.selectedCount,
    required this.allSelected,
    required this.onToggleSelectAll,
    required this.onDone,
    required this.title,
    required this.subtitle,
    required this.canPlay,
    required this.onPlay,
    required this.onSearch,
    required this.onSort,
    required this.selectEnabled,
    required this.onSelect,
    this.starting = false,
    this.flatTop = false,
    this.topRadiusOverride,
    this.showSelect = true,
  });

  final bool selecting;
  final int selectedCount;
  final bool allSelected;
  final VoidCallback? onToggleSelectAll;
  final VoidCallback onDone;
  final String title;
  final String subtitle;
  final bool canPlay;

  /// 起播中（弱网下 playSong 可能挂起 40~80s）。为真时播放键换成白色
  /// 转圈、置为非激活底色且不可点，让用户明确知道「点了、正在起播」。
  final bool starting;

  final VoidCallback onPlay;
  final VoidCallback onSearch;
  final VoidCallback onSort;
  final bool selectEnabled;
  final VoidCallback onSelect;
  final bool flatTop;
  final double? topRadiusOverride;

  /// 是否展示「多选」（编辑）入口；只读集合（推荐卡）隐藏。
  final bool showSelect;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final effectiveRadius =
        (topRadiusOverride ?? (flatTop ? 0.0 : AppRadius.lg))
            .clamp(0.0, AppRadius.lg);

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: effectiveRadius <= 0
            ? BorderRadius.zero
            : BorderRadius.vertical(
                top: Radius.circular(effectiveRadius),
              ),
        boxShadow: effectiveRadius <= 0
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? .25 : .07),
                  blurRadius: 12,
                  offset: const Offset(0, -4),
                ),
              ],
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      // 选择模式（参考图2）：复选框+全选+已选计数+右侧蓝色完成，
      // 顶栏不再重复放全选，返回箭头即退出选择。
      child: selecting
          ? Row(
              children: [
                MusicCircleCheckbox(
                  value: allSelected,
                  onChanged: onToggleSelectAll == null
                      ? null
                      : (_) => onToggleSelectAll!(),
                ),
                const SizedBox(width: 8),
                Text(
                  '全选',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '已选 $selectedCount 首',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
                Material(
                  color: colorScheme.primary.withValues(
                    alpha: isDark ? .22 : .12,
                  ),
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onDone,
                    mouseCursor: SystemMouseCursors.click,
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      alignment: Alignment.center,
                      child: Text(
                        '完成',
                        style: TextStyle(
                          color: colorScheme.primary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          : Row(
              children: [
                Material(
                  // 起播中沿用非激活底色（不再用主色实心），与禁用态一致；
                  // canPlay 由页面保证在起播中为 false，这里再兜一层。
                  color: canPlay && !starting
                      ? colorScheme.primary
                      : colorScheme.primary.withValues(alpha: .38),
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: canPlay && !starting ? onPlay : null,
                    mouseCursor: canPlay && !starting
                        ? SystemMouseCursors.click
                        : SystemMouseCursors.basic,
                    customBorder: const CircleBorder(),
                    child: SizedBox.square(
                      dimension: 40,
                      child: Center(
                        // 起播中把播放图标换成 24px 转圈：外层仍是 40px 圆形
                        // 容器且尺寸不变，图标↔转圈切换不会引起布局跳动。
                        child: starting
                            ? const SizedBox.square(
                                dimension: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.4,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.play_arrow_rounded,
                                size: 24,
                                color: Colors.white,
                              ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            Theme.of(context).textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                  height: 1.15,
                                ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                              fontSize: 11.5,
                              height: 1.15,
                            ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _StickyHeaderIconButton(
                  icon: Icons.search_rounded,
                  tooltip: '搜索',
                  onTap: onSearch,
                ),
                const SizedBox(width: 8),
                _StickyHeaderIconButton(
                  icon: Icons.sort_rounded,
                  tooltip: '排序',
                  onTap: onSort,
                ),
                if (showSelect) ...[
                  const SizedBox(width: 8),
                  _StickyHeaderIconButton(
                    icon: Icons.checklist_rounded,
                    tooltip: '多选',
                    onTap: selectEnabled ? onSelect : null,
                  ),
                ],
              ],
            ),
    );
  }
}

class _StickyHeaderIconButton extends StatelessWidget {
  const _StickyHeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark
        ? Colors.white.withValues(alpha: .08)
        : Colors.black.withValues(alpha: .04);
    final iconColor = onTap == null
        ? colorScheme.onSurface.withValues(alpha: .38)
        : colorScheme.onSurface;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: bgColor,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          mouseCursor: onTap != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          customBorder: const CircleBorder(),
          child: SizedBox.square(
            dimension: 36,
            child: Center(
              child: Icon(
                icon,
                size: 20,
                color: iconColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchEmpty extends StatelessWidget {
  const _SearchEmpty();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 40, 18, 160),
      child: Column(
        children: [
          Icon(
            Icons.search_off_rounded,
            size: 48,
            color: colorScheme.onSurfaceVariant.withValues(alpha: .5),
          ),
          const SizedBox(height: 12),
          Text(
            '没有找到匹配的歌曲',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _LoadMoreFooter extends StatelessWidget {
  const _LoadMoreFooter({
    required this.hasMore,
    required this.isLoading,
    required this.errorMessage,
    required this.onRetry,
  });

  final bool hasMore;
  final bool isLoading;
  final String? errorMessage;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    if (errorMessage != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 118),
        child: Center(
          child: TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }

    if (isLoading) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(18, 14, 18, 118),
        child: Center(
          child: SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 118),
      child: Center(
        child: Text(
          hasMore ? '继续下滑加载更多' : '已加载全部',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// 移动端歌单行：视觉委托给公共 [AppSongRow]，这里只组装
/// 多选复选框与更多菜单（下一首/加歌单/看歌手/删除/下载）。
class _SongRow extends StatelessWidget {
  const _SongRow({
    super.key,
    required this.song,
    required this.player,
    required this.unavailable,
    required this.canDelete,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onAddToPlaylist,
    required this.onDelete,
    required this.onViewArtist,
    this.onLongPress,
  });

  final Song song;
  final PlayerController player;

  /// 无 hash（下架/无版权）：置灰、不可播放，只响应提示点击。
  final bool unavailable;
  final bool canDelete;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onDelete;
  final VoidCallback onViewArtist;

  /// 本地附加歌曲长按移出歌单；普通歌曲为 null。
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return AppSongRow(
      song: song,
      player: player,
      unavailable: unavailable,
      subtitle: song.source == SongSource.local
          ? '本地 · ${song.artist}'
          : null,
      onTap: onTap,
      onLongPress: onLongPress,
      excludeSemantics: isDesktopPlatform,
      highlighted: selecting && selected,
      leading: selecting
          ? MusicCircleCheckbox(
              value: selected,
              onChanged: unavailable ? null : (_) => onTap(),
            )
          : null,
      trailing: selecting || (unavailable && !canDelete)
          ? const []
          : [AppSongRowMenuButton(onPressed: () => _showMenu(context))],
    );
  }

  void _showMenu(BuildContext context) {
    showSongActionSheet(
      context: context,
      song: song,
      actions: [
        if (!unavailable)
          SongSheetAction(
            icon: Icons.queue_music_rounded,
            title: '下一首播放',
          onTap: () => addSongToQueueWithFeedback(
            context: context,
            player: player,
            song: song,
          ),
        ),
        if (!unavailable)
          SongSheetAction(
            icon: Icons.playlist_add_rounded,
            title: '添加到歌单',
            onTap: onAddToPlaylist,
          ),
        if (!unavailable)
          SongSheetAction(
            icon: Icons.person_rounded,
            title: '查看歌手',
            onTap: onViewArtist,
          ),
        if (canDelete)
          SongSheetAction(
            icon: Icons.delete_outline_rounded,
            title: '从歌单删除',
            danger: true,
            onTap: onDelete,
          ),
        if (!unavailable && player.downloadController != null)
          SongSheetAction(
            icon: player.downloadController!.isDownloaded(song)
                ? Icons.download_done_rounded
                : Icons.download_rounded,
            title: player.downloadController!.isDownloaded(song)
                ? '已下载'
                : '下载',
            onTap: () => player.downloadController!
                .download(song, player.audioQuality),
          ),
      ],
    );
  }
}

typedef _DesktopSongTableHeader = DesktopSongTableHeader;
typedef _DesktopSongTableRow = DesktopSongTableRow;

class _DetailError extends StatelessWidget {
  const _DetailError({
    required this.title,
    required this.message,
    required this.onRetry,
  });

  final String title;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline_rounded, size: 42),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

enum _SongSortMode { defaultOrder, byTitle, byArtist, byAlbum }

class _SortOptionTile extends StatelessWidget {
  const _SortOptionTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: selected ? colorScheme.primary : null,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
            if (selected)
              Icon(Icons.check_rounded, size: 20, color: colorScheme.primary),
          ],
        ),
      ),
    );
  }
}

String _detailMeta(PlaylistSummary info) {
  if (info.isCollectedAlbum) {
    if (info.songCount != null) {
      return '${info.songCount} 首歌';
    }
    return '新专辑';
  }
  final parts = <String>[];
  if (info.songCount != null) {
    parts.add('${info.songCount} 首歌');
  }
  if (info.playCount != null) {
    parts.add(_playCount(info.playCount));
  }
  return parts.isEmpty ? '来自 ${AppConfig.appName}' : parts.join(' · ');
}

String _playCount(int? value) {
  if (value == null) {
    return '精选歌单';
  }
  if (value >= 10000) {
    return '${(value / 10000).toStringAsFixed(1)} 万次播放';
  }
  return '$value 次播放';
}
