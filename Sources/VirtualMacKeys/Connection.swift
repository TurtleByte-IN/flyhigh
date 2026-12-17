import Foundation

struct KeysError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// A TCP connection to a VNC server on this Mac.
final class Connection {
    private let descriptor: Int32

    init(port: UInt16) throws(KeysError) {
        descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw KeysError("could not make a socket: \(String(cString: strerror(errno)))") }

        // A server that stops answering must fail the check, not hang it.
        var patience = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            let reason = String(cString: strerror(errno))
            close(descriptor)
            throw KeysError("could not connect to 127.0.0.1:\(port): \(reason)")
        }
    }

    deinit {
        close(descriptor)
    }

    func send(_ data: Data) throws(KeysError) {
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { write(descriptor, $0.baseAddress! + sent, data.count - sent) }
            guard count > 0 else { throw KeysError("the VNC server stopped taking data") }
            sent += count
        }
    }

    func receive(_ count: Int) throws(KeysError) -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let got = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress! + received, count - received) }
            guard got > 0 else { throw KeysError("the VNC server closed the connection or stopped answering") }
            received += got
        }
        return Data(buffer)
    }

    func receiveUInt32() throws(KeysError) -> UInt32 {
        try receive(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}
