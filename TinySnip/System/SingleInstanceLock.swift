import Darwin
import Foundation

final class SingleInstanceLock {
    // Debug and Release have different bundle identifiers but share this lock across login sessions.
    private static let path = "/Users/Shared/.cn.hqyang.TinySnip.instance.lock"
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        close(descriptor)
    }

    static func acquire() throws -> SingleInstanceLock? {
        let descriptor = try openLockFile()
        var acquired = false
        defer {
            if !acquired { close(descriptor) }
        }

        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw posixError() }
        guard attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), attributes.st_nlink == 1 else {
            throw POSIXError(.EINVAL)
        }

        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let failure = errno
            if failure == EWOULDBLOCK { return nil }
            if failure != EINTR { throw posixError(failure) }
        }
        // Keep the file in place. The kernel releases the lock when the process exits.
        acquired = true
        return SingleInstanceLock(descriptor: descriptor)
    }

    private static func openLockFile() throws -> Int32 {
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let descriptor = open(path, flags | O_CREAT | O_EXCL, mode_t(0o644))
        if descriptor >= 0 {
            if fchmod(descriptor, mode_t(0o644)) == 0 { return descriptor }
            let error = posixError()
            close(descriptor)
            throw error
        }
        guard errno == EEXIST else { throw posixError() }

        let existingDescriptor = open(path, flags)
        guard existingDescriptor >= 0 else { throw posixError() }
        return existingDescriptor
    }

    private static func posixError(_ code: Int32 = errno) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
