import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, objectRuntimeType;
import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';

import 'components/images.dart' show targetGalleryDecodeSize;

class _BoundedFileImageProvider
    extends ImageProvider<_BoundedFileImageProvider> {
  const _BoundedFileImageProvider(this.filePath);

  final String filePath;

  @override
  Future<_BoundedFileImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<_BoundedFileImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _BoundedFileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
      debugLabel: key.filePath,
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Path: ${key.filePath}'),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    _BoundedFileImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    assert(key == this);
    try {
      final file = File(filePath);
      final lengthInBytes = await file.length();
      if (lengthInBytes == 0) {
        throw StateError(
          '$filePath is empty and cannot be loaded as an image.',
        );
      }
      final buffer = await ui.ImmutableBuffer.fromFilePath(filePath);
      return await decode(buffer, getTargetSize: targetGalleryDecodeSize);
    } catch (_) {
      PaintingBinding.instance.imageCache.evict(key);
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is _BoundedFileImageProvider && other.filePath == filePath;
  }

  @override
  int get hashCode => filePath.hashCode;

  @override
  String toString() =>
      '${objectRuntimeType(this, '_BoundedFileImageProvider')}("$filePath", scale: 1.0)';
}

// 预览图片
class FilePhotoViewScreen extends StatefulWidget {
  final String filePath;

  const FilePhotoViewScreen(this.filePath, {super.key});

  @override
  State<FilePhotoViewScreen> createState() => _FilePhotoViewScreenState();
}

class _FilePhotoViewScreenState extends State<FilePhotoViewScreen> {
  static const ValueKey<String> _backButtonKey = ValueKey<String>(
    'file_photo_view_back_button',
  );

  int _reloadGeneration = 0;

  void _retryLoad() {
    PaintingBinding.instance.imageCache.evict(
      _BoundedFileImageProvider(widget.filePath),
    );
    setState(() {
      _reloadGeneration++;
    });
  }

  void _closePreview() {
    Navigator.of(context).maybePop();
  }

  Widget _buildLoading(BuildContext context, ImageChunkEvent? event) {
    final expectedBytes = event?.expectedTotalBytes;
    final loadedBytes = event?.cumulativeBytesLoaded;
    final double? progress =
        expectedBytes != null && expectedBytes > 0 && loadedBytes != null
        ? (loadedBytes / expectedBytes).clamp(0.0, 1.0)
        : null;

    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 2.5,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              '正在加载图片...',
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError(
    BuildContext context,
    Object error,
    StackTrace? stackTrace,
  ) {
    return ColoredBox(
      color: Colors.black,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white54,
                    size: 44,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '图片加载失败',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '本地图片文件可能已损坏或为空，请重试或返回上一页。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton(
                        onPressed: _retryLoad,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(96, 44),
                          backgroundColor: Colors.white,
                          foregroundColor: Colors.black,
                        ),
                        child: const Text('重试'),
                      ),
                      OutlinedButton(
                        onPressed: _closePreview,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(96, 44),
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.32),
                          ),
                        ),
                        child: const Text('返回'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Stack(
      children: [
        PhotoView(
          key: ValueKey<(String, int)>((widget.filePath, _reloadGeneration)),
          imageProvider: _BoundedFileImageProvider(widget.filePath),
          backgroundDecoration: const BoxDecoration(color: Colors.black),
          initialScale: PhotoViewComputedScale.contained,
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.covered * 4.0,
          loadingBuilder: _buildLoading,
          errorBuilder: _buildError,
        ),
        Positioned(
          top: 0,
          left: 0,
          child: SafeArea(
            bottom: false,
            right: false,
            child: Padding(
              padding: const EdgeInsets.only(left: 16, top: 16),
              child: Semantics(
                button: true,
                label: '返回',
                child: Material(
                  color: const Color(0xFF1C1C1E).withValues(alpha: 0.72),
                  shape: CircleBorder(
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.18),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: IconButton(
                    key: _backButtonKey,
                    tooltip: '返回',
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                    padding: EdgeInsets.zero,
                    iconSize: 24,
                    color: Colors.white,
                    splashColor: Colors.white.withValues(alpha: 0.24),
                    highlightColor: Colors.white.withValues(alpha: 0.12),
                    onPressed: _closePreview,
                    icon: const Icon(Icons.keyboard_backspace),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
