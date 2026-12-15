import Foundation
import Security
#if os(iOS) || os(macOS) || os(tvOS)
import Darwin
#endif

// MARK: - ADB RSA-2048 Key Pair (Android libcrypto_utils 格式)

final class SpiderVMAdbKeyPair {
    let privateKey: SecKey
    let androidPublicKeyBase64: String

    private init(privateKey: SecKey, androidPublicKeyBase64: String) {
        self.privateKey = privateKey
        self.androidPublicKeyBase64 = androidPublicKeyBase64
    }

    /// 加载或生成持久化在 `storageDir/adbkey.der` 的 RSA-2048 密钥对，用于免弹窗 ADB 授权。
    static func loadOrCreate(in storageDir: URL) throws -> SpiderVMAdbKeyPair {
        let keyURL = storageDir.appendingPathComponent("adbkey.der")
        let fm = FileManager.default
        let privKey: SecKey

        if fm.fileExists(atPath: keyURL.path),
           let der = try? Data(contentsOf: keyURL),
           let restored = restorePrivateKey(der: der) {
            privKey = restored
        } else {
            let attrs: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                kSecAttrKeySizeInBits as String: 2048,
            ]
            var cfErr: Unmanaged<CFError>?
            guard let generated = SecKeyCreateRandomKey(attrs as CFDictionary, &cfErr) else {
                throw SpiderVMError.backendFailure("生成 ADB RSA 密钥失败: \(cfErr?.takeRetainedValue().localizedDescription ?? "unknown")")
            }
            if let exported = SecKeyCopyExternalRepresentation(generated, &cfErr) as Data? {
                try? exported.write(to: keyURL, options: .atomic)
                var rv = URLResourceValues()
                rv.isExcludedFromBackup = true
                var mutableURL = keyURL
                try? mutableURL.setResourceValues(rv)
            }
            privKey = generated
        }

        guard let pubKey = SecKeyCopyPublicKey(privKey) else {
            throw SpiderVMError.backendFailure("无法导出 ADB 公钥")
        }
        var cfErr: Unmanaged<CFError>?
        guard let pkcs1 = SecKeyCopyExternalRepresentation(pubKey, &cfErr) as Data? else {
            throw SpiderVMError.backendFailure("导出 ADB PKCS#1 公钥失败")
        }
        let b64 = try encodeAndroidPubKey(pkcs1: pkcs1)
        return SpiderVMAdbKeyPair(privateKey: privKey, androidPublicKeyBase64: b64)
    }

    func sign(token: Data) throws -> Data {
        var cfErr: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(privateKey, .rsaSignatureDigestPKCS1v15SHA1, token as CFData, &cfErr) as Data? else {
            throw SpiderVMError.backendFailure("ADB AUTH 签名失败: \(cfErr?.takeRetainedValue().localizedDescription ?? "unknown")")
        }
        return sig
    }

    private static func restorePrivateKey(der: Data) -> SecKey? {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
    }

    // MARK: - Android 524-byte RSAPublicKey Encoding

    private static func encodeAndroidPubKey(pkcs1: Data) throws -> String {
        let wordCount = 64
        let (modulusBytes, exponent) = try parsePKCS1PublicKey(pkcs1)
        guard modulusBytes.count == wordCount * 4, exponent == 65537 else {
            throw SpiderVMError.backendFailure("ADB 公钥格式不符 (bytes=\(modulusBytes.count), e=\(exponent))")
        }

        var modulus = [UInt32](repeating: 0, count: wordCount)
        for i in 0..<wordCount {
            let offset = modulusBytes.count - 4 * (i + 1)
            var w: UInt32 = 0
            for b in 0..<4 { w = (w << 8) | UInt32(modulusBytes[offset + b]) }
            modulus[i] = w
        }

        var inv = modulus[0]
        for _ in 0..<5 { inv = inv &* (2 &- modulus[0] &* inv) }
        let n0inv = 0 &- inv

        var rr = [UInt32](repeating: 0, count: wordCount)
        rr[0] = 1
        for _ in 0..<(32 * wordCount * 2) {
            var carry: UInt32 = 0
            for i in 0..<wordCount {
                let next = rr[i] >> 31
                rr[i] = (rr[i] << 1) | carry
                carry = next
            }
            if carry == 1 || !isLess(rr, modulus) {
                var borrow: UInt64 = 0
                for i in 0..<wordCount {
                    let diff = UInt64(rr[i]) &- UInt64(modulus[i]) &- borrow
                    rr[i] = UInt32(truncatingIfNeeded: diff)
                    borrow = diff >> 63
                }
            }
        }

        var out = Data(capacity: 524)
        appendLE(&out, UInt32(wordCount))
        appendLE(&out, n0inv)
        for w in modulus { appendLE(&out, w) }
        for w in rr { appendLE(&out, w) }
        appendLE(&out, UInt32(65537))
        return out.base64EncodedString()
    }

    private static func isLess(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] {
            return a[i] < b[i]
        }
        return false
    }

    private static func appendLE(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func parsePKCS1PublicKey(_ der: Data) throws -> ([UInt8], UInt64) {
        let bytes = Array(der)
        var idx = 0
        func readTLV(expectedTag: UInt8) throws -> [UInt8] {
            guard idx < bytes.count, bytes[idx] == expectedTag else {
                throw SpiderVMError.backendFailure("DER 标签不匹配")
            }
            idx += 1
            guard idx < bytes.count else { throw SpiderVMError.backendFailure("DER 截断") }
            var len = Int(bytes[idx])
            idx += 1
            if (len & 0x80) != 0 {
                let count = len & 0x7F
                guard count > 0, count <= 4, idx + count <= bytes.count else {
                    throw SpiderVMError.backendFailure("DER 长度非法")
                }
                len = 0
                for _ in 0..<count { len = (len << 8) | Int(bytes[idx]); idx += 1 }
            }
            guard idx + len <= bytes.count else { throw SpiderVMError.backendFailure("DER 越界") }
            let slice = Array(bytes[idx..<(idx + len)])
            idx += len
            return slice
        }

        let seq = try readTLV(expectedTag: 0x30)
        var innerIdx = 0
        func readInner(expectedTag: UInt8) throws -> [UInt8] {
            guard innerIdx < seq.count, seq[innerIdx] == expectedTag else {
                throw SpiderVMError.backendFailure("DER 内部标签不匹配")
            }
            innerIdx += 1
            var len = Int(seq[innerIdx]); innerIdx += 1
            if (len & 0x80) != 0 {
                let count = len & 0x7F
                len = 0
                for _ in 0..<count { len = (len << 8) | Int(seq[innerIdx]); innerIdx += 1 }
            }
            let slice = Array(seq[innerIdx..<(innerIdx + len)])
            innerIdx += len
            return slice
        }

        var modulus = try readInner(expectedTag: 0x02)
        let expBytes = try readInner(expectedTag: 0x02)
        while modulus.first == 0 { modulus.removeFirst() }
        let exp = expBytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return (modulus, exp)
    }
}

// MARK: - Minimal ADB Wire Protocol Client (over Kernarium vsock fd)

final class SpiderVMAdbClient {
    private static let cmdCNXN: UInt32 = 0x4E584E43 // "CNXN"
    private static let cmdAUTH: UInt32 = 0x48545541 // "AUTH"
    private static let cmdOPEN: UInt32 = 0x4E45504F // "OPEN"
    private static let cmdOKAY: UInt32 = 0x59414B4F // "OKAY"
    private static let cmdWRTE: UInt32 = 0x45545257 // "WRTE"
    private static let cmdCLSE: UInt32 = 0x45534C43 // "CLSE"

    private static let authToken: UInt32 = 1
    private static let authSignature: UInt32 = 2
    private static let authRSAPublicKey: UInt32 = 3

    private let fd: Int32
    private let keyPair: SpiderVMAdbKeyPair
    private var maxPayload: Int = 4096
    private var nextLocalId: UInt32 = 1
    private var closed = false

    init(fd: Int32, keyPair: SpiderVMAdbKeyPair) {
        self.fd = fd
        self.keyPair = keyPair
        #if os(iOS) || os(macOS) || os(tvOS)
        var tv = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    deinit {
        closeConnection()
    }

    func closeConnection() {
        guard !closed else { return }
        closed = true
        #if os(iOS) || os(macOS) || os(tvOS)
        close(fd)
        #endif
    }

    /// 完成 CNXN + AUTH 握手。
    func connect() throws {
        let banner = Data("host::features=shell_v2,cmd\0".utf8)
        try writePacket(cmd: Self.cmdCNXN, arg0: 0x01000001, arg1: 1024 * 1024, payload: banner)

        var sentSig = false
        for _ in 0..<8 {
            let pkt = try readPacket()
            if pkt.cmd == Self.cmdCNXN {
                maxPayload = max(4096, min(Int(pkt.arg1), 1024 * 1024))
                return
            }
            if pkt.cmd == Self.cmdAUTH && pkt.arg0 == Self.authToken {
                if !sentSig {
                    sentSig = true
                    let sig = try keyPair.sign(token: pkt.payload)
                    try writePacket(cmd: Self.cmdAUTH, arg0: Self.authSignature, arg1: 0, payload: sig)
                } else {
                    let pub = Data("\(keyPair.androidPublicKeyBase64) tvbox@ios\0".utf8)
                    try writePacket(cmd: Self.cmdAUTH, arg0: Self.authRSAPublicKey, arg1: 0, payload: pub)
                }
                continue
            }
            throw SpiderVMError.backendFailure("ADB 握手收到非预期包 cmd=0x\(String(pkt.cmd, radix: 16))")
        }
        throw SpiderVMError.backendFailure("ADB AUTH 握手超时或被拒绝")
    }

    /// 执行 shell 命令并返回 stdout/stderr 文本。
    @discardableResult
    func shell(_ command: String) throws -> String {
        let localId = allocLocalId()
        let dest = Data("shell:\(command)\0".utf8)
        try writePacket(cmd: Self.cmdOPEN, arg0: localId, arg1: 0, payload: dest)

        var remoteId: UInt32 = 0
        var output = Data()

        while true {
            let pkt = try readPacket()
            if pkt.arg1 != localId { continue }
            switch pkt.cmd {
            case Self.cmdOKAY:
                remoteId = pkt.arg0
            case Self.cmdWRTE:
                remoteId = pkt.arg0
                output.append(pkt.payload)
                try writePacket(cmd: Self.cmdOKAY, arg0: localId, arg1: remoteId, payload: Data())
            case Self.cmdCLSE:
                if remoteId != 0 {
                    try? writePacket(cmd: Self.cmdCLSE, arg0: localId, arg1: remoteId, payload: Data())
                }
                return String(decoding: output, as: UTF8.self)
            default:
                break
            }
        }
    }

    /// 通过 ADB sync:SEND 协议推送本地文件到 Guest Android。
    func push(localURL: URL, remotePath: String) throws {
        let localId = allocLocalId()
        try writePacket(cmd: Self.cmdOPEN, arg0: localId, arg1: 0, payload: Data("sync:\0".utf8))

        let remoteId: UInt32
        while true {
            let pkt = try readPacket()
            if pkt.arg1 == localId && pkt.cmd == Self.cmdOKAY {
                remoteId = pkt.arg0
                break
            }
            if pkt.arg1 == localId && pkt.cmd == Self.cmdCLSE {
                throw SpiderVMError.backendFailure("ADB sync 服务被拒绝")
            }
        }

        // 1. SEND + "<remotePath>,0644"
        let sendSpec = Data("\(remotePath),33188".utf8) // 0100644
        var header = Data("SEND".utf8)
        appendLE(&header, UInt32(sendSpec.count))
        header.append(sendSpec)
        try sendStreamData(localId: localId, remoteId: remoteId, data: header)

        // 2. 分块发送 DATA（每块 <= 64 KiB）
        let fh = try FileHandle(forReadingFrom: localURL)
        defer { try? fh.close() }
        let chunkLimit = min(64 * 1024, max(4096, maxPayload - 8))
        while true {
            guard let chunk = try fh.read(upToCount: chunkLimit), !chunk.isEmpty else { break }
            var frame = Data("DATA".utf8)
            appendLE(&frame, UInt32(chunk.count))
            frame.append(chunk)
            try sendStreamData(localId: localId, remoteId: remoteId, data: frame)
        }

        // 3. DONE + mtime
        var done = Data("DONE".utf8)
        appendLE(&done, UInt32(Date().timeIntervalSince1970))
        try sendStreamData(localId: localId, remoteId: remoteId, data: done)

        // 4. 读取 sync 响应（OKAY / FAIL）
        var resp = Data()
        while resp.count < 8 {
            let pkt = try readPacket()
            if pkt.arg1 != localId { continue }
            if pkt.cmd == Self.cmdWRTE {
                resp.append(pkt.payload)
                try writePacket(cmd: Self.cmdOKAY, arg0: localId, arg1: remoteId, payload: Data())
            } else if pkt.cmd == Self.cmdCLSE {
                break
            }
        }
        try? writePacket(cmd: Self.cmdCLSE, arg0: localId, arg1: remoteId, payload: Data())

        let statusTag = String(decoding: resp.prefix(4), as: UTF8.self)
        guard statusTag == "OKAY" else {
            let reason = resp.count > 8 ? String(decoding: resp.dropFirst(8), as: UTF8.self) : statusTag
            throw SpiderVMError.backendFailure("ADB 推送 APK 失败: \(reason)")
        }
    }

    /// 将宿主机已连接的 TCP socket 双向透传到 Guest Android 的 `127.0.0.1:<guestPort>`（经由 adbd `tcp:<port>`，完全绕开 libslirp/eth0/wlan0）。
    func bridgeTCP(clientFD: Int32, guestPort: UInt16) throws {
        #if os(iOS) || os(macOS) || os(tvOS)
        var nosig: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let localId = allocLocalId()
        try writePacket(cmd: Self.cmdOPEN, arg0: localId, arg1: 0, payload: Data("tcp:\(guestPort)\0".utf8))

        let remoteId: UInt32
        while true {
            let pkt = try readPacket()
            if pkt.arg1 != localId { continue }
            if pkt.cmd == Self.cmdOKAY {
                remoteId = pkt.arg0
                break
            }
            if pkt.cmd == Self.cmdCLSE {
                throw SpiderVMError.backendFailure("ADB tcp:\(guestPort) 连接被拒绝")
            }
        }

        let writeLock = NSLock()
        let stateLock = NSLock()
        var finished = false
        let okaySem = DispatchSemaphore(value: 0)
        let doneGroup = DispatchGroup()

        func safeWritePacket(cmd: UInt32, arg0: UInt32, arg1: UInt32, payload: Data) throws {
            writeLock.lock()
            defer { writeLock.unlock() }
            try self.writePacket(cmd: cmd, arg0: arg0, arg1: arg1, payload: payload)
        }

        func markFinishedAndShutdown() {
            stateLock.lock()
            let wasFinished = finished
            finished = true
            stateLock.unlock()
            if !wasFinished {
                okaySem.signal()
                Darwin.shutdown(clientFD, SHUT_RDWR)
            }
        }

        // 线程 A：clientFD -> ADB WRTE (流控等待 OKAY)
        doneGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                markFinishedAndShutdown()
                doneGroup.leave()
            }
            let chunkSize = min(32 * 1024, max(4096, self.maxPayload))
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            while true {
                let n = Darwin.read(clientFD, &buffer, chunkSize)
                if n <= 0 {
                    // 客户端关闭或出错，通知对端关闭流
                    try? safeWritePacket(cmd: Self.cmdCLSE, arg0: localId, arg1: remoteId, payload: Data())
                    break
                }
                let payload = Data(bytes: buffer, count: n)
                do {
                    try safeWritePacket(cmd: Self.cmdWRTE, arg0: localId, arg1: remoteId, payload: payload)
                } catch {
                    break
                }
                // 等待 adbd 回 OKAY（超时保护 30s）
                if okaySem.wait(timeout: .now() + 30) == .timedOut {
                    break
                }
                stateLock.lock()
                let isDone = finished
                stateLock.unlock()
                if isDone { break }
            }
        }

        // 当前线程：ADB WRTE/OKAY/CLSE -> clientFD
        defer {
            markFinishedAndShutdown()
            try? safeWritePacket(cmd: Self.cmdCLSE, arg0: localId, arg1: remoteId, payload: Data())
            doneGroup.wait()
        }

        while true {
            let pkt: Packet
            do {
                pkt = try readPacket()
            } catch {
                break
            }
            if pkt.arg1 != localId { continue }
            switch pkt.cmd {
            case Self.cmdOKAY:
                okaySem.signal()
            case Self.cmdWRTE:
                if !pkt.payload.isEmpty {
                    let ok = pkt.payload.withUnsafeBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return true }
                        var sent = 0
                        while sent < pkt.payload.count {
                            let w = Darwin.write(clientFD, base.advanced(by: sent), pkt.payload.count - sent)
                            if w <= 0 { return false }
                            sent += w
                        }
                        return true
                    }
                    if !ok { return }
                }
                do {
                    try safeWritePacket(cmd: Self.cmdOKAY, arg0: localId, arg1: remoteId, payload: Data())
                } catch {
                    return
                }
            case Self.cmdCLSE:
                return
            default:
                break
            }
        }
        #endif
    }

    // MARK: - Low-level Framing

    private func allocLocalId() -> UInt32 {
        defer { nextLocalId &+= 1 }
        return nextLocalId
    }

    private func sendStreamData(localId: UInt32, remoteId: UInt32, data: Data) throws {
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + maxPayload)
            let slice = data.subdata(in: offset..<end)
            try writePacket(cmd: Self.cmdWRTE, arg0: localId, arg1: remoteId, payload: slice)
            while true {
                let pkt = try readPacket()
                if pkt.arg1 == localId && pkt.cmd == Self.cmdOKAY { break }
                if pkt.arg1 == localId && pkt.cmd == Self.cmdCLSE {
                    throw SpiderVMError.backendFailure("ADB sync 流意外关闭")
                }
            }
            offset = end
        }
    }

    private struct Packet {
        let cmd: UInt32
        let arg0: UInt32
        let arg1: UInt32
        let payload: Data
    }

    private func writePacket(cmd: UInt32, arg0: UInt32, arg1: UInt32, payload: Data) throws {
        var checksum: UInt32 = 0
        for b in payload { checksum &+= UInt32(b) }
        var hdr = Data(capacity: 24)
        appendLE(&hdr, cmd)
        appendLE(&hdr, arg0)
        appendLE(&hdr, arg1)
        appendLE(&hdr, UInt32(payload.count))
        appendLE(&hdr, checksum)
        appendLE(&hdr, cmd ^ 0xFFFFFFFF)
        try writeAll(hdr)
        if !payload.isEmpty {
            try writeAll(payload)
        }
    }

    private func readPacket() throws -> Packet {
        let hdr = try readExact(24)
        let cmd = readLE(hdr, 0)
        let arg0 = readLE(hdr, 4)
        let arg1 = readLE(hdr, 8)
        let len = Int(readLE(hdr, 12))
        let payload = len > 0 ? try readExact(len) : Data()
        return Packet(cmd: cmd, arg0: arg0, arg1: arg1, payload: payload)
    }

    private func writeAll(_ data: Data) throws {
        #if os(iOS) || os(macOS) || os(tvOS)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 {
                    throw SpiderVMError.backendFailure("ADB socket 写入失败 (errno=\(errno))")
                }
                sent += n
            }
        }
        #endif
    }

    private func readExact(_ count: Int) throws -> Data {
        #if os(iOS) || os(macOS) || os(tvOS)
        var buf = Data(count: count)
        try buf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var got = 0
            while got < count {
                let n = Darwin.read(fd, base.advanced(by: got), count - got)
                if n <= 0 {
                    throw SpiderVMError.backendFailure("ADB socket 读取失败 (n=\(n), errno=\(errno))")
                }
                got += n
            }
        }
        return buf
        #else
        return Data()
        #endif
    }

    private func appendLE(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func readLE(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

// MARK: - Local TCP -> Vsock ADB tcp:<port> Tunnel

/// 监听宿主机 `127.0.0.1:<localPort>`，将每个 TCP 连接通过 Kernarium `vsock:5555` 的 ADB `tcp:<guestPort>`
/// 直通转发到 Android Guest 内部回环 `127.0.0.1:<guestPort>`，彻底绕开 libslirp / eth0 / wlan0 路由抖动。
final class SpiderVMVsockTCPTunnel {
    private let localPort: UInt16
    private let guestPort: UInt16
    private let keyPair: SpiderVMAdbKeyPair
    private let connectVsock: (UInt32, Int32) -> Int32

    private let lock = NSLock()
    private let streamSemaphore = DispatchSemaphore(value: 6)
    private var listenFD: Int32 = -1
    private var running = false

    var isListening: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && listenFD >= 0
    }

    init(
        localPort: UInt16,
        guestPort: UInt16,
        keyPair: SpiderVMAdbKeyPair,
        connectVsock: @escaping (UInt32, Int32) -> Int32
    ) {
        self.localPort = localPort
        self.guestPort = guestPort
        self.keyPair = keyPair
        self.connectVsock = connectVsock
    }

    deinit {
        stop()
    }

    func start() throws {
        #if os(iOS) || os(macOS) || os(tvOS)
        lock.lock()
        if running {
            lock.unlock()
            return
        }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            lock.unlock()
            throw SpiderVMError.backendFailure("创建本地隧道 socket 失败 (errno=\(errno))")
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = localPort.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0 else {
            let err = errno
            Darwin.close(fd)
            lock.unlock()
            throw SpiderVMError.backendFailure("绑定 127.0.0.1:\(localPort) 失败 (errno=\(err))")
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            lock.unlock()
            throw SpiderVMError.backendFailure("监听 127.0.0.1:\(localPort) 失败 (errno=\(err))")
        }

        self.listenFD = fd
        self.running = true
        lock.unlock()

        tvboxLog("SpiderVM[Tunnel]: 已启动 vsock TCP 隧道 127.0.0.1:\(localPort) -> vsock:5555 -> guest:127.0.0.1:\(guestPort)")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        #endif
    }

    func stop() {
        #if os(iOS) || os(macOS) || os(tvOS)
        lock.lock()
        let fd = listenFD
        listenFD = -1
        running = false
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        #endif
    }

    private func acceptLoop(listenFD: Int32) {
        #if os(iOS) || os(macOS) || os(tvOS)
        while true {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &clientLen)
                }
            }
            if clientFD < 0 {
                lock.lock()
                let stillRunning = running
                lock.unlock()
                if !stillRunning { break }
                if errno == EINTR { continue }
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(clientFD: clientFD)
            }
        }
        #endif
    }

    private func handleClient(clientFD: Int32) {
        #if os(iOS) || os(macOS) || os(tvOS)
        defer { Darwin.close(clientFD) }
        // 限制同时打向 Guest adbd/worker 的并发隧道数，防止全源搜索瞬间 50+ 连接打爆 vsock 队列
        streamSemaphore.wait()
        defer { streamSemaphore.signal() }
        lock.lock()
        let stillRunning = running
        lock.unlock()
        guard stillRunning else { return }

        let vsockFD = connectVsock(5555, 3000)
        guard vsockFD >= 0 else { return }
        let adb = SpiderVMAdbClient(fd: vsockFD, keyPair: keyPair)
        defer { adb.closeConnection() }
        do {
            try adb.connect()
            try adb.bridgeTCP(clientFD: clientFD, guestPort: guestPort)
        } catch {
            // 连接尚未就绪或客户端主动断开属于正常情况，静默关闭
        }
        #endif
    }
}
