import Foundation

extension FileManager {
    /// Copies a file as `copyItem(at:to:)` does, and where that is refused for want of
    /// permission, copies what the destination will take: the contents, the dates and
    /// the permissions, and each extended attribute it accepts.
    ///
    /// Some network shares take a file's contents and refuse an extended attribute
    /// that macOS keeps of its own, so a copy with everything fails there although the
    /// folder can be written to. The file itself is whole either way; an attribute the
    /// share will not hold is left behind.
    ///
    /// - Parameter whole: The copy with everything; for tests.
    func copyFile(
        at from: URL, to: URL, whole: ((URL, URL) throws -> Void)? = nil
    ) throws {
        do {
            if let whole { try whole(from, to) } else { try copyItem(at: from, to: to) }
        } catch {
            guard Self.isRefusalForWantOfPermission(error) else { throw error }
            // What a refused copy began is its own: the destination was not there before.
            try? removeItem(at: to)
            let plain = copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT | COPYFILE_SECURITY)
            guard copyfile(from.path, to.path, nil, plain) == 0 else {
                try? removeItem(at: to)
                throw error
            }
            Self.copyExtendedAttributesThatAreTaken(from: from, to: to)
        }
    }

    static func isRefusalForWantOfPermission(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain { return error.code == Int(EACCES) || error.code == Int(EPERM) }
        guard error.domain == NSCocoaErrorDomain,
              error.code == NSFileWriteNoPermissionError || error.code == NSFileReadNoPermissionError
        else { return false }
        return true
    }

    private static func copyExtendedAttributesThatAreTaken(from: URL, to: URL) {
        let size = listxattr(from.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(from.path, &names, size, XATTR_NOFOLLOW) == size else { return }
        for name in names.split(separator: 0).map({ String(cString: Array($0) + [0]) }) {
            let length = getxattr(from.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { continue }
            var value = [UInt8](repeating: 0, count: length)
            guard getxattr(from.path, name, &value, length, 0, XATTR_NOFOLLOW) == length else { continue }
            // One the destination will not hold is left behind.
            _ = setxattr(to.path, name, value, length, 0, XATTR_NOFOLLOW)
        }
    }
}
