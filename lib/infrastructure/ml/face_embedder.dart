import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class OnDeviceFaceEmbedder {
  Interpreter? _interpreter;
  int _embeddingDim = 0;

  bool get isAvailable => _interpreter != null;

  Future<void> init() async {
    try {
      final interp = await Interpreter.fromAsset('models_bundled/mobilefacenet.tflite');
      _embeddingDim = interp.getOutputTensor(0).shape[1];
      _interpreter = interp;
    } catch (_) {
      _interpreter = null;
    }
  }

  Future<Float32List> embed(Uint8List crop256jpeg) async {
    final interpreter = _interpreter;
    if (interpreter == null) {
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

    final outputBuffer = [Float32List(_embeddingDim)];
    interpreter.run(input, outputBuffer);

    final raw = outputBuffer[0];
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
    _interpreter?.close();
    _interpreter = null;
  }
}
