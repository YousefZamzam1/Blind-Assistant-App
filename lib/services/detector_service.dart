// detector_service.dart
//
// COCO-SSD object detection on a long-lived background Isolate.
//
// Why an Isolate (not just `compute()`):
//   - Each compute() call boots a fresh isolate, paying cold-start
//     for every frame (~20–60ms). That kills 60fps.
//   - We boot ONE worker isolate, hold the TFLite Interpreter inside
//     it, and stream frames in via SendPort. The main isolate stays
//     completely free for camera preview + UI animation.
//
// Pipeline per frame:
//   main      : CameraImage → 3 raw YUV planes + dims → SendPort.send
//   worker    : YUV→RGB → resize 300×300 → uint8 NHWC tensor →
//               Interpreter.run → parse 4 SSD outputs →
//               SendPort.send(List<Detection>)
//   main      : await reply → controller.onDetections(...)
//
// Back-pressure:
//   We track an `_inflight` flag. While a frame is being processed,
//   incoming frames are DROPPED, not queued. This is correct for a
//   real-time loop: stale frames have no value once newer ones are
//   available.
//
// Asset prerequisites (see pubspec.yaml `assets:` block):
//   assets/models/ssd_mobilenet.tflite  — 300×300 input, 4 outputs
//                                          (boxes / classes / scores /
//                                           num_detections)
//   assets/models/labels.txt            — 80 COCO class names, 1/line
//
// Where to get them:
//   https://www.kaggle.com/models/tensorflow/ssd-mobilenet-v1
//   (the "Quantized COCO SSD MobileNet v1" 300×300 .tflite)

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:camera/camera.dart' show CameraImage;
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as imglib;
import 'package:tflite_flutter/tflite_flutter.dart';

import '../models/detection.dart';

// ----- Isolate message types -----

class _InitMessage {
  final SendPort sendPort;
  final Uint8List modelBytes;
  final List<String> labels;
  final int inputSize;
  _InitMessage({
    required this.sendPort,
    required this.modelBytes,
    required this.labels,
    required this.inputSize,
  });
}

class _FrameMessage {
  final SendPort replyTo;
  // Camera frame: either YUV420 (3 planes) or BGRA8888 (1 plane).
  final List<Uint8List> planes;
  final List<int> rowStrides;
  final List<int> pixelStrides;
  final int width;
  final int height;
  final bool isYuv420;
  _FrameMessage({
    required this.replyTo,
    required this.planes,
    required this.rowStrides,
    required this.pixelStrides,
    required this.width,
    required this.height,
    required this.isYuv420,
  });
}

// ----- Public service -----

class DetectorService {
  static const String _modelAsset  = 'assets/models/ssd_mobilenet.tflite';
  static const String _labelsAsset = 'assets/models/labels.txt';
  static const int _inputSize = 300; // SSD MobileNet v1 expects 300×300.

  Isolate? _isolate;
  ReceivePort? _bootstrapPort;
  SendPort? _toIsolate;

  /// Drop-frame back-pressure flag.
  bool _inflight = false;

  /// Boot the worker isolate. Must be awaited before the first detect().
  Future<void> start() async {
    if (_isolate != null) return;

    final modelData = await rootBundle.load(_modelAsset);
    final labelsRaw = await rootBundle.loadString(_labelsAsset);
    final labels = labelsRaw
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (labels.length < 80) {
      debugPrint('[detector] ⚠ labels.txt has ${labels.length} entries '
          '(expected 80). Some indices will fall back to "label_<idx>".');
    }

    _bootstrapPort = ReceivePort();
    _isolate = await Isolate.spawn<_InitMessage>(
      _workerMain,
      _InitMessage(
        sendPort: _bootstrapPort!.sendPort,
        modelBytes: modelData.buffer.asUint8List(),
        labels: labels,
        inputSize: _inputSize,
      ),
      debugName: 'tflite-worker',
    );

    // First message back from the isolate is its inbound SendPort.
    _toIsolate = await _bootstrapPort!.first as SendPort;
    debugPrint('[detector] worker isolate ready');
  }

  /// Run inference on a CameraImage. Returns the parsed detections,
  /// or null if a previous inference is still in flight (frame dropped).
  Future<List<Detection>?> detect(CameraImage image) async {
    if (_inflight || _toIsolate == null) return null;
    _inflight = true;

    try {
      final isYuv = !kIsWeb && Platform.isAndroid;
      // Snapshot the planes — the reply is async and the underlying
      // CameraImage will be recycled by the camera plugin in the meantime.
      final planes      = image.planes.map((p) => Uint8List.fromList(p.bytes)).toList();
      final rowStrides  = image.planes.map((p) => p.bytesPerRow).toList();
      final pixelStrides = image.planes.map((p) => p.bytesPerPixel ?? 1).toList();

      final reply = ReceivePort();
      _toIsolate!.send(_FrameMessage(
        replyTo:       reply.sendPort,
        planes:        planes,
        rowStrides:    rowStrides,
        pixelStrides:  pixelStrides,
        width:         image.width,
        height:        image.height,
        isYuv420:      isYuv,
      ));

      final result = await reply.first as List<Detection>;
      reply.close();
      return result;
    } catch (e, st) {
      debugPrint('[detector] inference error: $e\n$st');
      return const [];
    } finally {
      _inflight = false;
    }
  }

  void stop() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _bootstrapPort?.close();
    _bootstrapPort = null;
    _toIsolate = null;
  }
}

// ============================================================
// WORKER ISOLATE — runs in its own Dart heap, no UI thread access
// ============================================================

void _workerMain(_InitMessage init) {
  final interpreter = Interpreter.fromBuffer(init.modelBytes);
  final labels = init.labels;
  final inputSize = init.inputSize;

  final inbound = ReceivePort();
  init.sendPort.send(inbound.sendPort);

  inbound.listen((message) {
    if (message is! _FrameMessage) return;
    try {
      final detections = _runFrame(
        interpreter, message, labels, inputSize,
      );
      message.replyTo.send(detections);
    } catch (e, st) {
      // Never let an exception kill the worker — just send back empty
      // and log so the controller's render loop keeps ticking.
      // ignore: avoid_print
      print('[detector worker] frame error: $e\n$st');
      message.replyTo.send(const <Detection>[]);
    }
  });
}

List<Detection> _runFrame(
  Interpreter interpreter,
  _FrameMessage msg,
  List<String> labels,
  int inputSize,
) {
  // 1. Convert raw camera bytes → an `image` package Image.
  final imglib.Image rgb = msg.isYuv420
      ? _yuv420ToImage(msg)
      : _bgra8888ToImage(msg);

  // 2. Resize to model input size.
  final resized = imglib.copyResize(rgb, width: inputSize, height: inputSize);

  // 3. Pack into a uint8 NHWC tensor: [1, H, W, 3].
  // Using a flat Uint8List is MUCH faster than nested Dart lists.
  final input = Uint8List(inputSize * inputSize * 3);
  int pixelIdx = 0;
  for (var y = 0; y < inputSize; y++) {
    for (var x = 0; x < inputSize; x++) {
      final p = resized.getPixel(x, y);
      input[pixelIdx++] = p.r.toInt();
      input[pixelIdx++] = p.g.toInt();
      input[pixelIdx++] = p.b.toInt();
    }
  }

  // 4. Allocate the four SSD output buffers.
  const int n = 10;
  final boxes   = List.generate(1, (_) => List.generate(n, (_) => List.filled(4, 0.0)));
  final classes = List.generate(1, (_) => List.filled(n, 0.0));
  final scores  = List.generate(1, (_) => List.filled(n, 0.0));
  final numDets = List.filled(1, 0.0);

  interpreter.runForMultipleInputs(
    [input.buffer.asUint8List()], // Pass as flat buffer
    {0: boxes, 1: classes, 2: scores, 3: numDets},
  );

  // 5. Parse outputs into Detection objects in ORIGINAL frame coords.
  final out = <Detection>[];
  final count = numDets[0].toInt();
  final fw = msg.width.toDouble();
  final fh = msg.height.toDouble();
  for (var i = 0; i < count && i < n; i++) {
    final score = scores[0][i];
    if (score < 0.40) continue; // رفعنا الـ threshold شوية لزيادة الدقة وتقليل التذبذب
    final clsIdx = classes[0][i].toInt();
    final label = (clsIdx >= 0 && clsIdx < labels.length)
        ? labels[clsIdx]
        : 'label_$clsIdx';
    final yMin = boxes[0][i][0] * fh;
    final xMin = boxes[0][i][1] * fw;
    final yMax = boxes[0][i][2] * fh;
    final xMax = boxes[0][i][3] * fw;
    out.add(Detection(
      label: label,
      score: score,
      bbox: Rect.fromLTRB(xMin, yMin, xMax, yMax),
    ));
  }
  return out;
}

// ----- Pixel-format conversion -----

/// YUV_420_888 (Android) → RGB image. Assumes Y full-res, U/V at half res.
imglib.Image _yuv420ToImage(_FrameMessage msg) {
  final width = msg.width;
  final height = msg.height;
  final out = imglib.Image(width: width, height: height);

  final yPlane = msg.planes[0];
  final uPlane = msg.planes[1];
  final vPlane = msg.planes[2];
  final yRow = msg.rowStrides[0];
  final uvRow = msg.rowStrides[1];
  final uvPx  = msg.pixelStrides[1];

  for (var y = 0; y < height; y++) {
    final uvy = (y >> 1);
    final yLine = y * yRow;
    final uvLine = uvy * uvRow;
    for (var x = 0; x < width; x++) {
      final uvIdx = uvLine + (x >> 1) * uvPx;
      final yVal = yPlane[yLine + x];
      final uVal = uPlane[uvIdx] - 128;
      final vVal = vPlane[uvIdx] - 128;

      // BT.601 conversion.
      final r = (yVal + 1.402   * vVal).clamp(0, 255).toInt();
      final g = (yVal - 0.34414 * uVal - 0.71414 * vVal).clamp(0, 255).toInt();
      final b = (yVal + 1.772   * uVal).clamp(0, 255).toInt();
      out.setPixelRgb(x, y, r, g, b);
    }
  }
  return out;
}

/// BGRA8888 (iOS) → RGB image.
imglib.Image _bgra8888ToImage(_FrameMessage msg) {
  final width = msg.width;
  final height = msg.height;
  final out = imglib.Image(width: width, height: height);
  final src = msg.planes[0];
  final stride = msg.rowStrides[0];

  for (var y = 0; y < height; y++) {
    final row = y * stride;
    for (var x = 0; x < width; x++) {
      final i = row + x * 4;
      final b = src[i];
      final g = src[i + 1];
      final r = src[i + 2];
      out.setPixelRgb(x, y, r, g, b);
    }
  }
  return out;
}
