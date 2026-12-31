import AVFoundation
import Flutter
import MediaToolbox

/// iOS 全套音效引擎（均衡器/低音/人声/高音/环绕宽度/混响/限幅）。
///
/// just_audio 在 iOS 走 AVPlayer/AVQueuePlayer，没有公开的 DSP 插入点，
/// 这里用 method swizzling 拦截 `replaceCurrentItem(with:)` 与
/// `AVQueuePlayer.insert(_:after:)`，给每个 AVPlayerItem 的音频轨挂
/// AVMutableAudioMix + MTAudioProcessingTap，在 tap 回调里对 Float32 PCM
/// 做实时处理。tap 始终挂着，参数关闭/全平直时直通，开关即时生效不用重挂。
///
/// 参数由 Dart 经 `shiyin_music/audio_effects` 通道的
/// `configureIOSEffects` 下发（与响度分析共用同一通道名，handler 在
/// 本文件统一注册，响度方法转发 LoudnessChannel.handle，避免同名通道
/// 后注册覆盖先注册把响度处理冲掉）。
enum AudioEffectsEngine {
  // MARK: - 参数快照（双缓冲无锁交换）

  /// 一次下发的完整参数。主线程写入非活跃槽后翻转索引，tap 线程只读
  /// 活跃槽——不加锁、不分配（eqGainDb 数组在主线程构造，tap 侧拷贝
  /// 结构体只是引用计数 +1）。
  struct Params {
    var version: Int = 0
    var enabled: Bool = false
    var eqEnabled: Bool = false
    /// 10 段 EQ 增益（dB，Dart 侧毫贝尔已换算）。
    var eqGainDb: [Double] = Array(repeating: 0, count: 10)
    var bassEnabled: Bool = false
    /// 低音强度 0..1 → low-shelf 0..+12dB。
    var bassStrength: Double = 0
    var surroundEnabled: Bool = false
    /// 环绕强度 0..1。
    var surroundStrength: Double = 0
    /// 立体声宽度 0..1（与环绕同语义独立下发，取两者较大者生效）。
    var widthStrength: Double = 0
    /// 人声强度 -1..1 → 2.5kHz peaking -6..+9dB。
    var vocalStrength: Double = 0
    /// 高音/清晰度 -1..1 → 8kHz high-shelf -6..+9dB。
    var trebleStrength: Double = 0
    /// 混响量 0..1 → wet 0..0.5。
    var reverbStrength: Double = 0
  }

  private static var snapshots: [Params] = [Params(), Params()]
  private static var activeIndex: Int = 0
  private static var versionCounter: Int = 0

  /// tap 线程读取当前参数快照。
  fileprivate static var currentParams: Params {
    snapshots[activeIndex]
  }

  /// 主线程更新参数（channel 回调保证在主线程）。
  private static func updateParams(_ params: Params) {
    versionCounter += 1
    var next = params
    next.version = versionCounter
    let inactive = 1 - activeIndex
    snapshots[inactive] = next
    activeIndex = inactive
  }

  // MARK: - 注册入口

  /// 装 swizzle + 注册通道。AppDelegate 在 LoudnessChannel 注册之后调用：
  /// 同名通道以最后注册的 handler 为准，本 handler 处理
  /// `configureIOSEffects` 并把响度方法转发给 LoudnessChannel。
  static func register(with messenger: FlutterBinaryMessenger) {
    _ = installSwizzles
    let channel = FlutterMethodChannel(
      name: "shiyin_music/audio_effects",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "configureIOSEffects":
        let args = call.arguments as? [String: Any] ?? [:]
        updateParams(parseParams(args))
        result(true)
      case "analyzeLoudness", "cancelLoudnessAnalysis":
        LoudnessChannel.handle(call, result: result, channel: channel)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func parseParams(_ args: [String: Any]) -> Params {
    func bool(_ key: String) -> Bool { (args[key] as? Bool) ?? false }
    func double(_ key: String) -> Double {
      ((args[key] as? NSNumber)?.doubleValue) ?? 0
    }
    var params = Params()
    params.enabled = bool("enabled")
    params.eqEnabled = bool("eqEnabled")
    // eqLevels 为毫贝尔整数数组，换算 dB 并钳到 ±12。
    let levels = (args["eqLevels"] as? [Any]) ?? []
    params.eqGainDb = (0..<10).map { index in
      guard index < levels.count,
        let millibels = (levels[index] as? NSNumber)?.doubleValue
      else { return 0 }
      return min(12, max(-12, millibels / 100))
    }
    params.bassEnabled = bool("bassEnabled")
    params.bassStrength = min(1, max(0, double("bassStrength")))
    params.surroundEnabled = bool("surroundEnabled")
    params.surroundStrength = min(1, max(0, double("surroundStrength")))
    params.widthStrength = min(1, max(0, double("widthStrength")))
    params.vocalStrength = min(1, max(-1, double("vocalStrength")))
    params.trebleStrength = min(1, max(-1, double("trebleStrength")))
    params.reverbStrength = min(1, max(0, double("reverbStrength")))
    return params
  }

  // MARK: - Swizzling

  private static let installSwizzles: Void = {
    swizzle(
      AVPlayer.self,
      #selector(AVPlayer.replaceCurrentItem(with:)),
      #selector(AVPlayer.shiyin_replaceCurrentItem(with:))
    )
    swizzle(
      AVQueuePlayer.self,
      #selector(AVQueuePlayer.insert(_:after:)),
      #selector(AVQueuePlayer.shiyin_insert(_:after:))
    )
  }()

  private static func swizzle(
    _ cls: AnyClass,
    _ original: Selector,
    _ replacement: Selector
  ) {
    guard let originalMethod = class_getInstanceMethod(cls, original),
      let replacementMethod = class_getInstanceMethod(cls, replacement)
    else { return }
    method_exchangeImplementations(originalMethod, replacementMethod)
  }

  // MARK: - 给 AVPlayerItem 挂 tap

  private static var attachedKey: UInt8 = 0

  /// KVO 观察 token 持有者：挂上或失败后立即 invalidate，
  /// 避免轨道迟到超过轮询窗口时整首挂不上音效。
  private final class ObservationHolder {
    var tokens: [NSKeyValueObservation] = []
    func invalidateAll() {
      tokens.forEach { $0.invalidate() }
      tokens.removeAll()
    }
  }

  /// 给 item 的音频轨挂 audioMix+tap，同一 item 只挂一次。
  /// KVO 观察 item.status 与 item.tracks（.initial 立即回调一次）：
  /// readyToPlay 且音频轨非空才挂，挂上立即 invalidate；
  /// token 存在 item 的 associated object 上随 item 释放。
  fileprivate static func attach(to item: AVPlayerItem?) {
    guard let item = item else { return }
    if objc_getAssociatedObject(item, &attachedKey) != nil { return }
    let holder = ObservationHolder()
    objc_setAssociatedObject(
      item, &attachedKey, holder, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    // 催 asset 异步加载轨道，KVO 回调负责等就绪。
    item.asset.loadValuesAsynchronously(forKeys: ["tracks"]) {}
    let check: () -> Void = { [weak item, weak holder] in
      guard let item = item, let holder = holder else { return }
      // 回调可能不在主队列，挂 audioMix 统一切回主队列。
      DispatchQueue.main.async {
        guard (objc_getAssociatedObject(item, &attachedKey)
          as? ObservationHolder) === holder
        else { return }
        if item.status == .failed {
          holder.invalidateAll()
          objc_setAssociatedObject(
            item, &attachedKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
          )
          return
        }
        let tracks = item.asset.tracks(withMediaType: .audio)
        guard item.status == .readyToPlay, !tracks.isEmpty else { return }
        holder.invalidateAll()
        applyAudioMix(to: item, tracks: tracks)
      }
    }
    holder.tokens = [
      item.observe(\.status, options: [.initial]) { _, _ in check() },
      item.observe(\.tracks, options: [.initial]) { _, _ in check() },
    ]
  }

  private static func applyAudioMix(
    to item: AVPlayerItem,
    tracks: [AVAssetTrack]
  ) {
    let mix = AVMutableAudioMix()
    // 保留既有 inputParameters 的音量等设置，只补挂 tap。
    let existing = item.audioMix?.inputParameters ?? []
    var parameters: [AVMutableAudioMixInputParameters] = []
    for track in tracks {
      let input: AVMutableAudioMixInputParameters
      if let old = existing.first(where: { $0.trackID == track.trackID }),
        let copy = old.mutableCopy() as? AVMutableAudioMixInputParameters
      {
        input = copy
      } else {
        input = AVMutableAudioMixInputParameters(track: track)
      }
      if let tap = makeTap() {
        input.audioTapProcessor = tap
      }
      parameters.append(input)
    }
    // 非音频轨的既有参数原样保留，避免冲掉 just_audio 可能的设置。
    for old in existing
    where !tracks.contains(where: { $0.trackID == old.trackID }) {
      if let copy = old.mutableCopy() as? AVMutableAudioMixInputParameters {
        parameters.append(copy)
      }
    }
    mix.inputParameters = parameters
    item.audioMix = mix
  }

  private static func makeTap() -> MTAudioProcessingTap? {
    let context = TapContext()
    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      clientInfo: Unmanaged.passRetained(context).toOpaque(),
      init: tapInit,
      finalize: tapFinalize,
      prepare: tapPrepare,
      unprepare: tapUnprepare,
      process: tapProcess
    )
    var tap: MTAudioProcessingTap?
    let status = MTAudioProcessingTapCreate(
      kCFAllocatorDefault,
      &callbacks,
      kMTAudioProcessingTapCreationFlag_PostEffects,
      &tap
    )
    if status != noErr || tap == nil {
      // 创建失败手动释放 context（finalize 不会被调用）。
      Unmanaged.passUnretained(context).release()
      return nil
    }
    return tap
  }
}

// MARK: - Swizzle 替换方法

extension AVPlayer {
  @objc dynamic func shiyin_replaceCurrentItem(with item: AVPlayerItem?) {
    AudioEffectsEngine.attach(to: item)
    // 交换后此调用即原实现。
    shiyin_replaceCurrentItem(with: item)
  }
}

extension AVQueuePlayer {
  @objc dynamic func shiyin_insert(
    _ item: AVPlayerItem,
    after afterItem: AVPlayerItem?
  ) {
    AudioEffectsEngine.attach(to: item)
    shiyin_insert(item, after: afterItem)
  }
}

// MARK: - Tap C 回调

/// 每个 tap 一份的 DSP 状态容器，经 clientInfo 以 retained 方式传入，
/// finalize 时释放。
private final class TapContext {
  let processor = DSPProcessor()
}

private func tapInit(
  _ tap: MTAudioProcessingTap,
  _ clientInfo: UnsafeMutableRawPointer?,
  _ tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) {
  tapStorageOut.pointee = clientInfo
}

private func tapFinalize(_ tap: MTAudioProcessingTap) {
  let storage = MTAudioProcessingTapGetStorage(tap)
  Unmanaged<TapContext>.fromOpaque(storage).release()
}

private func tapPrepare(
  _ tap: MTAudioProcessingTap,
  _ maxFrames: CMItemCount,
  _ processingFormat: UnsafePointer<AudioStreamBasicDescription>
) {
  let context = Unmanaged<TapContext>.fromOpaque(
    MTAudioProcessingTapGetStorage(tap)
  ).takeUnretainedValue()
  context.processor.prepare(format: processingFormat.pointee)
}

private func tapUnprepare(_ tap: MTAudioProcessingTap) {
  // 状态保留：同一 item 暂停/续播会反复 prepare/unprepare，清状态会让
  // 混响尾巴与滤波历史断掉；格式变化由 prepare 侧处理。
}

private func tapProcess(
  _ tap: MTAudioProcessingTap,
  _ numberFrames: CMItemCount,
  _ flags: MTAudioProcessingTapFlags,
  _ bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
  _ numberFramesOut: UnsafeMutablePointer<CMItemCount>,
  _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
) {
  let status = MTAudioProcessingTapGetSourceAudio(
    tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut
  )
  guard status == noErr, numberFramesOut.pointee > 0 else { return }
  let context = Unmanaged<TapContext>.fromOpaque(
    MTAudioProcessingTapGetStorage(tap)
  ).takeUnretainedValue()
  context.processor.process(
    bufferList: bufferListInOut,
    frames: Int(numberFramesOut.pointee)
  )
}

// MARK: - DSP

private struct BiquadCoeffs {
  var b0: Double = 1
  var b1: Double = 0
  var b2: Double = 0
  var a1: Double = 0
  var a2: Double = 0
}

private struct BiquadState {
  var x1: Float = 0
  var x2: Float = 0
  var y1: Float = 0
  var y2: Float = 0
}

/// Freeverb 风格 comb：带低通阻尼的反馈延迟线。
private final class CombFilter {
  private var buffer: [Float]
  private var index = 0
  private var filterStore: Float = 0
  var feedback: Float = 0.82
  var damp: Float = 0.2

  init(size: Int) {
    buffer = Array(repeating: 0, count: max(1, size))
  }

  func reset() {
    for i in buffer.indices { buffer[i] = 0 }
    filterStore = 0
  }

  @inline(__always)
  func process(_ input: Float) -> Float {
    let output = buffer[index]
    filterStore = output * (1 - damp) + filterStore * damp
    var next = input + filterStore * feedback
    if next > -1e-15 && next < 1e-15 { next = 0 }  // 防 denormal 拖慢
    buffer[index] = next
    index += 1
    if index >= buffer.count { index = 0 }
    return output
  }
}

/// Freeverb 风格 allpass。
private final class AllpassFilter {
  private var buffer: [Float]
  private var index = 0
  var feedback: Float = 0.5

  init(size: Int) {
    buffer = Array(repeating: 0, count: max(1, size))
  }

  func reset() {
    for i in buffer.indices { buffer[i] = 0 }
  }

  @inline(__always)
  func process(_ input: Float) -> Float {
    let buffered = buffer[index]
    var next = input + buffered * feedback
    if next > -1e-15 && next < 1e-15 { next = 0 }
    buffer[index] = next
    index += 1
    if index >= buffer.count { index = 0 }
    return buffered - input
  }
}

/// 单个 tap 的处理链。process 在音频渲染线程调用：不分配内存、不加锁，
/// 全部缓冲在 prepare 时预分配；参数经双缓冲快照无锁读取，系数在参数
/// 版本变化时于块边界重算并逐块插值，避免开关/拖动时爆音。
private final class DSPProcessor {
  // 13 级串联 biquad：10 段 EQ + 低音 shelf + 人声 peaking + 高音 shelf。
  private static let stageCount = 13
  private static let eqCenters: [Double] = [
    31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
  ]

  private var sampleRate: Double = 44100
  private var channels: Int = 2
  private var interleaved: Bool = true
  private var formatOK: Bool = false

  private var currentCoeffs = Array(
    repeating: BiquadCoeffs(), count: DSPProcessor.stageCount
  )
  private var targetCoeffs = Array(
    repeating: BiquadCoeffs(), count: DSPProcessor.stageCount
  )
  /// 每级双声道状态：states[stage * 2 + channel]。
  private var states = Array(
    repeating: BiquadState(), count: DSPProcessor.stageCount * 2
  )
  private var appliedVersion: Int = -1

  // 逐采样平滑的标量（目标值每块从参数快照刷新）。
  private var smoothAlpha: Float = 0.002
  private var effectMix: Float = 0
  private var effectMixTarget: Float = 0
  private var inputGain: Float = 1
  private var inputGainTarget: Float = 1
  private var sideGain: Float = 1
  private var sideGainTarget: Float = 1
  private var wetGain: Float = 0
  private var wetGainTarget: Float = 0
  /// 混响延迟线里是否有未播完的尾巴（全关直通时清一次）。
  private var reverbDirty: Bool = false

  private var combsL: [CombFilter] = []
  private var combsR: [CombFilter] = []
  private var allpassesL: [AllpassFilter] = []
  private var allpassesR: [AllpassFilter] = []

  func prepare(format: AudioStreamBasicDescription) {
    let newRate = format.mSampleRate > 0 ? format.mSampleRate : 44100
    channels = max(1, Int(format.mChannelsPerFrame))
    interleaved =
      (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
    // 只处理 Float32 PCM；其它格式直通（AVPlayer tap 实际恒为 Float32）。
    formatOK =
      format.mFormatID == kAudioFormatLinearPCM
      && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
      && format.mBitsPerChannel == 32
    if newRate != sampleRate || combsL.isEmpty {
      sampleRate = newRate
      buildReverb()
      // 采样率变化后系数必须按新采样率重算。
      appliedVersion = -1
      smoothAlpha = Float(1 - exp(-1.0 / (0.01 * sampleRate)))
    }
  }

  private func buildReverb() {
    // Freeverb 经典延迟长度（44.1kHz 基准），按采样率缩放，右声道加
    // 23 采样立体声展开。房间大小固定中等：feedback 0.82 / damp 0.2。
    let scale = sampleRate / 44100
    let combTunings = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
    let allpassTunings = [556, 441, 341, 225]
    let spread = Int((23 * scale).rounded())
    combsL = combTunings.map {
      CombFilter(size: Int((Double($0) * scale).rounded()))
    }
    combsR = combTunings.map {
      CombFilter(size: Int((Double($0) * scale).rounded()) + spread)
    }
    allpassesL = allpassTunings.map {
      AllpassFilter(size: Int((Double($0) * scale).rounded()))
    }
    allpassesR = allpassTunings.map {
      AllpassFilter(size: Int((Double($0) * scale).rounded()) + spread)
    }
  }

  /// 参数版本变化时重算目标系数与标量目标（块边界，渲染线程内仅
  /// 三角函数级开销，不分配）。
  private func refreshTargets(_ params: AudioEffectsEngine.Params) {
    let sr = sampleRate
    for stage in 0..<10 {
      let gainDb = params.eqEnabled ? params.eqGainDb[stage] : 0
      targetCoeffs[stage] = peaking(
        frequency: Self.eqCenters[stage], q: 1.0, gainDb: gainDb, sr: sr
      )
    }
    let bassDb = params.bassEnabled ? params.bassStrength * 12 : 0
    targetCoeffs[10] = lowShelf(frequency: 100, gainDb: bassDb, sr: sr)
    let vocalDb =
      params.vocalStrength >= 0
      ? params.vocalStrength * 9 : params.vocalStrength * 6
    targetCoeffs[11] = peaking(
      frequency: 2500, q: 0.7, gainDb: vocalDb, sr: sr
    )
    let trebleDb =
      params.trebleStrength >= 0
      ? params.trebleStrength * 9 : params.trebleStrength * 6
    targetCoeffs[12] = highShelf(frequency: 8000, gainDb: trebleDb, sr: sr)

    // 输入增益补偿：按总提升量预衰减，给限幅留余量，避免一开重低音
    // 就顶满。只补偿一部分（0.55 倍），响度损失与防破音折中。
    let maxEqBoost = params.eqEnabled
      ? max(0, params.eqGainDb.max() ?? 0) : 0
    let boost =
      maxEqBoost + max(0, bassDb) * 0.7 + max(0, vocalDb) * 0.5
      + max(0, trebleDb) * 0.5
    let compensationDb = -min(9, boost * 0.55)
    inputGainTarget = Float(pow(10, compensationDb / 20))

    let width = max(
      params.widthStrength,
      params.surroundEnabled ? params.surroundStrength : 0
    )
    sideGainTarget = Float(1 + 0.8 * width)
    wetGainTarget = Float(params.reverbStrength * 0.5)
    // 全平直（EQ 关或全 0、低音/人声/高音/宽度/混响全零）同样直通，
    // 避免限幅等环节对原声做无谓染色。
    let eqFlat = !params.eqEnabled
      || params.eqGainDb.allSatisfy { abs($0) < 0.01 }
    let isFlat =
      eqFlat && bassDb == 0 && vocalDb == 0 && trebleDb == 0
      && width == 0 && params.reverbStrength == 0
    effectMixTarget = params.enabled && !isFlat ? 1 : 0
  }

  func process(
    bufferList: UnsafeMutablePointer<AudioBufferList>,
    frames: Int
  ) {
    guard formatOK, frames > 0 else { return }
    let params = AudioEffectsEngine.currentParams
    if params.version != appliedVersion {
      refreshTargets(params)
      appliedVersion = params.version
    }
    // 全关且淡出完成：直通零处理（tap 仍挂着，开关即时生效）。
    if effectMixTarget == 0 && effectMix < 0.001 {
      effectMix = 0
      // 清掉冻结的混响尾巴，避免下次开启时旧尾音冒头（只清一次）。
      if wetGain > 0.0005 || reverbDirty {
        for comb in combsL { comb.reset() }
        for comb in combsR { comb.reset() }
        for allpass in allpassesL { allpass.reset() }
        for allpass in allpassesR { allpass.reset() }
        reverbDirty = false
      }
      wetGain = 0
      return
    }
    // 系数逐块向目标插值，拖动滑杆时不爆音。
    for stage in 0..<Self.stageCount {
      var current = currentCoeffs[stage]
      let target = targetCoeffs[stage]
      let alpha = 0.25
      current.b0 += (target.b0 - current.b0) * alpha
      current.b1 += (target.b1 - current.b1) * alpha
      current.b2 += (target.b2 - current.b2) * alpha
      current.a1 += (target.a1 - current.a1) * alpha
      current.a2 += (target.a2 - current.a2) * alpha
      currentCoeffs[stage] = current
    }

    let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
    guard buffers.count > 0, let firstData = buffers[0].mData else { return }
    let ptrL = firstData.assumingMemoryBound(to: Float.self)
    var ptrR: UnsafeMutablePointer<Float>? = nil
    var stride = 1
    if interleaved {
      stride = max(1, Int(buffers[0].mNumberChannels))
    } else if buffers.count > 1, let secondData = buffers[1].mData {
      ptrR = secondData.assumingMemoryBound(to: Float.self)
    }
    let isStereo = interleaved ? stride >= 2 : ptrR != nil

    for frame in 0..<frames {
      // 标量一阶平滑（约 10ms 时间常数）。
      effectMix += (effectMixTarget - effectMix) * smoothAlpha
      inputGain += (inputGainTarget - inputGain) * smoothAlpha
      sideGain += (sideGainTarget - sideGain) * smoothAlpha
      wetGain += (wetGainTarget - wetGain) * smoothAlpha

      let dryL: Float
      let dryR: Float
      if interleaved {
        dryL = ptrL[frame * stride]
        dryR = isStereo ? ptrL[frame * stride + 1] : dryL
      } else {
        dryL = ptrL[frame]
        dryR = ptrR?[frame] ?? dryL
      }

      var left = dryL * inputGain
      var right = dryR * inputGain

      // 13 级 biquad 串联（EQ → 低音 → 人声 → 高音）。
      for stage in 0..<Self.stageCount {
        let coeffs = currentCoeffs[stage]
        left = runBiquad(coeffs, &states[stage * 2], left)
        right = runBiquad(coeffs, &states[stage * 2 + 1], right)
      }

      // 立体声宽度/环绕：mid-side 展宽 + 等功率补偿。
      if isStereo && sideGain > 1.001 {
        let mid = (left + right) * 0.5
        let side = (left - right) * 0.5 * sideGain
        let compensation = 1 / sqrtf((1 + sideGain * sideGain) * 0.5)
        left = (mid + side) * compensation
        right = (mid - side) * compensation
      }

      // 混响：并行 comb 求和 → 串联 allpass，wet 叠加、dry 轻衰减。
      if wetGain > 0.0005 {
        reverbDirty = true
        let reverbInput = (left + right) * 0.25
        var wetL: Float = 0
        var wetR: Float = 0
        for comb in combsL { wetL += comb.process(reverbInput) }
        for comb in combsR { wetR += comb.process(reverbInput) }
        wetL *= 0.125
        wetR *= 0.125
        for allpass in allpassesL { wetL = allpass.process(wetL) }
        for allpass in allpassesR { wetR = allpass.process(wetR) }
        let dryScale = 1 - wetGain * 0.3
        left = left * dryScale + wetL * wetGain
        right = right * dryScale + wetR * wetGain
      }

      // 防破音软限幅：0.7 以下线性，以上 tanh 膝部渐近 0.98
      // （约 -0.2dBFS 上限，阈值区约 -1dBFS 起作用）。
      left = softLimit(left)
      right = softLimit(right)

      // 与干声交叉淡化（开关切换不爆音）。
      let outL = dryL + (left - dryL) * effectMix
      let outR = dryR + (right - dryR) * effectMix

      if interleaved {
        ptrL[frame * stride] = outL
        if isStereo { ptrL[frame * stride + 1] = outR }
      } else {
        ptrL[frame] = isStereo ? outL : (outL + outR) * 0.5
        if let ptrR = ptrR { ptrR[frame] = outR }
      }
    }
  }

  @inline(__always)
  private func runBiquad(
    _ coeffs: BiquadCoeffs,
    _ state: inout BiquadState,
    _ input: Float
  ) -> Float {
    let output =
      Float(coeffs.b0) * input + Float(coeffs.b1) * state.x1
      + Float(coeffs.b2) * state.x2 - Float(coeffs.a1) * state.y1
      - Float(coeffs.a2) * state.y2
    state.x2 = state.x1
    state.x1 = input
    state.y2 = state.y1
    state.y1 = output
    return output
  }

  @inline(__always)
  private func softLimit(_ input: Float) -> Float {
    let magnitude = abs(input)
    if magnitude <= 0.7 { return input }
    let shaped = 0.7 + 0.28 * tanhf((magnitude - 0.7) / 0.28)
    return input < 0 ? -shaped : shaped
  }

  // MARK: - RBJ biquad 系数

  private func peaking(
    frequency: Double, q: Double, gainDb: Double, sr: Double
  ) -> BiquadCoeffs {
    if abs(gainDb) < 0.01 { return BiquadCoeffs() }
    let f = min(frequency, sr * 0.45)
    let a = pow(10, gainDb / 40)
    let w = 2 * Double.pi * f / sr
    let alpha = sin(w) / (2 * q)
    let cosW = cos(w)
    let a0 = 1 + alpha / a
    return BiquadCoeffs(
      b0: (1 + alpha * a) / a0,
      b1: (-2 * cosW) / a0,
      b2: (1 - alpha * a) / a0,
      a1: (-2 * cosW) / a0,
      a2: (1 - alpha / a) / a0
    )
  }

  private func lowShelf(
    frequency: Double, gainDb: Double, sr: Double
  ) -> BiquadCoeffs {
    if abs(gainDb) < 0.01 { return BiquadCoeffs() }
    let f = min(frequency, sr * 0.45)
    let a = pow(10, gainDb / 40)
    let w = 2 * Double.pi * f / sr
    let cosW = cos(w)
    // shelf slope S=0.9。
    let alpha = sin(w) / 2 * sqrt((a + 1 / a) * (1 / 0.9 - 1) + 2)
    let twoSqrtAAlpha = 2 * sqrt(a) * alpha
    let a0 = (a + 1) + (a - 1) * cosW + twoSqrtAAlpha
    return BiquadCoeffs(
      b0: a * ((a + 1) - (a - 1) * cosW + twoSqrtAAlpha) / a0,
      b1: 2 * a * ((a - 1) - (a + 1) * cosW) / a0,
      b2: a * ((a + 1) - (a - 1) * cosW - twoSqrtAAlpha) / a0,
      a1: -2 * ((a - 1) + (a + 1) * cosW) / a0,
      a2: ((a + 1) + (a - 1) * cosW - twoSqrtAAlpha) / a0
    )
  }

  private func highShelf(
    frequency: Double, gainDb: Double, sr: Double
  ) -> BiquadCoeffs {
    if abs(gainDb) < 0.01 { return BiquadCoeffs() }
    let f = min(frequency, sr * 0.45)
    let a = pow(10, gainDb / 40)
    let w = 2 * Double.pi * f / sr
    let cosW = cos(w)
    let alpha = sin(w) / 2 * sqrt((a + 1 / a) * (1 / 0.9 - 1) + 2)
    let twoSqrtAAlpha = 2 * sqrt(a) * alpha
    let a0 = (a + 1) - (a - 1) * cosW + twoSqrtAAlpha
    return BiquadCoeffs(
      b0: a * ((a + 1) + (a - 1) * cosW + twoSqrtAAlpha) / a0,
      b1: -2 * a * ((a - 1) + (a + 1) * cosW) / a0,
      b2: a * ((a + 1) + (a - 1) * cosW - twoSqrtAAlpha) / a0,
      a1: 2 * ((a - 1) - (a + 1) * cosW) / a0,
      a2: ((a + 1) - (a - 1) * cosW - twoSqrtAAlpha) / a0
    )
  }
}
