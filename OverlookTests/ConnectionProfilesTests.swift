import Foundation
import Testing
@testable import Overlook

@Suite("Connection profiles")
struct ConnectionProfilesTests {
    private let hexA = "00 ff ff ff ff ff ff 00 4c 2d"
    private let hexB = "00 ff ff ff ff ff ff 00 10 ac"

    @Test func aKVMThatMatchesIsLeftAlone() {
        let plan = ConnectionProfilePlan.make(
            profile: .lanDefault,
            desiredEdidHex: hexA,
            currentEdidHex: hexA.uppercased().replacingOccurrences(of: " ", with: "\n"),
            currentBitrate: QualityPreset.lossless.h264Bitrate,
            currentZeroDelay: true
        )
        #expect(plan.isEmpty)
    }

    @Test func whateverDiffersIsPutBack() {
        let plan = ConnectionProfilePlan.make(
            profile: .lanDefault,
            desiredEdidHex: hexA,
            currentEdidHex: hexB,
            currentBitrate: QualityPreset.medium.h264Bitrate,
            currentZeroDelay: false
        )
        #expect(plan.edidHex == hexA)
        #expect(plan.quality == .lossless)
        #expect(plan.zeroDelay == true)
    }

    @Test func whatCouldNotBeReadOrIsNotSetIsNotTouched() {
        let unread = ConnectionProfilePlan.make(
            profile: .lanDefault, desiredEdidHex: hexA, currentEdidHex: nil, currentBitrate: nil, currentZeroDelay: nil
        )
        #expect(unread.isEmpty)
        let empty = ConnectionProfilePlan.make(
            profile: ConnectionProfile(), desiredEdidHex: nil, currentEdidHex: hexB, currentBitrate: 1, currentZeroDelay: false
        )
        #expect(empty.isEmpty)
    }

    @Test func theDefaultsAreTheAgreedOnes() {
        #expect(ConnectionProfile.lanDefault.edid == .fitThisMac(.fullScreen, refreshHz: 50))
        #expect(ConnectionProfile.lanDefault.qualityPreset == .lossless)
        #expect(ConnectionProfile.lanDefault.zeroDelay == true)
        #expect(ConnectionProfile.tailscaleDefault.edid == .preset(id: "E1920x1080"))
        #expect(ConnectionProfile.tailscaleDefault.qualityPreset == .medium)
        let preset = ProfileEDID.preset(id: "E1920x1080").hex(areas: nil)
        #expect(preset.map { MonitorIdentity.isCarried(by: edidBytes($0)) } == true)
    }

    /// The 13-inch Air's full screen in pixels, 2560×1664, fits whole at 50 Hz: pixel for pixel.
    @Test func the13InchAirsWholePanelFitsAt50Hz() throws {
        let fit = try #require(FitThisMac.fit(width: 2560, height: 1664, refreshHz: 50))
        #expect(fit.width == 2560 && fit.height == 1664 && fit.refreshHz == 50)
        #expect(FitThisMac.fit(width: 2560, height: 1664, refreshHz: 45) == nil)
    }

    @Test func aFixedRateShrinksTheSizeRatherThanTheRate() throws {
        // 3456×2234 (a 16-inch MacBook Pro's pixels) does not fit at 60 Hz, so a smaller size does.
        let fit = try #require(FitThisMac.fit(width: 3456, height: 2234, refreshHz: 60))
        #expect(fit.refreshHz == 60)
        #expect(fit.width < 3456)
        #expect(FitThisMac.fits((fit.width, fit.height), at: 60))
    }

    @Test @MainActor func profilesAreStoredPerNetworkAndDefaultOn() throws {
        let suite = "ConnectionProfilesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = ConnectionProfilePreferences(defaults: defaults)
        #expect(preferences.enabled)
        #expect(preferences.profile(for: .lan) == .lanDefault)
        #expect(preferences.profile(for: .tailscale) == .tailscaleDefault)

        let custom = ConnectionProfile(edid: .preset(id: "E2560x1440"), quality: QualityPreset.high.rawValue, zeroDelay: false)
        preferences.setProfile(custom, for: .tailscale)
        preferences.enabled = false
        let reloaded = ConnectionProfilePreferences(defaults: defaults)
        #expect(reloaded.profile(for: .tailscale) == custom)
        #expect(reloaded.profile(for: .lan) == .lanDefault)
        #expect(!reloaded.enabled)
        #expect(reloaded.activeProfile(for: DeviceAddress(host: "192.168.1.5", port: 443)) == nil)
    }

    @Test @MainActor func theAddressPicksTheProfile() throws {
        let suite = "ConnectionProfilesTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ConnectionProfilePreferences(defaults: defaults)

        #expect(preferences.activeProfile(for: DeviceAddress(host: "192.168.1.5", port: 443))?.tag == .lan)
        #expect(preferences.activeProfile(for: DeviceAddress(host: "kvm.tail1234.ts.net", port: 443))?.tag == .tailscale)
        #expect(preferences.activeProfile(for: DeviceAddress(host: "100.72.1.9", port: 443))?.tag == .tailscale)
        #expect(preferences.activeProfile(for: DeviceAddress(host: "kvm.example.com", port: 443)) == nil)
    }

    @Test func everyPickerRowRoundTrips() {
        for choice in ProfileEDIDChoice.all {
            #expect(ProfileEDIDChoice.tag(for: choice.edid) == choice.tag)
            #expect(ProfileEDIDChoice.edid(for: choice.tag) == choice.edid)
        }
        #expect(Set(ProfileEDIDChoice.all.map(\.tag)).count == ProfileEDIDChoice.all.count)
    }
}
