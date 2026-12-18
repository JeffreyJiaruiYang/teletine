import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../audio/audio_front.dart';
import '../audio/model_manager.dart';
import '../audio/opus_channel.dart';
import '../audio/playback_denoiser.dart';
import '../audio/replay_gate.dart';
import '../audio/speech_pipeline.dart';
import '../llm/organizer_service.dart';
import '../llm/quick_commands.dart';
import '../models/app_models.dart';
import '../sensors/slide_fusion.dart';
import '../sensors/sound_click.dart';
import '../storage/local_db.dart';
import 'battery_curve.dart';
import 'charge_estimate.dart';
import 'opus_bundle.dart';

// Omi BLE GATT UUIDs (from firmware/omi_devkit_softoff/src/transport.c & button.c)
final _audioService = Uuid.parse('19B10000-E8F2-537E-4F6C-D104768A1214');
final _audioData = Uuid.parse('19B10001-E8F2-537E-4F6C-D104768A1214');
final _audioFormat = Uuid.parse('19B10002-E8F2-537E-4F6C-D104768A1214');
final _buttonService = Uuid.parse('23BA7924-0000-1000-7450-346EAC492E92');
final _buttonData = Uuid.parse('23BA7925-0000-1000-7450-346EAC492E92');
final _imuService = Uuid.parse('32403790-0000-1000-7450-BF445E5829A2');
final _imuData = Uuid.parse('32403791-0000-1000-7450-BF445E5829A2');
final _batteryService = Uuid.parse('180F');
final _batteryLevel = Uuid.parse('2A19');
// Teletine 真实供电状态（固件 2.0.12 起）：flags bit0=插着 USB, bit1=正在充电；毫伏 LE16
final _powerService = Uuid.parse('54540000-7454-4000-8000-000000000001');
final _powerState = Uuid.parse('54540001-7454-4000-8000-000000000001');
final _disService = Uuid.parse('180A');
final _disFirmware = Uuid.parse('2A26');

/// 这版 app 配套的吊坠固件。设备页拿它和吊坠报上来的版本比。
const kRecommendedFirmware = '2.0.13-tb2-20k-imu0-pwr';

/// 只比前面的数字版本号（2.0.13），后面的后缀只是说明。饼干上的比推荐的新也算最新。
bool firmwareUpToDate(String fw, [String recommended = kRecommendedFirmware]) {
  List<int> nums(String v) => RegExp(r'^\d+(?:\.\d+)*')
      .stringMatch(v.trim())
      ?.split('.')
      .map(int.parse)
      .toList() ?? const [];
  final a = nums(fw), b = nums(recommended);
  if (a.isEmpty) return false;
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return true;
}
// Yuyin / Teletine encrypted control service (write 0x01 = unbind owner)
final _ctrlService = Uuid.parse('5975796E-0000-4000-8000-000000000000');
final _ctrlChar = Uuid.parse('5975796E-0001-4000-8000-000000000000');

class HeardBanner {
  const HeardBanner({
    this.time,
    required this.text,
    this.busy = false,
    this.rejected = false,
    this.score,
    this.isDefault = false,
  });

  final String? time;
  final String text;
  final bool busy;
  final bool rejected;
  final double? score;
  final bool isDefault;
}

class PendantController extends ChangeNotifier {
  PendantController() {
    db = LocalDb();
    organizer = OrganizerService(db);
  }

  late final LocalDb db;
  late final OrganizerService organizer;
  final ModelManager modelManager = ModelManager();
  final OpusDecoderChannel _opus = OpusDecoderChannel();
  final SpeechPipeline _speech = SpeechPipeline();
  final replayGate = ReplayGate();
  final FlutterReactiveBle _ble = FlutterReactiveBle();
  final FlutterLocalNotificationsPlugin _notes =
      FlutterLocalNotificationsPlugin();

  late FusionModel _fusionModel;
  late SlideFusionDetector _slideDetector;
  final _soundClicks = SoundClickDetector();

  // Settings & models
  AppSettings settings = const AppSettings();
  ModelPaths? modelPaths;
  bool downloadingModels = false;
  ModelDownloadProgress? downloadProgress;
  String? modelError;
  bool asrReady = false;
  bool speakerModelAvailable = false;
  bool diarizationAvailable = false;
  String? speakerModelKind;
  bool voiceEnrolled = false;
  int voiceSampleCount = 0;
  bool voiceprintMismatch = false;
  String modelsDirHint = '';

  String get speakerModelLabel => switch (speakerModelKind) {
        'eres2net' => 'ERes2Net',
        'campplus' => 'CAM++',
        _ => modelPaths?.speakerModelLabel ?? '未安装',
      };

  // BLE state
  String linkState = 'scanning'; // scanning | connected | disconnected
  String? deviceName;
  String? _connectedId;
  int? battery;
  bool batteryCharging = false;
  /// 插着 USB 电（新固件才知道）；插着但不在充 = 充满了
  bool usbPower = false;
  final _charge = ChargeEstimator();
  int? _battRaw;
  int? _battValley;
  int? _battPeak;
  /// 吊坠报上来的固件版本（设备信息服务），读不到时为 null
  String? firmwareVersion;
  /// 吊坠直接告诉我们是否在充电时为 true；旧固件只能靠电量回升去猜
  bool powerStateKnown = false;
  int? batteryMillivolt;
  /// 按电压算的电量（新固件才有电压）；没有时退回固件自己报的百分比
  int? _mvPct;
  int? _fwPct;
  final _mvSmooth = MvSmoother();
  final _battCsv = BatteryCsvLog(getExternalStorageDirectory);
  StreamSubscription? _powerSub;
  int _lastBattSaveMs = 0;
  bool _lastBattSavedCharging = false;
  final List<int> _battRecentRaw = [];
  bool bleEncrypted = false;
  bool _unbindPaused = false;

  /// 上次连上的吊坠。断开后先直接连它（不用扫描），连不上再扫描。
  String? _lastDeviceId;
  Timer? _reconnectTimer;
  Timer? _scanTimeout;
  int _reconnectAttempts = 0;
  DateTime? _droppedAt;
  static const _reconnectDelays = [3, 5, 10, 20, 30];
  bool imuActive = false;
  int lostPackets = 0;
  int audioPackets = 0;
  int audioBundles = 0;
  int bundledFrames = 0;
  int invalidBundles = 0;
  void Function(Int16List)? onLabPcm;
  int audioConnectionEpoch = 0;
  int decodedSamples = 0;
  double lastRms = 0.0;
  int sessionSecs = 0;
  DateTime? _connectedAt;
  int? _lastAudioSeq;
  final BytesBuilder _fragBuf = BytesBuilder(copy: false);
  int _lastFragMs = 0;
  int _lastFragIdx = -1;

  int get opusDecodedFrames => _opus.decodedFrames;
  int get opusDecodeErrors => _opus.decodeErrors;
  String? get opusLastError => _opus.lastError;

  // Waveform (96 bars = last 9.6 s at 10 Hz)
  static const int waveBars = 96;
  final List<double> waveHistory = List<double>.filled(waveBars, 0.0, growable: true);
  double _rmsAccum = 0.0;
  int _rmsCount = 0;

  // Heard strip & notifications
  HeardBanner heard = const HeardBanner(
    text: '对吊坠说「$kDefaultWakeWords」，再说想记的事。',
    isDefault: true,
  );
  int? freshItemId;
  String activeTab = 'task'; // task | log | memo | cal | said

  // Data
  List<RingItem> items = [];

  /// 最近一次能撤销的操作（语音或手动）。只留一步，说「饼饼撤销」或点撤销。
  ({String label, Future<void> Function() run})? _undo;
  bool get canUndo => _undo != null;

  /// 饼饼对最近一条语音命令的回话，主页气泡会说出来。
  String? commandReply;
  int commandReplySeq = 0;
  List<PendingCompletion> pendingCompletions = [];
  List<TranscriptLine> transcripts = [];
  SlideBreakdown slideToday = const SlideBreakdown();
  Map<String, int> slideDays = {};
  List<BatteryPoint> batteryHistory = [];
  String slideLiveText = '';
  String slideMetaText = '默认物理模型（正 0 / 负 0）';
  bool slideCalibrating = false;
  int slideCalibCountdown = 0;

  // Voice enrollment state
  bool enrollingVoice = false;
  bool _enrollAppend = false;
  int enrollCountdown = 0;
  final List<int> _enrollSamples = [];
  int _enrollNeeded = 0;
  String? enrollStatusText;

  // Internal subscriptions & timers
  StreamSubscription? _scanSub, _connSub, _audioSub, _buttonSub, _imuSub, _speechSub;
  Timer? _tick100ms, _secTimer, _batteryTimer, _passiveTimer, _pendingTimer, _enrollTimer, _calibTimer;
  final List<({Uint8List frame, int gap, bool? ptt})> _opusBatch = [];
  AudioLink audioLink = AudioLink();
  final _audioClock = Stopwatch();
  bool _adaptive = false;
  bool _pttPressed = false;
  bool _recordingPtt = false;
  bool _changingPriority = false;
  int _retryPriorityAt = 0;
  int _nextAudioLogMs = 5000;
  bool _decodingBatch = false;
  final List<String> _passiveQueue = [];
  String _passiveContext = '';
  bool _llmBusy = false;
  bool _started = false;

  int get pendingCount => items.where((i) => i.kind == 'pending').length;
  LiveImuSnapshot get liveImu => _slideDetector.live;

  Future<void> start() async {
    if (_started) return;
    _started = true;

    settings = await db.loadSettings();
    if (heard.isDefault) {
      heard = HeardBanner(
        text: '对吊坠说「${settings.primaryWakeWord}」，再说想记的事。',
        isDefault: true,
      );
    }
    modelsDirHint = await modelManager.modelsDirPath;

    final docDir = await getApplicationDocumentsDirectory();
    _fusionModel = await FusionModel.load(p.join(docDir.path, 'slide_fusion_model.json'));
    _slideDetector = SlideFusionDetector(_fusionModel);
    _refreshSlideMetaText();

    await _notes.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_stat_teletine'),
      ),
    );

    await reloadAllData();
    await _opus.init();
    _speechSub = _speech.events.listen(_onSpeechEvent);
    await refreshModelsAndStartSpeech();

    // 10 Hz timer: decode batched Opus frames, update waveform bar, check IMU calibration
    _tick100ms = Timer.periodic(const Duration(milliseconds: 100), (_) {
      _flushOpusBatch();
      _pushWaveBar();
      _checkSlideCalibration();
    });

    _secTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_connectedAt != null && linkState == 'connected') {
        _monitorAudio();
        sessionSecs = DateTime.now().difference(_connectedAt!).inSeconds;
        notifyListeners();
      }
    });

    // Passive everyday speech batch digest every 60s
    _passiveTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      _flushPassive();
    });

    // Retry offline pending items every 90s when API is configured
    _pendingTimer = Timer.periodic(const Duration(seconds: 90), (_) {
      if (pendingCount > 0 && settings.apiConfigured) {
        flushPending();
      }
    });

    unawaited(_startLink());
  }

  /// 任务的手动顺序（拖动排出来的），存 id 列表；不在列表里的新任务排在最上面。
  List<int> taskOrder = [];

  Future<void> _loadTaskOrder() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getStringList('task_order');
      taskOrder = [for (final s in raw ?? const <String>[]) ?int.tryParse(s)];
    } catch (_) {}
  }

  /// 拖动后保存未完成任务的新顺序
  Future<void> reorderTasks(List<int> ids) async {
    taskOrder = List.of(ids);
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance())
          .setStringList('task_order', [for (final id in ids) '$id']);
    } catch (_) {}
  }

  Future<void> reloadAllData() async {
    await _loadTaskOrder();
    items = await db.loadItems();
    pendingCompletions = await _loadActivePendingCompletions();
    transcripts = await db.loadRecentTranscripts(limit: 300);
    _trViewKey = null; // 转写页下次打开时按过滤条件重新取
    slideToday = await db.loadTodaySlideBreakdown();
    slideDays = await db.loadSlideDays();
    batteryHistory = await db.loadBatteryHistory(hours: 48);
    notifyListeners();
  }

  Future<List<PendingCompletion>> _loadActivePendingCompletions() async {
    final raw = await db.loadPendingCompletions();
    // Only keep suggestions whose target task still exists and is NOT already completed
    final openTaskIds = items
        .where((i) => i.kind == 'task' && !i.doneNow())
        .map((i) => i.id)
        .toSet();
    final active = raw.where((p) => openTaskIds.contains(p.taskId)).toList();
    if (active.length != raw.length) {
      await db.savePendingCompletions(active);
    }
    return active;
  }

  /// 六轴只在用户打开「六轴计数（实验）」时订阅；不订阅时固件让六轴休眠。
  void _subscribeImu(String id) {
    _imuSub?.cancel();
    _imuSub = null;
    imuActive = false;
    if (!settings.imuCounting) return;
    _imuSub = _ble
        .subscribeToCharacteristic(QualifiedCharacteristic(
          serviceId: _imuService,
          characteristicId: _imuData,
          deviceId: id,
        ))
        .listen(_onImuPacket, onError: (_) {
          imuActive = false;
          notifyListeners();
        });
  }

  Future<void> updateSettings(AppSettings next) async {
    final prevKeepDays = settings.keepAudioDays;
    final imuChanged = next.imuCounting != settings.imuCounting;
    settings = next;
    await db.saveSettings(next);
    _speech.setVoiceCheckEnabled(next.voiceCheckEnabled);
    _speech.setSpeakerThreshold(next.speakerThreshold);
    _speech.setWakeWords(next.wakeWords);
    _speech.setKeepAudio(next.keepAudio);
    if (heard.isDefault) {
      heard = HeardBanner(
        text: '对吊坠说「${next.primaryWakeWord}」，再说想记的事。',
        isDefault: true,
      );
    }
    if (next.keepAudioDays != prevKeepDays || !next.keepAudio) unawaited(pruneAudio(next));
    final id = _connectedId;
    if (imuChanged && id != null) _subscribeImu(id);
    notifyListeners();
    if (next.apiConfigured && pendingCount > 0) {
      unawaited(flushPending());
    }
  }

  /// 删掉超过保留天数的录音（按日期文件夹删）。关掉「保存录音」时不删已有的，只是不再存新的。
  Future<void> pruneAudio(AppSettings s) async {
    try {
      final root = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'audio'));
      if (!await root.exists()) return;
      final cut = todayYmd(DateTime.now().subtract(Duration(days: s.keepAudioDays)));
      await for (final e in root.list()) {
        final name = p.basename(e.path);
        if (e is Directory && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(name) && name.compareTo(cut) <= 0) {
          await e.delete(recursive: true);
        }
      }
    } catch (_) {}
  }

  void setTab(String tab) {
    activeTab = tab;
    notifyListeners();
  }

  // ---------------- Offline Models & Speech Pipeline ----------------
  Future<void> refreshModelsAndStartSpeech() async {
    modelPaths = await modelManager.resolvePaths();
    if (modelPaths!.asrReady) {
      modelError = null;
      final docDir = await getApplicationDocumentsDirectory();
      final vpPath = p.join(docDir.path, 'voiceprint.json');
      try {
        await _speech.start(
          paths: modelPaths!,
          voiceprintPath: vpPath,
          voiceCheckEnabled: settings.voiceCheckEnabled,
          speakerThreshold: settings.speakerThreshold,
          wakeWords: settings.wakeWords,
          audioDir: p.join(docDir.path, 'audio'),
          keepAudio: settings.keepAudio,
        );
        unawaited(pruneAudio(settings));
      } catch (e) {
        modelError = '启动语音引擎失败：$e';
        asrReady = false;
      }
    } else {
      asrReady = false;
    }
    notifyListeners();
  }

  Future<void> downloadOfflineModels() async {
    if (downloadingModels) return;
    downloadingModels = true;
    modelError = null;
    downloadProgress = const ModelDownloadProgress(
      stage: '准备连接镜像源…',
      receivedBytes: 0,
      totalBytes: 0,
    );
    notifyListeners();
    try {
      await modelManager.downloadAll(
        onProgress: (prog) {
          downloadProgress = prog;
          notifyListeners();
        },
      );
      await refreshModelsAndStartSpeech();
    } catch (e) {
      modelError = '下载失败：$e';
    } finally {
      downloadingModels = false;
      downloadProgress = null;
      notifyListeners();
    }
  }

  // ---------------- BLE Connection ----------------
  Future<void> _startLink() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastDeviceId = prefs.getString('last_ble_device');
    } catch (_) {}
    _reconnect();
  }

  /// 有记住的吊坠：先直接连两次，之后直接连和扫描轮流来。
  void _reconnect() {
    final id = _lastDeviceId;
    if (id != null && (_reconnectAttempts == 0 || _reconnectAttempts.isOdd)) {
      debugPrint('TeletineLink try direct attempts=$_reconnectAttempts');
      linkState = 'scanning';
      notifyListeners();
      _connect(id);
    } else {
      debugPrint('TeletineLink try scan attempts=$_reconnectAttempts');
      _scanAndConnect();
    }
  }

  /// 扫描一定要按音频服务过滤：熄屏时安卓（尤其三星）会直接屏蔽不带过滤的扫描，
  /// 结果就是 app 在后台一直扫不到，一打开 app 才连上。固件的广播包里一直带着这个 UUID。
  void _scanAndConnect() {
    linkState = 'scanning';
    notifyListeners();
    _scanSub?.cancel();
    _scanTimeout?.cancel();
    _scanTimeout = Timer(const Duration(seconds: 25), () {
      _scanSub?.cancel();
      debugPrint('TeletineLink scan timeout (25s, nothing found)');
      if (_connectedId == null) _scheduleReconnect();
    });
    _scanSub = _ble
        .scanForDevices(withServices: [_audioService], scanMode: ScanMode.lowLatency)
        .listen(
      (d) {
        _scanTimeout?.cancel();
        _scanSub?.cancel();
        deviceName = d.name.isEmpty ? 'Omi' : d.name;
        _connect(d.id);
      },
      onError: (Object e) {
        _scanTimeout?.cancel();
        debugPrint('TeletineLink scan error ${e.runtimeType}: $e');
        _scheduleReconnect();
      },
    );
  }

  void _connect(String id) {
    _connSub?.cancel();
    _connSub = _ble
        .connectToDevice(id: id, connectionTimeout: const Duration(seconds: 12))
        .listen(
      (u) async {
        if (u.connectionState == DeviceConnectionState.connected) {
          _connectedId = id;
          audioConnectionEpoch++;
          _connectedAt = DateTime.now();
          sessionSecs = 0;
          lostPackets = 0;
          audioPackets = 0;
          audioBundles = bundledFrames = invalidBundles = 0;
          _opusBatch.clear();
          _resetAudioLink();
          decodedSamples = 0;
          lastRms = 0.0;
          _lastAudioSeq = null;
          _fragBuf.clear();
          _lastFragIdx = -1;
          linkState = 'connected';
          final dropped = _droppedAt;
          debugPrint('TeletineLink connected id=${id.substring(id.length - 5)} '
              'after=${dropped == null ? '-' : '${DateTime.now().difference(dropped).inSeconds}s'} '
              'attempts=$_reconnectAttempts');
          _droppedAt = null;
          _reconnectAttempts = 0;
          _reconnectTimer?.cancel();
          if (_lastDeviceId != id) {
            _lastDeviceId = id;
            unawaited(SharedPreferences.getInstance()
                .then((p) => p.setString('last_ble_device', id))
                .catchError((_) => false));
          }
          notifyListeners();
          try {
            await _ble.requestMtu(deviceId: id, mtu: 247);
          } catch (_) {}
          await _subscribeAll(id);
        } else if (u.connectionState == DeviceConnectionState.disconnected) {
          debugPrint('TeletineLink disconnected failure=${u.failure?.code.name ?? '-'} '
              '${u.failure?.message ?? ''}'.trim());
          _scheduleReconnect();
        }
      },
      onError: (Object e) {
        debugPrint('TeletineLink connect error ${e.runtimeType}: $e');
        _scheduleReconnect();
      },
    );
  }

  void _resetAudioLink() {
    _audioClock..stop()..reset();
    audioLink = AudioLink();
    _adaptive = false;
    _pttPressed = false;
    _retryPriorityAt = 0;
    _nextAudioLogMs = 5000;
    if (_recordingPtt) _speech.setPtt(false);
    _recordingPtt = false;
  }

  void _monitorAudio() {
    if (!_audioClock.isRunning) return;
    final elapsed = _audioClock.elapsedMilliseconds;
    final high = audioLink.measure(elapsed, decodedSamples, talking: _pttPressed);
    unawaited(_setPriority(high));
    if (elapsed >= _nextAudioLogMs) {
      _nextAudioLogMs = elapsed + 10000;
      debugPrint('TeletineBLE ms=$elapsed pcm=$decodedSamples '
          'lost=$lostPackets errors=$opusDecodeErrors invalid=$invalidBundles '
          'kbps=${audioLink.kbps} backlog=${audioLink.backlog} '
          'missing=${audioLink.missingFrames} high=${audioLink.high}');
    }
  }

  Future<void> _setPriority(bool high) async {
    final id = _connectedId;
    final link = audioLink;
    if (high && !link.high) link.markCongested();
    if (id == null || link.high == high || _changingPriority ||
        _audioClock.elapsedMilliseconds < _retryPriorityAt) {
      return;
    }
    _changingPriority = true;
    try {
      await _ble.requestConnectionPriority(
        deviceId: id,
        priority: high ? ConnectionPriority.highPerformance : ConnectionPriority.balanced,
      ).timeout(const Duration(seconds: 4));
      link.high = high;
      debugPrint('TeletineBLE highPriority=$high');
    } catch (_) {
      if (link == audioLink) _retryPriorityAt = _audioClock.elapsedMilliseconds + 5000;
    } finally {
      _changingPriority = false;
    }
  }

  Future<void> setAudioBatch(bool enabled) async {
    final epoch = audioConnectionEpoch;
    if (enabled) {
      try {
        await _writeAudioMode(2);
        if (epoch == audioConnectionEpoch) _adaptive = true;
        return;
      } catch (_) {
        if (epoch != audioConnectionEpoch) return;
      }
    }
    await _writeAudioMode(enabled ? 1 : 0);
    if (epoch == audioConnectionEpoch) {
      _adaptive = false;
      audioLink.resetStream();
    }
  }

  Future<void> _writeAudioMode(int mode) async {
    final id = _connectedId;
    if (id == null) throw StateError('Disconnected');
    await _ble.writeCharacteristicWithResponse(
        QualifiedCharacteristic(
          serviceId: _audioService,
          characteristicId: _audioFormat,
          deviceId: id,
        ),
        value: [0x54, 0x42, mode],
      ).timeout(const Duration(seconds: 25));
  }

  /// Software unbind for encrypted Teletine / Yuyin firmware so another phone/App can pair.
  Future<bool> unbindPendant() async {
    final id = _connectedId;
    if (id == null) return false;
    try {
      await _ble
          .writeCharacteristicWithResponse(
            QualifiedCharacteristic(
              serviceId: _ctrlService,
              characteristicId: _ctrlChar,
              deviceId: id,
            ),
            value: const [0x01],
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      return false;
    }
    _unbindPaused = true;
    _reconnectTimer?.cancel();
    _scanTimeout?.cancel();
    _lastDeviceId = null;
    unawaited(SharedPreferences.getInstance()
        .then((p) => p.remove('last_ble_device'))
        .catchError((_) => false));
    _scanSub?.cancel();
    _connSub?.cancel();
    _audioSub?.cancel();
    _buttonSub?.cancel();
    _imuSub?.cancel();
    _batteryTimer?.cancel();
    _connectedId = null;
    _connectedAt = null;
    _resetAudioLink();
    _battValley = null;
    _battPeak = null;
    _battRecentRaw.clear();
    _mvSmooth.clear();
    _mvPct = null;
    _powerSub?.cancel();
    _powerSub = null;
    powerStateKnown = false;
    firmwareVersion = null;
    batteryMillivolt = null;
    usbPower = false;
    bleEncrypted = false;
    imuActive = false;
    linkState = 'disconnected';
    notifyListeners();
    return true;
  }

  Future<void> _subscribeAll(String id) async {
    // Probe encrypted control characteristic first: on encrypted firmware this cleanly
    // triggers the OS system "Pair" dialog with a generous timeout before subscribing.
    bleEncrypted = false;
    try {
      final ctrl = await _ble
          .readCharacteristic(QualifiedCharacteristic(
            serviceId: _ctrlService,
            characteristicId: _ctrlChar,
            deviceId: id,
          ))
          .timeout(const Duration(seconds: 25));
      if (ctrl.isNotEmpty) {
        bleEncrypted = true;
        notifyListeners();
      }
    } catch (_) {
      // Legacy unencrypted firmware without 5975796E control service — continue normally.
    }
    if (_connectedId != id) return;

    // Negotiate TB2, then TB1, then legacy single frames.
    try {
      await setAudioBatch(true);
      debugPrint('TeletineBLE TB${_adaptive ? 2 : 1} accepted');
    } catch (_) {
      debugPrint('TeletineBLE legacy audio');
    }
    if (_connectedId != id) return;
    _audioSub?.cancel();
    _audioSub = _ble
        .subscribeToCharacteristic(QualifiedCharacteristic(
          serviceId: _audioService,
          characteristicId: _audioData,
          deviceId: id,
        ))
        .listen(_onAudioPacket, onError: (_) {});

    _buttonSub?.cancel();
    _buttonSub = _ble
        .subscribeToCharacteristic(QualifiedCharacteristic(
          serviceId: _buttonService,
          characteristicId: _buttonData,
          deviceId: id,
        ))
        .listen((data) {
          if (data.isEmpty) return;
          final state = data[0];
          if (state == 4) {
            _pttPressed = true;
            unawaited(_setPriority(true));
            if (!_adaptive) _updatePtt(true);
            HapticFeedback.lightImpact();
            heard = const HeardBanner(text: '◉ 录音中…', busy: true);
            notifyListeners();
          } else if (state == 5) {
            _pttPressed = false;
            if (!_adaptive) _updatePtt(false);
          }
        }, onError: (_) {});

    _subscribeImu(id);

    unawaited(_readFirmwareVersion(id));
    _subscribePower(id);

    _batteryTimer?.cancel();
    await _readBattery(id);
    _batteryTimer =
        Timer.periodic(const Duration(seconds: 30), (_) => _readBattery(id));
  }

  Future<void> _readFirmwareVersion(String id) async {
    try {
      final v = await _ble.readCharacteristic(QualifiedCharacteristic(
        serviceId: _disService,
        characteristicId: _disFirmware,
        deviceId: id,
      ));
      firmwareVersion = String.fromCharCodes(v).trim();
      debugPrint('TeletineLink firmware=$firmwareVersion');
      notifyListeners();
    } catch (_) {}
  }

  void _applyPower(List<int> v) {
    if (v.isEmpty) return;
    if (!powerStateKnown) unawaited(_restoreCharge());
    powerStateKnown = true;
    final chg = v[0] & 0x02 != 0, usb = v[0] & 0x01 != 0;
    if (chg != batteryCharging || usb != usbPower || !_powerLogged) {
      _powerLogged = true;
      debugPrint('TeletinePower usb=$usb charging=$chg mv=${v.length >= 3 ? v[1] | (v[2] << 8) : '-'}');
    }
    batteryCharging = chg;
    usbPower = usb;
    if (v.length >= 3) {
      final mv = v[1] | (v[2] << 8);
      batteryMillivolt = mv;
      if (mv > 2500 && mv < 4500) {
        // 这次连接第一次拿到电压：之前按固件百分比攒的窗口作废，免得两种算法混着平滑
        if (_mvSmooth.isEmpty) _battRecentRaw.clear();
        _mvPct = percentFromMv(_mvSmooth.add(mv));
      }
      unawaited(_battCsv.append(
        at: DateTime.now(),
        mv: mv,
        usb: usb,
        charging: chg,
        firmwarePct: _fwPct,
        shownPct: battery,
      ));
    }
    final wasStart = _charge.startAt;
    _charge.onPower(
      usb: v[0] & 0x01 != 0,
      charging: batteryCharging,
      shown: battery,
      raw: _battRaw,
      now: DateTime.now(),
    );
    if (_charge.startAt != wasStart) unawaited(_saveCharge());
    notifyListeners();
  }

  bool _powerLogged = false;
  bool _chargeRestored = false;
  Future<void> _restoreCharge() async {
    if (_chargeRestored) return;
    _chargeRestored = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString('charge_est');
      if (raw == null) return;
      // 重启前就在充：接着上次的起点算（插上前的电量比重启后读到的电压更准）
      _charge.restore(Map<String, Object?>.from(jsonDecode(raw) as Map), DateTime.now());
    } catch (_) {}
  }

  Future<void> _saveCharge() async {
    try {
      (await SharedPreferences.getInstance()).setString('charge_est', jsonEncode(_charge.toJson()));
    } catch (_) {}
  }

  String? _gattRefreshedFor;
  Future<void> _refreshGattAndResubscribe(String id) async {
    try {
      await _ble.clearGattCache(id);
      await _ble.discoverAllServices(id);
      final has = (await _ble.getDiscoveredServices(id)).any((sv) => sv.id == _powerService);
      final services = (await _ble.getDiscoveredServices(id)).map((sv) => sv.id.toString().substring(0, 8)).join(',');
      debugPrint('TeletinePower gatt cache cleared, power service ${has ? 'found' : 'still missing'} services=$services');
      if (has && _connectedId == id) _subscribePower(id);
    } catch (e) {
      debugPrint('TeletinePower gatt refresh failed: $e');
    }
  }

  void _subscribePower(String id) {
    _powerSub?.cancel();
    powerStateKnown = false;
    final q = QualifiedCharacteristic(
      serviceId: _powerService,
      characteristicId: _powerState,
      deviceId: id,
    );
    _powerLogged = false;
    _ble.readCharacteristic(q).then(_applyPower, onError: (Object e) {
      debugPrint('TeletinePower read failed: $e');
      // 刷了新固件后，手机可能还记着旧的服务列表（加密配对的设备安卓会缓存），
      // 新加的充电状态特征就「找不到」。清一次缓存、重新发现服务再订阅。
      if ('$e'.contains('not found') && _gattRefreshedFor != id) {
        _gattRefreshedFor = id;
        unawaited(_refreshGattAndResubscribe(id));
      }
    });
    _powerSub = _ble.subscribeToCharacteristic(q).listen(_applyPower,
        onError: (Object e) => debugPrint('TeletinePower subscribe failed: $e'));
  }

  Future<void> _readBattery(String id) async {
    try {
      final v = await _ble.readCharacteristic(QualifiedCharacteristic(
        serviceId: _batteryService,
        characteristicId: _batteryLevel,
        deviceId: id,
      ));
      if (v.isNotEmpty) {
        _fwPct = v[0].clamp(0, 100);
        // 有电压就按 4.2V 满电的曲线算；旧固件没有电压，只能用固件那张表
        final raw = _mvPct ?? _fwPct!;
        _battRecentRaw.add(raw);
        if (_battRecentRaw.length > 5) _battRecentRaw.removeAt(0);

        // 3-sample median to suppress single-sample BLE TX ADC dips/spikes
        final win = _battRecentRaw.length >= 3
            ? (_battRecentRaw.sublist(_battRecentRaw.length - 3)..sort())
            : (List<int>.from(_battRecentRaw)..sort());
        final smooth = win[win.length ~/ 2];

        _battValley = _battValley == null ? smooth : (smooth < _battValley! ? smooth : _battValley!);
        _battPeak = _battPeak == null ? smooth : (smooth > _battPeak! ? smooth : _battPeak!);

        // 新固件直接报充电状态；旧固件才靠「电量比最低点回升 >= 4%」去猜。
        // 只看平滑后的值：单次 ADC 跳变（蓝牙发射时电压抖动）不再让它误报充电。
        if (powerStateKnown) {
          // batteryCharging 由 _applyPower 设置
        } else if (!batteryCharging) {
          if (smooth - _battValley! >= 4) {
            batteryCharging = true;
            _battPeak = smooth;
          }
        } else {
          if (_battPeak! - smooth >= 2) {
            batteryCharging = false;
            _battValley = smooth;
          }
        }

        _battRaw = smooth;
        // 新固件：充电时按电流 × 时间估，充满显示 100%，拔掉后先稳几分钟（见 ChargeEstimator）
        final est = powerStateKnown
            ? _charge.display(raw: smooth, shown: battery, now: DateTime.now())
            : null;
        // Prevent tiny +1~2% upward ADC wobble while discharging
        final nextDisplay = est ??
            ((!batteryCharging && battery != null && smooth > battery! && smooth - battery! <= 2)
                ? battery!
                : smooth);

        battery = nextDisplay;
        // 每 30 秒读一次电量，但曲线只每 2 分钟（或充电状态变化时）存一个点
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - _lastBattSaveMs >= 115000 || batteryCharging != _lastBattSavedCharging) {
          _lastBattSaveMs = now;
          _lastBattSavedCharging = batteryCharging;
          debugPrint('TeletineBatt shown=$nextDisplay mvPct=$_mvPct fw=$_fwPct mv=$batteryMillivolt');
          await db.insertBattery(nextDisplay, charging: batteryCharging);
          batteryHistory = await db.loadBatteryHistory(hours: 48);
        }
        notifyListeners();
      }
    } catch (_) {}
  }

  void _scheduleReconnect({bool force = false}) {
    // 同一次掉线可能先后收到 disconnected 和 onError：已经排好下一次重试就别再排一次，
    // 否则退避次数被白白加两次，一下跳到 20、30 秒的长间隔
    final alreadyPending = !force && (_reconnectTimer?.isActive ?? false);
    _audioSub?.cancel();
    _buttonSub?.cancel();
    _imuSub?.cancel();
    _batteryTimer?.cancel();
    _connectedId = null;
    _connectedAt = null;
    _resetAudioLink();
    _battValley = null;
    _battPeak = null;
    _battRecentRaw.clear();
    _mvSmooth.clear();
    _mvPct = null;
    _powerSub?.cancel();
    _powerSub = null;
    powerStateKnown = false;
    firmwareVersion = null;
    batteryMillivolt = null;
    bleEncrypted = false;
    imuActive = false;
    linkState = 'disconnected';
    notifyListeners();
    if (_unbindPaused) return;
    if (_droppedAt == null) {
      _droppedAt = DateTime.now();
      debugPrint('TeletineLink dropped');
    }
    if (alreadyPending) {
      debugPrint('TeletineLink reconnect already scheduled, skip');
      return;
    }
    // 退避重试：一直 3 秒一次会撞上安卓「30 秒内最多开 5 次扫描」的限制，之后扫描静默失效。
    final delay = _reconnectDelays[_reconnectAttempts.clamp(0, _reconnectDelays.length - 1)];
    _reconnectAttempts++;
    _reconnectTimer?.cancel();
    debugPrint('TeletineLink retry in ${delay}s attempts=$_reconnectAttempts');
    _reconnectTimer = Timer(Duration(seconds: delay), () {
      if (_connectedId == null && !_unbindPaused) _reconnect();
    });
  }

  void manualReconnect() {
    _unbindPaused = false;
    _reconnectAttempts = 0;
    _scanSub?.cancel();
    _connSub?.cancel();
    _scheduleReconnect(force: true);
  }

  // ---------------- Audio & IMU Streams ----------------
  void _updatePtt(bool pressed) {
    if (_recordingPtt == pressed) return;
    _recordingPtt = pressed;
    _speech.setPtt(pressed);
  }

  void _queueLegacy(Uint8List frame) {
    _opusBatch.add((frame: frame, gap: 0, ptt: null));
  }

  void _onAudioPacket(List<int> data) {
    if (data.length <= 3) return;
    final seq = data[0] | (data[1] << 8);
    final frag = data[2];
    if (_lastAudioSeq != null) {
      final expected = (_lastAudioSeq! + 1) & 0xFFFF;
      if (seq != expected) {
        final gap = (seq - _lastAudioSeq! - 1) & 0xFFFF;
        if (gap < 200) lostPackets += gap;
        // Drop incomplete fragmented frame on packet loss
        if (_fragBuf.isNotEmpty) {
          _fragBuf.clear();
          _lastFragIdx = -1;
        }
      }
    }
    _lastAudioSeq = seq;
    if (!_audioClock.isRunning) _audioClock.start();
    audioPackets++;
    if (audioPackets == 100 || audioPackets == 500 || audioPackets % 3000 == 0) {
      debugPrint('TeletineBLE rx=$audioPackets bundles=$audioBundles '
          'frames=$bundledFrames invalid=$invalidBundles lost=$lostPackets '
          'decoded=$opusDecodedFrames errors=$opusDecodeErrors pcm=$decodedSamples '
          'kbps=${audioLink.kbps} backlog=${audioLink.backlog} '
          'missing=${audioLink.missingFrames} coverage=${audioLink.coverage}');
    }
    if (frag == adaptiveBundleMarker) {
      final packet = AdaptiveBundle.parse(data);
      if (packet == null) {
        invalidBundles++;
        return;
      }
      final gap = audioLink.accept(packet);
      if (gap == null) return;
      if (_fragBuf.isNotEmpty) _queueLegacy(_fragBuf.takeBytes());
      _lastFragIdx = -1;
      audioBundles++;
      bundledFrames += packet.frames.length;
      if (packet.backlog >= 12 || gap > 0) unawaited(_setPriority(true));
      for (var i = 0; i < packet.frames.length; i++) {
        _opusBatch.add((frame: packet.frames[i], gap: i == 0 ? gap : 0, ptt: packet.ptt));
      }
      return;
    }
    if (frag == opusBundleMarker) {
      // A complete legacy frame may precede the first bundle.
      if (_fragBuf.isNotEmpty) _queueLegacy(_fragBuf.takeBytes());
      _lastFragIdx = -1;
      final frames = decodeOpusBundle(data);
      if (frames == null) {
        invalidBundles++;
        return;
      }
      audioBundles++;
      bundledFrames += frames.length;
      frames.forEach(_queueLegacy);
      return;
    }
    final payload = data.sublist(3);
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // Omi BLE framing: frag == 0 starts a new Opus frame; frag > 0 continues the current frame
    if (frag == 0) {
      if (_fragBuf.isNotEmpty) {
        _queueLegacy(_fragBuf.takeBytes());
      }
      _fragBuf.add(payload);
      _lastFragIdx = 0;
      _lastFragMs = nowMs;
    } else if (_fragBuf.isNotEmpty && frag == _lastFragIdx + 1) {
      _fragBuf.add(payload);
      _lastFragIdx = frag;
      _lastFragMs = nowMs;
    } else {
      // Out-of-order orphan fragment
      _fragBuf.clear();
      _lastFragIdx = -1;
    }
  }

  Future<void> _flushOpusBatch() async {
    if (_decodingBatch) return;
    // Flush a complete pending frame if no continuation fragment arrived within 15 ms
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_fragBuf.isNotEmpty && (nowMs - _lastFragMs) >= 15) {
      _queueLegacy(_fragBuf.takeBytes());
      _lastFragIdx = -1;
    }
    if (_opusBatch.isEmpty) return;
    _decodingBatch = true;
    final batch = _opusBatch.toList();
    final link = audioLink;
    _opusBatch.clear();
    try {
      // Split at capture-time button edges, even when several seconds of
      // buffered speech arrive after the physical button was released.
      var start = 0;
      while (start < batch.length) {
        final first = batch[start];
        var end = start + 1;
        while (end < batch.length && batch[end].gap == 0 && batch[end].ptt == first.ptt) {
          end++;
        }
        final frames = [for (var i = start; i < end; i++) batch[i].frame];
        final pcm = replayGate.filter(await _opus.decodeBatch(frames));
        if (link != audioLink) return;
        start = end;
        if (first.gap > 0) {
          // A long outage only needs enough silence to close the VAD segment.
          _speech.feedPcm16(Int16List(first.gap.clamp(1, 50) * 320));
        }
        final pressed = first.ptt;
        if (pressed != null) _updatePtt(pressed);
        if (pcm.isEmpty) continue;
        decodedSamples += pcm.length;
        onLabPcm?.call(pcm);
        final rms = computeRms(pcm);
        lastRms = rms;
        _rmsAccum += rms;
        _rmsCount++;

        if (settings.imuCounting) {
          _slideDetector.feedAudio(pcm);
        } else {
          for (final h in _soundClicks.feed(pcm)) {
            slideLiveText = '刚刚听到：推牌（声音计数 · 置信 ${(h.conf * 100).round()}%）';
            unawaited(_recordSlideHit(h));
          }
        }
        _speech.feedPcm16(pcm);

        if (_enrollNeeded > 0 && !replayGate.muted) {
          _enrollSamples.addAll(pcm);
          _enrollNeeded -= pcm.length;
          if (_enrollNeeded <= 0) {
            _finishVoiceEnroll();
          }
        }
      }
    } finally {
      _decodingBatch = false;
    }
  }

  void _pushWaveBar() {
    final val = _rmsCount > 0 ? (_rmsAccum / _rmsCount) : 0.0;
    _rmsAccum = 0.0;
    _rmsCount = 0;
    waveHistory.removeAt(0);
    waveHistory.add(val);
    notifyListeners();
  }

  void _onImuPacket(List<int> raw) {
    final pkt = parseImuPacket(Uint8List.fromList(raw));
    if (pkt == null) return;
    if (!imuActive) {
      imuActive = true;
    }
    final hits = _slideDetector.feedImu(pkt);
    final live = _slideDetector.live;
    if (hits.isEmpty) {
      slideLiveText =
          '实时六轴：冲击 ${live.jerk.toStringAsFixed(2)}g · 陀螺 ${live.gyro.toStringAsFixed(0)}°/s';
      return;
    }
    for (final h in hits) {
      final cn =
          {'slide': '推牌', 'spin': '旋牌', 'slide_quiet': '轻推'}[h.kind] ?? h.kind;
      slideLiveText =
          '刚刚识别：$cn（置信 ${(h.conf * 100).round()}% · jerk ${h.jerk}g · gyro ${h.gyro}°/s）';
      unawaited(_recordSlideHit(h));
    }
    notifyListeners();
  }

  Future<void> _recordSlideHit(SlideHit h) async {
    await db.insertSlideHit(
      kind: h.kind,
      conf: h.conf,
      jerk: h.jerk,
      gyro: h.gyro,
    );
    slideToday = await db.loadTodaySlideBreakdown();
    slideDays = await db.loadSlideDays();
    notifyListeners();
  }

  // ---------------- Fidget Calibration ----------------
  void startSlideCalibration(String label) {
    if (!imuActive) {
      slideMetaText = '请先连接支持六轴 IMU 的吊坠';
      notifyListeners();
      return;
    }
    _slideDetector.startCalibration(label, secs: 15.0);
    slideCalibrating = true;
    slideCalibCountdown = 15;
    final hint = label == 'pos' ? '请自然推牌 / 旋牌 10~15 下' : '请敲键盘 / 说话 / 走路（不要推牌）';
    slideMetaText = '录入中：$hint… 15s';
    _calibTimer?.cancel();
    _calibTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      slideCalibCountdown--;
      if (slideCalibCountdown > 0) {
        slideMetaText = '录入中：$hint… ${slideCalibCountdown}s';
      } else {
        slideMetaText = '正在训练模型…';
        t.cancel();
      }
      notifyListeners();
    });
    notifyListeners();
  }

  Future<void> _checkSlideCalibration() async {
    if (!slideCalibrating) return;
    final res = await _slideDetector.checkCalibrationDone();
    if (res == null) return;
    _calibTimer?.cancel();
    slideCalibrating = false;
    slideMetaText =
        '录入完成：捕获 ${res.captured} 条（正 ${res.posTotal} / 负 ${res.negTotal}）';
    notifyListeners();
  }

  Future<void> resetSlideModel() async {
    await _fusionModel.reset();
    _refreshSlideMetaText();
    notifyListeners();
  }

  void _refreshSlideMetaText() {
    slideMetaText = _fusionModel.active
        ? '个人模型 ✓（正 ${_fusionModel.posCount} / 负 ${_fusionModel.negCount}）'
        : '默认物理模型（正 ${_fusionModel.posCount} / 负 ${_fusionModel.negCount}）';
  }

  // ---------------- Voiceprint Enrollment ----------------
  /// 最近一次录入的结果：null = 还没出结果（录音中或没录过）
  bool? lastEnrollOk;
  double? lastEnrollSpeechSecs;

  void startVoiceEnroll({bool append = false, int? seconds}) {
    if (enrollingVoice) return;
    lastEnrollOk = null;
    lastEnrollSpeechSecs = null;
    if (!speakerModelAvailable) {
      enrollStatusText = '请先下载声纹模型（ERes2Net / CAM++）';
      notifyListeners();
      return;
    }
    if (linkState != 'connected') {
      enrollStatusText = '请先连接吊坠再录入声纹';
      notifyListeners();
      return;
    }
    final durSecs = seconds ?? (append ? 10 : 15);
    enrollingVoice = true;
    _enrollAppend = append;
    enrollCountdown = durSecs;
    _enrollSamples.clear();
    _enrollNeeded = kSpeechSampleRate * durSecs;
    final prefix = append ? '追加补录' : '正在录入';
    enrollStatusText = '$prefix：对着吊坠自然说话… ${durSecs}s';
    _enrollTimer?.cancel();
    _enrollTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      enrollCountdown--;
      if (enrollCountdown > 0) {
        enrollStatusText = '$prefix：对着吊坠自然说话… ${enrollCountdown}s';
      } else {
        t.cancel();
        if (_enrollSamples.length < kSpeechSampleRate * 3) {
          enrollingVoice = false;
          _enrollNeeded = 0;
          _enrollSamples.clear();
          enrollStatusText = '录入失败：未收到足够音频（请检查蓝牙音频流）';
          lastEnrollOk = false;
        } else {
          _finishVoiceEnroll();
        }
      }
      notifyListeners();
    });
    notifyListeners();
  }

  void _finishVoiceEnroll() {
    _enrollTimer?.cancel();
    _enrollNeeded = 0;
    enrollStatusText = '提取人声并计算声纹…';
    notifyListeners();
    _speech.enrollVoiceprint(
      Int16List.fromList(_enrollSamples),
      append: _enrollAppend,
    );
    _enrollSamples.clear();
  }

  void clearVoiceprint() {
    _speech.clearVoiceprint();
    voiceEnrolled = false;
    voiceSampleCount = 0;
    voiceprintMismatch = false;
    enrollStatusText = '已清除声纹，可重新录入';
    notifyListeners();
  }

  /// 自动识别的语气不对时手动改（比如假声唱歌、小声叫人被认成「低落」）。
  /// 传 'NEUTRAL' 就是去掉语气标记；传 'SINGING' 标成在唱歌（不再算语气）。
  /// 从唱歌改回某种语气时，同时去掉唱歌/音乐标记。
  Future<void> correctTranscriptEmotion(TranscriptLine line, String emotion) async {
    final singing = emotion == 'SINGING';
    final wasMusic = line.event == 'BGM' || line.event == 'Singing';
    final newEmotion = singing ? 'NEUTRAL' : emotion;
    final newEvent = singing ? 'Singing' : (wasMusic ? null : line.event);
    if (line.id != null) {
      await db.updateTranscriptEmotion(line.id!, newEmotion,
          event: newEvent, setEvent: newEvent != line.event);
    }
    _patchLine(line, (old) => old.copyWith(emotion: newEmotion, event: newEvent, setEvent: true));
    notifyListeners();
  }

  Future<void> correctTranscriptSpeaker(
    TranscriptLine line, {
    required bool isMe,
    bool reinforceVoiceprint = false,
  }) async {
    // 改成「别人」：原声是当初误认成我才存下的，删掉，只留文字
    final dropAudio = !isMe && (line.audioPath ?? '').isNotEmpty;
    if (dropAudio) await deleteClip(line.audioPath!);
    if (line.id != null) {
      await db.updateTranscriptSpeaker(line.id!, me: isMe, clearAudio: dropAudio);
    }
    _patchLine(line, (old) => old.copyWith(me: isMe, clearAudio: dropAudio));
    if (isMe && reinforceVoiceprint && line.audioPath != null && line.audioPath!.isNotEmpty) {
      _speech.addVoiceSampleFromWav(line.audioPath!);
    }
    notifyListeners();
  }

  // ---------------- Speech Pipeline Events ----------------
  void _onSpeechEvent(SpeechEvent e) {
    final d = e.data;
    switch (e.type) {
      case 'ready':
        asrReady = true;
        speakerModelAvailable = d['speakerAvailable'] as bool? ?? false;
        diarizationAvailable = d['diarizationAvailable'] as bool? ?? false;
        speakerModelKind = d['speakerModelKind'] as String?;
        voiceEnrolled = d['enrolled'] as bool? ?? false;
        voiceSampleCount = (d['voiceSamples'] as num?)?.toInt() ?? 0;
        voiceprintMismatch = d['voiceMismatch'] as bool? ?? false;
        if (voiceprintMismatch) {
          enrollStatusText = '已切换至 $speakerModelLabel 声纹模型，请重新录入 15 秒声音';
        }
        modelError = null;
        notifyListeners();
        break;
      case 'error':
        asrReady = false;
        modelError = d['message'] as String?;
        notifyListeners();
        break;
      case 'enroll':
        enrollingVoice = false;
        lastEnrollOk = d['ok'] == true;
        lastEnrollSpeechSecs = (d['speechSecs'] as num?)?.toDouble();
        if (d['ok'] == true) {
          voiceEnrolled = true;
          voiceprintMismatch = false;
          voiceSampleCount = (d['totalSamples'] as num?)?.toInt() ??
              (d['segments'] as num?)?.toInt() ??
              1;
          final appended = d['appended'] == true;
          final speechSecs = d['speechSecs'];
          enrollStatusText = appended
              ? '已追加声纹 ✓（$speakerModelLabel · 共 $voiceSampleCount 个样本）'
              : '声纹已录入 ✓（$speakerModelLabel · ${speechSecs ?? ''}s 纯人声 / $voiceSampleCount 样本）';
        } else {
          enrollStatusText = '录入失败：${d['error'] ?? '未知错误'}';
        }
        notifyListeners();
        break;
      case 'voiceprintUpdated':
        if (d['ok'] == false) {
          enrollStatusText = '强化声纹失败：${d['error'] ?? ''}';
        } else {
          voiceEnrolled = d['enrolled'] as bool? ?? voiceEnrolled;
          voiceSampleCount = (d['voiceSamples'] as num?)?.toInt() ?? voiceSampleCount;
          voiceprintMismatch = d['voiceMismatch'] as bool? ?? false;
          if (voiceEnrolled) {
            enrollStatusText = '已强化声纹 ✓（$speakerModelLabel · 共 $voiceSampleCount 个样本）';
          }
        }
        notifyListeners();
        break;
      case 'wake':
        HapticFeedback.mediumImpact();
        final preview = d['preview'] as String? ?? '正在听…';
        heard = HeardBanner(
          time: d['time'] as String?,
          text: preview,
          busy: true,
        );
        notifyListeners();
        unawaited(_showNotification(
          id: 9001,
          title: '听到了',
          body: preview,
        ));
        break;
      case 'transcript':
        final line = TranscriptLine(
          day: todayYmd(),
          time: d['time'] as String? ?? nowHms(),
          text: d['text'] as String? ?? '',
          score: (d['score'] as num?)?.toDouble(),
          me: d['me'] as bool? ?? true,
          dropReason: d['drop'] as String?,
          wake: d['wake'] as bool? ?? false,
          cont: d['cont'] as bool? ?? false,
          ptt: d['ptt'] as bool? ?? false,
          secs: (d['secs'] as num?)?.toDouble() ?? 0.0,
          audioPath: d['audio'] as String?,
          emotion: d['emotion'] as String?,
          event: d['event'] as String?,
        );
        unawaited(_saveTranscript(line));
        break;
      case 'wake_rejected':
        // 只记分数和原因，不记内容
        debugPrint('TeletineCmd wake rejected score=${(d['score'] as num?)?.toStringAsFixed(3) ?? '-'} '
            'reason=${d['reason'] ?? 'not_me'}${d['chars'] == null ? '' : ' chars=${d['chars']}'}');
        break;
      case 'command':
        final said = d['said'] as String? ?? '';
        final score = (d['score'] as num?)?.toDouble();
        final me = d['me'] as bool? ?? true;
        final ptt = d['ptt'] as bool? ?? false;
        final ctx = d['context'] as String? ?? '';
        if (!me) {
          heard = HeardBanner(
            time: nowHms().substring(0, 5),
            text: said,
            rejected: true,
            score: score,
          );
          notifyListeners();
          return;
        }
        unawaited(_organizeCommand(
          said: said,
          score: score,
          context: ctx,
          source: ptt ? 'ptt' : 'wake',
        ));
        break;
      case 'passive':
        if (settings.passiveEnabled) {
          final txt = d['text'] as String? ?? '';
          if (txt.length >= 4) {
            _passiveQueue.add(txt);
            _passiveContext = d['context'] as String? ?? '';
          }
        }
        break;
    }
  }

  Future<void> _saveTranscript(TranscriptLine line) async {
    final saved = await db.insertTranscript(line);
    transcripts.add(saved);
    if (transcripts.length > 300) transcripts.removeAt(0);
    if (_trViewKey != null &&
        transcriptVisible(saved, speaker: settings.trSpeaker, lite: settings.trLite)) {
      trView.add(saved);
    }
    notifyListeners();
  }

  /// 改一句（语气 / 说话人）时，内存里两份列表一起改。
  void _patchLine(TranscriptLine line, TranscriptLine Function(TranscriptLine old) f) {
    bool same(TranscriptLine t) =>
        (line.id != null && t.id == line.id) ||
        (t.day == line.day && t.time == line.time && t.text == line.text);
    for (final list in [transcripts, trView]) {
      final idx = list.indexWhere(same);
      if (idx >= 0) list[idx] = f(list[idx]);
    }
  }

  // ---------------- 转写页：按过滤条件分页 ----------------
  /// 转写页看到的句子（旧→新）。按「全部 / 自己 / 别人 / 省流版」从库里取，
  /// 音乐和背景声不再占「自己」那一栏的额度；滑到底能继续往前翻。
  List<TranscriptLine> trView = [];
  bool trViewEnd = false;
  bool trViewLoading = false;
  String? _trViewKey;
  static const _trPageSize = 300;

  /// 转写页每次 build 调一下：过滤条件变了就重新从库里取。
  void ensureTranscriptView() {
    final key = '${settings.trSpeaker}|${settings.trLite}';
    if (key == _trViewKey) return;
    _trViewKey = key;
    trView = [];
    trViewEnd = false;
    scheduleMicrotask(() => loadOlderTranscripts(key: key));
  }

  Future<void> loadOlderTranscripts({String? key}) async {
    key ??= _trViewKey;
    if (key == null || trViewLoading || trViewEnd) return;
    trViewLoading = true;
    notifyListeners();
    try {
      final speaker = settings.trSpeaker, lite = settings.trLite;
      final got = <TranscriptLine>[];
      var before = trView.isEmpty ? null : trView.first.id;
      var end = false;
      // 库里先粗筛，再用和界面一样的规则细筛；不够一页就接着往前取
      for (var round = 0; round < 6 && got.length < _trPageSize; round++) {
        final rows = await db.loadTranscriptPage(
          beforeId: before,
          limit: _trPageSize,
          speaker: speaker,
          lite: lite,
        );
        got.addAll(rows.where((t) => transcriptVisible(t, speaker: speaker, lite: lite)));
        if (rows.length < _trPageSize) {
          end = true;
          break;
        }
        before = rows.last.id;
      }
      if (key != _trViewKey) return;
      final have = {for (final t in trView) t.id};
      trView = [...got.reversed.where((t) => !have.contains(t.id)), ...trView];
      trViewEnd = end;
    } catch (_) {
      // 库读不出来时退回内存里最近的那些，至少不空着
      if (key == _trViewKey) {
        trView = transcripts
            .where((t) => transcriptVisible(t, speaker: settings.trSpeaker, lite: settings.trLite))
            .toList();
        trViewEnd = true;
      }
    } finally {
      trViewLoading = false;
      notifyListeners();
    }
  }

  Future<void> _organizeCommand({
    required String said,
    double? score,
    String context = '',
    String source = 'wake',
  }) async {
    final quick = parseQuickCommand(said);
    if (quick != null) {
      final reply = quick == QuickCommand.undo
          ? await undoLast()
          : await _deleteLastSpoken();
      _reply(reply, said: said, score: score);
      return;
    }

    heard = HeardBanner(
      time: nowHms().substring(0, 5),
      text: said,
      busy: true,
      score: score,
    );
    _llmBusy = true;
    notifyListeners();

    final out = await organizer.runCommand(
      said: said,
      settings: settings,
      context: context,
      source: source,
    );
    _llmBusy = false;
    final item = out.item;
    String? reply;
    switch (out.action) {
      case 'complete':
        _undo = (label: '完成「${item.text}」', run: () => organizer.undoTaskCompletion(item, items));
        reply = '「${item.text}」勾掉啦。';
      case 'archive':
        _undo = (label: '归档「${item.text}」', run: () => organizer.setArchived(item, false));
        reply = '「${item.text}」收进归档了。';
      case 'delete':
        _undo = (label: '删除「${item.text}」', run: () => db.restoreItem(item));
        reply = '删掉了「${item.text}」。说「饼饼撤销」能找回来。';
      case 'add':
        _undo = (label: '新记的「${item.text}」', run: () => db.trashItem(item));
      default:
        _undo = null; // 合并修改：改回去要看历史，先不支持撤销
    }
    items = await db.loadItems();
    pendingCompletions = await _loadActivePendingCompletions();
    if (out.action == 'add' || out.action == 'merge') {
      freshItemId = item.id;
      activeTab = item.kind == 'pending' ? 'memo' : item.kind;
    }
    heard = HeardBanner(
      time: nowHms().substring(0, 5),
      text: said,
      busy: false,
      score: score,
    );
    if (reply != null) {
      _reply(reply, said: said, score: score);
      return;
    }
    notifyListeners();

    if (item.kind != 'pending') {
      final label = kKindLabels[item.kind] ?? '条目';
      await _showNotification(
        id: 9001,
        title: '记好了 · $label',
        body: item.text,
      );
    } else {
      await _showNotification(
        id: 9001,
        title: '已暂存（待整理）',
        body: item.text,
      );
    }
  }

  void _reply(String reply, {required String said, double? score}) {
    commandReply = reply;
    commandReplySeq++;
    heard = HeardBanner(time: nowHms().substring(0, 5), text: said, score: score);
    notifyListeners();
    unawaited(_showNotification(id: 9001, title: '饼饼', body: reply));
  }

  /// 「删掉刚才那条」：删最近一条语音或手动记下的。
  Future<String> _deleteLastSpoken() async {
    final candidates = items
        .where((i) => i.kind != 'log' || i.completes == null)
        .where((i) => i.source != 'passive')
        .toList();
    RingItem? target;
    if (freshItemId != null) {
      for (final i in candidates) {
        if (i.id == freshItemId) target = i;
      }
    }
    target ??= candidates.isEmpty ? null : candidates.last;
    if (target == null) return '没找到刚记的那条。';
    await trashItem(target);
    return '删掉了「${target.text}」。说「饼饼撤销」能找回来。';
  }

  /// 撤销上一步，返回饼饼要说的话。
  Future<String> undoLast() async {
    final u = _undo;
    if (u == null) return '没有可以撤销的了。';
    _undo = null;
    await u.run();
    items = await db.loadItems();
    pendingCompletions = await _loadActivePendingCompletions();
    notifyListeners();
    return '撤销了：${u.label}。';
  }

  /// Manual quick capture right from the app (useful when testing without pendant or jotting a flash note)
  Future<void> captureManualText(String text) async {
    final clean = text.trim();
    if (clean.isEmpty) return;
    await _organizeCommand(said: clean, source: 'manual');
  }

  Future<void> _flushPassive() async {
    if (_passiveQueue.isEmpty || !settings.passiveEnabled || !settings.apiConfigured) {
      return;
    }
    final batch = _passiveQueue.join('\n');
    final ctx = _passiveContext;
    _passiveQueue.clear();
    final created = await organizer.handlePassive(
      text: batch,
      settings: settings,
      context: ctx,
    );
    if (created.isNotEmpty) {
      items = await db.loadItems();
      pendingCompletions = await _loadActivePendingCompletions();
      freshItemId = created.last.id;
      notifyListeners();
      for (final item in created) {
        await _showNotification(
          id: 9100 + (item.id % 500),
          title: '自动记下 · ${kKindLabels[item.kind] ?? ''}',
          body: item.text,
        );
      }
    }
  }

  Future<void> flushPending() async {
    if (_llmBusy || !settings.apiConfigured) return;
    _llmBusy = true;
    notifyListeners();
    try {
      await organizer.processPending(settings);
      items = await db.loadItems();
      pendingCompletions = await _loadActivePendingCompletions();
    } finally {
      _llmBusy = false;
      notifyListeners();
    }
  }

  // ---------------- Item CRUD ----------------
  Future<void> toggleItemDone(RingItem task) async {
    await organizer.toggleDone(task, items);
    items = await db.loadItems();
    pendingCompletions = await _loadActivePendingCompletions();
    notifyListeners();
  }

  Future<void> confirmPendingCompletion(PendingCompletion p) async {
    await organizer.confirmPendingCompletion(p, items);
    items = await db.loadItems();
    pendingCompletions = await _loadActivePendingCompletions();
    notifyListeners();
  }

  Future<void> dismissPendingCompletion(String id) async {
    await organizer.dismissPendingCompletion(id);
    pendingCompletions = await _loadActivePendingCompletions();
    notifyListeners();
  }

  Future<void> undoTaskCompletion(RingItem task) async {
    await organizer.undoTaskCompletion(task, items);
    items = await db.loadItems();
    pendingCompletions = await _loadActivePendingCompletions();
    notifyListeners();
  }

  RingItem? linkedCompletionLogFor(RingItem item) {
    if (item.kind != 'task') return null;
    for (var i = items.length - 1; i >= 0; i--) {
      if (items[i].kind == 'log' && items[i].completes == item.id) {
        return items[i];
      }
    }
    return null;
  }

  RingItem? linkedTaskFor(RingItem item) {
    if (item.completes == null) return null;
    for (final i in items) {
      if (i.id == item.completes && i.kind == 'task') return i;
    }
    return null;
  }

  Future<void> updateLinkedLogText(RingItem log, String newText) async {
    final clean = newText.trim();
    if (clean.isEmpty || clean == log.text) return;
    await organizer.editItem(log, text: clean, kind: 'log');
    items = await db.loadItems();
    notifyListeners();
  }

  Future<void> resetAllRecords({
    bool clearSlides = false,
    bool clearVoiceprintToo = false,
  }) async {
    await db.clearAllRecords(clearSlides: clearSlides);
    try {
      final audioRoot = Directory(
        p.join((await getApplicationDocumentsDirectory()).path, 'audio'),
      );
      if (await audioRoot.exists()) {
        await audioRoot.delete(recursive: true);
      }
    } catch (_) {}
    _passiveQueue.clear();
    _passiveContext = '';
    freshItemId = null;
    heard = HeardBanner(
      text: '对吊坠说「${settings.primaryWakeWord}」，再说想记的事。',
      isDefault: true,
    );
    if (clearVoiceprintToo) {
      clearVoiceprint();
    }
    await reloadAllData();
  }

  /// 删除都是软删除：进回收站，30 天内能找回。
  Future<void> deleteItem(int id) async {
    final idx = items.indexWhere((i) => i.id == id);
    if (idx < 0) return;
    await trashItem(items[idx]);
  }

  Future<void> trashItem(RingItem item) async {
    await db.trashItem(item);
    _undo = (label: '删除「${item.text}」', run: () => db.restoreItem(item));
    if (freshItemId == item.id) freshItemId = null;
    items = await db.loadItems();
    notifyListeners();
  }

  Future<void> restoreItem(RingItem item) async {
    await db.restoreItem(item);
    items = await db.loadItems();
    notifyListeners();
  }

  Future<List<TrashedItem>> loadTrash() => db.loadTrash();

  Future<void> purgeTrash({int? trashId}) => db.purgeTrash(trashId: trashId);

  Future<void> setMemoArchived(RingItem memo, bool archived) async {
    await organizer.setArchived(memo, archived);
    _undo = archived
        ? (label: '归档「${memo.text}」', run: () => organizer.setArchived(memo, false))
        : null;
    items = await db.loadItems();
    notifyListeners();
  }

  Future<void> editItem(
    RingItem item, {
    required String text,
    required String kind,
    String? when,
    String? repeat,
  }) async {
    await organizer.editItem(
      item,
      text: text,
      kind: kind,
      when: when,
      repeat: repeat,
    );
    items = await db.loadItems();
    freshItemId = item.id;
    activeTab = kind;
    notifyListeners();
  }

  Future<void> _showNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    if (!settings.notifyEnabled) return;
    try {
      await _notes.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'otolith_items',
            'Teletine 记录通知',
            icon: 'ic_stat_teletine',
            largeIcon: DrawableResourceAndroidBitmap('ic_teletine_notification_large'),
            importance: Importance.high,
            priority: Priority.high,
            enableVibration: true,
            // 锁屏默认不露出转写内容；解锁后可见（手表仍按系统设置同步）。
            visibility: NotificationVisibility.private,
          ),
        ),
      );
    } catch (_) {}
  }

  bool get llmBusy => _llmBusy;

  @override
  void dispose() {
    for (final s in [_scanSub, _connSub, _audioSub, _buttonSub, _imuSub, _speechSub, _powerSub]) {
      s?.cancel();
    }
    for (final t in [
      _tick100ms,
      _secTimer,
      _batteryTimer,
      _passiveTimer,
      _pendingTimer,
      _enrollTimer,
      _calibTimer,
      _reconnectTimer,
      _scanTimeout,
    ]) {
      t?.cancel();
    }
    _speech.dispose();
    _opus.release();
    super.dispose();
  }
}
