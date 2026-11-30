import Darwin
import Foundation

enum ControlSocket {
    private static let maximumFrameBytes = 256 * 1024

    static func directory() throws -> URL {
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard size > 1 else { throw POSIXError(.ENOENT) }
        var bytes = [CChar](repeating: 0, count: size)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &bytes, bytes.count) == size else {
            throw POSIXError(.ENOENT)
        }
        let path = String(decoding: bytes.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
        return URL(filePath: path, directoryHint: .isDirectory).appending(path: "kap2-control", directoryHint: .isDirectory)
    }

    static func connect() throws -> Int32 {
        let directory = try directory()
        try verifyDirectory(directory)
        let path = directory.appending(path: "control.sock").path
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posixError() }
        do {
            try configure(fd)
            try withAddress(path) { address, length in
                guard Darwin.connect(fd, address, length) == 0 else { throw posixError() }
            }
            try verifyPeer(fd)
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    static func listen() throws -> (fd: Int32, lock: Int32, path: String) {
        let directory = try directory()
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw posixError() }
        try verifyDirectory(directory)
        let lockPath = directory.appending(path: "control.lock").path
        let lock = Darwin.open(lockPath, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw posixError() }
        do {
            let path = directory.appending(path: "control.sock").path
            var old = stat()
            if lstat(path, &old) == 0 {
                guard old.st_mode & S_IFMT == S_IFSOCK, old.st_uid == geteuid() else { throw POSIXError(.EACCES) }
                guard unlink(path) == 0 else { throw posixError() }
            } else if errno != ENOENT {
                throw posixError()
            }
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw posixError() }
            var bound = false
            do {
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                      fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw posixError() }
                try withAddress(path) { address, length in
                    guard Darwin.bind(fd, address, length) == 0 else { throw posixError() }
                }
                bound = true
                guard chmod(path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else { throw posixError() }
                return (fd, lock, path)
            } catch {
                Darwin.close(fd)
                if bound { unlink(path) }
                throw error
            }
        } catch {
            Darwin.close(lock)
            throw error
        }
    }

    static func configure(_ fd: Int32) throws {
        var enabled: Int32 = 1
        var timeout = timeval(tv_sec: 8, tv_usec: 0)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, 0) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
        else { throw posixError() }
    }

    static func verifyPeer(_ fd: Int32) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { throw posixError() }
        guard uid == geteuid() else { throw POSIXError(.EACCES) }
    }

    static func receive<T: Decodable>(_ type: T.Type, from fd: Int32) throws -> T {
        var bytes = [UInt8](repeating: 0, count: 4096)
        var message = Data()
        while true {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw posixError() }
            guard count > 0 else { throw POSIXError(.ECONNRESET) }
            let chunk = bytes.prefix(count)
            let newline = chunk.firstIndex(of: 10)
            let frame = chunk.prefix(newline ?? count)
            guard message.count + frame.count <= maximumFrameBytes else { throw POSIXError(.EMSGSIZE) }
            message.append(contentsOf: frame)
            if newline != nil { return try JSONDecoder().decode(type, from: message) }
        }
    }

    static func send<T: Encodable>(_ message: T, to fd: Int32) throws {
        var frame = try JSONEncoder().encode(message)
        guard frame.count <= maximumFrameBytes else { throw POSIXError(.EMSGSIZE) }
        frame.append(10)
        try frame.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, base + offset, raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                if count < 0 { throw posixError() }
                guard count > 0 else { throw POSIXError(.EPIPE) }
                offset += count
            }
        }
    }

    private static func verifyDirectory(_ directory: URL) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0 else { throw posixError() }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw POSIXError(.EACCES)
        }
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        let bytes = path.utf8CString
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count <= capacity else { throw POSIXError(.ENAMETOOLONG) }
        let length = MemoryLayout<sockaddr_un>.size - capacity + bytes.count
        address.sun_len = UInt8(length)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
        }
        try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(length)) }
        }
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
