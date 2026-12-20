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
class FilePhotoViewScreen extends StatelessWidget {
  final String filePath;

  const FilePhotoViewScreen(this.filePath, {Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Stack(
          children: [
            PhotoView(
              imageProvider: _BoundedFileImageProvider(filePath),
              initialScale: PhotoViewComputedScale.contained,
              minScale: PhotoViewComputedScale.contained,
              maxScale: PhotoViewComputedScale.covered * 4.0,
            ),
            InkWell(
              onTap: () => Navigator.of(context).pop(),
              child: Container(
                margin: EdgeInsets.only(top: 30),
                padding: EdgeInsets.only(left: 4, right: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(.75),
                  borderRadius: BorderRadius.only(
                    topRight: Radius.circular(8),
                    bottomRight: Radius.circular(8),
                  ),
                ),
                child: Icon(Icons.keyboard_backspace, color: Colors.white),
              ),
            ),
          ],
        ),
      );
}
