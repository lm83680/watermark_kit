import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:watermark_kit/watermark_kit.dart';

// Use a 1920x1080 fixture on a physical Android device with
// --dart-define=VIDEO_INPUT=<device path or HTTP fixture URL>.
// Pull the output and inspect its frames/audio with ffprobe for end-to-end checks.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const input = String.fromEnvironment('VIDEO_INPUT');
  const codec = String.fromEnvironment('VIDEO_CODEC', defaultValue: 'h264');
  const outputUrl = String.fromEnvironment('VIDEO_OUTPUT_URL');
  const watermarkAsset = String.fromEnvironment('VIDEO_WATERMARK_ASSET');
  testWidgets(
    'Android video composition completes with playable output',
    (tester) async {
      expect(
        input,
        isNotEmpty,
        reason: 'Pass --dart-define=VIDEO_INPUT=<device path>',
      );
      final dir = await getTemporaryDirectory();
      var inputPath = input;
      if (input.startsWith('http://')) {
        inputPath = '${dir.path}/android_video_input.mp4';
        final client = HttpClient();
        try {
          final response =
              await (await client.getUrl(Uri.parse(input))).close();
          expect(response.statusCode, 200);
          await response.pipe(File(inputPath).openWrite());
        } finally {
          client.close();
        }
      }
      expect(await File(inputPath).exists(), isTrue);
      final output = '${dir.path}/android_video_$codec.mp4';
      final logo =
          watermarkAsset.isEmpty ? null : await rootBundle.load(watermarkAsset);
      final watch = Stopwatch()..start();
      final task = await WatermarkKit().composeVideo(
        inputVideoPath: inputPath,
        outputVideoPath: output,
        watermarkImage: logo?.buffer.asUint8List(
          logo.offsetInBytes,
          logo.lengthInBytes,
        ),
        text: logo == null ? 'Hardware watermark test' : null,
        codec: codec,
      );
      final result = await task.done.timeout(const Duration(minutes: 3));
      watch.stop();
      expect(result.path, output);
      expect(result.width, 1920);
      expect(result.height, 1080);
      expect(await File(output).length(), greaterThan(10000));
      final player = VideoPlayerController.file(File(output));
      try {
        await player.initialize();
        expect(
          player.value.duration.inMilliseconds,
          closeTo(result.durationMs, 250),
        );
        expect(player.value.size.width, result.width);
        expect(player.value.size.height, result.height);
      } finally {
        await player.dispose();
      }
      if (outputUrl.isNotEmpty) {
        final client = HttpClient();
        try {
          final request = await client.putUrl(Uri.parse(outputUrl));
          request.contentLength = await File(output).length();
          await request.addStream(File(output).openRead());
          final response = await request.close();
          expect(response.statusCode, 201);
          await response.drain<void>();
        } finally {
          client.close();
        }
      }
      // ignore: avoid_print
      print(
        'VIDEO_RESULT codec=$codec elapsedMs=${watch.elapsedMilliseconds} '
        'durationMs=${result.durationMs} output=$output',
      );
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
