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

    /// 执行 shell 命令并返回 stdout/stderr 文本（支持为 pm install 等耗时命令临时放宽读超时）。
    @discardableResult
    func shell(_ command: String, timeoutSeconds: Int = 30) throws -> String {
        #if os(iOS) || os(macOS) || os(tvOS)
        if timeoutSeconds != 30 {
            var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }
        defer {
            if timeoutSeconds != 30 {
                var tv = timeval(tv_sec: 30, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            }
        }
        #endif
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
    private let streamSemaphore = DispatchSemaphore(value: 24)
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
                let err = errno
                lock.lock()
                let stillRunning = running
                if err == EBADF || err == EINVAL || err == EOPNOTSUPP {
                    running = false
                    if self.listenFD == listenFD { self.listenFD = -1 }
                }
                lock.unlock()
                if !stillRunning || err == EBADF || err == EINVAL || err == EOPNOTSUPP { break }
                if err == EINTR { continue }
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

// MARK: - ADB Reverse HTTP Proxy (Guest 127.0.0.1:9099 -> vsock:5555 -> iOS Host URLSession)

extension SpiderVMAdbClient {
    /// 通过当前已握手的 ADB 长连接注册 `reverse:forward:tcp:<guestPort>;tcp:<guestPort>`，
    /// 并持续受理 Guest 内 `worker-android` 发起的 HTTP 转发请求，使用宿主机原生 `URLSession` 代发外网请求。
    func runReverseHTTPProxy(guestPort: UInt16 = 9099, isStopped: @escaping () -> Bool) throws {
        #if os(iOS) || os(macOS) || os(tvOS)
        // 长连接读循环不设短超时，靠 stop() 关闭 fd 立即唤醒退出
        var noTimeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))

        let writeLock = NSLock()
        func safeWrite(cmd: UInt32, arg0: UInt32, arg1: UInt32, payload: Data) throws {
            writeLock.lock()
            defer { writeLock.unlock() }
            try writePacket(cmd: cmd, arg0: arg0, arg1: arg1, payload: payload)
        }

        // 1. 发送 reverse:forward 命令让 Guest adbd 在 127.0.0.1:<guestPort> 开启监听
        let regLocalId = allocLocalId()
        let regDest = Data("reverse:forward:tcp:\(guestPort);tcp:\(guestPort)\0".utf8)
        try safeWrite(cmd: Self.cmdOPEN, arg0: regLocalId, arg1: 0, payload: regDest)

        var regDone = false
        var regRemoteId: UInt32 = 0
        var regPayload = Data()
        while !regDone && !isStopped() {
            let pkt = try readPacket()
            if pkt.arg1 != regLocalId { continue }
            switch pkt.cmd {
            case Self.cmdOKAY:
                regRemoteId = pkt.arg0
            case Self.cmdWRTE:
                regRemoteId = pkt.arg0
                regPayload.append(pkt.payload)
                try safeWrite(cmd: Self.cmdOKAY, arg0: regLocalId, arg1: regRemoteId, payload: Data())
            case Self.cmdCLSE:
                if regRemoteId != 0 {
                    try? safeWrite(cmd: Self.cmdCLSE, arg0: regLocalId, arg1: regRemoteId, payload: Data())
                }
                regDone = true
            default:
                break
            }
        }
        let regResp = String(decoding: regPayload, as: UTF8.self)
        if regResp.hasPrefix("FAIL") {
            throw SpiderVMError.backendFailure("ADB reverse 注册失败: \(regResp)")
        }
        tvboxLog("SpiderVM[HostRelay]: ADB reverse tcp:\(guestPort) 注册成功 (\(regResp.isEmpty ? "OKAY" : regResp))")

        final class ReverseStream {
            let localId: UInt32
            let remoteId: UInt32
            var reqBuffer = Data()
            var dispatched = false
            var closed = false
            var tunnelSocket: Int32 = -1
            let okaySem = DispatchSemaphore(value: 0)
            let writeQueue: DispatchQueue
            init(localId: UInt32, remoteId: UInt32) {
                self.localId = localId
                self.remoteId = remoteId
                self.writeQueue = DispatchQueue(label: "com.tvbox.hostrelay.write.\(localId)", qos: .userInitiated)
            }
            func closeTunnelSocket() {
                if tunnelSocket >= 0 {
                    Darwin.shutdown(tunnelSocket, SHUT_RDWR)
                    Darwin.close(tunnelSocket)
                    tunnelSocket = -1
                }
            }
        }

        let streamsLock = NSLock()
        var streams: [UInt32: ReverseStream] = [:]

        defer {
            streamsLock.lock()
            for s in streams.values {
                s.closed = true
                s.closeTunnelSocket()
                s.okaySem.signal()
            }
            streams.removeAll()
            streamsLock.unlock()
        }

        // 2. 主循环：受理 Guest adbd 发起的反向流 OPEN / WRTE / OKAY / CLSE
        while !isStopped() {
            let pkt = try readPacket()
            switch pkt.cmd {
            case Self.cmdOPEN:
                let remoteId = pkt.arg0
                let localId = allocLocalId()
                let stream = ReverseStream(localId: localId, remoteId: remoteId)
                streamsLock.lock()
                streams[localId] = stream
                streamsLock.unlock()
                try safeWrite(cmd: Self.cmdOKAY, arg0: localId, arg1: remoteId, payload: Data())

            case Self.cmdWRTE:
                let localId = pkt.arg1
                streamsLock.lock()
                let stream = streams[localId]
                var readyData: Data?
                var tunnelFD: Int32 = -1
                if let stream {
                    if stream.tunnelSocket >= 0 {
                        tunnelFD = stream.tunnelSocket
                    } else if !stream.dispatched {
                        stream.reqBuffer.append(pkt.payload)
                        if Self.isCompleteHTTPRequest(stream.reqBuffer) {
                            stream.dispatched = true
                            readyData = stream.reqBuffer
                        }
                    }
                }
                streamsLock.unlock()

                if let stream {
                    try safeWrite(cmd: Self.cmdOKAY, arg0: localId, arg1: stream.remoteId, payload: Data())
                    if tunnelFD >= 0 && !pkt.payload.isEmpty {
                        // CONNECT 透明双向隧道：通过该流独立的串行队列严格按序写入远端 TCP socket，杜绝并发乱序破坏 TLS 流
                        let payload = pkt.payload
                        stream.writeQueue.async {
                            payload.withUnsafeBytes { raw in
                                guard let base = raw.baseAddress else { return }
                                var sent = 0
                                while sent < payload.count {
                                    let n = Darwin.write(tunnelFD, base.advanced(by: sent), payload.count - sent)
                                    if n <= 0 { break }
                                    sent += n
                                }
                            }
                        }
                    } else if let rawReq = readyData {
                        let chunkLimit = max(4096, min(self.maxPayload, 65536))
                        // 检测是否为 HTTPS CONNECT 代理请求（如 CONNECT movie.douban.com:443 HTTP/1.1）
                        if let connectTarget = Self.parseConnectTarget(rawReq) {
                            DispatchQueue.global(qos: .userInitiated).async {
                                let remoteFD = Self.connectHostTCP(host: connectTarget.host, port: connectTarget.port, timeoutSec: 12)
                                guard remoteFD >= 0 else {
                                    let failResp = Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                                    try? safeWrite(cmd: Self.cmdWRTE, arg0: stream.localId, arg1: stream.remoteId, payload: failResp)
                                    _ = stream.okaySem.wait(timeout: .now() + 5)
                                    try? safeWrite(cmd: Self.cmdCLSE, arg0: stream.localId, arg1: stream.remoteId, payload: Data())
                                    streamsLock.lock()
                                    stream.closed = true
                                    streams.removeValue(forKey: stream.localId)
                                    streamsLock.unlock()
                                    return
                                }
                                streamsLock.lock()
                                if stream.closed {
                                    streamsLock.unlock()
                                    Darwin.close(remoteFD)
                                    return
                                }
                                stream.tunnelSocket = remoteFD
                                streamsLock.unlock()

                                let okResp = Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)
                                do {
                                    try safeWrite(cmd: Self.cmdWRTE, arg0: stream.localId, arg1: stream.remoteId, payload: okResp)
                                    if stream.okaySem.wait(timeout: .now() + 15) == .timedOut {
                                        throw SpiderVMError.backendFailure("CONNECT OKAY timeout")
                                    }
                                    // 若 CONNECT 首包后面紧跟着余下字节，一并写入远端
                                    if !connectTarget.trailing.isEmpty {
                                        connectTarget.trailing.withUnsafeBytes { raw in
                                            guard let base = raw.baseAddress else { return }
                                            var sent = 0
                                            while sent < connectTarget.trailing.count {
                                                let n = Darwin.write(remoteFD, base.advanced(by: sent), connectTarget.trailing.count - sent)
                                                if n <= 0 { break }
                                                sent += n
                                            }
                                        }
                                    }
                                    // 持续把远端返回字节流推回 Guest
                                    var buf = [UInt8](repeating: 0, count: chunkLimit)
                                    while !isStopped() {
                                        let n = Darwin.read(remoteFD, &buf, buf.count)
                                        if n <= 0 { break }
                                        streamsLock.lock()
                                        let isClosed = stream.closed
                                        streamsLock.unlock()
                                        if isClosed { break }
                                        try safeWrite(cmd: Self.cmdWRTE, arg0: stream.localId, arg1: stream.remoteId, payload: Data(buf[0..<n]))
                                        if stream.okaySem.wait(timeout: .now() + 20) == .timedOut { break }
                                    }
                                } catch {
                                    // 隧道自然关闭
                                }
                                try? safeWrite(cmd: Self.cmdCLSE, arg0: stream.localId, arg1: stream.remoteId, payload: Data())
                                streamsLock.lock()
                                stream.closed = true
                                stream.closeTunnelSocket()
                                streams.removeValue(forKey: stream.localId)
                                streamsLock.unlock()
                            }
                        } else {
                            DispatchQueue.global(qos: .userInitiated).async {
                                let httpResp = SpiderVMHostHTTPProxyRelay.executeForwardedHTTP(rawRequest: rawReq)
                                var offset = 0
                                while offset < httpResp.count && !isStopped() {
                                    streamsLock.lock()
                                    let isClosed = stream.closed
                                    streamsLock.unlock()
                                    if isClosed { break }
                                    let end = min(httpResp.count, offset + chunkLimit)
                                    let slice = httpResp.subdata(in: offset..<end)
                                    do {
                                        try safeWrite(cmd: Self.cmdWRTE, arg0: stream.localId, arg1: stream.remoteId, payload: slice)
                                    } catch {
                                        break
                                    }
                                    if stream.okaySem.wait(timeout: .now() + 20) == .timedOut {
                                        break
                                    }
                                    offset = end
                                }
                                try? safeWrite(cmd: Self.cmdCLSE, arg0: stream.localId, arg1: stream.remoteId, payload: Data())
                                streamsLock.lock()
                                stream.closed = true
                                streams.removeValue(forKey: stream.localId)
                                streamsLock.unlock()
                            }
                        }
                    }
                }

            case Self.cmdOKAY:
                let localId = pkt.arg1
                streamsLock.lock()
                let stream = streams[localId]
                streamsLock.unlock()
                stream?.okaySem.signal()

            case Self.cmdCLSE:
                let localId = pkt.arg1
                streamsLock.lock()
                if let stream = streams.removeValue(forKey: localId) {
                    stream.closed = true
                    stream.closeTunnelSocket()
                    stream.okaySem.signal()
                }
                streamsLock.unlock()

            default:
                break
            }
        }
        #endif
    }

    private static func isCompleteHTTPRequest(_ data: Data) -> Bool {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = data.range(of: sep) else { return false }
        let headerData = data.subdata(in: 0..<range.lowerBound)
        let headerStr = String(decoding: headerData, as: UTF8.self)
        var contentLength = 0
        for line in headerStr.split(separator: "\r\n").dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                contentLength = Int(val) ?? 0
                break
            }
        }
        return data.count >= range.upperBound + contentLength
    }

    private static func parseConnectTarget(_ rawRequest: Data) -> (host: String, port: UInt16, trailing: Data)? {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = rawRequest.range(of: sep) else { return nil }
        let headerStr = String(decoding: rawRequest.subdata(in: 0..<range.lowerBound), as: UTF8.self)
        guard let firstLine = headerStr.split(separator: "\r\n", maxSplits: 1).first else { return nil }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0].uppercased() == "CONNECT" else { return nil }
        let hostPort = String(parts[1])
        let host: String
        let port: UInt16
        if let colon = hostPort.lastIndex(of: ":") {
            host = String(hostPort[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            port = UInt16(hostPort[hostPort.index(after: colon)...]) ?? 443
        } else {
            host = hostPort
            port = 443
        }
        guard !host.isEmpty else { return nil }
        let trailing = rawRequest.subdata(in: range.upperBound..<rawRequest.count)
        return (host, port, trailing)
    }

    private static func connectHostTCP(host: String, port: UInt16, timeoutSec: Int) -> Int32 {
        #if os(iOS) || os(macOS) || os(tvOS)
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return -1 }
        defer { freeaddrinfo(first) }
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let info = cur {
            let s = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if s >= 0 {
                var tv = timeval(tv_sec: timeoutSec, tv_usec: 0)
                setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                var nosig: Int32 = 1
                setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
                if Darwin.connect(s, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                    var readTV = timeval(tv_sec: 30, tv_usec: 0)
                    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &readTV, socklen_t(MemoryLayout<timeval>.size))
                    return s
                }
                Darwin.close(s)
            }
            cur = info.pointee.ai_next
        }
        return -1
        #else
        return -1
        #endif
    }
}

/// 宿主机反向 HTTP 代理中继器：通过 Kernarium vsock:5555 注册 Guest `127.0.0.1:9099`，
/// 让 Guest 内 `worker-android` 的全部外网 HTTP/HTTPS 请求经 iOS 原生 `URLSession` 发出，
/// 彻底免疫 Android 17 `netd` / `libslirp` / DNS / 证书隔离问题。
final class SpiderVMHostHTTPProxyRelay {
    private let guestPort: UInt16
    private let keyPair: SpiderVMAdbKeyPair
    private let connectVsock: (UInt32, Int32) -> Int32
    private let lock = NSLock()
    private var running = false
    private var activeClient: SpiderVMAdbClient?

    private static let redirectSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 35
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession,
                        task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let noRedirectDelegate = NoRedirectDelegate()
    private static let noRedirectSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 35
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg, delegate: noRedirectDelegate, delegateQueue: nil)
    }()

    init(guestPort: UInt16 = 9099,
         keyPair: SpiderVMAdbKeyPair,
         connectVsock: @escaping (UInt32, Int32) -> Int32) {
        self.guestPort = guestPort
        self.keyPair = keyPair
        self.connectVsock = connectVsock
    }

    deinit {
        stop()
    }

    func start() {
        lock.lock()
        if running {
            lock.unlock()
            return
        }
        running = true
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runLoop()
        }
    }

    func stop() {
        lock.lock()
        running = false
        let client = activeClient
        activeClient = nil
        lock.unlock()
        client?.closeConnection()
    }

    private func isRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func runLoop() {
        while isRunning() {
            let fd = connectVsock(5555, 2000)
            if fd < 0 {
                Thread.sleep(forTimeInterval: 1.0)
                continue
            }
            let client = SpiderVMAdbClient(fd: fd, keyPair: keyPair)
            lock.lock()
            if !running {
                lock.unlock()
                client.closeConnection()
                break
            }
            activeClient = client
            lock.unlock()

            do {
                try client.connect()
                try client.runReverseHTTPProxy(guestPort: guestPort, isStopped: { [weak self] in
                    !(self?.isRunning() ?? false)
                })
            } catch {
                if isRunning() {
                    tvboxLog("SpiderVM[HostRelay]: 反向隧道重连中 (\(error.localizedDescription))")
                }
            }

            lock.lock()
            if activeClient === client { activeClient = nil }
            lock.unlock()
            client.closeConnection()
            if isRunning() {
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }

    /// 解析 Guest 发来的 HTTP/1.1 转发请求并用 iOS 原生 `URLSession` 执行，返回标准 HTTP/1.1 响应字节流。
    static func executeForwardedHTTP(rawRequest: Data) -> Data {
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = rawRequest.range(of: sep) else {
            return buildHTTPResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data("Bad Request".utf8))
        }
        let headerStr = String(decoding: rawRequest.subdata(in: 0..<range.lowerBound), as: UTF8.self)
        let lines = headerStr.split(separator: "\r\n")
        var reqHeaders: [String: String] = [:]
        var origHeaders: [(String, String)] = []
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let rawK = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let k = rawK.lowercased()
                let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                reqHeaders[k] = v
                origHeaders.append((rawK, v))
            }
        }
        // 同时兼容两类协议：
        // 1) OkGoHelper 自定义转发（POST /proxy + X-Target-URL）
        // 2) 标准 HTTP 代理请求（如 GET http://example.com/path HTTP/1.1）
        let isCustomRelay = (reqHeaders["x-target-url"] != nil)
        let targetStr: String
        let method: String
        if let customTarget = reqHeaders["x-target-url"] {
            targetStr = customTarget
            method = (reqHeaders["x-target-method"] ?? "GET").uppercased()
        } else if let firstLine = lines.first {
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, (parts[1].hasPrefix("http://") || parts[1].hasPrefix("https://")) else {
                return buildHTTPResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data("Missing X-Target-URL".utf8))
            }
            method = String(parts[0]).uppercased()
            targetStr = String(parts[1])
        } else {
            return buildHTTPResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data("Bad Request".utf8))
        }
        guard let targetURL = URL(string: targetStr) else {
            return buildHTTPResponse(status: 400, headers: ["Content-Type": "text/plain"], body: Data("Invalid URL".utf8))
        }
        let followRedirects = isCustomRelay ? ((reqHeaders["x-target-follow-redirects"] ?? "1") != "0") : false

        var urlReq = URLRequest(url: targetURL)
        urlReq.httpMethod = method
        urlReq.timeoutInterval = 20

        if isCustomRelay,
           let b64 = reqHeaders["x-target-headers"],
           let decoded = Data(base64Encoded: b64),
           let dict = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] {
            for (k, v) in dict {
                let lk = k.lowercased()
                if lk == "host" || lk == "content-length" || lk == "accept-encoding" || lk == "connection" {
                    continue
                }
                urlReq.setValue(String(describing: v), forHTTPHeaderField: k)
            }
        } else if !isCustomRelay {
            for (k, v) in origHeaders {
                let lk = k.lowercased()
                if lk == "host" || lk == "content-length" || lk == "accept-encoding" || lk == "connection" || lk == "proxy-connection" {
                    continue
                }
                urlReq.setValue(v, forHTTPHeaderField: k)
            }
        }
        let bodyData = rawRequest.subdata(in: range.upperBound..<rawRequest.count)
        if !bodyData.isEmpty && (method == "POST" || method == "PUT" || method == "PATCH") {
            urlReq.httpBody = bodyData
        }

        let sem = DispatchSemaphore(value: 0)
        var outStatus = 502
        var outHeaders: [String: String] = ["Content-Type": "text/plain"]
        var outBody = Data()

        let session = followRedirects ? redirectSession : noRedirectSession
        let task = session.dataTask(with: urlReq) { data, response, error in
            if let http = response as? HTTPURLResponse {
                outStatus = http.statusCode
                var hdrs: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    hdrs[String(describing: k)] = String(describing: v)
                }
                outHeaders = hdrs
                outBody = data ?? Data()
            } else if let error {
                outStatus = 502
                outBody = Data(error.localizedDescription.utf8)
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + 25) == .timedOut {
            task.cancel()
            outStatus = 504
            outBody = Data("Host relay timeout".utf8)
        }
        if isCustomRelay {
            return buildHTTPResponse(status: outStatus, headers: outHeaders, body: outBody)
        }
        return buildStandardProxyResponse(status: outStatus, headers: outHeaders, body: outBody)
    }

    private static func buildStandardProxyResponse(status: Int, headers: [String: String], body: Data) -> Data {
        var head = "HTTP/1.1 \(status) OK\r\n"
        for (k, v) in headers {
            let lk = k.lowercased()
            if lk == "content-length" || lk == "transfer-encoding" || lk == "content-encoding" || lk == "connection" {
                continue
            }
            head += "\(k): \(v)\r\n"
        }
        head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }

    private static func buildHTTPResponse(status: Int, headers: [String: String], body: Data) -> Data {
        let hdrJson = (try? JSONSerialization.data(withJSONObject: headers)) ?? Data("{}".utf8)
        let hdrB64 = hdrJson.base64EncodedString()
        let head = "HTTP/1.1 200 OK\r\n" +
            "X-Real-Status: \(status)\r\n" +
            "X-Real-Headers: \(hdrB64)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }
}
