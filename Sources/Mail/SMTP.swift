import Foundation

/// Sending: SMTP over TLS from the start (465) or after STARTTLS (587), as nanokit/email.py's smtplib does.
enum SMTPClient {
    static func send(host: String, port: Int, user: String, password: String, from: String, to: [String], message: Data,
                     implicitTLS: Bool? = nil) throws {
        let tls = implicitTLS ?? (port == 465)
        let s = try MailSocket(host: host, port: port, tls: tls)
        defer { s.close() }

        /// Reads one reply (its lines "250-…" up to "250 …"); throws unless its code is expected.
        @discardableResult
        func reply(_ ok: ClosedRange<Int>) throws -> String {
            var lines: [String] = []
            while true {
                let line = try s.readLine().mailText
                lines.append(line)
                if line.count < 4 || line[line.index(line.startIndex, offsetBy: 3)] != "-" { break }
            }
            let code = Int(lines.last?.prefix(3) ?? "") ?? 0
            let text = lines.map { String($0.dropFirst(4)) }.joined(separator: " ")
            guard ok.contains(code) else { throw MailSocket.Failure(message: "sending failed: \(code) \(text)") }
            return text
        }
        func say(_ line: String, _ ok: ClosedRange<Int> = 200...299) throws -> String {
            try s.write(line + "\r\n")
            return try reply(ok)
        }

        try reply(200...299)
        let me = "nanolocal.local"
        var features = try say("EHLO \(me)")
        if !tls {
            guard features.uppercased().contains("STARTTLS") else { throw MailSocket.Failure(message: "\(host) doesn't offer STARTTLS on port \(port)") }
            _ = try say("STARTTLS")
            s.secure()
            features = try say("EHLO \(me)")
        }
        // log in: PLAIN, else LOGIN
        let auth = features.uppercased()
        if auth.contains("PLAIN") || !auth.contains("LOGIN") {
            let token = Data(("\0" + user + "\0" + password).utf8).base64EncodedString()
            _ = try say("AUTH PLAIN " + token, 235...235)
        } else {
            _ = try say("AUTH LOGIN", 334...334)
            _ = try say(Data(user.utf8).base64EncodedString(), 334...334)
            _ = try say(Data(password.utf8).base64EncodedString(), 235...235)
        }
        _ = try say("MAIL FROM:<\(from)>")
        for r in to { _ = try say("RCPT TO:<\(r)>") }
        _ = try say("DATA", 354...354)
        // the message, lines starting with "." doubled, then a lone "."
        var body = message.mailText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        body = body.components(separatedBy: "\r\n").map { $0.hasPrefix(".") ? "." + $0 : $0 }.joined(separator: "\r\n")
        if !body.hasSuffix("\r\n") { body += "\r\n" }
        try s.write(body + ".\r\n")
        try reply(200...299)
        _ = try? say("QUIT", 200...299)
    }
}
