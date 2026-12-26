// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import DirconProtocol

private func hex(_ data: Data) -> String { data.map { String(format: "%02X", $0) }.joined(separator: " ") }

private let ftmsBase = "00 00 10 00 80 00 00 80 5F 9B 34 FB"

@Suite struct DirconFrameTests {
    @Test func discoverServicesIsJustTheHeader() {
        #expect(hex(DirconRequest.discoverServices(sequence: 1).encoded()) == "01 01 01 00 00 00")
    }

    @Test func readCarriesTheCharacteristicAsA128BitUUID() {
        let frame = DirconRequest.read(characteristic: 0x2ACD, sequence: 7)
        #expect(hex(frame.encoded()) == "01 03 07 00 00 10 00 00 2A CD \(ftmsBase)")
    }

    @Test func writeToTheControlPointAppendsTheValue() {
        let start = DirconRequest.write(characteristic: 0x2AD9, value: [0x07], sequence: 2)
        #expect(hex(start.encoded()) == "01 04 02 00 00 11 00 00 2A D9 \(ftmsBase) 07")
        let speed = DirconRequest.write(characteristic: 0x2AD9, value: [0x02, 0x2C, 0x01], sequence: 3)
        #expect(hex(speed.encoded()) == "01 04 03 00 00 13 00 00 2A D9 \(ftmsBase) 02 2C 01")
    }

    @Test func enableNotificationsCarriesOneFlagByte() {
        let on = DirconRequest.enableNotifications(characteristic: 0x2ACD, on: true, sequence: 4)
        #expect(hex(on.encoded()) == "01 05 04 00 00 11 00 00 2A CD \(ftmsBase) 01")
        let off = DirconRequest.enableNotifications(characteristic: 0x2ACD, on: false, sequence: 5)
        #expect(hex(off.encoded()).hasSuffix(" 00"))
    }

    @Test func theLengthIsBigEndian() {
        let frame = DirconFrame(identifier: 0x04, sequence: 1, payload: Data(repeating: 0xAA, count: 300))
        let bytes = [UInt8](frame.encoded())
        #expect(bytes[4] == 0x01 && bytes[5] == 0x2C)
        #expect(bytes.count == 306)
    }

    @Test func namesAreReadable() {
        let failed = DirconFrame(identifier: 0x04, sequence: 9, responseCode: 5)
        #expect(failed.summary == "write characteristic #9, NOT ALLOWED FOR THIS CHARACTERISTIC")
        #expect(!failed.isSuccess)
        #expect(Dircon.name(ofIdentifier: 0x7E) == "unknown message 0x7E")
    }
}

@Suite struct DirconStreamTests {
    private func frameBytes(id: UInt8, seq: UInt8, payload: [UInt8]) -> Data {
        DirconFrame(identifier: id, sequence: seq, payload: Data(payload)).encoded()
    }

    @Test func aFrameSplitAcrossReadsIsAssembled() {
        var parser = DirconStreamParser()
        let bytes = frameBytes(id: 0x03, seq: 1, payload: Array(0..<20))
        #expect(parser.feed(bytes.prefix(4)).isEmpty)
        #expect(parser.feed(bytes.dropFirst(4).prefix(10)).isEmpty)
        let frames = parser.feed(bytes.dropFirst(14))
        #expect(frames.count == 1)
        #expect(frames[0].payload == Data(0..<20))
        #expect(parser.pendingBytes == 0)
    }

    @Test func severalFramesInOneReadAreSeparated() {
        var parser = DirconStreamParser()
        let one = frameBytes(id: 0x06, seq: 0, payload: [1, 2, 3])
        let two = frameBytes(id: 0x01, seq: 4, payload: [])
        let frames = parser.feed(one + two + frameBytes(id: 0x06, seq: 0, payload: [9]).prefix(5))
        #expect(frames.map(\.identifier) == [0x06, 0x01])
        #expect(frames[1].sequence == 4)
        #expect(parser.pendingBytes == 5)
    }
}

@Suite struct DirconUUIDTests {
    @Test func shortUUIDsRoundTrip() {
        let bytes = DirconUUID.bytes(short: 0x1826)
        #expect(hex(bytes) == "00 00 18 26 \(ftmsBase)")
        #expect(DirconUUID.short(of: bytes) == 0x1826)
        #expect(DirconUUID.display(bytes) == "1826")
    }

    @Test func otherUUIDsShowInFull() {
        let custom = Data([0xA0, 0x26, 0xE0, 0x01, 0x0A, 0x7D, 0x4A, 0xB3, 0x97, 0xFA, 0xF1, 0x50, 0x0F, 0x9F, 0xEB, 0x8B])
        #expect(DirconUUID.short(of: custom) == nil)
        #expect(DirconUUID.display(custom) == "A026E001-0A7D-4AB3-97FA-F1500F9FEB8B")
    }
}

@Suite struct DirconAnswerTests {
    @Test func serviceListIsSplitIntoUUIDs() {
        let payload = DirconUUID.bytes(short: 0x1826) + DirconUUID.bytes(short: 0x180A)
        let services = DirconAnswer.services(payload)
        #expect(services.map(DirconUUID.display) == ["1826", "180A"])
    }

    @Test func characteristicListHasTheServiceThenUUIDAndProperties() {
        var payload = DirconUUID.bytes(short: 0x1826)
        payload += DirconUUID.bytes(short: 0x2ACD) + Data([Dircon.propertyNotify])
        payload += DirconUUID.bytes(short: 0x2AD9) + Data([Dircon.propertyWrite | Dircon.propertyIndicate])
        let answer = DirconAnswer.characteristics(payload)
        #expect(answer.map { DirconUUID.display($0.service) } == "1826")
        #expect(answer?.items.map { DirconUUID.display($0.uuid) } == ["2ACD", "2AD9"])
        #expect(answer?.items.map(\.properties) == [0x04, 0x0A])
        #expect(Dircon.propertiesText(0x0A) == "write, indicate")
    }

    @Test func aNotificationIsAUUIDFollowedByTheValue() {
        let payload = DirconUUID.bytes(short: 0x2AD9) + Data([0x80, 0x07, 0x01])
        let n = DirconAnswer.value(payload)
        #expect(n.map { DirconUUID.short(of: $0.uuid) } == 0x2AD9)
        #expect(n?.value == Data([0x80, 0x07, 0x01]))
        #expect(DirconAnswer.value(Data([1, 2, 3])) == nil)
    }
}
