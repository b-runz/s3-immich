import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:logging/logging.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

class OnDeviceFaceEmbedder {
  static final _log = Logger('OnDeviceFaceEmbedder');
  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;
  int _embeddingDim = 0;
  Future<void>? _initFuture;

  bool get isAvailable => _isolateInterpreter != null;

  Future<void> init() {
    _initFuture = _doInit();
    return _initFuture!;
  }

  Future<void> _doInit() async {
    try {
      final interp = await Interpreter.fromAsset('assets/models_bundled/mobilefacenet.tflite');
      _embeddingDim = interp.getOutputTensor(0).shape[1];
      _interpreter = interp;
      _isolateInterpreter = await IsolateInterpreter.create(address: interp.address);
      _log.info('mobilefacenet loaded OK, embeddingDim=$_embeddingDim');
    } catch (e, st) {
      _interpreter = null;
      _isolateInterpreter = null;
      _log.warning('mobilefacenet failed to load', e, st);
    }
  }

  /// Waits for [init] to complete. No-op if init was never called.
  Future<void> ensureReady() => _initFuture ?? Future.value();

  Future<Float32List> embed(Uint8List crop256jpeg) async {
    final isolateInterpreter = _isolateInterpreter;
    if (isolateInterpreter == null) {
      return Float32List(0);
    }

    final decoded = img.decodeJpg(crop256jpeg);
    if (decoded == null) {
      return Float32List(0);
    }
    final resized = img.copyResize(decoded, width: 112, height: 112);

    final input = List.generate(
      1,
      (_) => List.generate(
        112,
        (y) => List.generate(
          112,
          (x) {
            final pixel = resized.getPixel(x, y);
            return [
              pixel.r / 127.5 - 1.0,
              pixel.g / 127.5 - 1.0,
              pixel.b / 127.5 - 1.0,
            ];
          },
        ),
      ),
    );

    final outputBuffer = [List.filled(_embeddingDim, 0.0)];
    await isolateInterpreter.run(input, outputBuffer);

    final raw = Float32List.fromList(outputBuffer[0].cast<double>());
    return _l2Normalize(raw);
  }

  Float32List _l2Normalize(Float32List v) {
    double sumSq = 0.0;
    for (final x in v) {
      sumSq += x * x;
    }
    final norm = sqrt(sumSq);
    if (norm == 0.0) return v;
    final out = Float32List(v.length);
    for (int i = 0; i < v.length; i++) {
      out[i] = v[i] / norm;
    }
    return out;
  }

  Future<void> close() async {
    await _isolateInterpreter?.close();
    _isolateInterpreter = null;
    _interpreter?.close();
    _interpreter = null;
  }
}
