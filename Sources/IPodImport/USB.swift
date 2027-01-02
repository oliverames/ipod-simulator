import DiskArbitration
import Foundation
import IOKit
import IPodLibrary

extension ConnectedIPod {
    /// The iPods with video that are connected and mounted. Other drives are never opened, only asked what hardware they are,
    /// so the Mac does not ask for access to every USB stick. `standIns` are volumes to treat as iPods in a test.
    public static func connected(standIns: [String] = ProcessInfo.processInfo.environment["IPODSIM_STANDIN"]?.split(separator: ":").map(String.init) ?? []) -> [ConnectedIPod] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []).compactMap { v in
            if standIns.contains(v.path) { return ConnectedIPod(volume: v, usbProduct: nil) }
            return appleProduct(of: v) == usbProduct ? ConnectedIPod(volume: v, usbProduct: usbProduct) : nil
        }
    }

    /// The USB product number of the Apple device that holds a volume.
    private static func appleProduct(of volume: URL) -> Int? {
        guard let session = DASessionCreate(nil), let disk = DADiskCreateFromVolumePath(nil, session, volume as CFURL) else { return nil }
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        func number(_ key: String) -> Int? {
            (IORegistryEntrySearchCFProperty(media, kIOServicePlane, key as CFString, nil, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? NSNumber)?.intValue
        }
        return number("idVendor") == 0x05AC ? number("idProduct") : nil
    }
}
