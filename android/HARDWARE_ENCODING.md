# Android 硬编码修复与真机验证

2026-12-07，在连接的 Xiaomi 14 Ultra（型号 2410DPN6CC）上验证。

## 根因

当前仓库的 `createEncoderPreferSoftware` / `createDecoderPreferSoftware` 把
`c2.android.*`、`OMX.google.*` 排在厂商硬件之前，所以原版直接选择软件编解码器。
这里并没有背景描述中的独立硬件探测器；存在的是实际处理过程中的 Surface 停滞检测。

只把顺序改成硬件优先，可稳定复现：`c2.qti.avc.encoder` 已提交 20 帧、输出 0 帧，
约 3 秒触发 `Surface path stalled`。保留其余配置，仅在两处 EGL 配置选择中加入
`EGL_RECORDABLE_ANDROID = 1`，同一编码器即可完成整段视频。
因此这台设备上的问题由插件 EGL 配置触发，不能解释为该硬件编码器不支持 Surface。
无需改成编码器 ByteBuffer 输入或强制请求关键帧。

## 修复

- 使用同一个可录制的 RGBA8888 EGL 配置创建上下文和编码 Surface，检查 EGL 返回值。
- 使用系统的硬件能力标志排序编解码器；旧系统按软件组件名称识别。逐个尝试配置，
  某个组件配置失败后继续尝试下一个，而不是在创建成功时就停止选择。
- 等待 `SurfaceTexture.onFrameAvailable` 后才取解码帧；回调使用独立线程，避免和处理线程互相等待。
- 删除硬套给所有格式的 AVC Baseline / Level 3.1，让编码器选择匹配分辨率和格式的配置。
- 最后一帧提交完成后再通知编码器 EOS；补充正常运行时的编码器、启动和帧数日志。
- 音频复制完成后再关闭 muxer；统一释放原生资源，避免失败后遗留编码器和帧回调线程。

原有的 ByteBuffer **解码**兼容路径仍然存在，它并不是编码器的 ByteBuffer 输入路径。
本次真机成功运行均使用 Surface 解码与 Surface 硬编码，没有触发该兼容路径。

## 测试结果

输入取自 example 已选择的视频缓存：1920×1080 H.264，210.448 秒，5266 个视频包，
3288 个 AAC 音频包。MediaExtractor 报告帧率 25；ffprobe 的 `r_frame_rate` 为 30/1，
所以验证以实际帧数及每帧 PTS 为准。带图片水印，使用 Flutter debug 构建。
耗时从调用 composeVideo 开始到收到完成结果，包含水印准备、转码和音频复制，
不含安装、输入传输、播放验证和输出传输。

| 配置 | 编码器 | 首次输出格式 | 整段耗时 |
| --- | --- | --- | --- |
| 仓库原版 | c2.android.avc.encoder | 未记录 | 81.647 秒 |
| 仅硬件优先、缺少可录制 EGL 配置 | c2.qti.avc.encoder | 无输出 | 约 3 秒后回退 |
| 完整修复，H.264 | c2.qti.avc.encoder | 53 ms，已提交 17 帧 | 23.652 秒 |
| 完整修复，HEVC | c2.qti.hevc.encoder | 51 ms，已提交 15 帧 | 23.253 秒 |

两种格式均保留 1920×1080、5266 帧；视频包 PTS 与输入逐一比较，最大差值 0 ms。
输出视频轨时长 210.442 秒（容器对最后一个 sample 的时长估算相差 6 ms），
AAC 时长 210.312 秒、3288 包，与输入相同；音频压缩数据 SHA-256 完全一致。
H.264 在 60 秒处抽帧检查，画面方向正确，右下角水印可见。
两种输出均通过 Android video_player 初始化与时长/尺寸检查。
13 项 Dart 单元测试通过；其中修正了原有超时测试 catchError 返回类型不匹配的问题。

这些结论仅覆盖上述 Android 真机和输入，不包含 iOS 或其他设备的验证。

## 复现

从 example 目录运行新增的 `integration_test/android_video_test.dart`。
输入需要是可供应用读取的 1920×1080 视频。也可以用本机 HTTP 服务传入，避免
集成测试卸载应用时删除 fixture 缓存：

```sh
# 在包含 input.mp4 的目录中，单独启动服务
python3 -m http.server 18765 --bind 127.0.0.1

# 在另一个终端，进入 example 目录
adb -s DEVICE_SERIAL reverse tcp:18765 tcp:18765
flutter test integration_test/android_video_test.dart -d DEVICE_SERIAL \
  --dart-define=VIDEO_INPUT=http://127.0.0.1:18765/input.mp4 \
  --dart-define=VIDEO_CODEC=h264
```

`VIDEO_CODEC=hevc` 验证 HEVC。默认使用文字水印；`VIDEO_WATERMARK_ASSET` 可以指定已声明的图片资源。
可选的 `VIDEO_OUTPUT_URL` 会以 HTTP PUT 上传输出，要求接收端返回 201，方便在测试卸载应用前保存产物。
日志标签为 `WM`，应出现 `Using encoder=c2.qti.*`、`Encoder output started` 和
`Video complete: encoderFrames=5266 renderedFrames=5266`，且没有该次任务的停滞回退日志。
