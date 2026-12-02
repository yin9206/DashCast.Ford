import Foundation
import AVFoundation
import VideoToolbox

private final class FrameResult {
    let signal = DispatchSemaphore(value: 0)
    var sample: CMSampleBuffer?
}
@main
enum EasyConnSmoke {
    static var timer: DispatchSourceTimer?
    static let sender = EasyConnSender()
    static func main() throws {
        if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--decode" {
            let expectedWidth = CommandLine.arguments.count >= 5 ? (Int(CommandLine.arguments[3]) ?? InstrumentVideoProfile.width) : InstrumentVideoProfile.width
            let expectedHeight = CommandLine.arguments.count >= 5 ? (Int(CommandLine.arguments[4]) ?? InstrumentVideoProfile.height) : InstrumentVideoProfile.height
            try decodeTransportedFrame(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])), expectedWidth: expectedWidth, expectedHeight: expectedHeight, checkCenter: true)
            return
        }
        try checkDiagnostics()
        let business = EasyConnWire.business(0x70000010, Data("{\"phoneType\":\"iPhone\"}".utf8))
        var buffer = Data()
        for (index, byte) in business.enumerated() {
            buffer.append(byte)
            let packet = try EasyConnWire.next(&buffer, business: true)
            precondition((packet != nil) == (index == business.count - 1))
            if let packet { precondition(packet.command == 0x70000010) }
        }
        buffer = EasyConnWire.control(48) + EasyConnWire.control(112)
        let first = try EasyConnWire.next(&buffer, business: false), second = try EasyConnWire.next(&buffer, business: false)
        precondition(first?.command == 48 && second?.command == 112)
        func rejects(_ action: () throws -> Void) {
            do { try action(); fatalError("Invalid input accepted") } catch { }
        }
        var invalid = business; invalid[8] ^= 1
        rejects { _ = try EasyConnWire.next(&invalid, business: true) }
        var withExtra = EasyConnWire.business(0x10000, extra: 0x74)
        let parsedExtra = try EasyConnWire.next(&withExtra, business: true)
        precondition(parsedExtra?.command == 0x10000 && parsedExtra?.extra == 0x74 && parsedExtra?.body.isEmpty == true)
        var tooLarge = EasyConnWire.little(1) + EasyConnWire.little(UInt32.max) + EasyConnWire.little(UInt32.max ^ 1) + EasyConnWire.little(0)
        rejects { _ = try EasyConnWire.next(&tooLarge, business: true) }
        let fordQR = try EasyConnInvitation(payload: "https://sync.carbit.com.cn/connect?action=connect&ssid=ford-test&pwd=12345678")
        precondition(fordQR.ssid == "ford-test" && fordQR.password == "12345678" && fordQR.host.isEmpty)
        let qr = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=%E4%B8%AD%E6%96%87%20%2B%26&pwd=abc%2B%26%20%3D12&ip=192.168.137.1")
        precondition(qr.ssid == "中文 +&" && qr.password == "abc+& =12")
        let form = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=a+b&pwd=&ip=192.168.137.1")
        precondition(form.ssid == "a b" && form.password.isEmpty)
        for value in ["127.0.0.1", "0.0.0.0", "224.1.2.3", "1.2.3.999", "1.2.3"] { rejects { _ = try EasyConnInvitation.ipv4(value) } }
        rejects { _ = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=x&pwd=&ip=192.168.137.1&ip=192.168.137.2") }
        rejects { _ = try EasyConnInvitation(payload: "http://192.168.137.1/connect?action=wifi&ssid=%XX&pwd=&ip=192.168.137.1") }
        let jpeg = EasyConnWire.little(800, count: 2) + EasyConnWire.little(480, count: 2) + EasyConnWire.little(0) + EasyConnWire.little(1) + Data(count: 20)
        rejects { _ = try EasyConnWire.Capture(jpeg) }
        let config = EasyConnWire.little(800, count: 2) + EasyConnWire.little(480, count: 2) + EasyConnWire.little(0) + EasyConnWire.little(2) + Data(count: 20)
        let capture = try EasyConnWire.Capture(config)
        precondition(capture.encoder == 2 && capture.framesPerSecond == 0 && capture.bitrate == 0)
        var hd = EasyConnWire.little(1280, count: 2) + EasyConnWire.little(720, count: 2)
        hd.append(EasyConnWire.little(30) + EasyConnWire.little(2) + EasyConnWire.little(0))
        hd.append(EasyConnWire.little(40, count: 2) + EasyConnWire.little(60000, count: 2))
        hd.append(EasyConnWire.little(4_000_000) + Data(count: 8))
        let hdCapture = try EasyConnWire.Capture(hd)
        precondition(hdCapture.width == 1280 && hdCapture.height == 720 && hdCapture.framesPerSecond == 30 && hdCapture.bitrate == 4_000_000)
        var mondeoFull = hd; mondeoFull.replaceSubrange(0..<4, with: EasyConnWire.little(4032, count: 2) + EasyConnWire.little(756, count: 2))
        let fullCapture = try EasyConnWire.Capture(mondeoFull)
        precondition(fullCapture.width == 4032 && fullCapture.height == 756)
        var tooWide = hd; tooWide.replaceSubrange(0..<4, with: EasyConnWire.little(4097, count: 2) + EasyConnWire.little(756, count: 2))
        rejects { _ = try EasyConnWire.Capture(tooWide) }
        var badFPS = hd; badFPS.replaceSubrange(4..<8, with: EasyConnWire.little(61))
        rejects { _ = try EasyConnWire.Capture(badFPS) }
        var badBitrate = hd; badBitrate.replaceSubrange(20..<24, with: EasyConnWire.little(UInt32.max))
        rejects { _ = try EasyConnWire.Capture(badBitrate) }
        rejects { _ = try EasyConnWire.Capture(Data(config.prefix(31))) }
        print("PASS: fragmented/coalesced packets, malformed lengths, QR Unicode/special characters/duplicates and H264-only negotiation")
        print("PASS: legacy zero quality fields and 720p / 30 fps / 4 Mbps capture; invalid FPS and bitrate rejected")

        var capabilities = config
        capabilities.replaceSubrange(12..<16, with: EasyConnWire.little(2))
        capabilities[24] = 9; capabilities[25] = 1; capabilities[26] = 1
        capabilities[29] = 1; capabilities[30] = 7
        let capable = try EasyConnWire.Capture(capabilities)
        precondition(capable.supportedCodecs == 2 && capable.captureMode == 9 && capable.touchMode == 1)
        precondition(capable.orientation == 1 && capable.displayID == 0 && capable.reserved == 7)
        precondition(capable.reply.count == 9 && capable.reply.last == 0, "must not advertise unsupported extended protocol")
        precondition(capture.reply.count == 8, "legacy response layout must remain eight bytes")
        let diagnostic = EasyConnWire.captureDiagnostic(capabilities)
        precondition(diagnostic.contains("supportCodec=2") && diagnostic.contains("touchMode=1"))
        precondition(diagnostic.contains("supportExtendProtocol=1") && diagnostic.contains("reserved=7"))
        var secondary = capabilities; secondary[27] = 1
        rejects { _ = try EasyConnWire.Capture(secondary) }
        var alternateVideo = capabilities; alternateVideo[28] = 1
        rejects { _ = try EasyConnWire.Capture(alternateVideo) }
        var unknownCaptureMode = capabilities; unknownCaptureMode[24] = 128
        rejects { _ = try EasyConnWire.Capture(unknownCaptureMode) }
        print("PASS: named capability/mode bytes, extension capability decline, legacy reply and unsupported display/video rejection")


        let frame = FrameResult(); var compression: VTCompressionSession?
        precondition(VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: 64, height: 64, codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: { ref, _, status, _, sample in
                let frame = Unmanaged<FrameResult>.fromOpaque(ref!).takeUnretainedValue()
                if status == noErr { frame.sample = sample }; frame.signal.signal()
            }, refcon: Unmanaged.passUnretained(frame).toOpaque(), compressionSessionOut: &compression) == noErr)
        let encoder = compression!
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        precondition(VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr)
        var pixels: CVPixelBuffer?
        precondition(CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels) == kCVReturnSuccess)
        CVPixelBufferLockBaseAddress(pixels!, []); memset(CVPixelBufferGetBaseAddress(pixels!), 128, CVPixelBufferGetBytesPerRow(pixels!) * 64); CVPixelBufferUnlockBaseAddress(pixels!, [])
        precondition(VTCompressionSessionEncodeFrame(encoder, imageBuffer: pixels!, presentationTimeStamp: .zero, duration: CMTime(value: 1, timescale: 30), frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil) == noErr)
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        precondition(frame.signal.wait(timeout: .now() + 10) == .success)
        let sample = frame.sample!
        let annex = try EasyConnSender.annexB(sample, keyframe: true)
        precondition(annex.starts(with: [0,0,0,1]))
        precondition(annex[4] & 31 == 7)
        precondition(annex.suffix(6) == Data([0, 0, 0, 1, 0x09, 0xf0]), "streaming decoder must see an AU boundary before another picture arrives")
        precondition(annex.count > CMBlockBufferGetDataLength(CMSampleBufferGetDataBuffer(sample)!))
        VTCompressionSessionInvalidate(encoder)
        let transcode = InstrumentVideoTranscoder()
        var outputs = Data(); var outputCount = 0
        let encodingStart = ProcessInfo.processInfo.systemUptime
        for _ in 0..<20 {
            if let output = try transcode.process(sample, keyframe: true) {
                outputs.append(try EasyConnSender.annexB(output.sample, keyframe: output.keyframe))
                outputCount += 1
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - encodingStart
        precondition(outputCount > 0 && outputCount <= Int(ceil(elapsed * Double(InstrumentVideoProfile.maximumFPS))) + 1)
        precondition(outputs.count * 8 <= Int(Double(InstrumentVideoProfile.bitrate) * (elapsed + 1)))
        precondition(outputs.count > 5 && outputs[4] & 31 == 7 && outputs[5] == 66, "Output must be H264 Baseline")
        try decodeTransportedFrame(outputs, expectedWidth: 800, expectedHeight: 384, checkCenter: true)
        transcode.configure(InstrumentVideoProfile.Target(width: 2016, height: 756, maximumFPS: 30, bitrate: 8_000_000))
        if let wideOutput = try transcode.process(sample, keyframe: true, forceOutput: true) {
            let wideBytes = try EasyConnSender.annexB(wideOutput.sample, keyframe: wideOutput.keyframe)
            precondition(wideBytes.count > 5 && wideBytes[4] & 31 == 7 && wideBytes[5] == 66, "Mondeo half-screen output must remain H264 Baseline")
            try decodeTransportedFrame(wideBytes, expectedWidth: 2016, expectedHeight: 756, checkCenter: true)
        } else {
            fatalError("Expected 2016x756 transcoded frame")
        }
        transcode.reset()
        print("PASS: real decode/resize/Baseline encode to 800x384 and 2016x756, output frame limit and encoded rate budget")
        print("PASS: VideoToolbox compressed H264 sample converted to Annex B with SPS/PPS")
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let placeholder = try PlaceholderVideoFrame.encode(context.makeImage()!)
        let placeholderBytes = try EasyConnSender.annexB(placeholder, keyframe: true)
        precondition(placeholderBytes != annex)
        try decodeTransportedFrame(placeholderBytes)
        for (width, height) in [(800,384), (2016,756)] {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            let idle = try PlaceholderVideoFrame.encode(context.makeImage()!)
            let dimensions = CMVideoFormatDescriptionGetDimensions(CMSampleBufferGetFormatDescription(idle)!)
            precondition(dimensions.width == Int32(width) && dimensions.height == Int32(height))
            let payload = try EasyConnSender.annexB(idle, keyframe: true)
            try decodeTransportedFrame(payload, expectedWidth: width, expectedHeight: height)
        }
        print("PASS: single placeholder H264 keyframe decodes; all configured video sizes preserve their dimensions")
        if CommandLine.arguments.count < 3 { return }
        let commandPath = CommandLine.arguments[2]
        try DiagnosticFileLog.shared.fileURL.path.write(toFile: commandPath + ".logpath", atomically: true, encoding: .utf8)
        sender.onLog = { print($0) }
        // 使用合成天气注入网络协议测试，不定位、不访问真实天气接口。
        sender.onWeatherRequest = { completion in
            let now = Date()
            let fixture: [String: Any] = ["utc_offset_seconds": 28800, "current": ["time": now.timeIntervalSince1970,
                "temperature_2m": 21.6, "relative_humidity_2m": 65, "weather_code": 2,
                "wind_speed_10m": 3.4, "wind_direction_10m": 90]]
            do {
                let input = try JSONSerialization.data(withJSONObject: fixture)
                let payload = try InstrumentWeather.payload(from: input, city: "测试城市", province: "测试省", now: now)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { completion(.success(payload)) }
            } catch { completion(.failure(error)) }
        }
        var produceFrames = false
        // 先产生一张真实压缩帧，再保持静止；协商请求本身不产生新帧。
        sender.onNeedsKeyframe = { if produceFrames { sender.enqueue(sample, keyframe: true) } }
        sender.enqueuePlaceholder(placeholder)
        sender.start(host: CommandLine.arguments[1])
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: .milliseconds(100))
        timer.setEventHandler {
            if let command = try? String(contentsOfFile: commandPath, encoding: .utf8) {
                try? FileManager.default.removeItem(atPath: commandPath)
                if command == "restart" { produceFrames = false; sender.start(host: CommandLine.arguments[1]) }
                if command == "stop" { sender.stop() }
                if command == "idle" {
                    produceFrames = false; sender.enqueuePlaceholder(placeholder)
                    // snapshot 在发送队列同步取值，确保前序视频与占位编码完成后才确认切换。
                    _ = sender.snapshot()
                    try? "ready".write(toFile: commandPath + ".idle-ready", atomically: true, encoding: .utf8)
                }
                if command == "animate" { produceFrames = true }
            }
            if produceFrames { sender.enqueue(sample, keyframe: true) }
        }
        self.timer = timer; timer.resume(); dispatchMain()
    }
    /// 验证按键采集边界及超过旧界面条数限制的并发文件写入。
    private static func checkDiagnostics() throws {
        let body = Data(#"{"code":4359,"type":4,"extra":"do-not-log-this"}"#.utf8)
        let button = EasyConnWire.observeBusiness(.init(command: 0x10350, body: body))
        precondition(button.reply == 0x10351 && button.message.contains("4359") && button.message.contains("长按"))
        precondition(!button.message.contains("do-not-log-this"))
        for invalid in [#"{"code":true,"type":2}"#, #"{"code":1.5,"type":2}"#, #"{"code":2147483648,"type":2}"#, #"{"code":4359}"#, "not-json"] {
            precondition(EasyConnWire.observeBusiness(.init(command: 0x10350, body: Data(invalid.utf8))).reply == 0x80000020)
        }
        let capabilities = EasyConnWire.buttonCapabilityDiagnostic(Data(#"{"supportFunction":16384,"bluetoothPolicy":2,"supportHID":true,"supportDownloadScreenEvt":false,"token":"secret-token","btName":"secret-device","sn":"secret-sn"}"#.utf8))
        precondition(capabilities.contains("BLE_HID能力位=true") && capabilities.contains("supportHID=true"))
        precondition(capabilities.contains("supportDownloadScreenEvt=false") && capabilities.contains("transportType=未声明"))
        precondition(!capabilities.contains("secret"))
        precondition(EasyConnWire.buttonCapabilityDiagnostic(Data(#"{"supportHID":"secret","supportFunction":true}"#.utf8)).contains("BLE_HID能力位=未知"))
        precondition(EasyConnWire.buttonCapabilityDiagnostic(Data("[]".utf8)).contains("无法判断"))
        for status in 0...3 {
            let observation = EasyConnWire.observeBusiness(.init(command: 0x10760, body: Data("{\"status\":\(status),\"private\":\"secret\"}".utf8)))
            precondition(observation.reply == 0x10761 && observation.message.contains("status=\(status)"))
            precondition(!observation.message.contains("secret"))
        }
        for invalid in ["{}", #"{"status":true}"#, #"{"status":1.5}"#, #"{"status":4}"#] {
            precondition(EasyConnWire.observeBusiness(.init(command: 0x10760, body: Data(invalid.utf8))).reply == 0x80000020)
        }
        let envelope = EasyConnWire.little(0x10350) + EasyConnWire.little(0) + EasyConnWire.little(7) + EasyConnWire.little(0) + body
        let extended = EasyConnWire.observeBusiness(.init(command: 0x10600, body: envelope))
        precondition(extended.message.contains("4359") && extended.message.contains("request=7") && !extended.message.contains("do-not-log-this"))
        for length in 0..<16 {
            precondition(EasyConnWire.observeBusiness(.init(command: 0x10600, body: Data(count: length))).reply == 0x80000020)
        }
        let responseEnvelope = EasyConnWire.little(0x10350) + EasyConnWire.little(0) + EasyConnWire.little(7) + EasyConnWire.little(3) + body
        precondition(!EasyConnWire.observeBusiness(.init(command: 0x10600, body: responseEnvelope)).message.contains("code="))
        print("PASS: button capability privacy, BLE HID status validation and extended event boundary diagnostics")
        let event = EasyConnWire.observeBusiness(.init(command: 0x40010, body: Data(count: 10)))
        precondition(event.reply == nil && event.message.contains("keyCode=0"))
        let downBody = EasyConnWire.little(0, count: 2) + EasyConnWire.little(1008, count: 2) + EasyConnWire.little(378, count: 2) + EasyConnWire.little(0, count: 2) + EasyConnWire.little(0, count: 2)
        let parsedDown = EasyConnWire.touchEvent(from: .init(command: 0x40010, body: downBody))
        precondition(parsedDown == EasyConnWire.TouchEvent(phase: .down, x: 1008, y: 378, slot: 0))
        let upBody = EasyConnWire.little(1, count: 2) + EasyConnWire.little(1008, count: 2) + EasyConnWire.little(378, count: 2) + EasyConnWire.little(0, count: 2) + EasyConnWire.little(0, count: 2)
        precondition(EasyConnWire.touchEvent(from: .init(command: 0x40010, body: upBody))?.isDown == false)
        let keyBody = EasyConnWire.little(0, count: 2) + EasyConnWire.little(0, count: 2) + EasyConnWire.little(0, count: 2) + EasyConnWire.little(0, count: 2) + EasyConnWire.little(4, count: 2)
        precondition(EasyConnWire.touchEvent(from: .init(command: 0x40010, body: keyBody)) == nil)
        let oneToOne = EasyConnWire.mapTouch(x: 1008, y: 378, captureWidth: 2016, captureHeight: 756, sourceWidth: 2016, sourceHeight: 756)
        precondition(oneToOne?.x == 1008 && oneToOne?.y == 378)
        let centered = EasyConnWire.mapTouch(x: 2016, y: 378, captureWidth: 4032, captureHeight: 756, sourceWidth: 2016, sourceHeight: 756)
        precondition(centered?.x == 1008 && centered?.y == 378)
        let leftEdge = EasyConnWire.mapTouch(x: 1008, y: 0, captureWidth: 4032, captureHeight: 756, sourceWidth: 2016, sourceHeight: 756)
        precondition(leftEdge?.x == 0 && leftEdge?.y == 0)
        for command: UInt32 in [0x10351, 0x80000010, 0x60000020] {
            precondition(EasyConnWire.observeBusiness(.init(command: command, body: Data())).reply == nil)
        }
        precondition(EasyConnWire.observeBusiness(.init(command: 0x105F0, body: Data())).reply == 0x80000010)
        let screenDownBody = EasyConnWire.little(0) + EasyConnWire.little(1008) + EasyConnWire.little(378) + EasyConnWire.little(0) + EasyConnWire.little(0, count: 2)
        let screenDown = EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: screenDownBody))
        precondition(screenDown == EasyConnWire.TouchEvent(phase: .down, x: 1008, y: 378, slot: 0))
        let screenUpBody = EasyConnWire.little(1) + EasyConnWire.little(1008) + EasyConnWire.little(378) + EasyConnWire.little(0) + EasyConnWire.little(0, count: 2)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: screenUpBody))?.isDown == false)
        let screenMoveBody = EasyConnWire.little(2) + EasyConnWire.little(1907) + EasyConnWire.little(671) + EasyConnWire.little(0) + EasyConnWire.little(0, count: 2)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: screenMoveBody))?.phase == .move)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: EasyConnWire.little(5) + Data(count: 14))) == nil)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: screenDownBody + Data([4, 0]))) == nil)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: Data(count: 10))) == nil)
        precondition(EasyConnWire.rawTouchDiagnostic(Data([1, 2, 255])) == "01 02 FF")
        // 分辨率不再裁剪触点：车机屏幕分辨率大于视频编码尺寸时，越界坐标仍须解析成功交给映射层。
        precondition(EasyConnWire.fordTouchBounds.width == 800 && EasyConnWire.fordTouchBounds.height == 448)
        let bigScreenBody = EasyConnWire.little(0) + EasyConnWire.little(1919) + EasyConnWire.little(1079) + EasyConnWire.little(0) + EasyConnWire.little(0, count: 2)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: bigScreenBody)) == EasyConnWire.TouchEvent(phase: .down, x: 1919, y: 1079, slot: 0))
        // 绝对上限外仍拒绝，防止错误格式污染映射。
        let absurdBody = EasyConnWire.little(0) + EasyConnWire.little(UInt32(EasyConnWire.maxTouchCoordinate)) + EasyConnWire.little(378) + EasyConnWire.little(0) + EasyConnWire.little(0, count: 2)
        precondition(EasyConnWire.screenTouchEvent(from: .init(command: 0x0020, body: absurdBody)) == nil)

        // 帧投递诊断：实际发帧率 / 空取帧次数 / 平均响应耗时
        let delivery = FrameDeliveryDiagnostics(window: 10)
        precondition(delivery.framesPerSecond(now: 100) == 0)
        delivery.notePull(empty: false)
        delivery.noteDelivered(requestAt: 100, deliveredAt: 100.02, empty: false)
        delivery.notePull(empty: true)
        delivery.noteDelivered(requestAt: 100.5, deliveredAt: 100.8, empty: true)
        delivery.notePull(empty: false)
        delivery.noteDelivered(requestAt: 101, deliveredAt: 101.04, empty: false)
        precondition(delivery.totalPullCount == 3 && delivery.emptyPullCount == 1)
        // 只有两次非空帧计入发帧率：跨度 101.04-100.02=1.02s → (2-1)/1.02≈0.98fps
        precondition(abs(delivery.framesPerSecond(now: 101.04) - (1.0 / 1.02)) < 0.01)
        // 平均响应 = (0.02 + 0.30 + 0.04)/3 = 0.12s
        precondition(abs(delivery.averageResponseTime - 0.12) < 0.001)
        let deliverySummary = delivery.summary(now: 101.04)
        precondition(deliverySummary.contains("实际发帧率") && deliverySummary.contains("空取=1") && deliverySummary.contains("平均响应=120 ms"))
        // 滑动窗口裁剪：窗口 2 秒时，100.02 的帧在 now=103 时被移出，仅剩 101.04 一帧 → 0fps
        let shortWindow = FrameDeliveryDiagnostics(window: 2)
        shortWindow.noteDelivered(requestAt: 100, deliveredAt: 100.02, empty: false)
        shortWindow.noteDelivered(requestAt: 101, deliveredAt: 101.04, empty: false)
        precondition(shortWindow.framesPerSecond(now: 103) == 0)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tds-log-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileLog = DiagnosticFileLog(directory: folder)
        for index in 0..<1000 { fileLog.append("中文按键记录-\(index)") }
        DispatchQueue.concurrentPerform(iterations: 100) { fileLog.append("并发记录-\($0)") }
        let text = try String(contentsOf: fileLog.fileURL, encoding: .utf8)
        precondition(text.contains("中文按键记录-0\n") && text.contains("中文按键记录-999\n"))
        precondition(text.split(separator: "\n").count == 1101)
        let another = DiagnosticFileLog(directory: folder); another.append("新会话")
        precondition(another.fileURL != fileLog.fileURL && FileManager.default.fileExists(atPath: fileLog.fileURL.path))
        print("PASS: button collection validation, private-field omission, one-way/reply suppression and UTF-8 file logs beyond UI limits with concurrent writes")
    }
    /// 独立解码 TCP 实际收回的 Annex B 帧，验证 SPS/PPS 与 AVCC 转换后的位流。
    static func decodeTransportedFrame(_ data: Data, expectedWidth: Int = 64, expectedHeight: Int = 64, checkCenter: Bool = false) throws {
        let marker = Data([0, 0, 0, 1])
        var units: [Data] = []; var offset = 0
        while offset < data.count {
            precondition(data.subdata(in: offset..<min(offset + 4, data.count)) == marker, "Missing Annex B marker")
            let begin = offset + 4
            let end = data.range(of: marker, in: begin..<data.count)?.lowerBound ?? data.count
            units.append(data.subdata(in: begin..<end)); offset = end
        }
        var sps: Data?, pps: Data?, decoder: VTDecompressionSession?, activeSPS: Data?, activePPS: Data?
        var picture: [Data] = []; var frames = 0, decoded = 0
        defer { if let decoder { VTDecompressionSessionInvalidate(decoder) } }
        func decodePicture() throws {
            guard !picture.isEmpty else { return }
            guard let sps, let pps else { fatalError("Missing SPS/PPS before picture") }
            var format: CMVideoFormatDescription?
            let status = sps.withUnsafeBytes { a in pps.withUnsafeBytes { b in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: [a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!],
                    parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            } }
            precondition(status == noErr && format != nil)
            let changed = activeSPS != sps || activePPS != pps
            if changed {
                if let decoder { VTDecompressionSessionInvalidate(decoder) }
                let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
                precondition(VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format!, decoderSpecification: nil,
                    imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &decoder) == noErr)
                activeSPS = sps; activePPS = pps
            }
            var avcc = Data()
            for unit in picture {
                let n = UInt32(unit.count)
                avcc.append(Data([UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]))
                avcc.append(unit)
            }
            var block: CMBlockBuffer?
            precondition(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr)
            precondition(avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: avcc.count) } == noErr)
            var sample: CMSampleBuffer?; var size = avcc.count
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: Int64(frames), timescale: 30), decodeTimeStamp: .invalid)
            precondition(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr)
            frames += 1
            let result = VTDecompressionSessionDecodeFrame(decoder!, sampleBuffer: sample!, flags: [], infoFlagsOut: nil) { status, _, pixels, _, _ in
                precondition(status == noErr)
                guard let pixels else { fatalError("Missing decoded frame") }
                precondition(CVPixelBufferGetWidth(pixels) == expectedWidth && CVPixelBufferGetHeight(pixels) == expectedHeight)
                if checkCenter {
                    CVPixelBufferLockBaseAddress(pixels, .readOnly)
                    let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
                    let index = (expectedHeight / 2) * CVPixelBufferGetBytesPerRow(pixels) + (expectedWidth / 2) * 4
                    let brightness = Int(base[index]) + Int(base[index + 1]) + Int(base[index + 2])
                    CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
                    precondition(brightness > 30 && brightness < 744, "Synthetic source was replaced by a black/white frame")
                }
                decoded += 1
            }
            precondition(result == noErr)
            picture = []
        }
        for unit in units {
            guard let first = unit.first else { continue }
            switch first & 31 {
            case 7: sps = unit
            case 8: pps = unit
            case 1, 5: picture.append(unit)
            case 9: try decodePicture()
            default: break
            }
        }
        try decodePicture()
        if let decoder {
            VTDecompressionSessionFinishDelayedFrames(decoder)
            VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        }
        precondition(frames > 0 && decoded == frames, "Every transmitted picture must decode")
        print("PASS: VideoToolbox decoded \(decoded) transmitted frame(s) at \(expectedWidth)x\(expectedHeight)")
    }
}
