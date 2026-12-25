import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/motion_metrics.dart' show generateSyntheticPng;
import '../tool/synthetic_png.dart';

class _ParsedChunk {
  const _ParsedChunk({
    required this.type,
    required this.data,
    required this.crc,
    required this.expectedCrc,
  });

  final String type;
  final Uint8List data;
  final int crc;
  final int expectedCrc;
}

List<_ParsedChunk> _parsePngChunks(Uint8List bytes) {
  expect(bytes.length, greaterThanOrEqualTo(8));
  expect(bytes.sublist(0, 8), equals(pngSignature));

  final chunks = <_ParsedChunk>[];
  final bd = ByteData.sublistView(bytes);
  var offset = 8;
  while (offset < bytes.length) {
    final length = bd.getUint32(offset, Endian.big);
    final typeBytes = bytes.sublist(offset + 4, offset + 8);
    final type = ascii.decode(typeBytes);
    final dataStart = offset + 8;
    final dataEnd = dataStart + length;
    final data = bytes.sublist(dataStart, dataEnd);
    final crc = bd.getUint32(dataEnd, Endian.big);
    final expectedCrc = pngCrc32(typeBytes, data);
    chunks.add(
      _ParsedChunk(type: type, data: data, crc: crc, expectedCrc: expectedCrc),
    );
    offset = dataEnd + 4;
  }
  expect(offset, equals(bytes.length));
  return chunks;
}

({int width, int height, int bitDepth, int colorType, Uint8List scanlines})
_decodeSyntheticPng(Uint8List bytes) {
  final chunks = _parsePngChunks(bytes);
  expect(chunks.map((c) => c.type).toList(), equals(['IHDR', 'IDAT', 'IEND']));
  for (final chunk in chunks) {
    expect(
      chunk.crc,
      equals(chunk.expectedCrc),
      reason: 'CRC mismatch on chunk ${chunk.type}',
    );
  }
  final ihdr = ByteData.sublistView(chunks[0].data);
  expect(chunks[0].data.length, equals(13));
  expect(chunks[2].data, isEmpty);
  final scanlines = Uint8List.fromList(zlib.decode(chunks[1].data));
  return (
    width: ihdr.getUint32(0, Endian.big),
    height: ihdr.getUint32(4, Endian.big),
    bitDepth: ihdr.getUint8(8),
    colorType: ihdr.getUint8(9),
    scanlines: scanlines,
  );
}

void main() {
  group('pngCrc32', () {
    test('matches standard IEEE 802.3 check value for "123456789"', () {
      final checkBytes = ascii.encode('123456789');
      expect(pngCrc32(checkBytes), equals(0xCBF43926));
      expect(
        pngCrc32(checkBytes.sublist(0, 4), checkBytes.sublist(4)),
        equals(0xCBF43926),
      );
    });
  });

  group('synthetic PNG encoders', () {
    test('encodeSolidGrayPng writes valid 8-bit grayscale PNG', () {
      final png = encodeSolidGrayPng(width: 4, height: 3, gray: 180);
      final decoded = _decodeSyntheticPng(png);
      expect(decoded.width, equals(4));
      expect(decoded.height, equals(3));
      expect(decoded.bitDepth, equals(8));
      expect(decoded.colorType, equals(pngColorTypeGrayscale));
      expect(
        decoded.scanlines,
        equals(<int>[
          0,
          180,
          180,
          180,
          180,
          0,
          180,
          180,
          180,
          180,
          0,
          180,
          180,
          180,
          180,
        ]),
      );

      final black = encodeSolidGrayPng(width: 2, height: 2);
      final blackDecoded = _decodeSyntheticPng(black);
      expect(blackDecoded.scanlines, equals(<int>[0, 0, 0, 0, 0, 0]));
    });

    test('encodeSolidRgbPng writes valid 8-bit RGB PNG', () {
      final png = encodeSolidRgbPng(width: 2, height: 2, r: 40, g: 120, b: 200);
      final decoded = _decodeSyntheticPng(png);
      expect(decoded.width, equals(2));
      expect(decoded.height, equals(2));
      expect(decoded.bitDepth, equals(8));
      expect(decoded.colorType, equals(pngColorTypeRgb));
      expect(
        decoded.scanlines,
        equals(<int>[
          0,
          40,
          120,
          200,
          40,
          120,
          200,
          0,
          40,
          120,
          200,
          40,
          120,
          200,
        ]),
      );
    });

    test('encodeSolidRgbaPng writes valid 8-bit RGBA PNG', () {
      final png = encodeSolidRgbaPng(
        width: 2,
        height: 1,
        r: 10,
        g: 20,
        b: 30,
        a: 128,
      );
      final decoded = _decodeSyntheticPng(png);
      expect(decoded.width, equals(2));
      expect(decoded.height, equals(1));
      expect(decoded.bitDepth, equals(8));
      expect(decoded.colorType, equals(pngColorTypeRgba));
      expect(
        decoded.scanlines,
        equals(<int>[0, 10, 20, 30, 128, 10, 20, 30, 128]),
      );
    });

    test('encodeRgbaRowPng writes single-row RGBA pixels accurately', () {
      final png = encodeRgbaRowPng(const <List<int>>[
        <int>[255, 0, 0, 255],
        <int>[0, 255, 0, 128],
        <int>[0, 0, 255, 0],
      ]);
      final decoded = _decodeSyntheticPng(png);
      expect(decoded.width, equals(3));
      expect(decoded.height, equals(1));
      expect(decoded.colorType, equals(pngColorTypeRgba));
      expect(
        decoded.scanlines,
        equals(<int>[0, 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0]),
      );
    });

    test('encodeRgbaPng invokes per-pixel callback for every coordinate', () {
      final png = encodeRgbaPng(
        width: 2,
        height: 2,
        pixelAt: (x, y) => (x * 10, y * 20, x + y, 255),
      );
      final decoded = _decodeSyntheticPng(png);
      expect(decoded.colorType, equals(pngColorTypeRgba));
      expect(
        decoded.scanlines,
        equals(<int>[
          0,
          0,
          0,
          0,
          255,
          10,
          0,
          1,
          255,
          0,
          0,
          20,
          1,
          255,
          10,
          20,
          2,
          255,
        ]),
      );
    });

    test(
      'encodeRgbRectsPng overlays normalized rectangles over background',
      () {
        final png = encodeRgbRectsPng(
          width: 4,
          height: 4,
          bgR: 10,
          bgG: 20,
          bgB: 30,
          rects: const <SyntheticPngRectFill>[
            SyntheticPngRectFill(
              x: 0.25,
              y: 0.5,
              w: 0.5,
              h: 0.25,
              r: 200,
              g: 150,
              b: 100,
            ),
          ],
        );
        final decoded = _decodeSyntheticPng(png);
        expect(decoded.width, equals(4));
        expect(decoded.height, equals(4));
        expect(decoded.colorType, equals(pngColorTypeRgb));

        // Row 0 should be pure background.
        expect(
          decoded.scanlines.sublist(0, 13),
          equals(<int>[0, 10, 20, 30, 10, 20, 30, 10, 20, 30, 10, 20, 30]),
        );
        // Row 2 (y=2) has pixels x=1 and x=2 filled with (200, 150, 100).
        expect(
          decoded.scanlines.sublist(2 * 13, 3 * 13),
          equals(<int>[
            0,
            10,
            20,
            30,
            200,
            150,
            100,
            200,
            150,
            100,
            10,
            20,
            30,
          ]),
        );
      },
    );

    test('supports default zlib.encode and explicit ZLibCodec(level: 1)', () {
      final defaultPng = encodeSolidRgbPng(
        width: 64,
        height: 64,
        r: 12,
        g: 34,
        b: 56,
      );
      final level1Png = encodeSolidRgbPng(
        width: 64,
        height: 64,
        r: 12,
        g: 34,
        b: 56,
        zlibLevel: 1,
      );
      final defaultDecoded = _decodeSyntheticPng(defaultPng);
      final level1Decoded = _decodeSyntheticPng(level1Png);
      expect(defaultDecoded.scanlines, equals(level1Decoded.scanlines));

      final defaultIdat = _parsePngChunks(defaultPng)[1].data;
      final level1Idat = _parsePngChunks(level1Png)[1].data;
      expect(defaultIdat, equals(zlib.encode(defaultDecoded.scanlines)));
      expect(
        level1Idat,
        equals(ZLibCodec(level: 1).encode(level1Decoded.scanlines)),
      );
    });

    test('encodeSeededRgbPng is deterministic and seed-sensitive', () {
      final a1 = encodeSeededRgbPng(width: 8, height: 6, seed: 3);
      final a2 = encodeSeededRgbPng(width: 8, height: 6, seed: 3);
      final b = encodeSeededRgbPng(width: 8, height: 6, seed: 4);
      expect(a1, equals(a2));
      expect(a1, isNot(equals(b)));
      final decoded = _decodeSyntheticPng(a1);
      expect(decoded.width, equals(8));
      expect(decoded.height, equals(6));
      expect(decoded.colorType, equals(pngColorTypeRgb));
    });

    test(
      'encodeDeterministicTextureRgbPng and generateSyntheticPng match baseline bytes',
      () {
        final direct = encodeDeterministicTextureRgbPng(
          seed: 7,
          width: 32,
          height: 48,
        );
        final wrapped = generateSyntheticPng(7, 32, 48);
        expect(wrapped, equals(direct));
        expect(wrapped.length, equals(4724));
        expect(
          sha256.convert(wrapped).toString(),
          equals(
            'c0061200341155701abfc2fc3437d1b3f7b99b62f00f77506dfaf8b0752e5022',
          ),
        );
        final decoded = _decodeSyntheticPng(wrapped);
        expect(decoded.width, equals(32));
        expect(decoded.height, equals(48));
        expect(decoded.colorType, equals(pngColorTypeRgb));
      },
    );

    test(
      'encodeRawPng rejects invalid dimensions, color types, and buffers',
      () {
        expect(
          () => encodeRawPng(
            width: 0,
            height: 1,
            colorType: pngColorTypeRgb,
            rawScanlines: const <int>[],
          ),
          throwsRangeError,
        );
        expect(
          () => encodeRawPng(
            width: 1,
            height: 1,
            colorType: 3,
            rawScanlines: const <int>[0, 0],
          ),
          throwsArgumentError,
        );
        expect(
          () => encodeRawPng(
            width: 2,
            height: 2,
            colorType: pngColorTypeRgb,
            rawScanlines: const <int>[0, 1, 2, 3],
          ),
          throwsArgumentError,
        );
      },
    );
  });
}
