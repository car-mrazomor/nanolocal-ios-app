import Foundation

/// A mail server connection (IMAP or SMTP): bytes in and out over TLS, from the start (ports 993, 465) or after
/// STARTTLS (587). Blocking, with a deadline: it's used on a background task, one connection for one job, as
/// nanocode's nanokit/email.py does.
final class MailSocket {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let input: InputStream
    private let output: OutputStream
    private var buffer = Data()
    let host: String
    var timeout: TimeInterval = 40

    init(host: String, port: Int, tls: Bool, timeout: TimeInterval = 40) throws {
        self.host = host
        self.timeout = timeout
        var i: InputStream?
        var o: OutputStream?
        Stream.getStreamsToHost(withName: host, port: port, inputStream: &i, outputStream: &o)
        guard let i, let o else { throw Failure(message: "can't reach \(host)") }
        input = i
        output = o
        if tls { secure() }
        input.open()
        output.open()
        let deadline = Date().addingTimeInterval(timeout)
        while input.streamStatus == .opening || output.streamStatus == .opening {
            if Date() > deadline { close(); throw Failure(message: "\(host) didn't answer") }
            Thread.sleep(forTimeInterval: 0.01)
        }
        try check()
    }

    deinit { close() }

    /// TLS from here on (STARTTLS once the server said go ahead; or from the start).
    func secure() {
        input.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
        output.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
        #if DEBUG
        // only the Mac test of the mail code, against a local server with a self-made certificate
        if Self.trustAnyForTests {
            let settings = [kCFStreamSSLValidatesCertificateChain as String: false] as CFDictionary
            input.setProperty(settings, forKey: Stream.PropertyKey(kCFStreamPropertySSLSettings as String))
            output.setProperty(settings, forKey: Stream.PropertyKey(kCFStreamPropertySSLSettings as String))
        }
        #endif
    }
    #if DEBUG
    nonisolated(unsafe) static var trustAnyForTests = false
    #endif

    func close() {
        input.close()
        output.close()
    }

    private func check() throws {
        for s in [input as Stream, output as Stream] where s.streamStatus == .error || s.streamStatus == .closed {
            let why = s.streamError?.localizedDescription ?? "the connection closed"
            throw Failure(message: "\(host): \(why)")
        }
    }

    func write(_ text: String) throws { try write(Data(text.utf8)) }

    func write(_ data: Data) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var sent = 0
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            while sent < data.count {
                try check()
                if output.hasSpaceAvailable {
                    let n = output.write(base + sent, maxLength: data.count - sent)
                    if n < 0 { throw Failure(message: "\(host): " + (output.streamError?.localizedDescription ?? "couldn't send")) }
                    sent += n
                } else {
                    if Date() > deadline { throw Failure(message: "\(host) stopped answering") }
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
        }
    }

    /// More bytes into the buffer (waits for at least one).
    private func fill() throws {
        let deadline = Date().addingTimeInterval(timeout)
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if input.hasBytesAvailable {
                let n = input.read(&chunk, maxLength: chunk.count)
                if n > 0 { buffer.append(chunk, count: n); return }
                if n < 0 { throw Failure(message: "\(host): " + (input.streamError?.localizedDescription ?? "couldn't read")) }
            }
            try check()
            if input.streamStatus == .atEnd { throw Failure(message: "\(host) closed the connection") }
            if Date() > deadline { throw Failure(message: "\(host) stopped answering") }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    /// One line, without its CRLF.
    func readLine() throws -> Data {
        while true {
            if let r = buffer.firstRange(of: Data([13, 10])) {
                let line = buffer[buffer.startIndex..<r.lowerBound]
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                return Data(line)
            }
            if buffer.count > 50_000_000 { throw Failure(message: "\(host) sent a line that never ends") }
            try fill()
        }
    }

    /// Exactly n bytes (an IMAP literal).
    func read(count n: Int) throws -> Data {
        while buffer.count < n { try fill() }
        let out = buffer.prefix(n)
        buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + n))
        return Data(out)
    }
}

extension Data {
    /// Text from a mail server: UTF-8, else Latin-1 (never fails).
    var mailText: String { String(data: self, encoding: .utf8) ?? String(decoding: self, as: UTF8.self) }
}
