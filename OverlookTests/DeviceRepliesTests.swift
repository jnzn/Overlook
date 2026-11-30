import Foundation
import Testing
@testable import Overlook

// MARK: - kvmd's replies

/// The device's replies, as JSON bodies.
///
/// These come from GL.iNet's kvmd SOURCE (github.com/gl-inet/glkvm at 3e8dd23, "1.10.0"): the
/// handlers in `kvmd/apps/kvmd/api/*.py`, the state builders they call (`streamer.py`,
/// `plugins/hid/otg`, `plugins/atx`) and `htserver.make_json_response`, which wraps every reply in
/// `{"ok": status == 200, "result": …}`. They were NOT captured from an RM10; numbers are kvmd's
/// defaults or made up, keys and nesting are the source's. The one exception is `isInitedOnRM10`,
/// which is what a real RM10 answers. Replace each with a capture from the device when one is
/// made, and keep the source shape alongside where they differ.
enum KvmdReplies {
    /// `GET /api/init/is_inited` on a real RM10: newer firmware than the source adds `has_screen`.
    static let isInitedOnRM10 = #"{"ok": true, "result": {"country_code": "", "has_screen": true, "is_inited": true}}"#
    /// The same from the 1.10.0 source, on a device not yet given a password.
    static let isInitedSource = #"{"ok": true, "result": {"country_code": "US", "is_inited": false}}"#

    /// `POST /api/auth/login`, single-step: the token in the body (and an `auth_token` cookie).
    static let login = #"{"ok": true, "result": {"failed_since_last_success": 0, "token": "4f1d7c0a9e"}}"#
    /// `GET /api/2fa/is_enabled` with two-factor sign-in on. The login page asks it before
    /// signing in, and then sends the password with the 6-digit code after it in `passwd`.
    static let twoFactorEnabled = #"{"ok": true, "result": {"enabled": true}}"#
    /// `GET /api/upgrade/compare` with a newer release offered. Field names from the RM10's web
    /// interface, which reads `local_version`, `server_version` and `release_note` from it.
    static let firmwareCompare = #"{"ok": true, "result": {"local_version": "V1.4.1 release2", "local_model": "RM10", "server_version": "V1.5.0", "release_note": "1. Fixes.\n2. More fixes.", "release_note_cn": "", "beta_version": "", "beta_release_note": "", "beta_release_note_cn": ""}}"#
    /// A wrong password: `raise ForbiddenError()`, through `make_json_exception`.
    static let forbidden = #"{"ok": false, "result": {"error": "ForbiddenError", "error_msg": "Forbidden"}}"#
    /// Too many tries: status 429 with the seconds left.
    static let rateLimited = #"{"ok": false, "result": {"error": "RateLimitError", "error_msg": "Too many failed attempts", "remaining_time": 287}}"#
    /// No or an expired token, on any route that needs one.
    static let unauthorized = #"{"ok": false, "result": {"error": "UnauthorizedError", "error_msg": "Unauthorized"}}"#

    /// `GET /api/streamer` with the RM10's settings as kvmd builds them: quality and H.264 on, no
    /// resolution list (so no `resolution` feature value, param or limit), `zero_delay` off for
    /// the rm10 model; `h265`, `venc_mode`, `video_format` and `snapshot` are keys Overlook does not
    /// model. `streamer` is ustreamer's own `/state` result.
    static let streamer = #"""
    {"ok": true, "result": {
        "features": {"h264": true, "h265": true, "quality": true, "resolution": false, "venc_mode": true, "zero_delay": true},
        "limits": {"desired_fps": {"max": 70, "min": 0}, "h264_bitrate": {"max": 20000, "min": 0}, "h264_gop": {"max": 240, "min": 0}},
        "params": {"desired_fps": 40, "h264_bitrate": 5000, "h264_gop": 30, "quality": 80, "venc_mode": "normal", "video_format": 0, "zero_delay": false},
        "snapshot": {"saved": null},
        "streamer": {
            "encoder": {"quality": 80, "type": "CPU"},
            "instance_id": "",
            "source": {"captured_fps": 60, "desired_fps": 40, "online": true, "resolution": {"height": 1080, "width": 1920}},
            "stream": {"clients": 1, "clients_stat": {}, "queued_fps": 40}
        }
    }}
    """#
    /// The same with the pipeline stopped and the params kvmd always sends, but no quality or H.264.
    static let streamerMinimal = #"""
    {"ok": true, "result": {
        "features": {"h264": false, "h265": false, "quality": false, "resolution": false, "venc_mode": true, "zero_delay": true},
        "params": {"desired_fps": 40, "venc_mode": "normal", "video_format": 0, "zero_delay": true},
        "snapshot": {"saved": null},
        "streamer": null
    }}
    """#

    /// `GET /api/hid` from the OTG plugin, with the jiggler kvmd adds to it.
    static let hid = #"""
    {"ok": true, "result": {
        "busy": false, "connected": true, "enabled": true, "online": true,
        "jiggler": {"active": false, "enabled": true, "interval": 20, "schedule": []},
        "keyboard": {"leds": {"caps": false, "num": true, "scroll": false}, "online": true, "outputs": {"active": "", "available": []}},
        "mouse": {"absolute": true, "online": true, "outputs": {"active": "usb", "available": ["usb", "usb_rel", "usb_hybrid"]}}
    }}
    """#
    /// An older HID state with no jiggler object.
    static let hidWithoutJiggler = #"{"ok": true, "result": {"busy": false, "connected": true, "enabled": true, "online": true}}"#

    /// `GET /api/hid/keymaps`.
    static let keymaps = #"{"ok": true, "result": {"keymaps": {"available": ["de", "en-us", "fr", "ja"], "default": "en-us"}}}"#

    /// `GET /api/turn/get_turn` with no turnserver.json: kvmd's defaults.
    static let turnDefault = #"{"ok": true, "result": {"password": "", "ttl": 86400, "uris": [], "username": ""}}"#
    /// The same from a turnserver.json, with a key of its own.
    static let turnFromFile = #"{"ok": true, "result": {"password": "p4ss", "realm": "glkvm", "ttl": 3600, "uris": ["turn:turn.example.net:3478?transport=udp", "turns:turn.example.net:5349"], "username": "1700000000:kvm"}}"#

    /// `GET /api/upgrade/get_edid`: the saved EDID as hex, or "" when none was saved.
    static let edid = #"{"ok": true, "result": {"edid": "00ffffffffffff0004720000000000002c1e0103"}}"#
    static let edidNone = #"{"ok": true, "result": {"edid": ""}}"#
    /// Reading the file failed: `make_json_exception(str(ex), 500)`, so `error` is "str".
    static let edidFailed = #"{"ok": false, "result": {"error": "str", "error_msg": "[Errno 5] Input/output error"}}"#

    /// `GET /api/atx`, from the three ATX plugins: GPIO, GL.iNet's own (`glatx`, with `power`), and none.
    static let atxGPIO = #"{"ok": true, "result": {"busy": false, "enabled": true, "leds": {"hdd": false, "power": true}}}"#
    static let atxGLiNet = #"{"ok": true, "result": {"busy": false, "enabled": true, "leds": {"hdd": false, "power": false}, "power": "on"}}"#
    static let atxDisabled = #"{"ok": true, "result": {"busy": false, "enabled": false, "leds": {"hdd": false, "power": false}}}"#

    /// `GET /api/msd/partition_show`.
    static let partitions = #"""
    {"ok": true, "result": {"devices": {"/dev/mmcblk0p3": {"filesystem": "exfat", "is_current": true, "label": "KVM", "path": "/dev/disk/by-uuid/1234-ABCD", "size": 31914983424, "uuid": "1234-ABCD"}}}}
    """#
    /// `POST /api/msd/write`, when the upload is done.
    static let msdWrite = #"{"ok": true, "result": {"image": {"name": "debian.iso", "size": 4096, "written": 4096}}}"#

    /// `GET /api/system/get_config`: the web UI's own user file, with keys Overlook does not model
    /// and without several it does.
    static let systemConfig = #"""
    {"ok": true, "result": {"success": true, "config": {
        "keymap": "de", "video_mode": "flex_fec", "stream_quality": 2, "is_absolute_mouse": false,
        "language": "en", "wol_list": [{"mac": "00:11:22:33:44:55", "name": "NAS"}], "panel_width": 312.5
    }}}
    """#
}

/// The answer from `work`'s client error, or nil when it succeeded (or failed some other way).
private func clientError(_ work: () async throws -> Void) async -> GLKVMClient.ClientError? {
    do {
        try await work()
        return nil
    } catch let error as GLKVMClient.ClientError {
        return error
    } catch {
        Issue.record("Not a client error: \(error)")
        return nil
    }
}

private func decode<Result: Decodable>(_ type: Result.Type, _ json: String) throws -> GLKVMResponse<Result> {
    try JSONDecoder().decode(GLKVMResponse<Result>.self, from: Data(json.utf8))
}

// MARK: - Decoding

@Suite("Device replies: decoding")
struct DeviceReplyDecodingTests {
    @Test func isInitedFromAnRM10() throws {
        let reply = try decode(GLKVMInitStatus.self, KvmdReplies.isInitedOnRM10)
        #expect(reply.ok)
        #expect(reply.result.isInited)
        #expect(reply.result.countryCode == "")
    }

    @Test func isInitedFromTheSource() throws {
        let reply = try decode(GLKVMInitStatus.self, KvmdReplies.isInitedSource)
        #expect(!reply.result.isInited)
        #expect(reply.result.countryCode == "US")
    }

    @Test func aLoginTokenIsReadFromEitherKey() throws {
        #expect(try decode(GLKVMAuthLoginResult.self, KvmdReplies.login).result.token == "4f1d7c0a9e")
        #expect(try decode(GLKVMAuthLoginResult.self, #"{"ok": true, "result": {"auth_token": "a1"}}"#).result.token == "a1")
        // `token` wins when both are there.
        #expect(try decode(GLKVMAuthLoginResult.self, #"{"ok": true, "result": {"auth_token": "a1", "token": "t1"}}"#).result.token == "t1")
    }

    @Test func aLoginWithoutATokenDecodesAsNone() throws {
        // Auth turned off (`make_json_response()`), and an error.
        #expect(try decode(GLKVMAuthLoginResult.self, #"{"ok": true, "result": {}}"#).result.token == nil)
        let refused = try decode(GLKVMAuthLoginResult.self, KvmdReplies.forbidden)
        #expect(!refused.ok)
        #expect(refused.result.token == nil)
    }

    @Test func limitsWithoutH264FieldsStillDecode() throws {
        let json = #"{"ok": true, "result": {"limits": {"desired_fps": {"min": 0, "max": 70}}, "params": {"desired_fps": 30}}}"#
        let state = try decode(GLKVMStreamerState.self, json).result

        let limits = try #require(state.limits)
        #expect(limits.desiredFps == GLKVMStreamerState.Limits.MinMax(min: 0, max: 70))
        #expect(limits.h264Bitrate == nil)
        #expect(limits.h264Gop == nil)
    }

    @Test func theStreamerStateAsKvmdBuildsIt() throws {
        let state = try decode(GLKVMStreamerState.self, KvmdReplies.streamer).result

        let features = try #require(state.features)
        #expect(features.quality)
        #expect(!features.resolution)
        #expect(features.h264)
        #expect(features.zeroDelay)

        let limits = try #require(state.limits)
        #expect(limits.desiredFps == GLKVMStreamerState.Limits.MinMax(min: 0, max: 70))
        #expect(limits.h264Bitrate == GLKVMStreamerState.Limits.MinMax(min: 0, max: 20_000))
        #expect(limits.h264Gop == GLKVMStreamerState.Limits.MinMax(min: 0, max: 240))

        let params = try #require(state.params)
        #expect(params.desiredFps == 40)
        #expect(params.quality == 80)
        #expect(params.h264Bitrate == 5_000)
        #expect(params.h264Gop == 30)
        #expect(params.zeroDelay == false)
        #expect(params.resolution == nil)

        #expect(state.source == TargetSourceState(online: true, resolution: "1920x1080"))
    }

    @Test func aStreamerStateWithoutQualityOrH264() throws {
        let state = try decode(GLKVMStreamerState.self, KvmdReplies.streamerMinimal).result

        #expect(state.features?.h264 == false)
        #expect(state.limits == nil)
        #expect(state.params?.desiredFps == 40)
        #expect(state.params?.quality == nil)
        #expect(state.params?.h264Bitrate == nil)
        #expect(state.params?.h264Gop == nil)
        #expect(state.params?.zeroDelay == true)
        // `"streamer": null` reads as no pipeline state at all.
        #expect(state.streamer == nil)
        #expect(state.source == TargetSourceState())
    }

    @Test func anEmptyStreamerStateHasNothing() throws {
        let state = try decode(GLKVMStreamerState.self, #"{"ok": true, "result": {}}"#).result
        #expect(state.features == nil)
        #expect(state.limits == nil)
        #expect(state.params == nil)
        #expect(state.streamer == nil)
    }

    @Test func keymaps() throws {
        let keymaps = try decode(GLKVMHidKeymapsState.self, KvmdReplies.keymaps).result.keymaps
        #expect(keymaps.default == "en-us")
        #expect(keymaps.available == ["de", "en-us", "fr", "ja"])
    }

    @Test func turnCredentialsDefaultAndFromAFile() throws {
        let none = try decode(GLKVMTurnCredentials.self, KvmdReplies.turnDefault).result
        #expect(none.username == "")
        #expect(none.password == "")
        #expect(none.ttl == 86_400)
        #expect(none.uris.isEmpty)

        let file = try decode(GLKVMTurnCredentials.self, KvmdReplies.turnFromFile).result
        #expect(file.username == "1700000000:kvm")
        #expect(file.password == "p4ss")
        #expect(file.ttl == 3_600)
        #expect(file.uris == ["turn:turn.example.net:3478?transport=udp", "turns:turn.example.net:5349"])
    }

    @Test func msdPartitionsAndWrites() throws {
        let devices = try decode(GLKVMMSDPartitionShowResult.self, KvmdReplies.partitions).result.devices
        let partition = try #require(devices["/dev/mmcblk0p3"])
        #expect(partition == GLKVMMSDPartitionDevice(
            path: "/dev/disk/by-uuid/1234-ABCD",
            size: 31_914_983_424,
            uuid: "1234-ABCD",
            filesystem: "exfat",
            label: "KVM",
            isCurrent: true
        ))

        let write = try decode(GLKVMMSDWriteResult.self, KvmdReplies.msdWrite).result.image
        #expect(write == GLKVMMSDWriteImageInfo(name: "debian.iso", size: 4_096, written: 4_096))
    }

    @Test func aSystemConfigWithUnknownAndMissingKeys() throws {
        let config = try decode(GLKVMSystemGetConfigResult.self, KvmdReplies.systemConfig).result.config
        #expect(config.keymap == "de")
        #expect(config.videoMode == "flex_fec")
        #expect(config.streamQuality == 2)
        #expect(!config.isAbsoluteMouse)
        // Missing keys take the web UI's defaults.
        #expect(config.showCursor)
        #expect(config.scrollRate == 5)
        #expect(config.reverseScrolling == "STANDARD")
        #expect(config.shortcuts.isEmpty)

        let object = try decode(GLKVMSystemGetConfigObjectResult.self, KvmdReplies.systemConfig).result.config
        #expect(object["language"] == .string("en"))
        #expect(object["panel_width"]?.doubleValue == 312.5)
        #expect(object.count == 7)
    }

    @Test func anErrorReplyKeepsItsMessage() throws {
        let reply = try decode(GLKVMJSONObject.self, KvmdReplies.unauthorized)
        #expect(!reply.ok)
        #expect(reply.result["error"] == .string("UnauthorizedError"))
        #expect(reply.result["error_msg"] == .string("Unauthorized"))
    }

    @Test func atxPowerAndButtonNamesAreKvmds() {
        // `valid_atx_power_action` and `valid_atx_button` in kvmd/validators/kvm.py.
        let actions: [GLKVMClient.AtxPowerAction] = [.on, .off, .offHard, .resetHard]
        let buttons: [GLKVMClient.AtxButton] = [.power, .powerLong, .reset]
        #expect(actions.map(\.rawValue) == ["on", "off", "off_hard", "reset_hard"])
        #expect(buttons.map(\.rawValue) == ["power", "power_long", "reset"])
    }
}

// MARK: - Through the client

/// The client's calls against a stubbed device giving the replies above.
@Suite("Device replies: client")
struct DeviceReplyClientTests {
    @Test func firmwareVersionsOrderAsTheWebInterfaceOrdersThem() throws {
        func v(_ text: String) throws -> FirmwareVersion { try #require(FirmwareVersion(text)) }
        #expect(try v("V1.4.1") < v("V1.4.2"))
        #expect(try v("V1.4.9") < v("V1.10.0"))
        #expect(try v("V1.5.0 alpha3") < v("V1.5.0 beta1"))
        #expect(try v("V1.5.0 beta2") < v("V1.5.0 release"))
        #expect(try v("V1.5.0 release1") < v("V1.5.0 release2"))
        #expect(try v("V1.5.0 release9") < v("V1.5.0"))
        #expect(try v("V1.5.0") == v("V1.5.0"))
        for unreadable in ["", "1.5.0", "V1.5", "V1.5.0.1", "V1.5.x", "V1.5.0 gamma", "V1.5.0 beta2x", "V+1.5.0"] {
            #expect(FirmwareVersion(unreadable) == nil, "\(unreadable)")
        }
    }

    @Test func firmwareUpdateRule() {
        func status(_ local: String?, _ server: String?) -> FirmwareStatus {
            FirmwareStatus(GLKVMFirmwareVersions(localVersion: local, localModel: "RM10", serverVersion: server, releaseNote: nil))
        }
        #expect(status("V1.4.1", "V1.5.0").isUpdateAvailable)
        #expect(status("V1.5.0", "V1.5.0").isUpdateAvailable == false)
        #expect(status("V1.6.0", "V1.5.0").isUpdateAvailable == false)
        // As in the web interface, an installed version it cannot read counts as older.
        #expect(status("custom", "V1.5.0").isUpdateAvailable)
        // A newest version Overlook cannot read, or none, offers nothing.
        #expect(status("V1.4.1", "garbage").isUpdateAvailable == false)
        #expect(status("V1.4.1", "").isUpdateAvailable == false)
        #expect(status("V1.4.1", nil).latest == nil)
    }

    private func device(_ json: String, status: Int = 200, headers: [String: String] = [:]) -> StubDevice {
        StubDevice { _ in StubDevice.Response(status: status, body: Data(json.utf8), headers: headers) }
    }

    @Test func isInited() async throws {
        let stub = device(KvmdReplies.isInitedOnRM10)
        let status = try await stub.makeClient().isInited()
        #expect(status.isInited)
        #expect(stub.requests(to: "/api/init/is_inited").first?.method == "GET")
    }

    @Test func signInReadsTheTokenFromTheBody() async throws {
        let stub = device(KvmdReplies.login)

        let token = try await stub.makeClient().authLogin(password: "s3cret pass")

        #expect(token == "4f1d7c0a9e")
        let request = try #require(stub.requests(to: "/api/auth/login").first)
        #expect(request.method == "POST")
        #expect(request.bodyText.contains("name=\"user\"\r\n\r\nadmin\r\n"))
        #expect(request.bodyText.contains("name=\"passwd\"\r\n\r\ns3cret pass\r\n"))
    }

    @Test func aWrongPasswordIsAForbiddenHTTPError() async {
        let stub = device(KvmdReplies.forbidden, status: 403)

        let error = await clientError { _ = try await stub.makeClient().authLogin(password: "wrong") }

        guard case .httpError(let status, let body)? = error else {
            Issue.record("Expected an HTTP error, got \(String(describing: error))")
            return
        }
        #expect(status == 403)
        #expect(body?.contains("ForbiddenError") == true)
    }

    @Test func tooManyTriesIsA429() async {
        let stub = device(KvmdReplies.rateLimited, status: 429)

        let error = await clientError { _ = try await stub.makeClient().authLogin(password: "wrong") }

        guard case .httpError(let status, _)? = error else {
            Issue.record("Expected an HTTP error, got \(String(describing: error))")
            return
        }
        #expect(status == 429)
    }

    @Test func twoFactorStatus() async throws {
        // Each stub is held for the whole request: a stub let go of unregisters its host.
        let on = device(KvmdReplies.twoFactorEnabled)
        let off = device(#"{"ok": true, "result": {"enabled": false}}"#)
        #expect(try await on.makeClient().isTwoFactorEnabled())
        #expect(try await off.makeClient().isTwoFactorEnabled() == false)
        #expect(on.requests(to: "/api/2fa/is_enabled").first?.method == "GET")
    }

    @Test func firmwareUpdateOffered() async throws {
        let stub = device(KvmdReplies.firmwareCompare)
        let status = try #require(await stub.makeClient().firmwareStatus())
        #expect(status.installed == "V1.4.1 release2")
        #expect(status.latest == "V1.5.0")
        #expect(status.releaseNotes == "1. Fixes.\n2. More fixes.")
        #expect(status.isUpdateAvailable)
        #expect(stub.requests(to: "/api/upgrade/compare").first?.method == "GET")
    }

    @Test func firmwareWithoutGLiNetsServerShowsOnlyTheInstalledVersion() async throws {
        // `compare` fails when the KVM has no internet access; `version` still answers.
        let stub = StubDevice { request in
            if request.path == "/api/upgrade/compare" {
                return StubDevice.Response(body: Data(#"{"ok": false, "result": {"error": "Error", "error_msg": "network"}}"#.utf8))
            }
            return .ok(.object(["version": .string("V1.4.1"), "model": .string("RM10")]))
        }
        let status = try #require(await stub.makeClient().firmwareStatus())
        #expect(status.installed == "V1.4.1")
        #expect(status.latest == nil)
        #expect(status.isUpdateAvailable == false)
        #expect(stub.requests(to: "/api/upgrade/version").count == 1)
    }

    @Test func networkConfigReadsAsTheWebUIWritesIt() async throws {
        let stub = device(#"{"ok": true, "result": {"config": {"mode": "static", "ip_address": "192.168.0.131", "netmask": "255.255.255.0", "gateway": "192.168.0.1", "dns_servers": "192.168.0.1,1.1.1.1"}}}"#)
        let config = try await stub.makeClient().getNetworkConfig()
        #expect(config == GLKVMNetworkConfig(mode: .staticIP, ipAddress: "192.168.0.131", netmask: "255.255.255.0", gateway: "192.168.0.1", dnsServers: ["192.168.0.1", "1.1.1.1"]))
        // An array of DNS servers reads the same.
        #expect(GLKVMNetworkConfig(.object(["mode": .string("dhcp"), "dns_servers": .array([.string("9.9.9.9")])])).dnsServers == ["9.9.9.9"])
    }

    @Test func aStaticAddressIsSentAsTheWebUISendsIt() async throws {
        let stub = device(#"{"ok": true, "result": {}}"#)
        let config = GLKVMNetworkConfig(mode: .staticIP, ipAddress: "192.168.0.140", netmask: "255.255.255.0", gateway: "192.168.0.1", dnsServers: ["192.168.0.1", ""])
        try await stub.makeClient().setNetworkConfig(config)
        let sent = try #require(stub.requests(to: "/api/system/set_network_config").first)
        #expect(sent.method == "POST")
        #expect(sent.query == ["mode": "static", "ip_address": "192.168.0.140", "netmask": "255.255.255.0", "gateway": "192.168.0.1", "dns_servers": "192.168.0.1"])
        // DHCP sends the mode alone.
        #expect(GLKVMNetworkConfig(mode: .dhcp, ipAddress: "1.2.3.4").queryItems == [URLQueryItem(name: "mode", value: "dhcp")])
    }

    @Test func aStaticSettingIsCheckedBeforeItIsSent() {
        var config = GLKVMNetworkConfig(mode: .staticIP, ipAddress: "192.168.0.140", netmask: "255.255.255.0", gateway: "192.168.0.1", dnsServers: ["192.168.0.1"])
        #expect(config.isValidStatic)
        config.netmask = "255.0.255.0"
        #expect(!config.isValidStatic)
        config.netmask = "255.255.255.0"
        config.dnsServers = []
        #expect(!config.isValidStatic)
        config.dnsServers = ["192.168.0.1", "not-an-address"]
        #expect(!config.isValidStatic)
        #expect(GLKVMNetworkConfig(mode: .dhcp).isValidStatic)
    }

    @Test func theClockAndTimezonesRead() async throws {
        let time = GLKVMSystemTime(.object(["timezone_name": .string("America/Chicago"), "time": .int(1_796_000_000)]))
        #expect(time.timezoneName == "America/Chicago")
        #expect(time.date == Date(timeIntervalSince1970: 1_796_000_000))
        #expect(GLKVMSystemTime(.object(["timestamp": .int(1_796_000_000_123)])).date == Date(timeIntervalSince1970: 1_796_000_000.123))

        let names = device(#"{"ok": true, "result": {"timezones": ["America/Chicago", "Europe/London"]}}"#)
        #expect(try await names.makeClient().getTimezoneList() == ["America/Chicago", "Europe/London"])
        let objects = device(#"{"ok": true, "result": {"timezones": [{"name": "UTC"}]}}"#)
        #expect(try await objects.makeClient().getTimezoneList() == ["UTC"])
    }

    @Test func wifiStatusSaysWhatItIsOn() async throws {
        let stub = StubDevice { request in
            switch request.path {
            case "/api/repeater/get_status":
                return .ok(.object(["enable": .bool(true), "connected": .bool(true), "ssid": .string("HomeNet")]))
            case "/api/ap/status":
                return .ok(.object(["enable": .bool(false)]))
            default:
                return StubDevice.Response(status: 404, body: Data())
            }
        }
        let wifi = try #require(await stub.makeClient().getWiFiStatus())
        #expect(wifi.summary == "Connected to HomeNet")
        #expect(GLKVMWiFiStatus(clientEnabled: false, connected: false, ssid: nil, hotspotEnabled: true, hotspotSSID: "GL-RM10").summary == "Hotspot on: GL-RM10")
        // A model without Wi-Fi answers neither.
        let none = device(#"{"ok": false, "result": {"error": "NotFound"}}"#, status: 404)
        #expect(await (try none.makeClient()).getWiFiStatus() == nil)
    }

    @Test func theWiFiReplyOfAnRM10Reads() async throws {
        // As an RM10 on Wi-Fi answered (MAC addresses left out).
        let stub = StubDevice { request in
            switch request.path {
            case "/api/repeater/get_status":
                return StubDevice.Response(body: Data(#"{"ok": true, "result": {"channel": 157, "connected": true, "enable": true, "freq": 5785, "gateway": "192.168.0.1", "ip": "192.168.0.131", "noise": -92, "signal": -41, "snr": 51, "ssid": "ZOOKEEPER"}}"#.utf8))
            default:
                return StubDevice.Response(status: 400, body: Data(#"{"ok": false, "result": {"error": "Error", "error_msg": "Failed to get ap status"}}"#.utf8))
            }
        }
        let wifi = try #require(await (try stub.makeClient()).getWiFiStatus())
        #expect(wifi.summary == "Connected to ZOOKEEPER")
        #expect(wifi.detail == "192.168.0.131 · 5 GHz · signal excellent (-41 dBm)")
    }

    @Test func aKVMOnWiFiRefusesItsEthernetSettings() async throws {
        let stub = device(#"{"ok": false, "result": {"error": "Error", "error_msg": "Ethernet service not found"}}"#, status: 400)
        let error = await clientError { _ = try await stub.makeClient().getNetworkConfig() }
        guard case .httpError(400, let body)? = error else {
            Issue.record("Expected a refusal, got \(String(describing: error))")
            return
        }
        #expect(body == "Ethernet service not found")
    }

    @Test func theFactoryResetNeedsTheKVMsName() {
        #expect(FactoryResetSheet.matches("Surface KVM", deviceName: "Surface KVM"))
        #expect(FactoryResetSheet.matches("  surface kvm ", deviceName: "Surface KVM"))
        #expect(!FactoryResetSheet.matches("Surface", deviceName: "Surface KVM"))
        #expect(!FactoryResetSheet.matches("", deviceName: "Surface KVM"))
    }

    @Test func anExpiredTokenIsA401WithKvmdsMessage() async {
        let stub = device(KvmdReplies.unauthorized, status: 401)

        let error = await clientError { _ = try await stub.makeClient().getStreamerState() }

        guard case .httpError(let status, let body)? = error else {
            Issue.record("Expected an HTTP error, got \(String(describing: error))")
            return
        }
        #expect(status == 401)
        #expect(body == "Unauthorized")
    }

    @Test func aRefusalWithAnOKStatusIsAnHTTPErrorToo() async {
        // How some GL.iNet firmware is said to report a wrong password (see
        // `SessionConnection.isAuthRejection`); the 1.10.0 source answers 403 instead.
        let stub = device(KvmdReplies.forbidden)

        let error = await clientError { _ = try await stub.makeClient().authLogin(password: "wrong") }

        guard case .httpError(200, let body)? = error else {
            Issue.record("Expected an HTTP error with status 200, got \(String(describing: error))")
            return
        }
        #expect(body?.contains("ForbiddenError") == true)
    }

    @MainActor
    @Test func refusalsAreAuthRejectionsAndRateLimitsAreNot() async {
        for (json, status, rejected) in [(KvmdReplies.forbidden, 403, true), (KvmdReplies.forbidden, 200, true), (KvmdReplies.rateLimited, 429, false)] {
            let stub = device(json, status: status)
            let error = await clientError { _ = try await stub.makeClient().authLogin(password: "wrong") }
            #expect(error.map { SessionConnection.isAuthRejection($0) } == rejected, "\(status)")
            #expect(stub.requests.count == 1)
        }
    }

    @Test func aReplyThatIsNotKvmdsKeepsItsText() async {
        // A proxy's page in front of the device.
        let stub = device("<html><body>502 Bad Gateway</body></html>", status: 502)

        let error = await clientError { _ = try await stub.makeClient().getHidKeymaps() }

        guard case .httpError(502, let body)? = error else {
            Issue.record("Expected an HTTP 502, got \(String(describing: error))")
            return
        }
        #expect(body == "<html><body>502 Bad Gateway</body></html>")
    }

    @Test func anErrorObjectWithAnOKStatusIsARefusal() async {
        // kvmd never sends `ok: false` with 200, but if something did, it is the device saying no,
        // with its message, as a login's is.
        let stub = device(KvmdReplies.unauthorized)

        let error = await clientError { _ = try await stub.makeClient().getHidKeymaps() }

        guard case .httpError(200, let body)? = error else {
            Issue.record("Expected a refusal with status 200, got \(String(describing: error))")
            return
        }
        #expect(body == "Unauthorized")
    }

    @Test func aRefusalOfAWriteWithAnOKStatusIsNotASuccess() async {
        // A write whose reply has nothing to decode used to succeed on any 200.
        let stub = device(KvmdReplies.forbidden)

        let error = await clientError { try await stub.makeClient().setEDID("00") }

        guard case .httpError(200, let body)? = error else {
            Issue.record("Expected a refusal with status 200, got \(String(describing: error))")
            return
        }
        #expect(body == "Forbidden")
    }

    @Test func deviceSessionsKeepNothingOnDisk() {
        let config = GLKVMClient.deviceSessionConfiguration(from: .default)
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieAcceptPolicy == .never)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func aLoginsTokenStillComesFromItsCookieHeader() async throws {
        // With no cookie store, the token is read from the reply's own Set-Cookie header.
        let stub = device(#"{"ok": true, "result": {}}"#, headers: ["Set-Cookie": "auth_token=c00k1e; Path=/; HttpOnly"])
        let token = try await stub.makeClient().authLogin(password: "pw")
        #expect(token == "c00k1e")
    }

    @Test func anUnreadableReplyIsLoggedWithoutItsText() throws {
        let secret = #"{"ok": true, "result": {"password": "hunter2"}}"#
        let error: Error
        do {
            _ = try JSONDecoder().decode(GLKVMResponse<GLKVMInitStatus>.self, from: Data(secret.utf8))
            Issue.record("Expected the reply not to decode")
            return
        } catch let caught {
            error = caught
        }

        let line = GLKVMClient.unreadableReplyLine(path: "/api/init/is_inited", status: 200, byteCount: secret.utf8.count, error: error)

        #expect(line.hasPrefix("Could not read the reply to /api/init/is_inited (HTTP 200, \(secret.utf8.count) bytes): "))
        #expect(!line.contains("hunter2"))
        #expect(!line.contains("password"))
    }

    @Test func streamerState() async throws {
        let stub = device(KvmdReplies.streamer)
        let state = try await stub.makeClient().getStreamerState()
        #expect(state.params?.h264Bitrate == 5_000)
        #expect(state.source.online == true)
        #expect(stub.requests(to: "/api/streamer").count == 1)
    }

    @Test func hidStateAndItsJiggler() async throws {
        let stub = device(KvmdReplies.hid)
        let client = try stub.makeClient()

        let state = try await client.getHidState()
        #expect(state["connected"] == .bool(true))
        #expect(state["mouse"]?["absolute"]?.boolValue == true)
        #expect(state["keyboard"]?["leds"]?["num"]?.boolValue == true)

        let jiggler = try await client.getMouseJiggler()
        #expect(jiggler == GLKVMJigglerState(isAvailable: true, isActive: false, interval: 20))
        #expect(stub.requests(to: "/api/hid").count == 2)
    }

    @Test func firmwareWithoutAJigglerHasNone() async throws {
        let stub = device(KvmdReplies.hidWithoutJiggler)
        let jiggler = try await stub.makeClient().getMouseJiggler()
        #expect(jiggler == nil)
        #expect(stub.requests(to: "/api/hid").count == 1)
    }

    @Test func keymapsThroughTheClient() async throws {
        let stub = device(KvmdReplies.keymaps)
        let keymaps = try await stub.makeClient().getHidKeymaps()
        #expect(keymaps.keymaps.available.contains("en-us"))
        #expect(stub.requests(to: "/api/hid/keymaps").count == 1)
    }

    @Test func turnCredentialsThroughTheClient() async throws {
        let stub = device(KvmdReplies.turnFromFile)
        let turn = try await stub.makeClient().getTurnCredentials()
        #expect(turn.uris.count == 2)
        #expect(stub.requests(to: "/api/turn/get_turn").count == 1)
    }

    @Test func theSavedEDIDIsItsHex() async throws {
        let saved = device(KvmdReplies.edid)
        let none = device(KvmdReplies.edidNone)
        let hex = try await saved.makeClient().getEDID()
        let empty = try await none.makeClient().getEDID()
        #expect(hex == "00ffffffffffff0004720000000000002c1e0103")
        #expect(empty == "")
        #expect(saved.requests(to: "/api/upgrade/get_edid").count == 1)
        #expect(none.requests(to: "/api/upgrade/get_edid").count == 1)
    }

    @Test func aFailedEDIDReadIsA500WithTheMessage() async {
        let stub = device(KvmdReplies.edidFailed, status: 500)

        let error = await clientError { _ = try await stub.makeClient().getEDID() }

        guard case .httpError(500, let body)? = error else {
            Issue.record("Expected an HTTP 500, got \(String(describing: error))")
            return
        }
        #expect(body == "[Errno 5] Input/output error")
    }

    @Test(arguments: [KvmdReplies.atxGPIO, KvmdReplies.atxGLiNet, KvmdReplies.atxDisabled])
    func atxStateFromEachPlugin(json: String) async throws {
        let stub = device(json)
        let state = try await stub.makeClient().getAtxState()
        #expect(stub.requests(to: "/api/atx").count == 1)
        #expect(state["enabled"]?.boolValue != nil)
        #expect(state["busy"]?.boolValue == false)
        #expect(state["leds"]?["power"]?.boolValue != nil)
        #expect(state["leds"]?["hdd"]?.boolValue == false)
    }

    @Test func atxStateReadsPowerAndLEDs() async throws {
        let stubs = [device(KvmdReplies.atxGPIO), device(KvmdReplies.atxGLiNet), device(KvmdReplies.atxDisabled)]
        let gpio = try await stubs[0].makeClient().getAtxState()
        let glinet = try await stubs[1].makeClient().getAtxState()
        let disabled = try await stubs[2].makeClient().getAtxState()
        #expect(gpio["leds"]?["power"]?.boolValue == true)
        #expect(gpio["power"] == nil)
        #expect(glinet["power"]?.stringValue == "on")
        #expect(disabled["enabled"]?.boolValue == false)
        #expect(stubs.allSatisfy { $0.requests.count == 1 })
    }

    @Test func atxActionsAreSentAsKvmdsQuery() async throws {
        let stub = device(#"{"ok": true, "result": {}}"#)
        let client = try stub.makeClient()

        try await client.atxPower(.offHard)
        try await client.atxClick(.powerLong, wait: true)

        let power = try #require(stub.requests(to: "/api/atx/power").first)
        #expect(power.method == "POST")
        #expect(power.query == ["action": "off_hard"])
        let click = try #require(stub.requests(to: "/api/atx/click").first)
        #expect(click.query == ["button": "power_long", "wait": "true"])
    }

    @Test func msdPartitionsAndAWriteThroughTheClient() async throws {
        let partitionStub = device(KvmdReplies.partitions)
        let partitions = try await partitionStub.makeClient().msdPartitionShow()
        #expect(partitions.devices.keys.sorted() == ["/dev/mmcblk0p3"])
        #expect(partitionStub.requests(to: "/api/msd/partition_show").count == 1)

        let stub = device(KvmdReplies.msdWrite)
        let written = try await stub.makeClient().msdWrite(image: "debian.iso", data: Data(count: 4_096))
        #expect(written.image.written == 4_096)
        #expect(stub.requests(to: "/api/msd/write").first?.query == ["image": "debian.iso"])
    }
}
