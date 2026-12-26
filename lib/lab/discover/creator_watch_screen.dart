import 'package:flutter/material.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

import 'creator_watch.dart';

/// No work starts until this local feature or its observation hook is used.
class CreatorWatchScreen extends StatefulWidget {
  final String? suggestedName;
  final List<CreatorTitleCandidate> titleCandidates;
  final CreatorWatchController? controller;
  final Future<void> Function(CreatorWatchHit)? onOpenHit;
  final Future<void> Function(String)? onLookup;

  const CreatorWatchScreen({
    super.key,
    this.suggestedName,
    this.titleCandidates = const [],
    this.controller,
    this.onOpenHit,
    this.onLookup,
  });

  @override
  State<CreatorWatchScreen> createState() => _CreatorWatchScreenState();
}

class _CreatorWatchScreenState extends State<CreatorWatchScreen> {
  late final _controller = widget.controller ?? creatorWatchController;
  bool _ready = false;
  bool _busy = false;
  bool _loadFailed = false;
  int _view = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _loadFailed = false;
    });
    try {
      await _controller.load(forceRetry: true);
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(Future<void> Function() action) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        final message = error is FormatException
            ? error.message
            : '本地保存失败，记录未更改，请重试。';
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit({
    WatchedArtist? artist,
    String initial = '',
    List<CreatorTitleCandidate> candidates = const [],
  }) async {
    final confirmed = await showDialog<WatchedArtist>(
      context: context,
      builder: (_) => _ArtistEditor(
        artist: artist,
        initial: initial,
        candidates: candidates,
      ),
    );
    if (confirmed != null && mounted) {
      await _change(() => _controller.saveArtist(confirmed));
    }
  }

  Future<void> _remove(WatchedArtist artist) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除画师关注？'),
        content: Text('同时删除“${artist.name}”的本地候选记录。不会更改网站数据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      await _change(() => _controller.deleteArtist(artist.name));
    }
  }

  Future<void> _search(WatchedArtist artist) async {
    var keyword = artist.name;
    if (artist.aliases.isNotEmpty) {
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('选择名称，在网站主动搜索'),
          children: artist.terms
              .map(
                (term) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, term),
                  child: Text(term),
                ),
              )
              .toList(),
        ),
      );
      if (selected == null || !mounted) return;
      keyword = selected;
    }
    if (widget.onLookup != null) {
      await widget.onLookup!(keyword);
    } else {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => SearchScreen(keyword: keyword)),
      );
    }
  }

  Future<void> _openHit(CreatorWatchHit hit) async {
    // Only an explicit candidate entry marks seen. Persistence failure must not
    // block reading; the unchanged local new-state and error remain truthful.
    if (!hit.seen) await _change(() => _controller.enterHit(hit.id));
    if (!mounted) return;
    if (widget.onOpenHit != null) {
      await widget.onOpenHit!(hit);
    } else {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => ComicInfoScreen(
            ComicSimple(
              id: hit.id,
              cover: '',
              title: hit.title,
              favouriteId: 0,
            ),
          ),
        ),
      );
    }
  }

  void _showInfoSheet(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '画师关注说明',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '只关注你核对过的画师名称和别名，不是系列、社团、翻译或上传者。标题匹配仅作参考，不代表作品归属。',
                key: const Key('CREATOR_WATCH_INFO_SCOPE'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '仅匹配你已浏览加载的列表，不会在后台抓取；点击搜索会打开现有网站搜索。本地最多保存 40 位画师、240 条候选，超出候选容量时会淘汰最早记录。',
                key: const Key('CREATOR_WATCH_INFO_LIMITS'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _manage(CreatorWatchState state) => ListView.builder(
    itemCount: state.authors.length + 1,
    itemBuilder: (context, index) {
      if (index == 0) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.titleCandidates.isNotEmpty)
                TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                  onPressed: _busy
                      ? null
                      : () => _edit(
                          initial:
                              widget.suggestedName ??
                              widget.titleCandidates.first.value,
                          candidates: widget.titleCandidates,
                        ),
                  child: Text(
                    widget.titleCandidates.length > 1
                        ? '核对标题候选（需要核对，共 ${widget.titleCandidates.length} 项）'
                        : '核对标题候选（需要核对）：${widget.titleCandidates.first.value}',
                  ),
                )
              else if (widget.suggestedName != null)
                TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                  onPressed: _busy
                      ? null
                      : () => _edit(initial: widget.suggestedName!),
                  child: Text('核对标题中的画师候选：${widget.suggestedName}'),
                ),
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _busy ? null : () => _edit(),
                icon: const Icon(Icons.person_add_alt_1),
                label: const Text('添加画师'),
              ),
            ],
          ),
        );
      }
      final artist = state.authors[index - 1];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            title: Text(artist.name),
            subtitle: Text(
              artist.aliases.isEmpty
                  ? '未设置别名'
                  : '已核对别名：${artist.aliases.join('、')}',
            ),
            onTap: _busy ? null : () => _edit(artist: artist),
            trailing: IconButton(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              tooltip: '按 ${artist.name} 主动搜索作品',
              onPressed: _busy ? null : () => _search(artist),
              icon: const Icon(Icons.search),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                  onPressed: _busy ? null : () => _edit(artist: artist),
                  child: const Text('管理别名'),
                ),
                TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                  onPressed: _busy ? null : () => _remove(artist),
                  child: const Text('删除关注'),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _candidates(CreatorWatchState state) {
    final viewed = _view == 2;
    final hits = state.hits.where((hit) => hit.seen == viewed).toList();
    return ListView.builder(
      itemCount: hits.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return ListTile(
            title: Text(viewed ? '已查看的标题候选' : '新观察到的标题候选'),
            subtitle: Text(
              hits.isEmpty
                  ? '暂无记录。可在关注管理中主动搜索，或浏览已接入观察的列表。'
                  : '“新”仅指本地尚未进入，不代表网站新发布。进入作品才记为已查看；候选归属未经证实。',
            ),
          );
        }
        final hit = hits[index - 1];
        final matchLabel = hit.matchedAlias == hit.artist
            ? hit.artist
            : '${hit.artist}（${hit.matchedAlias}）';
        return ListTile(
          key: ValueKey('creator-hit-${hit.id}'),
          onTap: _busy ? null : () => _openHit(hit),
          title: Text(hit.title, maxLines: 3, overflow: TextOverflow.ellipsis),
          subtitle: Text('$matchLabel · 按标题匹配 · 仅供参考'),
          trailing: Icon(
            viewed ? Icons.visibility_outlined : Icons.fiber_new_outlined,
            semanticLabel: viewed ? '已查看' : '未进入的新候选',
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = _controller.state;
    return Scaffold(
      appBar: AppBar(
        title: const Text('画师关注'),
        actions: [
          IconButton(
            key: const Key('CREATOR_WATCH_INFO_ACTION'),
            tooltip: '使用说明',
            icon: const Icon(Icons.info_outline),
            onPressed: () => _showInfoSheet(context),
          ),
        ],
      ),
      body: !_ready || state == null
          ? Center(
              child: _loadFailed
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('本地关注读取失败，未覆盖已有数据。'),
                        TextButton(
                          onPressed: _busy ? null : _load,
                          child: const Text('重试'),
                        ),
                      ],
                    )
                  : const CircularProgressIndicator(),
            )
          : (_view == 0 ? _manage(state) : _candidates(state)),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _view,
        onTap: (value) => setState(() => _view = value),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.people_outline),
            label: '关注管理',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.fiber_new_outlined),
            label: '新候选',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.visibility_outlined),
            label: '已查看',
          ),
        ],
      ),
    );
  }
}

class _ArtistEditor extends StatefulWidget {
  final WatchedArtist? artist;
  final String initial;
  final List<CreatorTitleCandidate> candidates;
  const _ArtistEditor({
    this.artist,
    this.initial = '',
    this.candidates = const [],
  });

  @override
  State<_ArtistEditor> createState() => _ArtistEditorState();
}

class _ArtistEditorState extends State<_ArtistEditor> {
  late final _name = TextEditingController(
    text: widget.artist?.name ?? widget.initial,
  );
  late final _aliases = TextEditingController(
    text: widget.artist?.aliases.join('，') ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _aliases.dispose();
    super.dispose();
  }

  List<String> _parseAliasList() => _aliases.text
      .replaceAll('，', ',')
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  void _selectPrimary(String value) {
    setState(() {
      _name.text = value;
      _error = null;
    });
  }

  void _addAlias(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    final currentName = _name.text.trim().toLowerCase();
    final existing = _parseAliasList();
    if (trimmed.toLowerCase() == currentName ||
        existing.any((e) => e.toLowerCase() == trimmed.toLowerCase())) {
      return;
    }
    setState(() {
      existing.add(trimmed);
      _aliases.text = existing.join('，');
      _error = null;
    });
  }

  void _confirm() {
    try {
      final artist = WatchedArtist(
        name: _name.text,
        aliases: _parseAliasList(),
      );
      Navigator.pop(context, artist);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Widget _candidateSection() {
    final currentName = _name.text.trim().toLowerCase();
    final existingAliases = _parseAliasList()
        .map((e) => e.toLowerCase())
        .toSet();
    final aliasOptions = <String>[];
    final seenAliasValues = <String>{};
    for (final candidate in widget.candidates) {
      final lower = candidate.value.toLowerCase();
      if (lower == currentName ||
          existingAliases.contains(lower) ||
          !seenAliasValues.add(lower)) {
        continue;
      }
      aliasOptions.add(candidate.value);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('标题候选（需要核对，未自动确认）：'),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (var i = 0; i < widget.candidates.length; i++)
                ChoiceChip(
                  key: ValueKey('creator-candidate-primary-$i'),
                  label: Text(
                    '${widget.candidates[i].value} · ${widget.candidates[i].label}',
                  ),
                  selected:
                      widget.candidates[i].value.toLowerCase() == currentName,
                  onSelected: (_) => _selectPrimary(widget.candidates[i].value),
                ),
            ],
          ),
          if (widget.candidates.length > 1 && aliasOptions.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final value in aliasOptions)
                  ActionChip(
                    key: ValueKey('creator-candidate-alias-$value'),
                    label: Text('设「$value」为别名'),
                    onPressed: () => _addAlias(value),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('核对画师名称与别名'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '请确认这些是画师本人名称或别名，不是作品、社团、翻译或上传者。标题候选需要核对，未自动确认作者归属。保存仅确认名称，不确认作品归属。',
        ),
        if (widget.artist == null && widget.candidates.isNotEmpty)
          _candidateSection(),
        TextField(
          controller: _name,
          readOnly: widget.artist != null,
          maxLength: 100,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: '画师名称'),
        ),
        TextField(
          controller: _aliases,
          maxLength: 1211,
          maxLines: 3,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: '已核对别名（逗号分隔，最多 12 个）'),
        ),
        if (_error != null) Text(_error!, semanticsLabel: '输入错误：$_error'),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _confirm, child: const Text('已核对，保存关注')),
    ],
  );
}

/// Lightweight detail affordance. Parsing a bounded title starts no I/O.
/// [parseCreatorTitleCandidates] returns structured candidates for user review.
class CreatorWatchButton extends StatelessWidget {
  final String title;
  const CreatorWatchButton({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    final candidates = parseCreatorTitleCandidates(title);
    if (candidates.isEmpty) return const SizedBox.shrink();
    final suggested = suggestArtistFromTitle(title) ?? candidates.first.value;
    return TextButton.icon(
      onPressed: () => Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => CreatorWatchScreen(
            suggestedName: suggested,
            titleCandidates: candidates,
          ),
        ),
      ),
      icon: const Icon(Icons.person_add_alt_1),
      label: const Text('核对并关注画师'),
    );
  }
}
