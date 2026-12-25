class CacheImageResult {
  final String localPath;
  final int width;
  final int height;

  const CacheImageResult({
    required this.localPath,
    required this.width,
    required this.height,
  });

  @override
  int get hashCode => localPath.hashCode ^ width.hashCode ^ height.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CacheImageResult &&
          runtimeType == other.runtimeType &&
          localPath == other.localPath &&
          width == other.width &&
          height == other.height;
}

class ComicDownloadDto {
  final String host;
  final int id;
  final String cover;
  final String title;
  final int status;
  final bool coverDownload;
  final bool fetchedInfo;
  final bool fetchPage;
  final int pageCount;
  final int pageDown;
  final bool deleting;
  final String coverPath;
  final String lastErrorCode;
  final String lastErrorMessage;
  final String lastErrorHost;
  final int queueOrder;
  final int createdAt;

  const ComicDownloadDto({
    required this.host,
    required this.id,
    required this.cover,
    required this.title,
    required this.status,
    required this.coverDownload,
    required this.fetchedInfo,
    required this.fetchPage,
    required this.pageCount,
    required this.pageDown,
    required this.deleting,
    required this.coverPath,
    this.lastErrorCode = '',
    this.lastErrorMessage = '',
    this.lastErrorHost = '',
    this.queueOrder = 0,
    this.createdAt = 0,
  });

  @override
  int get hashCode =>
      host.hashCode ^
      id.hashCode ^
      cover.hashCode ^
      title.hashCode ^
      status.hashCode ^
      coverDownload.hashCode ^
      fetchedInfo.hashCode ^
      fetchPage.hashCode ^
      pageCount.hashCode ^
      pageDown.hashCode ^
      deleting.hashCode ^
      coverPath.hashCode ^
      lastErrorCode.hashCode ^
      lastErrorMessage.hashCode ^
      lastErrorHost.hashCode ^
      queueOrder.hashCode ^
      createdAt.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicDownloadDto &&
          runtimeType == other.runtimeType &&
          host == other.host &&
          id == other.id &&
          cover == other.cover &&
          title == other.title &&
          status == other.status &&
          coverDownload == other.coverDownload &&
          fetchedInfo == other.fetchedInfo &&
          fetchPage == other.fetchPage &&
          pageCount == other.pageCount &&
          pageDown == other.pageDown &&
          deleting == other.deleting &&
          coverPath == other.coverPath &&
          lastErrorCode == other.lastErrorCode &&
          lastErrorMessage == other.lastErrorMessage &&
          lastErrorHost == other.lastErrorHost &&
          queueOrder == other.queueOrder &&
          createdAt == other.createdAt;
}

class ComicDownloadInfoDto {
  final String host;
  final int id;
  final String cover;
  final String title;
  final int status;
  final bool coverDownload;
  final int pageCount;
  final int pageDown;
  final bool deleting;
  final List<String> labels;
  final List<String> tags;
  final String description;
  final String lastErrorCode;
  final String lastErrorMessage;
  final String lastErrorHost;

  const ComicDownloadInfoDto({
    required this.host,
    required this.id,
    required this.cover,
    required this.title,
    required this.status,
    required this.coverDownload,
    required this.pageCount,
    required this.pageDown,
    required this.deleting,
    required this.labels,
    required this.tags,
    required this.description,
    this.lastErrorCode = '',
    this.lastErrorMessage = '',
    this.lastErrorHost = '',
  });

  @override
  int get hashCode =>
      host.hashCode ^
      id.hashCode ^
      cover.hashCode ^
      title.hashCode ^
      status.hashCode ^
      coverDownload.hashCode ^
      pageCount.hashCode ^
      pageDown.hashCode ^
      deleting.hashCode ^
      labels.hashCode ^
      tags.hashCode ^
      description.hashCode ^
      lastErrorCode.hashCode ^
      lastErrorMessage.hashCode ^
      lastErrorHost.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicDownloadInfoDto &&
          runtimeType == other.runtimeType &&
          host == other.host &&
          id == other.id &&
          cover == other.cover &&
          title == other.title &&
          status == other.status &&
          coverDownload == other.coverDownload &&
          pageCount == other.pageCount &&
          pageDown == other.pageDown &&
          deleting == other.deleting &&
          labels == other.labels &&
          tags == other.tags &&
          description == other.description &&
          lastErrorCode == other.lastErrorCode &&
          lastErrorMessage == other.lastErrorMessage &&
          lastErrorHost == other.lastErrorHost;
}

class ComicDownloadsRes {
  final List<ComicDownloadDto> downloads;

  const ComicDownloadsRes({required this.downloads});

  @override
  int get hashCode => downloads.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicDownloadsRes &&
          runtimeType == other.runtimeType &&
          downloads == other.downloads;
}

class ComicInfo {
  final List<String> labels;
  final List<String> tags;
  final String description;

  /// Parsed official body page count from `.uwconn` labels (e.g. `頁數：528P`),
  /// or `null` when absent/unparseable.
  final int? pageCount;

  /// Parsed official favorite count from `.uwconn` labels (e.g. `收藏：56`),
  /// or `null` when absent/unparseable (never faked as 0).
  final int? favoriteCount;

  const ComicInfo({
    required this.labels,
    required this.tags,
    required this.description,
    this.pageCount,
    this.favoriteCount,
  });

  @override
  int get hashCode => labels.hashCode ^ tags.hashCode ^ description.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicInfo &&
          runtimeType == other.runtimeType &&
          labels == other.labels &&
          tags == other.tags &&
          description == other.description;
}

class ComicInfoResult {
  final ComicInfo comicInfo;
  final Uploader uploader;

  const ComicInfoResult({required this.comicInfo, required this.uploader});

  @override
  int get hashCode => comicInfo.hashCode ^ uploader.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicInfoResult &&
          runtimeType == other.runtimeType &&
          comicInfo == other.comicInfo &&
          uploader == other.uploader;
}

class ComicPage {
  final String caption;
  final String url;

  const ComicPage({required this.caption, required this.url});

  @override
  int get hashCode => caption.hashCode ^ url.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicPage &&
          runtimeType == other.runtimeType &&
          caption == other.caption &&
          url == other.url;
}

class ComicPagesResult {
  final List<ComicPage> pages;

  const ComicPagesResult({required this.pages});

  @override
  int get hashCode => pages.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicPagesResult &&
          runtimeType == other.runtimeType &&
          pages == other.pages;
}

class ComicSimple {
  final int id;
  final String cover;
  final String title;
  final int favouriteId;
  final int favouriteRecordId;

  /// Webpage date label shown for this card in `.info_col` on an opt-in public
  /// listing (UTC midnight calendar date as displayed only; not a proven
  /// upload/publication date). Null when absent, ambiguous, or invalid.
  final DateTime? listedDate;

  /// Official body page count parsed from list card `.info_col`
  /// (e.g. `528張圖片`), or `null` when absent or ambiguous.
  final int? pageCount;

  const ComicSimple({
    required this.id,
    required this.cover,
    required this.title,
    required this.favouriteId,
    this.favouriteRecordId = 0,
    this.listedDate,
    this.pageCount,
  });

  String get shelfTargetKey =>
      favouriteRecordId > 0 ? 'r$favouriteRecordId' : '$favouriteId';

  @override
  int get hashCode =>
      id.hashCode ^
      cover.hashCode ^
      title.hashCode ^
      favouriteId.hashCode ^
      favouriteRecordId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicSimple &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          cover == other.cover &&
          title == other.title &&
          favouriteId == other.favouriteId &&
          favouriteRecordId == other.favouriteRecordId;
}

class ComicViewedMark {
  final int comicId;
  final bool viewed;

  const ComicViewedMark({required this.comicId, required this.viewed});

  @override
  int get hashCode => comicId.hashCode ^ viewed.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicViewedMark &&
          runtimeType == other.runtimeType &&
          comicId == other.comicId &&
          viewed == other.viewed;
}

class DownloadComicPageDto {
  final int width;
  final int height;
  final String format;
  final String path;
  final String url;
  final String caption;

  const DownloadComicPageDto({
    required this.width,
    required this.height,
    required this.format,
    required this.path,
    required this.url,
    required this.caption,
  });

  @override
  int get hashCode =>
      width.hashCode ^
      height.hashCode ^
      format.hashCode ^
      path.hashCode ^
      url.hashCode ^
      caption.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DownloadComicPageDto &&
          runtimeType == other.runtimeType &&
          width == other.width &&
          height == other.height &&
          format == other.format &&
          path == other.path &&
          url == other.url &&
          caption == other.caption;
}

class DownloadComicPages {
  final List<DownloadComicPageDto> pages;

  const DownloadComicPages({required this.pages});

  @override
  int get hashCode => pages.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DownloadComicPages &&
          runtimeType == other.runtimeType &&
          pages == other.pages;
}

class FavoritesPartitionDto {
  final int id;
  final String name;

  const FavoritesPartitionDto({required this.id, required this.name});

  @override
  int get hashCode => id.hashCode ^ name.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FavoritesPartitionDto &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          name == other.name;
}

class FavoritesPartitionResult {
  final List<FavoritesPartitionDto> partitionList;

  const FavoritesPartitionResult({required this.partitionList});

  @override
  int get hashCode => partitionList.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FavoritesPartitionResult &&
          runtimeType == other.runtimeType &&
          partitionList == other.partitionList;
}

class FetchComicResult {
  final List<ComicSimple> comics;
  final int currentPage;
  final int maxPage;

  const FetchComicResult({
    required this.comics,
    required this.currentPage,
    required this.maxPage,
  });

  @override
  int get hashCode => comics.hashCode ^ currentPage.hashCode ^ maxPage.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FetchComicResult &&
          runtimeType == other.runtimeType &&
          comics == other.comics &&
          currentPage == other.currentPage &&
          maxPage == other.maxPage;
}

class LoginUser {
  final String nicename;

  const LoginUser({required this.nicename});

  @override
  int get hashCode => nicename.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LoginUser &&
          runtimeType == other.runtimeType &&
          nicename == other.nicename;
}

final RegExp _uploaderListPath = RegExp(r'^/albums-user-uid-(\d+)\.html$');

class Uploader {
  final String name;
  final String? uid;
  final String? listPath;

  const Uploader({required this.name, this.uid, this.listPath});

  /// Recognizes a relative uploader route, independent of its source origin.
  /// Remote HTML links must also pass the site adapter's same-origin check.
  static String? uidForListPath(String? value) {
    final match = _uploaderListPath.firstMatch(value?.trim() ?? '');
    if (match == null) {
      return null;
    }
    final uid = match.group(1)!;
    final number = int.tryParse(uid);
    return number != null && number > 0 ? uid : null;
  }

  bool get hasValidListRoute {
    final pathUid = uidForListPath(listPath);
    return pathUid != null && (uid == null || uid!.trim() == pathUid);
  }

  @override
  int get hashCode => Object.hash(name, uid, listPath);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Uploader &&
          runtimeType == other.runtimeType &&
          name == other.name &&
          uid == other.uid &&
          listPath == other.listPath;
}
