#if os(macOS)
import XCTest
@testable import UtilityCore

final class ExternalDisksTests: XCTestCase {
    /// Un plist XML con il dizionario dato (le voci sono già in XML).
    private func plist(_ body: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \(body)
        </dict>
        </plist>
        """.utf8)
    }

    // 1. Disco APFS su USB.
    func testInfoAPFSUSB() throws {
        let data = plist("""
        <key>VolumeName</key><string>Archivio Studio</string>
        <key>MountPoint</key><string>/Volumes/Archivio Studio</string>
        <key>DeviceIdentifier</key><string>disk4s1</string>
        <key>ParentWholeDisk</key><string>disk4</string>
        <key>BusProtocol</key><string>USB</string>
        <key>FilesystemType</key><string>apfs</string>
        <key>FilesystemName</key><string>APFS</string>
        <key>TotalSize</key><integer>2000398934016</integer>
        <key>APFSContainerFree</key><integer>120034000000</integer>
        <key>Ejectable</key><true/>
        <key>RemovableMedia</key><true/>
        <key>Internal</key><false/>
        <key>Encrypted</key><false/>
        <key>WritableVolume</key><true/>
        <key>WholeDisk</key><false/>
        <key>SMARTStatus</key><string>Not Supported</string>
        """)
        let info = try XCTUnwrap(DiskutilParse.info(data))
        XCTAssertEqual(info.volumeName, "Archivio Studio")
        XCTAssertEqual(info.mountPoint, "/Volumes/Archivio Studio")
        XCTAssertEqual(info.deviceIdentifier, "disk4s1")
        XCTAssertEqual(info.parentWholeDisk, "disk4")
        XCTAssertEqual(info.busProtocol, "USB")
        XCTAssertEqual(info.filesystemType, "apfs")
        XCTAssertEqual(info.filesystemName, "APFS")
        XCTAssertEqual(info.totalSize, 2_000_398_934_016)
        XCTAssertEqual(info.containerFree, 120_034_000_000)
        XCTAssertNil(info.freeSpace)
        XCTAssertTrue(info.ejectable)
        XCTAssertTrue(info.removableMedia)
        XCTAssertFalse(info.internalDisk)
        XCTAssertFalse(info.encrypted)
        XCTAssertTrue(info.writableVolume)
        XCTAssertFalse(info.wholeDisk)
        XCTAssertEqual(info.smartStatus, "Not Supported")

        let v = DiskClassify.volume(from: info, timeMachineMounts: [], smartOfWholeDisk: nil)
        XCTAssertEqual(v.fileSystem, .apfs)
        XCTAssertEqual(v.bus, .usb)
        XCTAssertEqual(v.freeBytes, 120_034_000_000)
        XCTAssertEqual(v.totalBytes, 2_000_398_934_016)
        XCTAssertEqual(v.smart, .notSupported)
        XCTAssertFalse(v.isReadOnly)
        XCTAssertEqual(v.id, "/Volumes/Archivio Studio")
        XCTAssertEqual(v.wholeDiskID, "disk4")
        XCTAssertFalse(v.isTimeMachine)
    }

    // 2. Scheda SD in FAT32.
    func testSDCardFAT32() throws {
        let data = plist("""
        <key>VolumeName</key><string>FOTOCAMERA</string>
        <key>MountPoint</key><string>/Volumes/FOTOCAMERA</string>
        <key>DeviceIdentifier</key><string>disk5s1</string>
        <key>BusProtocol</key><string>Secure Digital</string>
        <key>FilesystemType</key><string>msdos</string>
        <key>FilesystemName</key><string>MS-DOS FAT32</string>
        <key>TotalSize</key><integer>31914983424</integer>
        <key>FreeSpace</key><integer>20000000000</integer>
        """)
        let info = try XCTUnwrap(DiskutilParse.info(data))
        let v = DiskClassify.volume(from: info, timeMachineMounts: [], smartOfWholeDisk: nil)
        XCTAssertEqual(v.fileSystem, .fat32)
        XCTAssertEqual(v.bus, .sdCard)
        XCTAssertEqual(v.smart, .unknown)
        XCTAssertEqual(v.freeBytes, 20_000_000_000)
        XCTAssertFalse(v.isReadOnly)
        XCTAssertTrue(DiskAdvice.warnings(for: v).contains { $0.id == "fat32" })
    }

    // 3. Disco NTFS (sola lettura su Mac).
    func testNTFS() throws {
        let data = plist("""
        <key>VolumeName</key><string>WINDOWS</string>
        <key>MountPoint</key><string>/Volumes/WINDOWS</string>
        <key>FilesystemType</key><string>ntfs</string>
        <key>FilesystemName</key><string>Windows NT File System (NTFS)</string>
        <key>WritableVolume</key><false/>
        """)
        let info = try XCTUnwrap(DiskutilParse.info(data))
        XCTAssertFalse(info.writableVolume)
        let v = DiskClassify.volume(from: info, timeMachineMounts: [], smartOfWholeDisk: nil)
        XCTAssertEqual(v.fileSystem, .ntfs)
        XCTAssertTrue(v.isReadOnly)
        XCTAssertTrue(DiskAdvice.warnings(for: v).contains { $0.id == "ntfs" })
    }

    // 4. Disco cifrato (Encrypted oppure FileVault).
    func testEncrypted() throws {
        let encrypted = try XCTUnwrap(DiskutilParse.info(plist("""
        <key>VolumeName</key><string>Sicuro</string>
        <key>MountPoint</key><string>/Volumes/Sicuro</string>
        <key>FilesystemType</key><string>apfs</string>
        <key>Encrypted</key><true/>
        """)))
        let v = DiskClassify.volume(from: encrypted, timeMachineMounts: [], smartOfWholeDisk: nil)
        XCTAssertTrue(v.isEncrypted)
        XCTAssertFalse(DiskAdvice.warnings(for: v).contains { $0.id == "crypt" })

        let fileVault = try XCTUnwrap(DiskutilParse.info(plist("""
        <key>VolumeName</key><string>Sicuro</string>
        <key>MountPoint</key><string>/Volumes/Sicuro</string>
        <key>FilesystemType</key><string>apfs</string>
        <key>FileVault</key><true/>
        """)))
        let w = DiskClassify.volume(from: fileVault, timeMachineMounts: [], smartOfWholeDisk: nil)
        XCTAssertTrue(w.isEncrypted)
        XCTAssertFalse(DiskAdvice.warnings(for: w).contains { $0.id == "crypt" })

        // Lo stesso disco senza cifratura riceve l'avviso.
        let plain = try XCTUnwrap(DiskutilParse.info(plist("""
        <key>VolumeName</key><string>Aperto</string>
        <key>MountPoint</key><string>/Volumes/Aperto</string>
        <key>FilesystemType</key><string>apfs</string>
        """)))
        let p = DiskClassify.volume(from: plain, timeMachineMounts: [], smartOfWholeDisk: nil)
        XCTAssertTrue(DiskAdvice.warnings(for: p).contains { $0.id == "crypt" })
    }

    // 5. Salute SMART.
    func testSmart() {
        XCTAssertEqual(DiskClassify.smart("Verified"), .verified)
        XCTAssertEqual(DiskClassify.smart("Failing"), .failing)
        XCTAssertEqual(DiskClassify.smart("Not Supported"), .notSupported)
        XCTAssertEqual(DiskClassify.smart(nil), .unknown)

        let info = DiskutilInfo(volumeName: "Lavoro", mountPoint: "/Volumes/Lavoro", parentWholeDisk: "disk6",
                                filesystemType: "apfs")
        XCTAssertNil(info.smartStatus)
        let v = DiskClassify.volume(from: info, timeMachineMounts: [], smartOfWholeDisk: .verified)
        XCTAssertEqual(v.smart, .verified)
        // Lo stato del volume, se c'è, vale più di quello del disco fisico.
        var own = info
        own.smartStatus = "Failing"
        let f = DiskClassify.volume(from: own, timeMachineMounts: [], smartOfWholeDisk: .verified)
        XCTAssertEqual(f.smart, .failing)
        XCTAssertEqual(DiskAdvice.warnings(for: f).first?.id, "smart")
    }

    // 6. Disco quasi pieno.
    func testAlmostFull() {
        let critical = ExternalVolume(id: "a", name: "A", totalBytes: 1000, freeBytes: 40)
        let w1 = DiskAdvice.warnings(for: critical)
        XCTAssertEqual(w1.first?.id, "full")
        XCTAssertEqual(w1.first?.level, .critical)
        XCTAssertEqual(w1.last?.id, "eject")

        let warning = ExternalVolume(id: "b", name: "B", totalBytes: 1000, freeBytes: 90)
        let w2 = DiskAdvice.warnings(for: warning)
        XCTAssertEqual(w2.first { $0.id == "full" }?.level, .warning)

        let fine = ExternalVolume(id: "c", name: "C", totalBytes: 1000, freeBytes: 200)
        XCTAssertFalse(DiskAdvice.warnings(for: fine).contains { $0.id == "full" })
    }

    // 7. diskutil list -plist external.
    func testExternalList() {
        let data = plist("""
        <key>AllDisksAndPartitions</key>
        <array>
            <dict>
                <key>DeviceIdentifier</key><string>disk4</string>
                <key>Size</key><integer>64000000000</integer>
                <key>Content</key><string>GUID_partition_scheme</string>
                <key>Partitions</key>
                <array>
                    <dict>
                        <key>DeviceIdentifier</key><string>disk4s1</string>
                        <key>VolumeName</key><string>Chiavetta</string>
                        <key>MountPoint</key><string>/Volumes/Chiavetta</string>
                        <key>Size</key><integer>40000000000</integer>
                        <key>Content</key><string>Microsoft Basic Data</string>
                    </dict>
                    <dict>
                        <key>DeviceIdentifier</key><string>disk4s2</string>
                        <key>VolumeName</key><string>Seconda</string>
                        <key>Size</key><integer>23000000000</integer>
                        <key>Content</key><string>Microsoft Basic Data</string>
                    </dict>
                    <dict>
                        <key>DeviceIdentifier</key><string>disk4s3</string>
                        <key>Size</key><integer>209715200</integer>
                        <key>Content</key><string>EFI</string>
                    </dict>
                </array>
            </dict>
        </array>
        """)
        let list = DiskutilParse.externalList(data)
        XCTAssertEqual(list.count, 2)
        XCTAssertFalse(list.contains { $0.deviceID == "disk4s3" })
        let unmounted = list.filter { $0.mountPoint == nil }
        XCTAssertEqual(unmounted.count, 1)
        XCTAssertEqual(unmounted.first?.deviceID, "disk4s2")
        XCTAssertEqual(unmounted.first?.sizeBytes, 23_000_000_000)
        XCTAssertEqual(list.first { $0.deviceID == "disk4s1" }?.mountPoint, "/Volumes/Chiavetta")
    }

    // 8. tmutil destinationinfo.
    func testTimeMachine() {
        let text = """
        ====================================================
        Name          : Backup Studio
        Kind          : Local
        Mount Point   : /Volumes/Backup Studio
        ID            : 12345678-ABCD-4EF0-9876-0123456789AB
        """
        let destinations = DiskutilParse.timeMachineDestinations(text)
        XCTAssertEqual(destinations.count, 1)
        XCTAssertEqual(destinations.first?.name, "Backup Studio")
        XCTAssertEqual(destinations.first?.mountPoint, "/Volumes/Backup Studio")

        let info = DiskutilInfo(volumeName: "Backup Studio", mountPoint: "/Volumes/Backup Studio", filesystemType: "apfs")
        let mounts = Set(destinations.compactMap { $0.mountPoint })
        let v = DiskClassify.volume(from: info, timeMachineMounts: mounts, smartOfWholeDisk: nil)
        XCTAssertTrue(v.isTimeMachine)
        XCTAssertTrue(DiskAdvice.warnings(for: v).contains { $0.id == "tm" })
    }

    // 9. lsof.
    func testLsof() {
        let text = """
        COMMAND   PID USER   FD   TYPE DEVICE  SIZE/OFF NODE NAME
        QuickTime 123 utente txt  REG  1,18    1048576  42 /Volumes/Chiavetta/video.mov
        QuickTime 123 utente 4r   REG  1,18    1048576  42 /Volumes/Chiavetta/video.mov
        Finder    456 utente 12r  DIR  1,18    96       2  /Volumes/Chiavetta
        """
        XCTAssertEqual(DiskutilParse.lsofProcessNames(text), ["QuickTime", "Finder"])
    }

    // 10. La radice di un disco esterno è protetta, i file dentro no.
    func testSafetyPolicyVolumeRoot() {
        XCTAssertTrue(SafetyPolicy.default.isProtected(URL(fileURLWithPath: "/Volumes/Chiavetta")))
        XCTAssertFalse(SafetyPolicy.default.isProtected(URL(fileURLWithPath: "/Volumes/Chiavetta/vecchio.mov")))
    }
}
#endif
